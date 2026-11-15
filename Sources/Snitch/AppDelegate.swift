import AppKit
import Combine
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
    private let prefs = Prefs.shared
    private var store: CaptureStore!
    private var statusItem: NSStatusItem?
    private var selection: SelectionController?
    private var countdown: CountdownController?
    private var editor: EditorWindowController?
    private var settingsWindow: NSWindow?
    private var subscriptions = Set<AnyCancellable>()
    /// Links that arrived before launch finished.
    private var pendingURLs: [URL] = []

    private enum HotKeyID { static let capture: UInt32 = 1, timed: UInt32 = 2 }

    // MARK: Launch

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let path = DebugHarness.argument(after: "--ui-snapshot") {
            runSnapshot(to: path)
            return
        }
        if let path = DebugHarness.argument(after: "--overlay-live-test") {
            runOverlayLiveTest(to: path)
            return
        }

        let twins = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "-")
        if twins.contains(where: { $0 != .current }) {
            NSApp.terminate(nil)
            return
        }

        NSApp.setActivationPolicy(.accessory)
        store = CaptureStore()
        buildMainMenu()
        buildStatusItem()
        registerHotKeys()
        prefs.$captureHotKey.merge(with: prefs.$timedHotKey)
            .dropFirst(2)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.registerHotKeys() }
            .store(in: &subscriptions)

        if !prefs.hasLaunchedBefore {
            prefs.hasLaunchedBefore = true
            showSettings()
        }
        let waiting = pendingURLs
        pendingURLs = []
        waiting.forEach(handle)
    }

    // MARK: Links

    /// `snitch://capture`, `snitch://timed?seconds=5`, `snitch://last` and
    /// `snitch://settings` let other tools and scripts drive Snitch.
    /// `snitch://capture?rect=x,y,width,height` skips the selection; the
    /// rectangle is in points from the top-left of the main display.
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls where url.scheme?.lowercased() == "snitch" {
            if store == nil { pendingURLs.append(url) } else { handle(url) }
        }
    }

    private func handle(_ url: URL) {
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { query.first { $0.name == name }?.value }

        switch url.host?.lowercased() {
        case "capture":
            let numbers = (value("rect") ?? "").split(separator: ",").compactMap { Double($0) }
            if numbers.count == 4, numbers[2] >= 1, numbers[3] >= 1 {
                guard ScreenCapture.hasPermission else { return explainPermission() }
                let mainHeight = NSScreen.screens.first?.frame.height ?? 0
                capture(CGRect(x: numbers[0], y: mainHeight - numbers[1] - numbers[3], width: numbers[2], height: numbers[3]))
            } else {
                startCapture(timed: false)
            }
        case "timed":
            startCapture(timed: true, seconds: value("seconds").flatMap { Int($0) }.map { min(max($0, 1), 60) })
        case "last":
            showLastCapture()
        case "settings":
            showSettings()
        default:
            break
        }
    }

    /// Opening Snitch again while it runs brings back the last capture.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows { showLastCapture() }
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    private func registerHotKeys() {
        HotKeyCenter.shared.register(id: HotKeyID.capture, combo: prefs.captureHotKey) { [weak self] in
            MainActor.assumeIsolated { self?.startCapture(timed: false) }
        }
        HotKeyCenter.shared.register(id: HotKeyID.timed, combo: prefs.timedHotKey) { [weak self] in
            MainActor.assumeIsolated { self?.startCapture(timed: true) }
        }
    }

    // MARK: Menus

    private func buildStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let image = NSImage(systemSymbolName: "viewfinder", accessibilityDescription: "Snitch")
        image?.isTemplate = true
        item.button?.image = image
        item.button?.toolTip = "Snitch"
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        statusItem = item
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.addItem(menuItem("Capture Area", #selector(captureAction), combo: prefs.captureHotKey))
        menu.addItem(menuItem("Timed Capture (\(prefs.timerSeconds)s)", #selector(timedCaptureAction), combo: prefs.timedHotKey))
        menu.addItem(.separator())
        let last = menuItem("Show Last Capture", #selector(showLastCaptureAction))
        last.isEnabled = !store.items.isEmpty
        menu.addItem(last)
        menu.addItem(.separator())
        menu.addItem(menuItem("Settings…", #selector(settingsAction)))
        menu.addItem(menuItem("Quit Snitch", #selector(NSApplication.terminate(_:)), target: NSApp))
    }

    private func menuItem(_ title: String, _ action: Selector, combo: KeyCombo? = nil, target: AnyObject? = nil) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = target ?? self
        if let combo, combo.keyName.count == 1 {
            item.keyEquivalent = combo.keyName.lowercased()
            item.keyEquivalentModifierMask = combo.cocoaFlags
        }
        return item
    }

    /// Only visible while a window is open and Snitch shows in the Dock.
    private func buildMainMenu() {
        let main = NSMenu()

        let app = NSMenu()
        app.addItem(withTitle: "About Snitch", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(keyItem("Settings…", #selector(settingsAction), ","))
        app.addItem(.separator())
        app.addItem(withTitle: "Hide Snitch", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(withTitle: "Quit Snitch", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        let file = NSMenu(title: "File")
        file.addItem(keyItem("New Capture", #selector(captureAction), "n"))
        file.addItem(keyItem("New Timed Capture", #selector(timedCaptureAction), "n", [.command, .shift]))
        file.addItem(.separator())
        file.addItem(keyItem("Save As…", #selector(saveAction), "s"))
        file.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")

        let edit = NSMenu(title: "Edit")
        edit.addItem(keyItem("Undo", #selector(undoAction), "z"))
        edit.addItem(keyItem("Redo", #selector(redoAction), "z", [.command, .shift]))
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")

        for (title, submenu) in [("Snitch", app), ("File", file), ("Edit", edit)] {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.submenu = submenu
            main.addItem(item)
        }
        NSApp.mainMenu = main
    }

    private func keyItem(_ title: String, _ action: Selector, _ key: String,
                         _ modifiers: NSEvent.ModifierFlags = .command) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        item.target = self
        return item
    }

    @objc private func captureAction() { startCapture(timed: false) }
    @objc private func timedCaptureAction() { startCapture(timed: true) }
    @objc private func showLastCaptureAction() { showLastCapture() }
    @objc private func settingsAction() { showSettings() }
    @objc private func saveAction() { editor?.model.save() }

    /// While a name or text is being typed, undo belongs to that field.
    @objc private func undoAction() {
        if let text = NSApp.keyWindow?.firstResponder as? NSTextView {
            text.undoManager?.undo()
        } else {
            editor?.model.undo()
        }
    }

    @objc private func redoAction() {
        if let text = NSApp.keyWindow?.firstResponder as? NSTextView {
            text.undoManager?.redo()
        } else {
            editor?.model.redo()
        }
    }

    // MARK: Capturing

    private func startCapture(timed: Bool, seconds: Int? = nil) {
        // Pressing the shortcut again backs out of whatever is in progress.
        if let selection {
            selection.cancel()
            return
        }
        if let countdown {
            countdown.cancel()
            return
        }
        guard ScreenCapture.hasPermission else {
            explainPermission()
            return
        }
        let controller = SelectionController(timerSeconds: timed ? (seconds ?? prefs.timerSeconds) : 0) { [weak self] rect, delay in
            self?.selectionFinished(rect: rect, delay: delay)
        }
        selection = controller
        controller.begin()
    }

    private func selectionFinished(rect: CGRect?, delay: Int) {
        selection = nil
        guard let rect else { return }
        if delay > 0 {
            prefs.timerSeconds = delay
            let controller = CountdownController(rect: rect, seconds: delay) { [weak self] finalRect in
                self?.countdown = nil
                if let finalRect { self?.capture(finalRect) }
            }
            countdown = controller
            controller.begin()
        } else {
            // Give the window server a moment to take the overlay off screen.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in self?.capture(rect) }
        }
    }

    private func capture(_ rect: CGRect) {
        Task { @MainActor in
            do {
                let image = try await ScreenCapture.capture(cocoaRect: rect)
                didCapture(image, pointWidth: rect.width)
            } catch {
                if ScreenCapture.hasPermission {
                    present(error: error)
                } else {
                    explainPermission()
                }
            }
        }
    }

    private func didCapture(_ image: CGImage, pointWidth: CGFloat) {
        if prefs.playSound { Self.shutter?.play() }
        let scale = max(1, (CGFloat(image.width) / max(pointWidth, 1) * 2).rounded() / 2)
        let meta = store.add(image: image, scale: scale)
        if prefs.autoCopy { EditorModel.copy(image, scale: scale) }
        showEditor(meta: meta, image: image)
    }

    private static let shutter: NSSound? = {
        let path = "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/system/Screen Capture.aif"
        return NSSound(contentsOfFile: path, byReference: true)
    }()

    // MARK: Windows

    private func showEditor(meta: CaptureMeta, image: CGImage) {
        if editor == nil {
            let actions = EditorActions(
                newCapture: { [weak self] in self?.startCapture(timed: false) },
                timedCapture: { [weak self] seconds in self?.startCapture(timed: true, seconds: seconds) },
                openSettings: { [weak self] in self?.showSettings() }
            )
            let controller = EditorWindowController(store: store, actions: actions)
            controller.onClose = { [weak self] in
                // Let the window finish closing before letting go of it.
                DispatchQueue.main.async {
                    self?.editor = nil
                    self?.updateDockPresence()
                }
            }
            editor = controller
        }
        NSApp.setActivationPolicy(.regular)
        editor?.show(meta: meta, image: image)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func showLastCapture() {
        if let editor, editor.window.isVisible {
            NSApp.activate(ignoringOtherApps: true)
            editor.window.makeKeyAndOrderFront(nil)
        } else if let last = store.items.first, let image = store.image(for: last.id) {
            showEditor(meta: last, image: image)
        } else {
            showSettings()
        }
    }

    private func showSettings() {
        if settingsWindow == nil {
            let window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.title = "Snitch Settings"
            window.isReleasedWhenClosed = false
            let content = NSHostingView(rootView: SettingsView())
            window.contentView = content
            window.setContentSize(content.fittingSize)
            window.delegate = self
            settingsWindow = window
        }
        guard let window = settingsWindow else { return }
        let editorWindow = editor?.window
        let parent = editorWindow?.isVisible == true ? editorWindow : nil
        let mouse = NSEvent.mouseLocation
        let screen = parent?.screen ?? NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        if let area = screen?.visibleFrame {
            let center = parent?.frame ?? area
            let x = max(area.minX, min(center.midX - window.frame.width / 2, area.maxX - window.frame.width))
            let y = max(area.minY, min(center.midY - window.frame.height / 2, area.maxY - window.frame.height))
            window.setFrameOrigin(CGPoint(x: x, y: y))
        }
        NSApp.setActivationPolicy(.regular)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ notification: Notification) {
        guard (notification.object as? NSWindow) === settingsWindow else { return }
        DispatchQueue.main.async { [weak self] in
            self?.settingsWindow = nil
            self?.updateDockPresence()
        }
    }

    /// Snitch only sits in the Dock while one of its windows is open.
    private func updateDockPresence() {
        if editor == nil, settingsWindow == nil { NSApp.setActivationPolicy(.accessory) }
    }

    // MARK: Problems

    private func explainPermission() {
        // The first request shows the system's own prompt; that is enough.
        if !prefs.hasAskedForScreenAccess {
            prefs.hasAskedForScreenAccess = true
            ScreenCapture.requestPermission()
            return
        }
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Snitch needs permission to capture your screen"
        alert.informativeText = "Open System Settings → Privacy & Security → Screen & System Audio Recording, turn on Snitch, then choose Quit & Reopen when macOS asks."
        alert.addButton(withTitle: "Open System Settings")
        alert.addButton(withTitle: "Not Now")
        if alert.runModal() == .alertFirstButtonReturn {
            ScreenCapture.requestPermission()
            ScreenCapture.openPrivacySettings()
        }
    }

    private func present(error: Error) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "The screenshot could not be taken"
        alert.informativeText = error.localizedDescription
        alert.runModal()
    }

    // MARK: Development

    /// `Snitch --overlay-live-test out.png` opens the real selection overlay,
    /// drags a selection through the view's own code path, and pictures the
    /// panel while the reveal is visible and after it fades, plus timed mode.
    private func runOverlayLiveTest(to path: String) {
        NSApp.setActivationPolicy(.accessory)
        let controller = SelectionController(timerSeconds: 0) { _, _ in }
        controller.begin()
        guard let view = controller.views.first, let window = view.window else { exit(1) }
        let mid = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
        view.debugDrag(from: CGPoint(x: mid.x - 300, y: mid.y + 180), to: CGPoint(x: mid.x + 260, y: mid.y - 160))
        let base = URL(fileURLWithPath: path).deletingPathExtension()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
            DebugHarness.snapshot(window: window, to: base.appendingPathExtension("cutting.png").path)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) {
            DebugHarness.snapshot(window: window, to: base.appendingPathExtension("normal.png").path)
            controller.cycleTimer()
            view.debugDrag(from: CGPoint(x: mid.x - 300, y: mid.y + 180), to: CGPoint(x: mid.x + 262, y: mid.y - 162))
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                DebugHarness.snapshot(window: window, to: base.appendingPathExtension("timed.png").path)
                controller.cancel()
                let countdown = CountdownController(rect: CGRect(x: 400, y: 400, width: 420, height: 260), seconds: 30) { _ in }
                countdown.begin()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    if let frame = NSApp.windows.first(where: { $0.contentView is RegionFrameView }) {
                        DebugHarness.snapshot(window: frame, to: base.appendingPathExtension("countdown.png").path)
                    }
                    countdown.cancel()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { exit(0) }
                }
            }
        }
    }

    /// `Snitch --ui-snapshot out.png` opens the editor on a sample capture
    /// and writes a picture of the window, without touching real history.
    private func runSnapshot(to path: String) {
        NSApp.setActivationPolicy(.accessory)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("snitch-snapshot-\(UUID().uuidString)")
        store = CaptureStore(root: root)
        let sample = DebugHarness.sampleImage()
        let first = store.add(image: sample, scale: 2)
        _ = store.add(image: sample, scale: 2)
        var meta = store.add(image: sample, scale: 2)
        meta.state = DebugHarness.sampleState()
        store.update(meta)
        _ = first

        let controller = EditorWindowController(store: store, actions: EditorActions())
        editor = controller
        controller.show(meta: meta, image: sample)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            DebugHarness.snapshot(window: controller.window, to: path)
            try? FileManager.default.removeItem(at: root)
            self.showSettings()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                if let settings = self.settingsWindow {
                    let out = URL(fileURLWithPath: path).deletingPathExtension().appendingPathExtension("settings.png")
                    DebugHarness.snapshot(window: settings, to: out.path)
                }
                exit(0)
            }
        }
    }
}
