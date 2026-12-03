import AVFoundation
import VideoToolbox

/// Software HEVC encoding with libx265: decoded frames in, ready-to-mux CMSampleBuffers out.
final class X265Encoder {
    enum Rate {
        case crf(Double)
        /// Average bitrate in bits per second.
        case bitrate(Double)
    }

    struct ColorTags {
        var primaries: String
        var transfer: String
        var matrix: String
    }

    let formatDescription: CMVideoFormatDescription
    private(set) var error: Error?

    private let api: UnsafePointer<x265_api>
    private let param: UnsafeMutablePointer<x265_param>
    private let encoder: OpaquePointer
    private let pictureIn: UnsafeMutablePointer<x265_picture>
    private let pictureOut: UnsafeMutablePointer<x265_picture>
    private let width: Int
    private let height: Int
    private let frameDuration: CMTime
    private let transfer: VTPixelTransferSession
    private let pool: CVPixelBufferPool
    private var flushing = false
    private var finished = false

    private static let timescale: Int32 = 90_000

    init(width: Int, height: Int, fps: Double, rate: Rate, maxBitrate: Double?,
         color: ColorTags?, preset: String) throws {
        guard let api = vs_x265_api(), let param = api.pointee.param_alloc() else {
            throw CompressError.failed("x265 недоступен")
        }
        self.api = api
        self.param = param
        self.width = width
        self.height = height
        frameDuration = CMTime(value: CMTimeValue((Double(Self.timescale) / fps).rounded()), timescale: Self.timescale)

        _ = api.pointee.param_default_preset(param, preset, nil)
        let fpsMilli = Int((fps * 1000).rounded())
        var options: [(String, String)] = [
            ("input-res", "\(width)x\(height)"),
            ("fps", fpsMilli % 1000 == 0 ? "\(fpsMilli / 1000)" : "\(fpsMilli)/1000"),
            ("input-csp", "i420"),
            ("annexb", "0"),          // length-prefixed NALs, as MP4 expects
            ("repeat-headers", "0"),
            ("open-gop", "0"),        // every keyframe is a clean IDR
            ("keyint", "\(max(Int(fps.rounded()) * 5, 10))"),
            ("info", "0"),
            ("log-level", "error"),
        ]
        switch rate {
        case .crf(let crf):
            options.append(("crf", String(format: "%.1f", crf)))
        case .bitrate(let bps):
            options.append(("bitrate", "\(max(Int(bps / 1000), 1))"))
        }
        if let maxBitrate {
            // Caps peaks so a re-encode never balloons past the source's own data rate.
            let kbps = max(Int(maxBitrate / 1000), 1)
            options += [("vbv-maxrate", "\(kbps)"), ("vbv-bufsize", "\(kbps * 2)")]
        }
        if let color {
            options += [("colorprim", color.primaries), ("transfer", color.transfer),
                        ("colormatrix", color.matrix), ("range", "limited")]
        }
        for (name, value) in options where api.pointee.param_parse(param, name, value) != 0 {
            api.pointee.param_free(param)
            throw CompressError.failed("x265 не принял параметр \(name)=\(value)")
        }

        guard let encoder = api.pointee.encoder_open(param) else {
            api.pointee.param_free(param)
            throw CompressError.failed("Не удалось запустить x265")
        }
        guard let pictureIn = api.pointee.picture_alloc(), let pictureOut = api.pointee.picture_alloc() else {
            api.pointee.encoder_close(encoder)
            api.pointee.param_free(param)
            throw CompressError.failed("Нет памяти для x265")
        }
        self.encoder = encoder
        self.pictureIn = pictureIn
        self.pictureOut = pictureOut

        formatDescription = try Self.makeFormatDescription(api: api, encoder: encoder)

        var session: VTPixelTransferSession?
        VTPixelTransferSessionCreate(allocator: nil, pixelTransferSessionOut: &session)
        var pool: CVPixelBufferPool?
        CVPixelBufferPoolCreate(nil, nil, [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8Planar,
            kCVPixelBufferWidthKey: width,
            kCVPixelBufferHeightKey: height,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
        ] as CFDictionary, &pool)
        guard let session, let pool else { throw CompressError.failed("Не удалось подготовить кадры для x265") }
        transfer = session
        self.pool = pool
    }

