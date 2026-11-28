import AppKit
import CoastRenderer
import MetalKit

enum RenderDetail: String, CaseIterable {
    case low = "Low", balanced = "Balanced", high = "High Detail", native = "Display Resolution"

    var quality: RenderQuality {
        switch self {
        case .low: return .low
        case .balanced: return .balanced
        case .high, .native: return .high
        }
    }

    func longEdge(lowPower: Bool) -> CGFloat {
        switch self {
        case .low: return lowPower ? 960 : 1280
        case .balanced: return lowPower ? 1280 : 1920
        case .high: return lowPower ? 1920 : 2880
        case .native: return .greatestFiniteMagnitude
        }
    }
}

enum CameraSpeed: String, CaseIterable {
    case subtle = "Subtle", slow = "Slow", medium = "Medium", fast = "Fast"

    var multiplier: Double {
        switch self {
        case .subtle: return 1
        case .slow: return 2
        case .medium: return 4
        case .fast: return 8
        }
    }
}

final class AnimationClock {
    struct Time: Equatable {
        var scene: TimeInterval = 0
        var camera: TimeInterval = 0
    }

    private(set) var cameraSpeed: CameraSpeed
    private var elapsed = Time()
    private var anchor: TimeInterval? = ProcessInfo.processInfo.systemUptime

    init(cameraSpeed: CameraSpeed) { self.cameraSpeed = cameraSpeed }

    var time: Time { time(at: ProcessInfo.processInfo.systemUptime) }

    private func time(at uptime: TimeInterval) -> Time {
        let interval = anchor.map { uptime - $0 } ?? 0
        return Time(scene: elapsed.scene + interval, camera: elapsed.camera + interval * cameraSpeed.multiplier)
    }

    func setCameraSpeed(_ speed: CameraSpeed) {
        guard cameraSpeed != speed else { return }
        if anchor != nil {
            let now = ProcessInfo.processInfo.systemUptime
            elapsed = time(at: now)
            anchor = now
        }
        cameraSpeed = speed
    }

    func setRunning(_ run: Bool) {
        guard run != (anchor != nil) else { return }
        let now = ProcessInfo.processInfo.systemUptime
        elapsed = time(at: now)
        anchor = run ? now : nil
    }

    func reset() {
        elapsed = Time()
        if anchor != nil { anchor = ProcessInfo.processInfo.systemUptime }
    }
}

private final class DesktopWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

final class WallpaperDisplay: NSObject, MTKViewDelegate {
    let window: NSWindow
    let view: MTKView
    let engine: MetalCoast
    var scene: RenderedCoast
    private let clock: AnimationClock
    private var targets: FrameTargets?
    private let inFlight = DispatchSemaphore(value: 2)
    private(set) var completedFrames = 0
    private(set) var gpuDurations: [Double] = []
    private(set) var failure: String?
    var onFailure: ((String) -> Void)?

    init(screen: NSScreen, engine: MetalCoast, scene: RenderedCoast, clock: AnimationClock, detail: RenderDetail) {
        self.engine = engine
        self.scene = scene
        self.clock = clock
        window = DesktopWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) + 1)
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        window.isOpaque = true
        window.backgroundColor = .black
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.hidesOnDeactivate = false
        window.isReleasedWhenClosed = false
        window.isExcludedFromWindowsMenu = true
        window.animationBehavior = .none
        window.title = "Palawan — \(screen.localizedName)"
        view = MTKView(frame: NSRect(origin: .zero, size: screen.frame.size), device: engine.device)
        view.colorPixelFormat = MetalCoast.outputFormat
        view.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        view.autoResizeDrawable = false
        view.enableSetNeedsDisplay = false
        view.isPaused = true
        view.autoresizingMask = [.width, .height]
        super.init()
        window.contentView = view
        view.delegate = self
        configure(screen, detail: detail)
        window.orderFrontRegardless()
    }

    func configure(_ screen: NSScreen, detail: RenderDetail) {
        window.setFrame(screen.frame, display: true)
        let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        let size = screen.frame.size
        let cap = detail.longEdge(lowPower: lowPower)
        let scale = min(screen.backingScaleFactor, cap / max(1, max(size.width, size.height)))
        let pixels = CGSize(width: max(1, (size.width * scale).rounded()), height: max(1, (size.height * scale).rounded()))
        if view.drawableSize != pixels { view.drawableSize = pixels }
        view.preferredFramesPerSecond = lowPower ? 12 : (detail == .native ? 15 : 24)
    }

    func stop() {
        view.isPaused = true
        view.delegate = nil
        window.orderOut(nil)
        window.close()
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) { targets = nil }

    func draw(in view: MTKView) {
        guard inFlight.wait(timeout: .now()) == .success else { return }
        guard let drawable = view.currentDrawable, let command = engine.queue.makeCommandBuffer() else {
            inFlight.signal()
            return
        }
        do {
            let w = drawable.texture.width, h = drawable.texture.height
            if targets?.width != w || targets?.height != h { targets = try FrameTargets(device: engine.device, width: w, height: h, tracesWater: scene.tracesWater, quality: engine.quality) }
            guard let targets else { throw RenderFailure("The display render targets are unavailable.") }
            let time = clock.time
            try engine.encode(scene, seconds: time.scene, cameraSeconds: time.camera,
                              targets: targets, output: drawable.texture, command: command)
            command.present(drawable)
            let semaphore = inFlight
            command.addCompletedHandler { [weak self] completed in
                let error = completed.error?.localizedDescription
                let duration = completed.gpuEndTime - completed.gpuStartTime
                semaphore.signal()
                DispatchQueue.main.async {
                    guard let self else { return }
                    if let error { self.report(error); return }
                    self.completedFrames += 1
                    if self.gpuDurations.count < 48 && self.completedFrames > 2 && duration > 0 {
                        self.gpuDurations.append(duration)
                    }
                }
            }
            command.commit()
        } catch {
            inFlight.signal()
            report(error.localizedDescription)
        }
    }

    private func report(_ message: String) {
        guard failure != message else { return }
        failure = message
        view.isPaused = true
        onFailure?(message)
    }
}
