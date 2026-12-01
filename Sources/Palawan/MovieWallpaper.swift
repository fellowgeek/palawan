import AppKit
import AVFoundation
import CoastRenderer
import Metal

/// Matching displays share the encode and the asset, with an independent playback layer on each screen.
@MainActor
final class WallpaperMovieSource {
    let movie: CoastMovie
    let device: MTLDevice
    let screens = NSHashTable<MovieWallpaperDisplay>.weakObjects()
    private(set) var asset: AVURLAsset?
    private(set) var preview: CGImage?
    private var task: Task<Void, Never>?
    private var generation = 0
    var onReady: (() -> Void)?
    var onFailure: ((String) -> Void)?

    init(movie: CoastMovie, device: MTLDevice) {
        self.movie = movie
        self.device = device
    }

    func prepare(in folder: URL, after cancelled: [Task<Void, Never>]) {
        guard asset == nil, task == nil else { return }
        let movie = movie, device = device, request = generation
        task = Task { [weak self] in
            for previous in cancelled { await previous.value }
            guard !Task.isCancelled else { return }
            do {
                let asset = try await movie.prepare(in: folder, device: device) { [weak self] change in
                    guard let self, self.generation == request, case .preview(let frame) = change else { return }
                    self.preview = frame
                    for screen in self.screens.allObjects { screen.show(frame) }
                }
                try Task.checkCancellation()
                guard let self else { return }
                self.asset = asset
                self.preview = nil
                for screen in self.screens.allObjects { screen.play(asset) }
                self.task = nil
                self.onReady?()
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.task = nil
                self.onFailure?(error.localizedDescription)
            }
        }
    }

    func cancel() -> Task<Void, Never>? {
        let previous = task
        generation += 1
        previous?.cancel()
        task = nil
        return previous
    }
}

@MainActor
final class MovieWallpaperDisplay {
    let window: DesktopWindow
    let source: WallpaperMovieSource
    private let video = AVPlayerLayer()
    private let still = CALayer()
    private let player = AVQueuePlayer()
    private let referenceTime: (MovieWallpaperDisplay) -> Double?
    private var looper: AVPlayerLooper?
    private var status: NSKeyValueObservation?
    private var ready: NSKeyValueObservation?
    private var running = false
    var showingPreview: Bool { still.contents != nil }
    var isPlayingVideo: Bool { video.isReadyForDisplay && looper?.status == .ready && !showingPreview }
    var completedLoops: Int { looper?.loopCount ?? 0 }
    var elapsed: Double {
        let seconds = player.currentTime().seconds
        return isPlayingVideo && seconds.isFinite ? max(0, seconds) : 0
    }

    init(screen: NSScreen, source: WallpaperMovieSource, referenceTime: @escaping (MovieWallpaperDisplay) -> Double?) {
        self.referenceTime = referenceTime
        self.source = source
        window = DesktopWindow(screen: screen)
        let view = NSView(frame: NSRect(origin: .zero, size: screen.frame.size))
        view.wantsLayer = true
        window.contentView = view
        video.videoGravity = .resizeAspectFill
        still.contentsGravity = .resizeAspectFill
        for layer in [video as CALayer, still] {
            layer.frame = view.bounds
            layer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
            view.layer?.addSublayer(layer)
        }
        player.isMuted = true
        source.screens.add(self)
        if let preview = source.preview { show(preview) }
        if let asset = source.asset { play(asset) }
        window.orderFrontRegardless()
    }

    func show(_ frame: CGImage) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        still.contents = frame
        CATransaction.commit()
    }

    func play(_ asset: AVURLAsset) {
        video.player = player
        let looper = AVPlayerLooper(player: player, templateItem: AVPlayerItem(asset: asset))
        self.looper = looper
        ready = video.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak self] layer, _ in
            guard layer.isReadyForDisplay else { return }
            DispatchQueue.main.async {
                self?.still.contents = nil
            }
        }
        status = looper.observe(\.status, options: [.initial, .new]) { [weak self] observed, _ in
            DispatchQueue.main.async {
                guard let self, self.looper === observed else { return }
                if observed.status == .failed {
                    self.source.onFailure?(observed.error?.localizedDescription ?? "Unable to play the desktop movie.")
                } else if observed.status == .ready {
                    // A newly attached display can join an already-playing coast partway through its loop.
                    if let position = self.referenceTime(self) {
                        self.player.seek(to: CMTime(seconds: position, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
                    }
                    self.setRunning(self.running)
                }
            }
        }
        setRunning(running)
    }

    func setRunning(_ run: Bool) {
        running = run
        if run && looper?.status == .ready { player.play() } else { player.pause() }
    }

    func stop() {
        source.screens.remove(self)
        ready = nil
        status = nil
        player.pause()
        looper?.disableLooping()
        looper = nil
        video.player = nil
        player.removeAllItems()
        window.orderOut(nil)
        window.close()
    }
}