    deinit {
        api.pointee.encoder_close(encoder)
        api.pointee.picture_free(pictureIn)
        api.pointee.picture_free(pictureOut)
        api.pointee.param_free(param)
    }

    /// Pulls decoded frames from `frames` until x265 emits the next access unit; nil when done.
    func nextSample(from frames: () -> CMSampleBuffer?, onInput: (CMTime) -> Void) -> CMSampleBuffer? {
        do {
            while !finished {
                if !flushing {
                    guard let frame = frames(), let image = CMSampleBufferGetImageBuffer(frame) else {
                        flushing = true
                        continue
                    }
                    let pts = CMSampleBufferGetPresentationTimeStamp(frame)
                    onInput(pts)
                    if let sample = try encode(image, pts: pts) { return sample }
                } else if let sample = try encode(nil, pts: .invalid) {
                    return sample
                } else {
                    finished = true
                }
            }
        } catch {
            self.error = error
            finished = true
        }
        return nil
    }

    private func encode(_ image: CVPixelBuffer?, pts: CMTime) throws -> CMSampleBuffer? {
        var nals: UnsafeMutablePointer<x265_nal>?
        var nalCount: UInt32 = 0
        let result: Int32

        if let image {
            var converted: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &converted)
            guard let converted,
                  VTPixelTransferSessionTransferImage(transfer, from: image, to: converted) == noErr else {
                throw CompressError.failed("Не удалось преобразовать кадр")
            }
            CVPixelBufferLockBaseAddress(converted, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(converted, .readOnly) }

            api.pointee.picture_init(param, pictureIn)
            pictureIn.pointee.planes.0 = CVPixelBufferGetBaseAddressOfPlane(converted, 0)
            pictureIn.pointee.planes.1 = CVPixelBufferGetBaseAddressOfPlane(converted, 1)
            pictureIn.pointee.planes.2 = CVPixelBufferGetBaseAddressOfPlane(converted, 2)
            pictureIn.pointee.stride.0 = Int32(CVPixelBufferGetBytesPerRowOfPlane(converted, 0))
            pictureIn.pointee.stride.1 = Int32(CVPixelBufferGetBytesPerRowOfPlane(converted, 1))
            pictureIn.pointee.stride.2 = Int32(CVPixelBufferGetBytesPerRowOfPlane(converted, 2))
            pictureIn.pointee.pts = CMTimeConvertScale(pts, timescale: Self.timescale, method: .roundHalfAwayFromZero).value
            // x265 copies the pixels during this call, so the buffer can be released right after.
            result = api.pointee.encoder_encode(encoder, &nals, &nalCount, pictureIn, pictureOut)
        } else {
            result = api.pointee.encoder_encode(encoder, &nals, &nalCount, nil, pictureOut)
        }

