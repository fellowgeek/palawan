import CoastCore
import CoastRenderer
import Darwin
import Foundation
import Metal

enum OutputKind { case image, video, mesh }

struct ExportOptions {
    var kind = OutputKind.image
    var destination: URL?
    var seed: UInt64?
    var width = 1920, height = 1080
    var quality = RenderQuality.balanced
    var seconds = 0.0
    var fps = 24, duration = 24
    var useRays = true

    init(_ arguments: [String]) throws {
        var args = arguments[...], selectedMode = false, hasMovieOption = false
        func value(_ flag: String) throws -> String {
            guard let item = args.popFirst(), !item.hasPrefix("-") else { throw RenderFailure("Missing value for \(flag).") }
            return item
        }
        func integer(_ flag: String, _ range: ClosedRange<Int>) throws -> Int {
            guard let number = Int(try value(flag)), range.contains(number) else {
                throw RenderFailure("\(flag) accepts integers from \(range.lowerBound) to \(range.upperBound).")
            }
            return number
        }
        func file(_ name: String) throws -> URL {
            guard destination == nil else { throw RenderFailure("Supply one output filename.") }
            return URL(fileURLWithPath: (name as NSString).expandingTildeInPath)
        }
        while let flag = args.popFirst() {
            switch flag {
            case "--image", "--render", "--video", "--export-obj":
                guard !selectedMode else { throw RenderFailure("Choose one export mode.") }
                selectedMode = true
                kind = flag == "--video" ? .video : (flag == "--export-obj" ? .mesh : .image)
                if flag == "--render" || kind == .mesh { destination = try file(value(flag)) }
                else if let next = args.first, !next.hasPrefix("-") { destination = try file(value(flag)) }
            case "-o", "--output": destination = try file(value(flag))
            case "--seed":
                guard let number = UInt64(try value(flag)) else { throw RenderFailure("Seed must be a decimal integer from 0 to \(UInt64.max).") }
                seed = number
            case "--1080p": (width, height) = (1920, 1080)
            case "--4k": (width, height) = (3840, 2160)
            case "--width": width = try integer(flag, 16...8192)
            case "--height": height = try integer(flag, 16...8192)
            case "--size":
                let size = try value(flag).lowercased().split(separator: "x", omittingEmptySubsequences: false)
                guard size.count == 2, let w = Int(size[0]), let h = Int(size[1]),
                      (16...8192).contains(w), (16...8192).contains(h) else { throw RenderFailure("Use WIDTHxHEIGHT, each 16–8192.") }
                (width, height) = (w, h)
            case "--quality":
                guard let option = RenderQuality(rawValue: try value(flag).lowercased()) else { throw RenderFailure("Choose low, balanced or high quality.") }
                quality = option
            case "--time":
                guard let number = Double(try value(flag)), number.isFinite, (0...31_536_000).contains(number) else {
                    throw RenderFailure("Camera time must be between 0 and 31536000 seconds.")
                }
                seconds = number
            case "--duration": duration = try integer(flag, 2...120); hasMovieOption = true
            case "--fps": fps = try integer(flag, 1...60); hasMovieOption = true
            case "--raster": useRays = false
            default: throw RenderFailure("Unknown option \(flag).")
            }
        }
        guard !hasMovieOption || kind == .video else { throw RenderFailure("Use --video with --fps or --duration.") }
        if kind == .video && (!width.isMultiple(of: 2) || !height.isMultiple(of: 2) || max(width, height) > 4096 || min(width, height) > 2304) {
            throw RenderFailure("Video dimensions must be even and fit within 4096 × 2304 in either orientation.")
        }
        let ext = kind == .video ? "mp4" : (kind == .mesh ? "obj" : "png")
        if let destination, destination.pathExtension.lowercased() != ext { throw RenderFailure("This export needs a .\(ext) filename.") }
    }
}

public enum CoastCLI {
    public static let help = """
    palawan-cli  —  Render a seeded coast with Metal

    Usage
      palawan-cli --image [FILE.png] [options]
      palawan-cli --video [FILE.mp4] [options]
      palawan-cli --seed 8316 --4k --quality high -o coast.png

    Output
      --image [FILE.png]      Save one lossless sRGB PNG (default mode).
      --video [FILE.mp4]      Save one seamless H.264 MP4 loop.
      -o, --output FILE       Output path. Default: Palawan-<seed>.png or .mp4 in the current directory.
      --export-obj FILE.obj   Export the generated mesh for inspection.

    Scene and resolution
      --seed N                0–18446744073709551615. Omit for a random seed, printed before rendering.
      --1080p                 1920 × 1080 (default).
      --4k                    3840 × 2160.
      --size WIDTHxHEIGHT     Custom output dimensions, each 16–8192 pixels for PNG.
      --width W --height H    Set either dimension individually. Later size options take precedence.
      --quality LEVEL         low, balanced (default), high. Preserves the requested output dimensions.
      --time SECONDS          Starting desktop camera time, 0–31536000, including fractions (default 0).
      --raster                Force the Metal reflection and seabed-map fallback.

    Video
      --duration SECONDS      One complete loop, 2–120 whole seconds (default 24).
      --fps N                 1–60 frames per second (default 24).
                              Even frame dimensions, up to 4096 × 2304 in either orientation.

      -h, --help              Show this help, also displayed when invoked without arguments.
    """

    public static func run(_ arguments: [String]) async throws {
        if arguments.isEmpty || arguments.contains("--help") || arguments.contains("-h") { print(help); return }
        let options = try ExportOptions(arguments)
        let seed = options.seed ?? UInt64.random(in: .min ... .max)
        let ext = options.kind == .video ? "mp4" : (options.kind == .image ? "png" : "obj")
        let url = options.destination ?? URL(fileURLWithPath: "Palawan-\(seed).\(ext)")
        print("Seed \(seed)")
        fflush(stdout)
        let job = Task.detached { try await render(options, seed: seed, to: url) }
        let sources = [SIGINT, SIGTERM].map { number -> DispatchSourceSignal in
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
            source.setEventHandler { job.cancel() }
            source.resume()
            return source
        }
        defer { for source in sources { source.cancel() } }
        try await job.value
        print("Saved \(url.path)")
    }

    private static func render(_ options: ExportOptions, seed: UInt64, to url: URL) async throws {
        let coast = Coastline(seed: seed)
        let mesh = coast.makeMesh()
        try Task.checkCancellation()
        if options.kind == .mesh { try exportOBJ(mesh, to: url); return }
        guard let device = MTLCreateSystemDefaultDevice() else { throw RenderFailure("A Metal GPU is required.") }
        let engine = try MetalCoast(device: device, enableRayTracing: options.useRays, quality: options.quality)
        let scene = try engine.prepare(coast: coast, mesh: mesh)
        print("\(coast.view.rawValue) · \(options.width) × \(options.height) · \(options.quality.rawValue) · \(device.name)")
        if options.kind == .video {
            print("Rendering one \(options.duration)-second loop at \(options.fps) fps")
            try await engine.writeLoop(scene, start: options.seconds, width: options.width, height: options.height,
                                       duration: options.duration, fps: options.fps, to: url) { frame, total in
                print("Frames \(frame)/\(total)")
                fflush(stdout)
            }
        } else {
            try engine.capture(scene, seconds: options.seconds, width: options.width, height: options.height, to: url)
        }
    }
}
