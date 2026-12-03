import AVFoundation
import VideoToolbox

enum Engine: String, CaseIterable, Identifiable {
    case x265 = "HEVC — лучшее сжатие"
    case hardwareHEVC = "HEVC — быстро"
    case hardwareH264 = "H.264 — совместимость"
    var id: Self { self }

    var isHardware: Bool { self != .x265 }

    /// Bits per pixel per frame that still looks clean; picks the resolution in size mode.
    var comfortableBitsPerPixel: Double {
        switch self {
        case .x265: return 0.03
        case .hardwareHEVC: return 0.055
        case .hardwareH264: return 0.08
        }
    }

    /// Below this, even the smallest allowed resolution turns to mush.
    var minimumBitsPerPixel: Double { comfortableBitsPerPixel * 0.5 }
}

/// Compression levels, mirroring what online converters offer. Resolution is left alone.
enum Level: String, CaseIterable, Identifiable {
    case optimal = "Оптимальный"
    case small = "Маленький"
    case smallest = "Самый маленький"
    var id: Self { self }

    /// x265 constant rate factor (lower = better).
    var crf: Double {
        switch self {
        case .optimal: return 23
        case .small: return 26
        case .smallest: return 29
        }
    }

    /// VideoToolbox constant-quality value (0...1, higher = better), tuned to land near the x265 levels.
    func hardwareQuality(_ engine: Engine) -> Double {
        let base: Double
        switch self {
        case .optimal: base = 0.62
        case .small: base = 0.52
        case .smallest: base = 0.44
        }
        // H.264 needs more bits for the same look.
        return engine == .hardwareH264 ? base + 0.12 : base
    }

    var audioBitrate: Int {
        switch self {
        case .optimal: return 128_000
        case .small, .smallest: return 96_000
        }
    }
}

enum MaxResolution: String, CaseIterable, Identifiable {
    case original = "Как в оригинале"
    case p2160 = "4K (2160p)"
    case p1080 = "1080p"
    case p720 = "720p"
    case p480 = "480p"
    var id: Self { self }

    var shortSide: CGFloat? {
        switch self {
        case .original: return nil
        case .p2160: return 2160
        case .p1080: return 1080
        case .p720: return 720
        case .p480: return 480
        }
    }
}

enum CompressionMode: String, CaseIterable, Identifiable {
    case quality = "По качеству"
    case targetSize = "По размеру"
    var id: Self { self }
}

struct CompressionSettings {
    var mode: CompressionMode = .quality
    var engine: Engine = .x265
    var level: Level = .optimal
    var resolution: MaxResolution = .original
    var targetSizeMB: Double = 5
    var keepAudio = true
}

struct CompressionResult {
    var size: CGSize
    var fps: Double
    var engine: Engine
    var attempts: Int
}

enum CompressError: LocalizedError {
    case noVideoTrack
    case cancelled
    case cannotFit(targetMB: Double, minimumMB: Double)
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .noVideoTrack: return "В файле нет видеодорожки"
        case .cancelled: return "Отменено"
        case let .cannotFit(target, minimum):
            return "В \(Self.mb(target)) без «каши» не влезет: этому видео нужно минимум ~\(Self.mb(minimum)). "
                + "Увеличьте лимит или выберите режим «По качеству»"
        case .failed(let msg): return msg
        }
    }

    var isCannotFit: Bool {
        if case .cannotFit = self { return true }
        return false
    }

    private static func mb(_ value: Double) -> String {
        value.truncatingRemainder(dividingBy: 1) == 0 ? "\(Int(value)) МБ" : String(format: "%.1f МБ", value)
    }
}

private struct AudioPlan {
    var bitrate: Int
    var channels = 2
    var sampleRate = 48_000
}

private enum RateControl {
    case quality(Level)
    /// Average video bitrate in bits per second.
    case bitrate(Double)
}

private struct EncodePlan {
    var engine: Engine
    var isHDR: Bool
    var size: CGSize
    /// Output frame rate; frames are dropped when it's below the source rate.
    var fps: Double
    var sourceFps: Double
    var rate: RateControl
    var sourceBitrate: Double?
    var audio: AudioPlan?

    var minFrameInterval: Double { fps < sourceFps * 0.95 ? 1 / fps : 0 }
}

/// Feeds one writer input from a sample source on the writer's callback queue.
/// @unchecked: the input and source are only touched from that one serial queue.
private final class PumpJob: @unchecked Sendable {
    private let input: AVAssetWriterInput
    private let next: () -> CMSampleBuffer?

    init(input: AVAssetWriterInput, next: @escaping () -> CMSampleBuffer?) {
        self.input = input
        self.next = next
    }

    func run(queue: DispatchQueue) async {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            input.requestMediaDataWhenReady(on: queue) { [self] in
                while input.isReadyForMoreMediaData {
                    guard let sample = next(), input.append(sample) else {
                        input.markAsFinished()
                        cont.resume()
                        return
                    }
                }
            }
        }
    }
}

