import AVFoundation
import CoastCore
import CoastRenderer
import Metal
import OSLog
import UIKit

private let movieLog = Logger(subsystem: "dev.palawan.fellowgeek.tv", category: "Movie")

final class CoastMovieView: UIView {
    static func cacheFolder() throws -> URL { try CoastMovie.cacheDirectory(named: "PalawanLoops-v1") }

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
    private var generated = false
    private var active = false
    private var paused = false
    var isReady: Bool { looper?.status == .ready }

    func select(seed: UInt64, height: Int) {
        let next = CoastMovie(seed: seed, width: height * 16 / 9, height: height, quality: .balanced, rayTracing: false)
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
        generated = false
        let began = CACurrentMediaTime()
        let update: @MainActor @Sendable (CoastMovie.Update) -> Void = { [weak self] change in
            guard let self, generation == id else { return }
            switch change {
            case .started:
                generated = true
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
                guard let device = MTLCreateSystemDefaultDevice() else { throw RenderFailure("Metal is unavailable on this Apple TV.") }
                let folder = try Self.cacheFolder()
                let asset = try await selection.prepare(in: folder, device: device, update: update)
                try Task.checkCancellation()
                guard let self, generation == id else { return }
                if generated {
                    movieLog.notice("Generated \(selection.width)×\(selection.height), seed \(selection.seed), \(CoastMovie.duration * CoastMovie.fps) frames in \(CACurrentMediaTime() - began) s")
                } else {
                    movieLog.notice("Cached movie ready in \(CACurrentMediaTime() - began) s, seed \(selection.seed), \(selection.width)×\(selection.height)")
                }
                CoastMovie.trimCache(in: folder, keeping: [selection])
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