        guard result >= 0 else { throw CompressError.failed("Ошибка кодирования x265") }
        guard nalCount > 0, let nals else { return nil }
        return try makeSample(nals: UnsafeBufferPointer(start: nals, count: Int(nalCount)))
    }

    private func makeSample(nals: UnsafeBufferPointer<x265_nal>) throws -> CMSampleBuffer {
        let total = nals.reduce(0) { $0 + Int($1.sizeBytes) }
        var block: CMBlockBuffer?
        CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: total,
                                           blockAllocator: nil, customBlockSource: nil, offsetToData: 0,
                                           dataLength: total, flags: kCMBlockBufferAssureMemoryNowFlag,
                                           blockBufferOut: &block)
        guard let block else { throw CompressError.failed("Нет памяти для кадра") }
        var offset = 0
        for nal in nals {
            CMBlockBufferReplaceDataBytes(with: nal.payload, blockBuffer: block,
                                          offsetIntoDestination: offset, dataLength: Int(nal.sizeBytes))
            offset += Int(nal.sizeBytes)
        }

        var timing = CMSampleTimingInfo(
            duration: frameDuration,
            presentationTimeStamp: CMTime(value: pictureOut.pointee.pts, timescale: Self.timescale),
            decodeTimeStamp: CMTime(value: pictureOut.pointee.dts, timescale: Self.timescale))
        var size = total
        var sample: CMSampleBuffer?
        CMSampleBufferCreateReady(allocator: nil, dataBuffer: block, formatDescription: formatDescription,
                                  sampleCount: 1, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
                                  sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sample)
        guard let sample else { throw CompressError.failed("Не удалось собрать кадр") }

        if pictureOut.pointee.sliceType != X265_TYPE_IDR,
           let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true),
           CFArrayGetCount(attachments) > 0 {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(dict, Unmanaged.passUnretained(kCMSampleAttachmentKey_NotSync).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        return sample
    }

    private static func makeFormatDescription(api: UnsafePointer<x265_api>,
                                              encoder: OpaquePointer) throws -> CMVideoFormatDescription {
        var nals: UnsafeMutablePointer<x265_nal>?
        var count: UInt32 = 0
        guard api.pointee.encoder_headers(encoder, &nals, &count) >= 0, let nals else {
            throw CompressError.failed("x265 не выдал заголовки потока")
        }
        // VPS, SPS, PPS, each with a 4-byte length prefix (annexb=0) that the format description must not include.
        let parameterSets = UnsafeBufferPointer(start: nals, count: Int(count))
            .filter { (32...34).contains($0.type) }
            .map { Data(bytes: $0.payload + 4, count: Int($0.sizeBytes) - 4) }
        guard parameterSets.count == 3 else { throw CompressError.failed("Неполные заголовки HEVC") }

        var description: CMVideoFormatDescription?
        let status = parameterSets[0].withUnsafeBytes { vps in
            parameterSets[1].withUnsafeBytes { sps in
                parameterSets[2].withUnsafeBytes { pps in
                    let pointers = [vps, sps, pps].map { $0.bindMemory(to: UInt8.self).baseAddress! }
                    let sizes = parameterSets.map(\.count)
                    return CMVideoFormatDescriptionCreateFromHEVCParameterSets(
                        allocator: nil, parameterSetCount: 3, parameterSetPointers: pointers,
                        parameterSetSizes: sizes, nalUnitHeaderLength: 4, extensions: nil,
                        formatDescriptionOut: &description)
                }
            }
        }
        guard status == noErr, let description else {
            throw CompressError.failed("Не удалось описать поток HEVC (\(status))")
        }
        return description
    }

    /// Maps the source's CoreVideo color tags to x265's names so colors survive the re-encode.
    static func colorTags(from fd: CMFormatDescription) -> ColorTags? {
        func ext(_ key: CFString) -> String? {
            CMFormatDescriptionGetExtension(fd, extensionKey: key) as? String
        }
        let primaries: [String: String] = [
            kCVImageBufferColorPrimaries_ITU_R_709_2 as String: "bt709",
            kCVImageBufferColorPrimaries_SMPTE_C as String: "smpte170m",
            kCVImageBufferColorPrimaries_EBU_3213 as String: "bt470bg",
            kCVImageBufferColorPrimaries_ITU_R_2020 as String: "bt2020",
            kCVImageBufferColorPrimaries_P3_D65 as String: "smpte432",
        ]
        let transfers: [String: String] = [
            kCVImageBufferTransferFunction_ITU_R_709_2 as String: "bt709",
            kCVImageBufferTransferFunction_SMPTE_240M_1995 as String: "smpte240m",
            kCVImageBufferTransferFunction_sRGB as String: "iec61966-2-1",
        ]
        let matrices: [String: String] = [
            kCVImageBufferYCbCrMatrix_ITU_R_709_2 as String: "bt709",
            kCVImageBufferYCbCrMatrix_ITU_R_601_4 as String: "smpte170m",
            kCVImageBufferYCbCrMatrix_SMPTE_240M_1995 as String: "smpte240m",
        ]
        guard let p = ext(kCMFormatDescriptionExtension_ColorPrimaries).flatMap({ primaries[$0] }),
              let t = ext(kCMFormatDescriptionExtension_TransferFunction).flatMap({ transfers[$0] }),
              let m = ext(kCMFormatDescriptionExtension_YCbCrMatrix).flatMap({ matrices[$0] }) else { return nil }
        return ColorTags(primaries: p, transfer: t, matrix: m)
    }
}