final class VideoCompressor {
    private var reader: AVAssetReader?
    private var isCancelled = false

    /// Never go below this short side in size mode, it stops being watchable.
    static let minimumShortSide: CGFloat = 480

    func cancel() {
        isCancelled = true
        reader?.cancelReading()
    }

    @discardableResult
    func compress(input: URL, output: URL, settings: CompressionSettings,
                  progress: @escaping (Double) -> Void) async throws -> CompressionResult {
        let asset = AVURLAsset(url: input)
        guard let videoTrack = try await asset.loadTracks(withMediaType: .video).first else {
            throw CompressError.noVideoTrack
        }
        let duration = try await asset.load(.duration)
        let (naturalSize, nominalFps, dataRate, characteristics) =
            try await videoTrack.load(.naturalSize, .nominalFrameRate, .estimatedDataRate, .mediaCharacteristics)
        let audioTrack = settings.keepAudio ? try await asset.loadTracks(withMediaType: .audio).first : nil

        // HDR (e.g. iPhone Dolby Vision/HLG) goes through the hardware encoder as 10-bit HEVC,
        // which keeps the HDR look; the bundled x265 is 8-bit and H.264 can't carry HDR.
        let isHDR = characteristics.contains(.containsHDRVideo)
        let engine: Engine = isHDR ? .hardwareHEVC : settings.engine
        let fps = nominalFps > 0 ? Double(nominalFps) : 30

        var plan = EncodePlan(engine: engine, isHDR: isHDR, size: .zero, fps: fps, sourceFps: fps,
                              rate: .quality(settings.level),
                              sourceBitrate: dataRate > 0 ? Double(dataRate) : nil, audio: nil)

        switch settings.mode {
        case .quality:
            plan.size = Self.targetSize(naturalSize, limit: settings.resolution.shortSide)
            if audioTrack != nil { plan.audio = AudioPlan(bitrate: settings.level.audioBitrate) }
            try await encode(asset: asset, videoTrack: videoTrack, audioTrack: audioTrack,
                             output: output, plan: plan, progress: progress)
            return CompressionResult(size: plan.size, fps: plan.fps, engine: engine, attempts: 1)

        case .targetSize:
            let targetBytes = settings.targetSizeMB * 1_000_000
            let seconds = max(duration.seconds, 0.1)
            plan.fps = min(fps, 30) // 60 fps eats half the budget for little visible gain
            // ~3% goes to mp4 container overhead (moov, sample tables).
            let totalRate = targetBytes * 8 * 0.97 / seconds
            if audioTrack != nil {
                plan.audio = AudioPlan(bitrate: totalRate > 1_500_000 ? 128_000 : totalRate > 600_000 ? 96_000 : 64_000)
            }
            let audioRate = Double(plan.audio?.bitrate ?? 0)
            var videoRate = totalRate - audioRate
            if let source = plan.sourceBitrate { videoRate = min(videoRate, source * 0.9) }

            // Refuse rather than produce mush: check the budget against the smallest allowed resolution.
            let floorSide = min(Self.minimumShortSide, min(abs(naturalSize.width), abs(naturalSize.height)))
            let floorSize = Self.targetSize(naturalSize, limit: floorSide)
            let floorRate = Double(floorSize.width * floorSize.height) * plan.fps * engine.minimumBitsPerPixel
            if videoRate < floorRate {
                let minimumBytes = (floorRate + audioRate) * seconds / 8 / 0.97
                let minimumMB = (minimumBytes / 1_000_000 * 2).rounded(.up) / 2
                throw CompressError.cannotFit(targetMB: settings.targetSizeMB, minimumMB: minimumMB)
            }
            plan.size = Self.fittingSize(naturalSize, bitrate: videoRate, fps: plan.fps, engine: engine,
                                         limit: settings.resolution.shortSide, floor: floorSide)

            // Single-pass rate control isn't exact, so verify and retry if we overshoot.
            let maxAttempts = 3
            for attempt in 1...maxAttempts {
                plan.rate = .bitrate(videoRate)
                try await encode(asset: asset, videoTrack: videoTrack, audioTrack: audioTrack,
                                 output: output, plan: plan, progress: progress)
                let actual = Double(AppModel.fileSize(output))
                if actual <= targetBytes || attempt == maxAttempts {
                    return CompressionResult(size: plan.size, fps: plan.fps, engine: engine, attempts: attempt)
                }
                let audioBytes = audioRate / 8 * seconds
                let videoBytes = max(actual - audioBytes, 1)
                let allowedVideoBytes = max(targetBytes * 0.97 - audioBytes, targetBytes * 0.1)
                videoRate *= allowedVideoBytes / videoBytes * 0.95
                progress(0)
            }
            fatalError("unreachable")
        }
    }

