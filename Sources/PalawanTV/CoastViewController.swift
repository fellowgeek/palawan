import CoastCore
import CoastRenderer
import MetalKit
import OSLog
import SwiftUI
import UIKit

private let log = Logger(subsystem: "dev.palawan.fellowgeek.tv", category: "Renderer")

final class CoastViewController: UIViewController, MTKViewDelegate {
    private let movie: CoastMovieView? = CommandLine.arguments.contains("--live") ? nil : CoastMovieView()
    private lazy var metalView = MTKView()
    private var seed: UInt64 = 0
    private var hasCoast: Bool { movie?.isReady ?? (coast != nil) }
    private var heights: [Int] { movie == nil ? [720, 1080, 2160] : [1080, 2160] }
    private let clock = ClockOverlay()
    private let status = UILabel()
    private let generator = DispatchQueue(label: "PalawanTV.coast", qos: .userInitiated)
    private let inFlight = DispatchSemaphore(value: 2)
    private let benchmarking = CommandLine.arguments.contains("--benchmark")
    private var benchmark = FrameBenchmark()
    private var measurementID = 0
    private var engine: MetalCoast?
    private var coast: RenderedCoast?
    private var targets: FrameTargets?
    private var renderHeight = 720
    private var active = false
    private var paused = false
    private var loading = false
    private var elapsed: Double = 0
    private var anchor: Double?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        if let movie {
            movie.frame = view.bounds
            movie.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            movie.onMessage = { [weak self] text in
                guard let self else { return }
                self.status.text = text
                self.clock.showingCoast = self.active && self.hasCoast
            }
            view.addSubview(movie)
        } else {
            metalView.device = MTLCreateSystemDefaultDevice()
            metalView.colorPixelFormat = MetalCoast.outputFormat
            (metalView.layer as? CAMetalLayer)?.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
            metalView.preferredFramesPerSecond = 30
            metalView.autoResizeDrawable = false
            metalView.isPaused = true
            metalView.accessibilityLabel = "Coast"
            metalView.frame = view.bounds
            metalView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            metalView.delegate = self
            view.addSubview(metalView)
        }

