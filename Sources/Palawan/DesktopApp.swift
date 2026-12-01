import AppKit
import CoastCore
import CoastRenderer
import MetalKit

@MainActor
final class DesktopApp: NSObject, NSApplicationDelegate {
    let options: DesktopOptions
    let checking: Bool
    private let clock: AnimationClock
    private var displays: [CGDirectDisplayID: WallpaperDisplay] = [:]
    private var movieDisplays: [CGDirectDisplayID: MovieWallpaperDisplay] = [:]
    private var retiringEncodes: [UUID: Task<Void, Never>] = [:]
    private let checkFolder = FileManager.default.temporaryDirectory.appendingPathComponent("Palawan-check-\(UUID())", isDirectory: true)
    private var requestedSeed: UInt64?
    private var efficiency: Bool
    private let efficiencyItem = NSMenuItem(title: "Efficiency Mode", action: #selector(toggleEfficiency), keyEquivalent: "")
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
              let device = screen.metalDevice else { return nil }
        let timing: FrameTiming
        if let display = self.movieDisplays[screen.displayID] {
            guard display.showingPreview || display.isPlayingVideo else { return nil }
            timing = display.source.movie.timing(elapsed: display.elapsed)
        } else {
            guard self.displays[screen.displayID] != nil else { return nil }
            let time = self.clock.time
            timing = FrameTiming(seconds: time.scene, cameraSeconds: time.camera)
        }
        let frame = screen.convertRectToBacking(NSRect(origin: .zero, size: screen.frame.size))
        return WallpaperSnapshot(coast: coast, timing: timing, pixels: frame.size,
                                 device: device, allowRays: self.options.enableRayTracing)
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
        efficiency = options.checkEfficiency || (!checking && UserDefaults.standard.bool(forKey: "efficiencyMode"))
        paused = !checking && UserDefaults.standard.bool(forKey: "paused")
        if checking {
            detail = options.checkEfficiency ? .balanced : .high
        } else {
            detail = UserDefaults.standard.string(forKey: "renderDetail").flatMap(RenderDetail.init(rawValue:)) ?? .high
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if !checking || options.checkEfficiency { makeMenu() }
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
        if options.checkEfficiency {
            Task { await verifyEfficiency() }
        } else if checking {
            DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in self?.fail("Timed out waiting for live desktop frames.") }
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        imageExport.prepareToQuit()
    }

    func applicationWillTerminate(_ notification: Notification) {
        pending?.cancel()
        stopMovieDisplays()
        if options.checkEfficiency { try? FileManager.default.removeItem(at: checkFolder) }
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
        efficiencyItem.target = self
        efficiencyItem.state = efficiency ? .on : .off
        menu.addItem(efficiencyItem)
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
        if efficiency { syncScreens() }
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
    @objc private func toggleEfficiency() {
        efficiency.toggle()
        efficiencyItem.state = efficiency ? .on : .off
        if !checking { UserDefaults.standard.set(efficiency, forKey: "efficiencyMode") }
        if efficiency {
            for display in displays.values { display.stop() }
            displays.removeAll()
            scenes.removeAll()
            engines.removeAll()
        } else {
            stopMovieDisplays()
            world = nil
        }
        if let requestedSeed { generate(requestedSeed) }
    }

    @objc private func togglePause() {
        paused.toggle()
        if !checking { UserDefaults.standard.set(paused, forKey: "paused") }
        applyMotion()
    }
    @objc private func quit() { NSApp.terminate(nil) }

    private func generate(_ seed: UInt64) {
        requestedSeed = seed
        generation += 1
        let request = generation
        pending?.cancel()
        sceneItem.title = "Generating coast…"
        if efficiency {
            let coast = Coastline(seed: seed)
            select(coast)
            syncScreens()
            return
        }
        let job = DispatchWorkItem { [weak self] in
            let coast = Coastline(seed: seed)
            let mesh = coast.makeMesh()
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == request else { return }
                do {
                    try self.install(coast, mesh: mesh)
                    if self.checking && !self.options.checkEfficiency { self.startWindowCheck() }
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
        select(coast)
        try reconcileScreens()
        trimMovieCache()
    }

    private func select(_ coast: Coastline) {
        world = coast
        clock.reset()
        seedItem.title = "Seed \(coast.seed)"
        sceneItem.title = coast.view.rawValue
        if !checking { UserDefaults.standard.set(String(coast.seed), forKey: "seed") }
    }

    private func backend(for screen: NSScreen) throws -> (CGDirectDisplayID, MetalCoast) {
        let id = screen.displayID
        guard let device = screen.metalDevice else {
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
        if efficiency {
            try reconcileMovieScreens(seed: world.seed)
            applyMotion()
            return
        }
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

    private func retire(_ source: WallpaperMovieSource) {
        guard let task = source.cancel() else { return }
        let id = UUID()
        retiringEncodes[id] = task
        Task {
            await task.value
            retiringEncodes.removeValue(forKey: id)
            trimMovieCache()
        }
    }

    private func stopMovieDisplays() {
        for display in movieDisplays.values {
            display.stop()
            retire(display.source)
        }
        movieDisplays.removeAll()
    }

    private func reconcileMovieScreens(seed: UInt64) throws {
        let folder = try movieCacheFolder()
        var sources: [CoastMovie: WallpaperMovieSource] = [:]
        for display in movieDisplays.values { sources[display.source.movie] = display.source }
        let screens = activeScreens
        let connected = Set(screens.map(\.displayID))
        for id in Set(movieDisplays.keys).subtracting(connected) { movieDisplays.removeValue(forKey: id)?.stop() }
        for screen in screens {
            guard let device = screen.metalDevice else { throw RenderFailure("Metal is unavailable for \(screen.localizedName).") }
            let size = detail.movieSize(for: screen)
            let rays = options.enableRayTracing && detail.quality != .low && MetalCoast.supportsCoastRayTracing(on: device)
            let movie = CoastMovie(seed: seed, width: size.width, height: size.height,
                                   quality: detail.quality, rayTracing: rays, cameraSpeed: clock.cameraSpeed.multiplier)
            if let display = movieDisplays[screen.displayID], display.source.movie == movie {
                display.window.setFrame(screen.frame, display: true)
                continue
            }
            let source = sources[movie] ?? WallpaperMovieSource(movie: movie, device: device)
            sources[movie] = source
            source.onFailure = { [weak self] message in self?.fail(message) }
            source.onReady = { [weak self] in self?.trimMovieCache() }
            movieDisplays[screen.displayID]?.stop()
            movieDisplays[screen.displayID] = MovieWallpaperDisplay(screen: screen, source: source) { [weak self] joining in
                self?.movieDisplays.values.first { $0 !== joining && $0.isPlayingVideo }?.elapsed
            }
        }
        for source in sources.values where source.screens.allObjects.isEmpty { retire(source) }
        trimMovieCache()
        if !screensSleeping && !sessionInactive {
            for source in sources.values where !source.screens.allObjects.isEmpty {
                source.prepare(in: folder, after: Array(retiringEncodes.values))
            }
        }
    }

    private func trimMovieCache() {
        guard let world, let folder = try? movieCacheFolder() else { return }
        if movieDisplays.isEmpty {
            CoastMovie.trimCache(in: folder, keepingSeed: world.seed)
        } else if movieDisplays.values.contains(where: { $0.source.asset != nil }) {
            CoastMovie.trimCache(in: folder, keeping: Set(movieDisplays.values.map { $0.source.movie }))
        }
    }

    private func movieCacheFolder() throws -> URL {
        if checking { return checkFolder }
        return try CoastMovie.cacheDirectory(named: "dev.palawan.fellowgeek/WallpaperLoops-v1")
    }

    private func applyMotion(refresh: Bool = false) {
        let asleep = screensSleeping || sessionInactive
        let run = !paused && !asleep && !displays.isEmpty
        clock.setRunning(run)
        for display in movieDisplays.values {
            display.setRunning(!paused && !asleep)
            if asleep { retire(display.source) }
        }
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

private extension DesktopApp {
    func verifyEfficiency() async {
        func waitFor(_ description: String, timeout: TimeInterval = 120, _ ready: () -> Bool) async throws {
            let deadline = ProcessInfo.processInfo.systemUptime + timeout
            while !ready() {
                guard ProcessInfo.processInfo.systemUptime < deadline else { throw RenderFailure("Timed out waiting for \(description).") }
                try await Task.sleep(nanoseconds: 50_000_000)
            }
        }

        do {
            guard let screen = activeScreens.first, let display = movieDisplays[screen.displayID] else {
                throw RenderFailure("A movie wallpaper is missing.")
            }
            let low = RenderDetail.low.movieSize(for: screen)
            guard min(low.width, low.height) >= 1080 || max(low.width, low.height) == 4096 else {
                throw RenderFailure("The low-detail movie fell below the 1080p minimum.")
            }
            try await waitFor("the first frame") { display.showingPreview && display.source.asset == nil }
            print("First frame visible during encoding at \(display.source.movie.width) × \(display.source.movie.height).")
            try await waitFor("movie playback") { self.movieDisplays.values.allSatisfy { $0.isPlayingVideo && $0.elapsed > 0.1 } }
            guard displays.isEmpty, scenes.isEmpty, engines.isEmpty, display.window.frame == screen.frame,
                  display.window.isVisible, display.window.ignoresMouseEvents else {
                throw RenderFailure("Movie playback did not replace the live wallpaper.")
            }
            selectedDisplay = screen.persistentID
            syncScreens()
            guard Set(movieDisplays.keys) == [screen.displayID], movieDisplays[screen.displayID] === display else {
                throw RenderFailure("Selecting a display interrupted its movie.")
            }
            selectedDisplay = nil
            syncScreens()
            guard Set(movieDisplays.keys) == Set(activeScreens.map(\.displayID)) else {
                throw RenderFailure("Could not restore movie wallpaper on all displays.")
            }
            togglePause()
            let frozen = display.elapsed
            try await Task.sleep(nanoseconds: 300_000_000)
            guard abs(display.elapsed - frozen) < 0.04 else { throw RenderFailure("Pause did not freeze the movie.") }
            togglePause()
            try await waitFor("a full playback loop", timeout: 20) { display.completedLoops > 0 && display.elapsed > 0.1 }
            let files = FileManager.default
            guard let url = display.source.asset?.url else { throw RenderFailure("The movie has no cached asset.") }
            let original = try files.attributesOfItem(atPath: url.path)[.systemFileNumber] as? NSNumber
            guard let menu = efficiencyItem.menu, efficiencyItem.state == .on else {
                throw RenderFailure("Efficiency Mode is missing from the wallpaper menu.")
            }
            let toggle = menu.index(of: efficiencyItem)
            menu.performActionForItem(at: toggle)
            try await waitFor("live rendering") { self.displays[screen.displayID].map { $0.completedFrames >= 2 } == true }
            togglePause()
            menu.performActionForItem(at: toggle)
            try await waitFor("the cached movie while paused") { self.movieDisplays[screen.displayID]?.isPlayingVideo == true }
            guard efficiencyItem.state == .on, let cachedDisplay = movieDisplays[screen.displayID], cachedDisplay.elapsed < 0.04 else {
                throw RenderFailure("Reopening a paused coast advanced the video.")
            }
            togglePause()
            try await waitFor("cached playback") { cachedDisplay.elapsed > 0.1 }
            let reused = try files.attributesOfItem(atPath: url.path)[.systemFileNumber] as? NSNumber
            guard original != nil, original == reused else { throw RenderFailure("Reopening the movie regenerated its file.") }
            generate(display.source.movie.seed &+ 1)
            try await waitFor("the replacement coast") {
                self.movieDisplays.values.allSatisfy { $0.isPlayingVideo && $0.elapsed > 0.1 }
            }
            guard !files.fileExists(atPath: url.path) else { throw RenderFailure("The previous coast's movie is still cached.") }
            print("Verified first-frame preview, video looping, pause and resume, release of live rendering resources, return to live rendering, cached replay and removal of the previous coast.")
            NSApp.terminate(nil)
        } catch {
            try? FileManager.default.removeItem(at: checkFolder)
            fail(error.localizedDescription)
        }
    }
}


private extension NSScreen {
    var metalDevice: MTLDevice? { CGDirectDisplayCopyCurrentMetalDevice(displayID) ?? MTLCreateSystemDefaultDevice() }

    var displayID: CGDirectDisplayID {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    }

    var persistentID: String {
        guard let uuid = CGDisplayCreateUUIDFromDisplayID(displayID)?.takeRetainedValue() else { return String(displayID) }
        return CFUUIDCreateString(nil, uuid) as String
    }
}
