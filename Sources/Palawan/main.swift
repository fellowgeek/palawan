import AppKit
import CoastCommands
import CoastRenderer

struct DesktopOptions {
    var seed: UInt64?
    var checking = false
    var checkEfficiency = false
    var enableRayTracing = true

    init(_ arguments: [String]) throws {
        var args = arguments[...]
        while let flag = args.popFirst() {
            switch flag {
            case "--seed":
                guard let text = args.popFirst(), let value = UInt64(text) else { throw RenderFailure("Use an unsigned 64-bit seed.") }
                seed = value
            case "--check-desktop": checking = true
            case "--check-efficiency": checking = true; checkEfficiency = true
            case "--raster": enableRayTracing = false
            case "-NSDocumentRevisionsDebugMode":
                if args.first == "YES" || args.first == "NO" { args.removeFirst() }
            case let launch where launch.hasPrefix("-psn_"): continue
            default: throw RenderFailure("Unknown desktop option \(flag). Use --help for the available commands.")
            }
        }
    }
}

@MainActor
func startWallpaper(_ options: DesktopOptions) {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let delegate = DesktopApp(options: options)
    app.delegate = delegate
    withExtendedLifetime(delegate) { app.run() }
}

let args = Array(CommandLine.arguments.dropFirst())
do {
    if args.contains("--help") || args.contains("-h") {
        print("Palawan [--seed N] [--raster] [--check-desktop | --check-efficiency]\n\n" + CoastCLI.help)
    } else if args.contains(where: { ["--render", "--image", "--video", "--export-obj"].contains($0) }) {
        try await CoastCLI.run(args)
    } else {
        startWallpaper(try DesktopOptions(args))
    }
} catch is CancellationError {
    exit(130)
} catch {
    FileHandle.standardError.write(Data(("Palawan: " + error.localizedDescription + "\n").utf8))
    exit(1)
}
