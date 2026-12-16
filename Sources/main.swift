import AppKit
import SwiftUI

struct VideoSqueezeApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        Window("VideoSqueeze", id: "main") {
            ContentView()
                .environmentObject(model)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1080, height: 700)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Добавить видео…") { model.openPanel() }
                    .keyboardShortcut("o")
            }
        }
    }
}

/// Headless mode for scripting/testing:
/// VideoSqueeze --cli <input> <output> [engine=x265|hw|h264] [level=optimal|small|smallest] [size=<MB>] [720]
func runCLI(_ args: [String]) -> Never {
    var settings = CompressionSettings()
    func value(_ key: String) -> String? {
        args.first { $0.hasPrefix(key + "=") }.map { String($0.dropFirst(key.count + 1)) }
    }
    switch value("engine") {
    case "hw": settings.engine = .hardwareHEVC
    case "h264": settings.engine = .hardwareH264
    default: settings.engine = .x265
    }
    switch value("level") {
    case "small": settings.level = .small
    case "smallest": settings.level = .smallest
    default: settings.level = .optimal
    }
    if args.contains("720") { settings.resolution = .p720 }
    if let mb = value("size").flatMap(Double.init) {
        settings.mode = .targetSize
        settings.targetSizeMB = mb
    }
    let input = URL(fileURLWithPath: args[0])
    let output = URL(fileURLWithPath: args[1])
    let done = DispatchSemaphore(value: 0)
    var code: Int32 = 0
    Task.detached {
        do {
            let r = try await VideoCompressor().compress(input: input, output: output, settings: settings) { _ in }
            print("OK \(Int(r.size.width))x\(Int(r.size.height)) fps=\(Int(r.fps.rounded())) engine=\(r.engine) attempts=\(r.attempts)")
        } catch {
            print("\nERROR: \(error.localizedDescription)")
            code = 1
        }
        done.signal()
    }
    done.wait()
    exit(code)
}

let arguments = CommandLine.arguments
if let i = arguments.firstIndex(of: "--cli"), arguments.count > i + 2 {
    runCLI(Array(arguments[(i + 1)...]))
} else {
    VideoSqueezeApp.main()
}
