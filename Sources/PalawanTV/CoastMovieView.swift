import AVFoundation
import CoastCore
import CoastRenderer
import Metal
import OSLog
import UIKit
import VideoToolbox

private let movieLog = Logger(subsystem: "dev.palawan.fellowgeek.tv", category: "Movie")

private enum GenerationUpdate {
    case started
    case preview(CGImage)
    case progress(Float)
}

private struct CoastMovie: Equatable {
    let seed: UInt64
    let height: Int
    var width: Int { height * 16 / 9 }
    static let duration = 12
    static let fps = 30

    /// A versioned, size-bounded cache. The shared exporter publishes each completed file atomically.
    func prepare(update: @escaping @MainActor @Sendable (GenerationUpdate) -> Void) async throws -> AVURLAsset {
        let files = FileManager.default
        let folder = try files.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("PalawanLoops-v1", isDirectory: true)
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("\(seed)-\(width)x\(height)-\(Self.duration)s-\(Self.fps)fps.mp4")
        let began = CACurrentMediaTime()
        if files.fileExists(atPath: url.path), let cached = try? await checkedAsset(at: url) {
            try Task.checkCancellation()
            try? files.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
            movieLog.notice("Cached movie ready in \(CACurrentMediaTime() - began) s, seed \(seed), \(width)×\(height)")
            return cached
        }
        try Task.checkCancellation()
        await update(.started)
        guard let device = MTLCreateSystemDefaultDevice() else { throw RenderFailure("Metal is unavailable on this Apple TV.") }
        let engine = try MetalCoast(device: device, enableRayTracing: false, quality: .balanced)
        try Task.checkCancellation()
        let world = Coastline(seed: seed)
        let mesh = world.makeMesh()
        try Task.checkCancellation()
        let scene = try engine.prepare(coast: world, mesh: mesh)
        try await engine.writeLoop(scene, start: 0, width: width, height: height, duration: Self.duration,
                                   fps: Self.fps, to: url, firstFrame: { pixel in
            var preview: CGImage?
            if VTCreateCGImageFromCVPixelBuffer(pixel, options: nil, imageOut: &preview) == noErr, let preview {
                DispatchQueue.main.async { update(.preview(preview)) }
            }
        }) { frame, total in
            DispatchQueue.main.async { update(.progress(Float(frame) / Float(total))) }
        }
        let asset = try await checkedAsset(at: url)
        try Task.checkCancellation()
        // Only touch files in our private cache. A killed export can leave its hidden staging file here.
        let entries = try files.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])
        let olderMovies = entries.filter { $0 != url && $0.pathExtension == "mp4" && !$0.lastPathComponent.hasPrefix(".") }
            .sorted { lhs, rhs in
                let left = try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
                let right = try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
                return (left ?? .distantPast) > (right ?? .distantPast)
            }
        for entry in olderMovies.dropFirst() { try? files.removeItem(at: entry) }
        for entry in entries where entry.lastPathComponent.hasPrefix(".palawan-") {
            let stamp = try? entry.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            if let stamp, stamp.timeIntervalSinceNow < -86_400 { try? files.removeItem(at: entry) }
        }
        movieLog.notice("Generated \(width)×\(height), seed \(seed), \(Self.duration * Self.fps) frames in \(CACurrentMediaTime() - began) s")
        return asset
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
}

