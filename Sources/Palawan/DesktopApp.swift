import AppKit
import CoastCore
import CoastRenderer
import MetalKit

final class DesktopApp: NSObject, NSApplicationDelegate {
    let options: DesktopOptions
    let checking: Bool
    private let clock: AnimationClock
    private var displays: [CGDirectDisplayID: WallpaperDisplay] = [:]
    private var engines: [UInt64: MetalCoast] = [:]
    private var scenes: [UInt64: RenderedCoast] = [:]
    private var world: Coastline?
    private let screenMenu = NSMenu(title: "Displays")
    private var selectedDisplay: String?
    private var selectedName: String?
    private var activeScreens: [NSScreen] {
        NSScreen.screens.filter { selectedDisplay == nil || $0.persistentID == selectedDisplay }
    }
    private lazy var imageExport = SaveImageMenu { [weak self] in
        guard let self, let coast = self.world else { return nil }
        let screens = self.activeScreens
        guard let screen = screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? screens.first,
              let display = self.displays[screen.displayID] else { return nil }
        let frame = screen.convertRectToBacking(NSRect(origin: .zero, size: screen.frame.size))
        return WallpaperSnapshot(coast: coast, time: self.clock.time, pixels: frame.size,
                                 device: display.engine.device, allowRays: self.options.enableRayTracing)
    }
    private var item: NSStatusItem?
    private let sceneItem = NSMenuItem(), seedItem = NSMenuItem(), pauseItem = NSMenuItem()
    private let resolutionMenu = NSMenu(title: "Render Quality")
    private lazy var cameraMenu: NSMenu = {
        let menu = NSMenu(title: "Camera Speed")
        for speed in CameraSpeed.allCases {
            let entry = menu.addItem(withTitle: speed.rawValue, action: #selector(changeCameraSpeed(_:)), keyEquivalent: "")
            entry.target = self
            entry.state = speed == clock.cameraSpeed ? .on : .off
        }
        return menu
    }()
    private var paused: Bool
    private var detail: RenderDetail
    private var screensSleeping = false, sessionInactive = false
    private var generation = 0
    private var pending: DispatchWorkItem?
    private let generator = DispatchQueue(label: "Palawan.procedural-world", qos: .userInitiated)
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []

    init(options: DesktopOptions) {
        self.options = options
        checking = options.checking
        if !checking {
            selectedDisplay = UserDefaults.standard.string(forKey: "displayUUID")
            selectedName = UserDefaults.standard.string(forKey: "displayName")
        }
        let speed = UserDefaults.standard.string(forKey: "cameraSpeed").flatMap(CameraSpeed.init(rawValue:))
        clock = AnimationClock(cameraSpeed: checking ? .subtle : (speed ?? .subtle))
        paused = !checking && UserDefaults.standard.bool(forKey: "paused")
        detail = checking ? .high : (UserDefaults.standard.string(forKey: "renderDetail").flatMap(RenderDetail.init(rawValue:)) ?? .high)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if !checking { makeMenu() }
        let workspace = NSWorkspace.shared.notificationCenter
        observe(NSApplication.didChangeScreenParametersNotification, on: .default) { $0.syncScreens() }
        observe(.NSProcessInfoPowerStateDidChange, on: .default) { $0.syncScreens() }
        observe(NSWorkspace.screensDidSleepNotification, on: workspace) { $0.screensSleeping = true; $0.applyMotion() }
        observe(NSWorkspace.screensDidWakeNotification, on: workspace) { $0.screensSleeping = false; $0.syncScreens() }
        observe(NSWorkspace.sessionDidResignActiveNotification, on: workspace) { $0.sessionInactive = true; $0.applyMotion() }
        observe(NSWorkspace.sessionDidBecomeActiveNotification, on: workspace) { $0.sessionInactive = false; $0.syncScreens() }
        applyMotion()
        let saved = UserDefaults.standard.string(forKey: "seed").flatMap(UInt64.init)
        let initial = options.seed ?? (checking ? 8316 : saved ?? UInt64.random(in: .min ... .max))
        generate(initial)
        if checking {
            DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in self?.fail("Timed out waiting for live desktop frames.") }
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        imageExport.prepareToQuit()
    }

    func applicationWillTerminate(_ notification: Notification) {
        pending?.cancel()
        for (center, token) in observers { center.removeObserver(token) }
        for display in displays.values { display.stop() }
    }

    private func observe(_ name: Notification.Name, on center: NotificationCenter, action: @escaping (DesktopApp) -> Void) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            if let self { action(self) }
        }
        observers.append((center, token))
    }

    private func makeMenu() {
        let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item = status
        if let icon = NSImage(systemSymbolName: "sun.horizon", accessibilityDescription: "Palawan wallpaper") {
            icon.isTemplate = true
            status.button?.image = icon
        } else { status.button?.title = "Palawan" }
        status.button?.toolTip = "Palawan"
        let menu = NSMenu(title: "Palawan")
        sceneItem.title = "Generating coast…"
        seedItem.title = "Seed"
        menu.addItem(sceneItem)
        menu.addItem(seedItem)
        menu.addItem(.separator())
        func command(_ title: String, _ action: Selector, key: String = "") {
            let entry = menu.addItem(withTitle: title, action: action, keyEquivalent: key)
            entry.target = self
        }
        command("New Coast", #selector(newCoast), key: "n")
        command("Enter Seed…", #selector(enterSeed))
        command("Copy Seed", #selector(copySeed))
        menu.addItem(.separator())
        imageExport.install(in: menu)
        menu.addItem(.separator())
        let screens = NSMenuItem(title: "Displays", action: nil, keyEquivalent: "")
        screens.submenu = screenMenu
        menu.addItem(screens)
        rebuildScreenMenu()
        let resolution = NSMenuItem(title: "Render Quality", action: nil, keyEquivalent: "")
        for option in RenderDetail.allCases {
            let entry = resolutionMenu.addItem(withTitle: option.rawValue, action: #selector(changeDetail(_:)), keyEquivalent: "")
            entry.target = self
            entry.state = option == detail ? .on : .off
        }
        resolution.submenu = resolutionMenu
        menu.addItem(resolution)
        let camera = NSMenuItem(title: cameraMenu.title, action: nil, keyEquivalent: "")
        camera.submenu = cameraMenu
        menu.addItem(camera)
        pauseItem.target = self
        pauseItem.action = #selector(togglePause)
        menu.addItem(pauseItem)
        command("Quit Palawan", #selector(quit), key: "q")
        status.menu = menu
    }

    private func rebuildScreenMenu() {
        screenMenu.removeAllItems()
        func entry(_ title: String, id: String?) {
            let item = screenMenu.addItem(withTitle: title, action: #selector(chooseDisplay(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = id
            item.state = id == selectedDisplay ? .on : .off
        }
        entry("All Displays", id: nil)
        screenMenu.addItem(.separator())
        let connected = NSScreen.screens
        let names = Dictionary(grouping: connected, by: \.localizedName)
        for (index, screen) in connected.enumerated() {
            let suffix = (names[screen.localizedName]?.count ?? 0) > 1 ? " (\(index + 1))" : ""
            entry(screen.localizedName + suffix, id: screen.persistentID)
        }
        if let selectedDisplay, !connected.contains(where: { $0.persistentID == selectedDisplay }) {
            let missing = NSMenuItem(title: "\(selectedName ?? "Selected display") (disconnected)", action: nil, keyEquivalent: "")
            missing.state = .on
            screenMenu.addItem(missing)
        }
    }

    @objc private func chooseDisplay(_ sender: NSMenuItem) {
        selectedDisplay = sender.representedObject as? String
        selectedName = selectedDisplay == nil ? nil : sender.title
        UserDefaults.standard.set(selectedDisplay, forKey: "displayUUID")
        UserDefaults.standard.set(selectedName, forKey: "displayName")
        syncScreens()
    }

    @objc private func newCoast() { generate(UInt64.random(in: .min ... .max)) }
    @objc private func changeCameraSpeed(_ sender: NSMenuItem) {
        guard let speed = CameraSpeed(rawValue: sender.title) else { return }
        clock.setCameraSpeed(speed)
        for entry in cameraMenu.items { entry.state = entry === sender ? .on : .off }
        if !checking { UserDefaults.standard.set(speed.rawValue, forKey: "cameraSpeed") }
    }

    @objc private func changeDetail(_ sender: NSMenuItem) {
        guard let choice = RenderDetail(rawValue: sender.title) else { return }
        detail = choice
        for entry in resolutionMenu.items { entry.state = entry === sender ? .on : .off }
        UserDefaults.standard.set(detail.rawValue, forKey: "renderDetail")
        syncScreens()
    }
    @objc private func copySeed() {
        guard let world else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(String(world.seed), forType: .string)
    }
    @objc private func enterSeed() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Open a coast by seed"
        alert.informativeText = "Enter a whole number from 0 to \(UInt64.max)."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 285, height: 25))
        field.stringValue = world.map { String($0.seed) } ?? ""
        alert.accessoryView = field
        alert.addButton(withTitle: "Open Coast")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        while alert.runModal() == .alertFirstButtonReturn {
            if let seed = UInt64(field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)) {
                generate(seed)
                return
            }
            alert.informativeText = "Use decimal digits within the unsigned 64-bit range."
            field.selectText(nil)
        }
    }
    @objc private func togglePause() {
        paused.toggle()
        if !checking { UserDefaults.standard.set(paused, forKey: "paused") }
        applyMotion()
    }
    @objc private func quit() { NSApp.terminate(nil) }

    private func generate(_ seed: UInt64) {
        generation += 1
        let request = generation
        pending?.cancel()
        sceneItem.title = "Generating coast…"
        let job = DispatchWorkItem { [weak self] in
            let coast = Coastline(seed: seed)
            let mesh = coast.makeMesh()
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == request else { return }
                do {
                    try self.install(coast, mesh: mesh)
                    if self.checking { self.startWindowCheck() }
                } catch { self.fail(error.localizedDescription) }
            }
        }
        pending = job
        generator.async(execute: job)
    }

    private func install(_ coast: Coastline, mesh: CoastMesh) throws {
        var newScenes: [UInt64: RenderedCoast] = [:]
        for screen in activeScreens {
            let (_, engine) = try backend(for: screen)
            let key = engine.device.registryID
            if newScenes[key] == nil { newScenes[key] = try engine.prepare(coast: coast, mesh: mesh) }
        }
        scenes = newScenes
        world = coast
        clock.reset()
        try reconcileScreens()
        seedItem.title = "Seed \(coast.seed)"
        sceneItem.title = coast.view.rawValue
        if !checking { UserDefaults.standard.set(String(coast.seed), forKey: "seed") }
    }

    private func backend(for screen: NSScreen) throws -> (CGDirectDisplayID, MetalCoast) {
        let id = screen.displayID
        guard let device = CGDirectDisplayCopyCurrentMetalDevice(id) ?? MTLCreateSystemDefaultDevice() else {
            throw RenderFailure("Metal is unavailable for \(screen.localizedName).")
        }
        if let engine = engines[device.registryID], engine.quality == detail.quality { return (id, engine) }
        let engine = try MetalCoast(device: device, enableRayTracing: options.enableRayTracing, quality: detail.quality)
        scenes.removeValue(forKey: device.registryID)
        engines[device.registryID] = engine
        return (id, engine)
    }

    private func syncScreens() {
        if !checking { rebuildScreenMenu() }
        do { try reconcileScreens() } catch { fail(error.localizedDescription) }
    }

    private func reconcileScreens() throws {
        guard let world else { return }
        var live = Set<CGDirectDisplayID>(), devices = Set<UInt64>()
        var meshForNewDevice: CoastMesh?
        for screen in activeScreens {
            let (id, engine) = try backend(for: screen), deviceID = engine.device.registryID
            live.insert(id)
            devices.insert(deviceID)
            if scenes[deviceID] == nil {
                if meshForNewDevice == nil { meshForNewDevice = world.makeMesh() }
                if let meshForNewDevice { scenes[deviceID] = try engine.prepare(coast: world, mesh: meshForNewDevice) }
            }
            guard let scene = scenes[deviceID] else { throw RenderFailure("Could not prepare a coast for \(screen.localizedName).") }
            if let display = displays[id], display.engine === engine && display.failure == nil {
                display.scene = scene
                display.configure(screen, detail: detail)
            } else {
                displays[id]?.stop()
                let surface = WallpaperDisplay(screen: screen, engine: engine, scene: scene, clock: clock, detail: detail)
                surface.onFailure = { [weak self] message in self?.fail(message) }
                displays[id] = surface
            }
        }
        for id in Set(displays.keys).subtracting(live) { displays.removeValue(forKey: id)?.stop() }
        scenes = scenes.filter { devices.contains($0.key) }
        engines = engines.filter { devices.contains($0.key) }
        applyMotion(refresh: true)
    }

    private func applyMotion(refresh: Bool = false) {
        let asleep = screensSleeping || sessionInactive
        let run = !paused && !asleep && !displays.isEmpty
        clock.setRunning(run)
        for surface in displays.values {
            surface.view.isPaused = !run
            if refresh && !asleep { surface.view.draw() }
        }
        pauseItem.title = paused ? "Resume Animation" : "Pause Animation"
    }

    private func fail(_ message: String) {
        FileHandle.standardError.write(Data(("Palawan: \(message)\n").utf8))
        if checking { exit(1) }
        sceneItem.title = "Could not render coast"
        seedItem.title = message
    }

    private func startWindowCheck() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { [weak self] in
            guard let self else { return }
            self.verifyWindows()
        }
    }

    private func verifyWindows() {
        let screens = NSScreen.screens
        guard !screens.isEmpty, displays.count == screens.count else { fail("The desktop window count differs from the connected display count."); return }
        for screen in screens {
            guard let (id, _) = try? backend(for: screen), let surface = displays[id] else { fail("A connected display is missing its wallpaper."); return }
            let w = surface.window
            let info = CGWindowListCopyWindowInfo(.optionIncludingWindow, CGWindowID(w.windowNumber)) as? [[String: Any]]
            let layer = info?.first?[kCGWindowLayer as String] as? Int
            guard layer == w.level.rawValue, w.level.rawValue > Int(CGWindowLevelForKey(.desktopWindow)),
                  w.level.rawValue < Int(CGWindowLevelForKey(.desktopIconWindow)), w.frame.equalTo(screen.frame),
                  w.ignoresMouseEvents, !w.canBecomeKey, w.isVisible, surface.completedFrames >= 2 else {
                fail("Desktop verification failed on \(screen.localizedName), layer \(String(describing: layer)), frames \(surface.completedFrames).")
                return
            }
            let ordered = surface.gpuDurations.sorted()
            let ms = ordered.isEmpty ? 0 : ordered[ordered.count / 2] * 1000
            print("\(screen.localizedName) · \(Int(surface.view.drawableSize.width)) × \(Int(surface.view.drawableSize.height)) · layer \(w.level.rawValue) · \(surface.completedFrames) completed frames · median GPU \(String(format: "%.1f", ms)) ms")
        }
        guard let medium = cameraMenu.item(withTitle: CameraSpeed.medium.rawValue),
              let fast = cameraMenu.item(withTitle: CameraSpeed.fast.rawValue) else {
            fail("The camera speed menu is incomplete.")
            return
        }
        let beforeChange = clock.time
        changeCameraSpeed(medium)
        let afterChange = clock.time
        let advance = afterChange.camera - beforeChange.camera
        guard advance >= 0, advance <= (afterChange.scene - beforeChange.scene) * CameraSpeed.medium.multiplier + 1e-8 else {
            fail("Changing the camera speed jumped along its path.")
            return
        }
        togglePause()
        let frozen = clock.time
        changeCameraSpeed(fast)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self else { return }
            guard self.clock.time == frozen, self.displays.values.allSatisfy({ $0.view.isPaused }) else { self.fail("Pause did not freeze every display."); return }
            self.togglePause()
            self.syncScreens()
            guard self.displays.values.allSatisfy({ !$0.view.isPaused }) else { self.fail("A wallpaper failed to resume."); return }
            let resumed = self.clock.time
            let sceneAdvance = resumed.scene - frozen.scene
            let cameraAdvance = resumed.camera - frozen.camera
            guard sceneAdvance > 0, abs(cameraAdvance - sceneAdvance * CameraSpeed.fast.multiplier) < 1e-8,
                  self.cameraMenu.items.filter({ $0.state == .on }) == [fast] else {
                self.fail("The selected camera speed did not advance the camera independently.")
                return
            }
            if let screen = screens.first {
                self.selectedDisplay = screen.persistentID
                self.syncScreens()
                guard Set(self.displays.keys) == [screen.displayID] else { self.fail("Single-display selection failed."); return }
                self.selectedDisplay = nil
                self.syncScreens()
                guard self.displays.count == screens.count else { self.fail("Could not restore all wallpaper displays."); return }
            }
            print("Verified desktop placement, Metal presentation, display selection, camera speed, pause and resume on \(self.displays.count) displays.")
            NSApp.terminate(nil)
        }
    }
}


private extension NSScreen {
    var displayID: CGDirectDisplayID {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    }

    var persistentID: String {
        guard let uuid = CGDisplayCreateUUIDFromDisplayID(displayID)?.takeRetainedValue() else { return String(displayID) }
        return CFUUIDCreateString(nil, uuid) as String
    }
}
