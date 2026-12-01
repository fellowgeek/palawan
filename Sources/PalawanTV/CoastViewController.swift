import CoastCore
import CoastRenderer
import MetalKit
import OSLog
import UIKit

private let log = Logger(subsystem: "dev.palawan.fellowgeek.tv", category: "Renderer")

final class CoastViewController: UIViewController, MTKViewDelegate {
    private let metalView = MTKView()
    private let status = UILabel()
    private let generator = DispatchQueue(label: "PalawanTV.coast", qos: .userInitiated)
    private let inFlight = DispatchSemaphore(value: 2)
    private let benchmarking = CommandLine.arguments.contains("--benchmark")
    private var benchmark = FrameBenchmark()
    private var measurementID = 0
    private var engine: MetalCoast?
    private var coast: RenderedCoast?
    private var targets: FrameTargets?
    private var renderHeight = 1080
    private var active = false
    private var paused = false
    private var loading = false
    private var elapsed: Double = 0
    private var anchor: Double?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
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
        if [720, 1080, 2160].contains(requestedHeight) { renderHeight = requestedHeight }
        let seed = defaults.string(forKey: "coastSeed").flatMap(UInt64.init)
            ?? defaults.string(forKey: "lastCoastSeed").flatMap(UInt64.init) ?? UInt64.random(in: .min ... .max)
        generate(seed)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let bounds = metalView.bounds
        guard bounds.height > 0, bounds.width > 0 else { return }
        let height = min(CGFloat(renderHeight), bounds.height * (view.window?.screen.scale ?? traitCollection.displayScale))
        let size = CGSize(width: (height * bounds.width / bounds.height).rounded(), height: height.rounded())
        if size != metalView.drawableSize { metalView.drawableSize = size }
    }

    private func generate(_ seed: UInt64) {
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
                    self.syncPlayback()
                }
            } catch {
                DispatchQueue.main.async { self.fail(error.localizedDescription) }
            }
        }
    }

    func setActive(_ active: Bool) {
        self.active = active
        syncPlayback()
    }

    private func syncPlayback() {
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
        guard coast != nil else { return }
        paused.toggle()
        status.text = paused ? "Paused" : nil
        syncPlayback()
    }

    @objc private func showOptions() {
        guard !loading, presentedViewController == nil else { return }
        let options = UIAlertController(title: "Palawan", message: coast.map { "Seed \($0.coast.seed)" }, preferredStyle: .actionSheet)
        options.addAction(UIAlertAction(title: "New Coast", style: .default) { _ in self.generate(UInt64.random(in: .min ... .max)) })
        if coast != nil {
            options.addAction(UIAlertAction(title: paused ? "Resume" : "Pause", style: .default) { _ in self.togglePause() })
        }
        for height in [720, 1080, 2160] {
            let title = height == 2160 ? "4K" : "\(height)p"
            options.addAction(UIAlertAction(title: height == renderHeight ? "\(title) ✓" : title, style: .default) { _ in
                self.renderHeight = height
                UserDefaults.standard.set(height, forKey: "renderHeight")
                self.view.setNeedsLayout()
                self.view.layoutIfNeeded()
                if self.paused && self.active { self.metalView.draw() }
            })
        }
        options.addAction(UIAlertAction(title: "Close", style: .cancel))
        present(options, animated: true)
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
            try engine.encode(coast, seconds: time, targets: targets, output: drawable.texture, command: command)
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