final class CoastMovieView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    private var videoLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    var onMessage: ((String?) -> Void)?
    private var selection: CoastMovie?
    private var task: Task<Void, Never>?
    private var generation = 0
    private var looper: AVPlayerLooper?
    private var statusObservation: NSKeyValueObservation?
    private let generationView = CoastGenerationView()
    private var displayObservation: NSKeyValueObservation?
    private var completionObserver: NSObjectProtocol?
    private var lastLoopEnd: Double?
    private var active = false
    private var paused = false
    var isReady: Bool { looper?.status == .ready }

    func select(seed: UInt64, height: Int) {
        let next = CoastMovie(seed: seed, height: height)
        guard next != selection || looper == nil else { return }
        selection = next
        stopPlayer()
        paused = false
        start()
    }

    func setActive(_ active: Bool) {
        guard self.active != active else { return }
        self.active = active
        if active && looper == nil {
            start()
        } else {
            if !active { generation += 1; task?.cancel() }
            syncPlayback()
        }
    }

    func setPaused(_ paused: Bool) {
        self.paused = paused
        syncPlayback()
    }

    private func syncPlayback() {
        lastLoopEnd = nil
        if active && !paused { videoLayer.player?.play() } else { videoLayer.player?.pause() }
    }

    private func start() {
        generation += 1
        let id = generation
        let previous = task
        previous?.cancel()
        guard active, let selection else { return }
        onMessage?(nil)
        let update: @MainActor @Sendable (GenerationUpdate) -> Void = { [weak self] change in
            guard let self, generation == id else { return }
            switch change {
            case .started:
                generationView.frame = bounds
                generationView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                addSubview(generationView)
            case .preview(let frame): generationView.show(frame)
            case .progress(let fraction): generationView.setProgress(fraction)
            }
        }
        task = Task { [weak self] in
            // A cancelled encode owns its staging file and GPU allocations until it unwinds.
            await previous?.value
            guard !Task.isCancelled else { return }
            do {
                let asset = try await selection.prepare(update: update)
                try Task.checkCancellation()
                guard let self, generation == id else { return }
                play(asset, selection: selection)
            } catch {
                guard !Task.isCancelled, let self, generation == id else { return }
                showError(error.localizedDescription)
            }
        }
    }

    private func play(_ asset: AVURLAsset, selection: CoastMovie) {
        let player = AVQueuePlayer()
        player.isMuted = true
        videoLayer.videoGravity = .resizeAspect
        videoLayer.player = player
        let looper = AVPlayerLooper(player: player, templateItem: AVPlayerItem(asset: asset))
        self.looper = looper
        displayObservation = videoLayer.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak self] layer, _ in
            guard layer.isReadyForDisplay else { return }
            DispatchQueue.main.async {
                guard let self, self.videoLayer.player === player else { return }
                self.generationView.reset()
            }
        }
        statusObservation = looper.observe(\.status, options: [.initial, .new]) { [weak self] observed, _ in
            DispatchQueue.main.async {
                guard let self, self.looper === observed else { return }
                switch observed.status {
                case .ready:
                    self.accessibilityLabel = "Coast"
                    self.accessibilityValue = "Seed \(selection.seed), \(selection.height)p"
                    self.isAccessibilityElement = true
                    self.onMessage?(self.paused ? "Paused" : nil)
                    UserDefaults.standard.set(String(selection.seed), forKey: "lastCoastSeed")
                    self.syncPlayback()
                case .failed:
                    self.showError(observed.error?.localizedDescription ?? "Unable to play this coast.")
                default: break
                }
            }
        }
        if CommandLine.arguments.contains("--benchmark") {
            completionObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime,
                                                                         object: nil, queue: .main) { [weak self] event in
                guard let self, let item = event.object as? AVPlayerItem,
                      (item.asset as? AVURLAsset)?.url == asset.url else { return }
                let now = CACurrentMediaTime()
                let interval = self.lastLoopEnd.map { String(format: "%.3f s", now - $0) } ?? "first loop"
                self.lastLoopEnd = now
                let events = item.accessLog()?.events ?? []
                let drops = events.map(\.numberOfDroppedVideoFrames).filter { $0 >= 0 }
                let dropText = drops.isEmpty ? "unavailable" : String(drops.reduce(0, +))
                movieLog.notice("Playback completed \(selection.height)p loop, \(interval, privacy: .public), dropped frames: \(dropText, privacy: .public)")
            }
        }
        syncPlayback()
    }

    private func showError(_ message: String) {
        stopPlayer()
        movieLog.error("Coast movie: \(message, privacy: .public)")
        onMessage?(message)
    }

    deinit {
        task?.cancel()
        if let completionObserver { NotificationCenter.default.removeObserver(completionObserver) }
    }

    private func stopPlayer() {
        generationView.reset()
        displayObservation = nil
        statusObservation = nil
        if let completionObserver { NotificationCenter.default.removeObserver(completionObserver) }
        completionObserver = nil
        videoLayer.player?.pause()
        looper?.disableLooping()
        looper = nil
        videoLayer.player = nil
        isAccessibilityElement = false
    }
}