        clock.frame = view.bounds
        clock.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(clock)
        status.textColor = .white
        status.numberOfLines = 0
        status.textAlignment = .center
        status.font = .preferredFont(forTextStyle: .headline)
        status.layer.shadowOpacity = 1
        status.layer.shadowRadius = 4
        status.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(status)
        NSLayoutConstraint.activate([
            status.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            status.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            status.widthAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.widthAnchor, multiplier: 0.9)
        ])

        for (type, action) in [(UIPress.PressType.select, #selector(showOptions)),
                               (.playPause, #selector(togglePause))] {
            let tap = UITapGestureRecognizer(target: self, action: action)
            tap.allowedPressTypes = [NSNumber(value: type.rawValue)]
            view.addGestureRecognizer(tap)
        }
        let defaults = UserDefaults.standard
        let requestedHeight = defaults.integer(forKey: "renderHeight")
        renderHeight = heights.contains(requestedHeight) ? requestedHeight : heights[0]
        let seed = defaults.string(forKey: "coastSeed").flatMap(UInt64.init)
            ?? defaults.string(forKey: "lastCoastSeed").flatMap(UInt64.init) ?? UInt64.random(in: .min ... .max)
        generate(seed)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard movie == nil else { return }
        let bounds = metalView.bounds
        guard bounds.height > 0, bounds.width > 0 else { return }
        let height = min(CGFloat(renderHeight), bounds.height * (view.window?.screen.scale ?? traitCollection.displayScale))
        let size = CGSize(width: (height * bounds.width / bounds.height).rounded(), height: height.rounded())
        if size != metalView.drawableSize { metalView.drawableSize = size }
    }

    private func generate(_ seed: UInt64) {
        self.seed = seed
        if let movie {
            paused = false
            movie.setPaused(false)
            movie.select(seed: seed, height: renderHeight)
            return
        }
        guard !loading else { return }
        guard let device = metalView.device else { fail("Metal is unavailable on this Apple TV."); return }
        loading = true
        metalView.isAccessibilityElement = false
        coast = nil
        targets = nil
        paused = false
        syncPlayback()
        status.text = "Generating coast…"
        let existingEngine = engine
        generator.async {
            do {
                let engine = try existingEngine ?? MetalCoast(device: device, enableRayTracing: false, quality: .balanced)
                let world = Coastline(seed: seed)
                let scene = try engine.prepare(coast: world, mesh: world.makeMesh())
                DispatchQueue.main.async {
                    self.engine = engine
                    self.coast = scene
                    self.loading = false
                    self.elapsed = 0
                    self.status.text = nil
                    UserDefaults.standard.set(String(seed), forKey: "lastCoastSeed")
                    if let folder = try? CoastMovieView.cacheFolder() {
                        CoastMovie.trimCache(in: folder, keepingSeed: seed)
                    }
                    self.syncPlayback()
                }
            } catch {
                DispatchQueue.main.async { self.fail(error.localizedDescription) }
            }
        }
    }

    func setActive(_ active: Bool) {
        self.active = active
        clock.showingCoast = active && hasCoast
        if let movie { movie.setActive(active) } else { syncPlayback() }
    }

    private func syncPlayback() {
        clock.showingCoast = active && hasCoast
        let running = active && coast != nil && !paused
        if running != (anchor != nil) {
            let now = CACurrentMediaTime()
            if let anchor { elapsed += now - anchor }
            anchor = running ? now : nil
            resetMeasurement()
        }
        metalView.isPaused = !running
    }

    @objc private func togglePause() {
        guard hasCoast else { return }
        paused.toggle()
        status.text = paused ? "Paused" : nil
        if let movie { movie.setPaused(paused) } else { syncPlayback() }
    }

    @objc private func showOptions() {
        guard !loading, presentedViewController == nil else { return }
        let options = UIAlertController(title: "Palawan", message: nil, preferredStyle: .actionSheet)
        options.addAction(UIAlertAction(title: "New Coast", style: .default) { _ in self.generate(UInt64.random(in: .min ... .max)) })
        if hasCoast {
            options.addAction(UIAlertAction(title: paused ? "Resume" : "Pause", style: .default) { _ in self.togglePause() })
        }
        for height in heights {
            let title = height == 2160 ? "4K" : "\(height)p"
            options.addAction(UIAlertAction(title: height == renderHeight ? "\(title) ✓" : title, style: .default) { _ in
                guard height != self.renderHeight else { return }
                self.renderHeight = height
                UserDefaults.standard.set(height, forKey: "renderHeight")
                if self.movie != nil { self.generate(self.seed); return }
                self.view.setNeedsLayout()
                self.view.layoutIfNeeded()
                if self.paused && self.active { self.metalView.draw() }
            })
        }
        options.addAction(UIAlertAction(title: "Clock & Date", style: .default) { _ in self.showClockSettings() })
        options.addAction(UIAlertAction(title: "Close", style: .cancel))
        present(options, animated: true)
    }

    private func showClockSettings() {
        let panel = UIHostingController(rootView: ClockSettings { [weak self] in
            self?.clock.refresh()
            self?.dismiss(animated: true)
        })
        panel.modalPresentationStyle = .overFullScreen
        panel.view.backgroundColor = .clear
        if let menu = presentedViewController {
            menu.dismiss(animated: true) { self.present(panel, animated: true) }
        } else {
            present(panel, animated: true)
        }
    }

    private func fail(_ message: String) {
        metalView.isAccessibilityElement = false
        log.error("Coast renderer: \(message, privacy: .public)")
        loading = false
        coast = nil
        targets = nil
        syncPlayback()
        status.text = message
    }

    private func resetMeasurement() {
        measurementID += 1
        benchmark = FrameBenchmark()
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        targets = nil
        resetMeasurement()
    }

    func draw(in view: MTKView) {
        guard active, let coast, let engine, inFlight.wait(timeout: .now()) == .success else { return }
        guard let drawable = view.currentDrawable, let command = engine.queue.makeCommandBuffer() else {
            inFlight.signal()
            return
        }
        let w = drawable.texture.width, h = drawable.texture.height
        let id = measurementID
        do {
            if targets?.width != w || targets?.height != h {
                targets = try FrameTargets(device: engine.device, width: w, height: h, quality: engine.quality)
                metalView.isAccessibilityElement = true
                metalView.accessibilityValue = "Seed \(coast.coast.seed), \(h)p"
                log.info("Drawing \(w)×\(h), seed \(coast.coast.seed), on \(engine.device.name, privacy: .public)")
            }
            guard let targets else { throw RenderFailure("Could not allocate the coast buffers.") }
            let time = elapsed + (anchor.map { CACurrentMediaTime() - $0 } ?? 0)
            try engine.encodeAmbient(coast, seconds: time, targets: targets, output: drawable.texture, command: command)
            command.present(drawable)
            command.addCompletedHandler { [weak self, inFlight, benchmarking] completed in
                let now = CACurrentMediaTime()
                inFlight.signal()
                if let error = completed.error {
                    DispatchQueue.main.async { if self?.coast === coast { self?.fail(error.localizedDescription) } }
                } else if benchmarking {
                    let gpuSeconds = completed.gpuEndTime - completed.gpuStartTime
                    DispatchQueue.main.async {
                        guard let self, id == self.measurementID, let result = self.benchmark.record(at: now, gpuSeconds: gpuSeconds) else { return }
                        log.notice("Benchmark seed \(coast.coast.seed), \(w)×\(h): \(result, privacy: .public)")
                    }
                }
            }
            command.commit()
        } catch {
            inFlight.signal()
            fail(error.localizedDescription)
        }
    }
}
