import AppKit
import SwiftUI

/// Window that forwards ⌘C to the editor when no text field wants it.
final class EditorWindow: NSWindow {
    weak var model: EditorModel?

    @objc func copy(_ sender: Any?) {
        MainActor.assumeIsolated { model?.copyToClipboard() }
    }
}

@MainActor
final class EditorWindowController: NSObject, NSWindowDelegate {
    let window: EditorWindow
    let model: EditorModel
    var onClose: (() -> Void)?

    // Space the chrome takes around the picture.
    private static let chrome = CGSize(width: 76 + 14 + 48 + 14, height: 64 + 72 + 48)

    init(store: CaptureStore, actions: EditorActions) {
        model = EditorModel(store: store)
        window = EditorWindow(contentRect: CGRect(x: 0, y: 0, width: 900, height: 620),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        super.init()

        window.model = model
        window.title = "Snitch"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = Chrome.background
        window.minSize = CGSize(width: 900, height: 560)
        window.tabbingMode = .disallowed
        window.delegate = self
        window.contentView = NSHostingView(rootView: EditorView(model: model, store: store, actions: actions))
        model.onEmpty = { [weak self] in self?.window.close() }
    }

    func show(meta: CaptureMeta, image: CGImage) {
        // Recent captures only appear when asked for with the stack button.
        model.showHistory = false
        model.load(meta: meta, image: image)
        if !window.isVisible { fitWindow(to: meta) }
        window.makeKeyAndOrderFront(nil)
        DispatchQueue.main.async { [weak self] in
            guard let self, let canvas = self.model.canvas else { return }
            self.window.makeFirstResponder(canvas)
        }
    }

    private func fitWindow(to meta: CaptureMeta) {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        let area = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let picture = CGSize(width: CGFloat(meta.pixelWidth) / meta.scale, height: CGFloat(meta.pixelHeight) / meta.scale)
        let width = min(max(picture.width + Self.chrome.width, 920), area.width * 0.92)
        let height = min(max(picture.height + Self.chrome.height, 620), area.height * 0.92)
        let origin = CGPoint(x: area.midX - width / 2, y: area.midY - height / 2)
        window.setFrame(CGRect(origin: origin, size: CGSize(width: width, height: height)), display: true)
    }

    func windowWillClose(_ notification: Notification) {
        model.unload()
        onClose?()
    }
}