    private func encode(asset: AVAsset, videoTrack: AVAssetTrack, audioTrack: AVAssetTrack?,
                        output: URL, plan: EncodePlan, progress: @escaping (Double) -> Void) async throws {
        let (transform, formatDescriptions) = try await videoTrack.load(.preferredTransform, .formatDescriptions)
        let duration = try await asset.load(.duration)

        try? FileManager.default.removeItem(at: output)
        let reader = try AVAssetReader(asset: asset)
        let writer = try AVAssetWriter(outputURL: output, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = true
        self.reader = reader
        if isCancelled { throw CompressError.cancelled }

        // Video
        let pixelFormat = plan.isHDR ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
                                     : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        let videoOutput = AVAssetReaderTrackOutput(
            track: videoTrack,
            outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: pixelFormat])
        videoOutput.alwaysCopiesSampleData = false
        reader.add(videoOutput)

        let videoInput: AVAssetWriterInput
        var x265: X265Encoder?
        if plan.engine == .x265 {
            let rate: X265Encoder.Rate
            switch plan.rate {
            case .quality(let level): rate = .crf(level.crf)
            case .bitrate(let bps): rate = .bitrate(bps)
            }
            let pixels = plan.size.width * plan.size.height
            let encoder = try X265Encoder(
                width: Int(plan.size.width), height: Int(plan.size.height), fps: plan.fps, rate: rate,
                maxBitrate: plan.sourceBitrate,
                color: formatDescriptions.first.flatMap(X265Encoder.colorTags(from:)),
                // "medium" is the sweet spot up to 1080p; above that it gets too slow for a desktop app.
                preset: pixels > 2_100_000 ? "fast" : "medium")
            videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: nil,
                                            sourceFormatHint: encoder.formatDescription)
            x265 = encoder
        } else {
            videoInput = AVAssetWriterInput(mediaType: .video,
                                            outputSettings: Self.hardwareSettings(plan, formatDescriptions.first))
        }
        videoInput.transform = transform
        videoInput.expectsMediaDataInRealTime = false
        writer.add(videoInput)

