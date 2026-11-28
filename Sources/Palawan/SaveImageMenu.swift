import AppKit
import CoastCore
import CoastRenderer
import Metal
import UniformTypeIdentifiers

struct WallpaperSnapshot {
    let coast: Coastline
    let time: AnimationClock.Time
    let pixels: CGSize
    let device: MTLDevice
    let allowRays: Bool
}

final class SaveImageMenu: NSObject, NSMenuItemValidation {
    private let snapshot: () -> WallpaperSnapshot?
    private let item = NSMenuItem(title: "Save as Image…", action: #selector(save), keyEquivalent: "s")
    private var job: Task<Void, Never>?
    private var quitting = false

    init(snapshot: @escaping () -> WallpaperSnapshot?) { self.snapshot = snapshot }

    func install(in menu: NSMenu) { item.target = self; menu.addItem(item) }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool { job == nil && snapshot() != nil }

    @objc private func save() {
        guard job == nil, let view = snapshot() else { return }
        let longEdge = max(view.pixels.width, view.pixels.height)
        let choices = [min(longEdge, 8192), CGFloat(3840)].reduce(into: [CGFloat]()) { result, edge in
            if !result.contains(edge) { result.append(edge) }
        }
        let picker = NSPopUpButton(frame: .zero, pullsDown: false)
        let sizes = choices.map { edge in
            (max(16, Int((view.pixels.width * edge / longEdge).rounded())),
             max(16, Int((view.pixels.height * edge / longEdge).rounded())))
        }
        for (w, h) in sizes { picker.addItem(withTitle: "\(w) × \(h) pixels") }
        picker.setAccessibilityLabel("Image dimensions")
        let row = NSStackView(views: [NSTextField(labelWithString: "Image size"), picker])
        row.spacing = 10
        row.frame.size = row.fittingSize
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = "Palawan-\(view.coast.seed).png"
        panel.title = "Save as Image"
        panel.message = "Save this view as a high-quality Metal PNG."
        panel.accessoryView = row
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let (width, height) = sizes[picker.indexOfSelectedItem]
        item.title = "Saving Image…"
        // A private renderer keeps the desktop's wave, shadow and command queue state independent.
        job = Task.detached(priority: .userInitiated) {
            let result = Result {
                try Task.checkCancellation()
                let engine = try MetalCoast(device: view.device, enableRayTracing: view.allowRays, quality: .high)
                let scene = try engine.prepare(coast: view.coast, mesh: view.coast.makeMesh())
                try engine.capture(scene, seconds: view.time.scene, cameraSeconds: view.time.camera,
                                   width: width, height: height, to: url)
            }
            await MainActor.run {
                self.job = nil
                self.item.title = "Save as Image…"
                if self.quitting { NSApp.reply(toApplicationShouldTerminate: true); return }
                if case .failure(let error) = result, !(error is CancellationError) {
                    let alert = NSAlert()
                    alert.messageText = "Couldn’t save the image"
                    alert.informativeText = error.localizedDescription
                    alert.runModal()
                }
            }
        }
    }

    func prepareToQuit() -> NSApplication.TerminateReply {
        guard let job else { return .terminateNow }
        quitting = true
        job.cancel()
        return .terminateLater
    }
}
