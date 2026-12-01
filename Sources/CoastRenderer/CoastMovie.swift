import AVFoundation
import CoastCore
import Metal
import VideoToolbox

/// One encoded wallpaper, identified by every setting that changes its frames.
public struct CoastMovie: Hashable {
    public enum Update {
        case started
        case preview(CGImage)
        case progress(Float)
    }

    public static let duration = 12
    public static let fps = 30
    public let seed: UInt64
    public let width: Int
    public let height: Int
    public let quality: RenderQuality
    public let rayTracing: Bool
    public let cameraSpeed: Double

    public init(seed: UInt64, width: Int, height: Int, quality: RenderQuality, rayTracing: Bool, cameraSpeed: Double = 1) {
        self.seed = seed
        self.width = width
        self.height = height
        self.quality = quality
        self.rayTracing = rayTracing
        self.cameraSpeed = cameraSpeed
    }

    private var filename: String {
        let base = "\(seed)-\(width)x\(height)-\(Self.duration)s-\(Self.fps)fps"
        // Keep existing balanced raster movies on Apple TV usable after an update.
        if quality == .balanced && !rayTracing && cameraSpeed == 1 { return base + ".mp4" }
        return "\(base)-\(quality.rawValue)-\(rayTracing ? "ray" : "raster")-\(cameraSpeed)x.mp4"
    }

    public static func cacheDirectory(named name: String) throws -> URL {
        try FileManager.default.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent(name, isDirectory: true)
    }

    public func prepare(in folder: URL, device: MTLDevice,
                        update: @escaping @MainActor @Sendable (Update) -> Void) async throws -> AVURLAsset {
        let files = FileManager.default
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(filename)
        if files.fileExists(atPath: url.path), let cached = try? await checkedAsset(at: url) {
            try Task.checkCancellation()
            return cached
        }
        try Task.checkCancellation()
        await update(.started)
        let engine = try MetalCoast(device: device, enableRayTracing: rayTracing, quality: quality)
        try Task.checkCancellation()
        let world = Coastline(seed: seed)
        let mesh = world.makeMesh()
        try Task.checkCancellation()
        let scene = try engine.prepare(coast: world, mesh: mesh)
        try await engine.writeLoop(scene, start: 0, width: width, height: height, duration: Self.duration,
                                   fps: Self.fps, to: url, cameraSpeed: cameraSpeed, firstFrame: { pixel in
            var image: CGImage?
            if VTCreateCGImageFromCVPixelBuffer(pixel, options: nil, imageOut: &image) == noErr, let image {
                DispatchQueue.main.async { update(.preview(image)) }
            }
        }) { frame, total in
            DispatchQueue.main.async { update(.progress(Float(frame) / Float(total))) }
        }
        try Task.checkCancellation()
        return try await checkedAsset(at: url)
    }

    public func timing(elapsed: Double) -> FrameTiming {
        let frameTime = floor(elapsed * Double(Self.fps)) / Double(Self.fps)
        return FrameTiming(start: 0, elapsed: frameTime, duration: Double(Self.duration), cameraSpeed: cameraSpeed)
    }

    private func checkedAsset(at url: URL) async throws -> AVURLAsset {
        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        guard duration == CMTime(value: Int64(Self.duration), timescale: 1), let track = tracks.first,
              try await track.load(.naturalSize) == CGSize(width: width, height: height),
              try await asset.load(.isPlayable) else { throw RenderFailure("The cached coast movie is incomplete.") }
        return asset
    }

    /// Keep all formats in use, including requested movies that another display is still encoding.
    public static func trimCache(in folder: URL, keeping active: Set<CoastMovie>) {
        let names = Set(active.map(\.filename))
        trimCache(in: folder, keep: names.contains)
    }

    /// Live rendering can reuse a movie for this seed if the user switches back to playback.
    public static func trimCache(in folder: URL, keepingSeed seed: UInt64) {
        let prefix = "\(seed)-"
        trimCache(in: folder) { $0.hasPrefix(prefix) }
    }

    private static func trimCache(in folder: URL, keep: (String) -> Bool) {
        let files = FileManager.default
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .contentModificationDateKey]
        guard let entries = try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys)) else { return }
        for entry in entries where entry.pathExtension == "mp4" {
            let name = entry.lastPathComponent
            guard !keep(name), let values = try? entry.resourceValues(forKeys: keys), values.isRegularFile == true else { continue }
            if name.hasPrefix(".palawan-") {
                // The exporter owns recent staging files and removes them on completion or cancellation.
                guard let stamp = values.contentModificationDate, stamp.timeIntervalSinceNow < -86_400 else { continue }
            } else {
                let movieName = #"^[0-9]+-[0-9]+x[0-9]+-[0-9]+s-[0-9]+fps(-[^/]+)?\.mp4$"#
                guard name.range(of: movieName, options: .regularExpression) != nil else { continue }
            }
            try? files.removeItem(at: entry)
        }
    }
}