        // Audio
        var audioPair: (AVAssetReaderTrackOutput, AVAssetWriterInput)?
        if let audioTrack, let audio = plan.audio {
            let audioOutput = AVAssetReaderTrackOutput(track: audioTrack, outputSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: audio.sampleRate,
                AVNumberOfChannelsKey: audio.channels,
            ])
            let audioInput = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: audio.sampleRate,
                AVNumberOfChannelsKey: audio.channels,
                AVEncoderBitRateKey: audio.bitrate,
            ])
            audioInput.expectsMediaDataInRealTime = false
            if reader.canAdd(audioOutput), writer.canAdd(audioInput) {
                reader.add(audioOutput)
                writer.add(audioInput)
                audioPair = (audioOutput, audioInput)
            }
        }

        guard writer.startWriting() else {
            throw CompressError.failed(writer.error?.localizedDescription ?? "Не удалось начать запись")
        }
        guard reader.startReading() else {
            writer.cancelWriting()
            throw CompressError.failed(reader.error?.localizedDescription ?? "Не удалось прочитать файл")
        }
        writer.startSession(atSourceTime: .zero)

        let reporter = ProgressReporter(total: duration.seconds, progress: progress)
        let frames = FrameReader(output: videoOutput, minFrameInterval: plan.minFrameInterval)
        let nextVideo: () -> CMSampleBuffer?
        if let x265 {
            nextVideo = { x265.nextSample(from: frames.next, onInput: reporter.report) }
        } else {
            nextVideo = {
                let sample = frames.next()
                if let sample { reporter.report(CMSampleBufferGetPresentationTimeStamp(sample)) }
                return sample
            }
        }
        let videoJob = PumpJob(input: videoInput, next: nextVideo)
        let audioJob = audioPair.map { output, input in PumpJob(input: input) { output.copyNextSampleBuffer() } }
        async let videoDone: Void = videoJob.run(queue: DispatchQueue(label: "video"))
        async let audioDone: Void = { if let audioJob { await audioJob.run(queue: DispatchQueue(label: "audio")) } }()
        _ = await (videoDone, audioDone)

        if isCancelled {
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: output)
            throw CompressError.cancelled
        }
        if reader.status == .failed || x265?.error != nil {
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: output)
            throw x265?.error ?? CompressError.failed(reader.error?.localizedDescription ?? "Ошибка чтения")
        }
        await writer.finishWriting()
        guard writer.status == .completed else {
            try? FileManager.default.removeItem(at: output)
            throw CompressError.failed(writer.error?.localizedDescription ?? "Ошибка записи")
        }
        progress(1)
    }

    private static func hardwareSettings(_ plan: EncodePlan, _ fd: CMFormatDescription?) -> [String: Any] {
        let roundedFps = max(Int(plan.fps.rounded()), 1)
        var compression: [String: Any] = [
            AVVideoExpectedSourceFrameRateKey: roundedFps,
            AVVideoMaxKeyFrameIntervalKey: roundedFps * 2,
        ]
        switch plan.rate {
        case .quality(let level):
            // Constant quality: Apple Silicon's take on CRF.
            compression[AVVideoQualityKey] = level.hardwareQuality(plan.engine)
        case .bitrate(let bps):
            compression[AVVideoAverageBitRateKey] = Int(bps)
        }
        if plan.engine == .hardwareH264 {
            compression[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel
        } else {
            compression[AVVideoProfileLevelKey] = (plan.isHDR ? kVTProfileLevel_HEVC_Main10_AutoLevel
                                                              : kVTProfileLevel_HEVC_Main_AutoLevel) as String
        }
        var settings: [String: Any] = [
            AVVideoCodecKey: plan.engine == .hardwareH264 ? AVVideoCodecType.h264 : AVVideoCodecType.hevc,
            AVVideoWidthKey: Int(plan.size.width),
            AVVideoHeightKey: Int(plan.size.height),
            AVVideoScalingModeKey: AVVideoScalingModeResizeAspectFill,
            AVVideoCompressionPropertiesKey: compression,
        ]
        if let fd, let color = colorProperties(fd) {
            settings[AVVideoColorPropertiesKey] = color
        }
        return settings
    }

    /// Scales so the short side fits `limit`, keeping aspect ratio and even dimensions.
    static func targetSize(_ natural: CGSize, limit: CGFloat?) -> CGSize {
        var w = abs(natural.width), h = abs(natural.height)
        if let limit, min(w, h) > limit {
            let scale = limit / min(w, h)
            w *= scale
            h *= scale
        }
        func even(_ v: CGFloat) -> CGFloat { max(2, (v / 2).rounded() * 2) }
        return CGSize(width: even(w), height: even(h))
    }

    /// Largest standard resolution (not below `floor`) whose bits-per-pixel stays clean at the given bitrate.
    static func fittingSize(_ natural: CGSize, bitrate: Double, fps: Double, engine: Engine,
                            limit: CGFloat?, floor: CGFloat) -> CGSize {
        let shortSide = min(abs(natural.width), abs(natural.height))
        let cap = min(limit ?? shortSide, shortSide)
        for side in [2160, 1440, 1080, 720, 540] as [CGFloat] where side <= cap && side > floor {
            let size = targetSize(natural, limit: side)
            if Double(size.width * size.height) * fps * engine.comfortableBitsPerPixel <= bitrate {
                return size
            }
        }
        return targetSize(natural, limit: min(floor, cap))
    }

    private static func colorProperties(_ fd: CMFormatDescription) -> [String: Any]? {
        func ext(_ key: CFString) -> String? {
            CMFormatDescriptionGetExtension(fd, extensionKey: key) as? String
        }
        guard let primaries = ext(kCMFormatDescriptionExtension_ColorPrimaries),
              let transfer = ext(kCMFormatDescriptionExtension_TransferFunction),
              let matrix = ext(kCMFormatDescriptionExtension_YCbCrMatrix) else { return nil }
        return [
            AVVideoColorPrimariesKey: primaries,
            AVVideoTransferFunctionKey: transfer,
            AVVideoYCbCrMatrixKey: matrix,
        ]
    }
}

/// Reads decoded frames, optionally dropping some to reach a lower frame rate.
private final class FrameReader {
    private let output: AVAssetReaderOutput
    private let minFrameInterval: Double
    private var nextFrameTime = -Double.infinity

    init(output: AVAssetReaderOutput, minFrameInterval: Double) {
        self.output = output
        self.minFrameInterval = minFrameInterval
    }

    func next() -> CMSampleBuffer? {
        while let sample = output.copyNextSampleBuffer() {
            guard minFrameInterval > 0 else { return sample }
            let time = CMSampleBufferGetPresentationTimeStamp(sample).seconds
            if time < nextFrameTime { continue }
            nextFrameTime = nextFrameTime.isFinite
                ? max(nextFrameTime + minFrameInterval, time + minFrameInterval * 0.5)
                : time + minFrameInterval
            return sample
        }
        return nil
    }
}

/// Throttles progress callbacks to every half percent.
private final class ProgressReporter {
    private let total: Double
    private let progress: (Double) -> Void
    private var last = -1.0

    init(total: Double, progress: @escaping (Double) -> Void) {
        self.total = max(total, 0.001)
        self.progress = progress
    }

    func report(_ time: CMTime) {
        let p = min(max(time.seconds / total, 0), 1)
        if p - last >= 0.005 {
            last = p
            progress(p)
        }
    }
}
