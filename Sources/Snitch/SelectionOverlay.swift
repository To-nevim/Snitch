import AppKit

/// A borderless panel that can take keyboard focus without activating
/// Snitch, so the app underneath keeps looking exactly as it did.
final class OverlayPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    static func make(frame: CGRect) -> OverlayPanel {
        let panel = OverlayPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                                 backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isFloatingPanel = true
        // After isFloatingPanel, which would otherwise reset the level and
        // leave the overlay underneath the menu bar and Dock.
        panel.level = .screenSaver
        panel.becomesKeyOnlyIfNeeded = false
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.setFrame(frame, display: false)
        return panel
    }
}

/// Dims every display and lets the user drag out the area to capture.
@MainActor
final class SelectionController {
    static let timerSteps = [0, 3, 5, 10]

    private(set) var timerSeconds: Int
    private var panels: [OverlayPanel] = []
    private var views: [SelectionView] = []
    private var finished = false
    /// Called once with the chosen rectangle in AppKit screen coordinates,
    /// or nil if the user cancelled, plus the timer delay (0 = none).
    private let onFinish: (CGRect?, Int) -> Void

    init(timerSeconds: Int, onFinish: @escaping (CGRect?, Int) -> Void) {
        self.timerSeconds = timerSeconds
        self.onFinish = onFinish
    }

    func begin() {
        let mouse = NSEvent.mouseLocation
        for screen in NSScreen.screens {
            let panel = OverlayPanel.make(frame: screen.frame)
            panel.acceptsMouseMovedEvents = true
            let view = SelectionView(frame: CGRect(origin: .zero, size: screen.frame.size), controller: self)
            view.hintBaseline = screen.visibleFrame.minY - screen.frame.minY + 28
            panel.contentView = view
            panel.orderFrontRegardless()
            if screen.frame.contains(mouse) || panels.isEmpty {
                panel.makeKey()
                panel.makeFirstResponder(view)
            }
            panels.append(panel)
            views.append(view)
        }
        views.forEach { $0.refresh() }
        NSCursor.crosshair.set()
    }

    func cycleTimer() {
        let steps = Self.timerSteps
        let index = steps.firstIndex(of: timerSeconds) ?? 0
        timerSeconds = steps[(index + 1) % steps.count]
        views.forEach { $0.refresh() }
    }

    func cancel() { finish(rect: nil) }

    func finish(rect: CGRect?) {
        guard !finished else { return }
        finished = true
        panels.forEach { $0.orderOut(nil) }
        panels.removeAll()
        views.removeAll()
        NSCursor.arrow.set()
        let callback = onFinish
        let seconds = timerSeconds
        DispatchQueue.main.async { callback(rect, seconds) }
    }
}

/// A small dark rounded label drawn with layers.
final class PillLayer: CALayer {
    private let textLayer = CATextLayer()
    private let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)

    override init() {
        super.init()
        backgroundColor = CGColor(gray: 0.08, alpha: 0.82)
        borderColor = CGColor(gray: 1, alpha: 0.18)
        borderWidth = 0.5
        cornerRadius = 9
        textLayer.font = font
        textLayer.fontSize = font.pointSize
        textLayer.foregroundColor = CGColor(gray: 1, alpha: 1)
        textLayer.alignmentMode = .center
        addSublayer(textLayer)
    }

    override init(layer: Any) { super.init(layer: layer) }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Sets the text and returns the size the pill needs.
    @discardableResult
    func setText(_ string: String, contentsScale scale: CGFloat) -> CGSize {
        let measured = (string as NSString).size(withAttributes: [.font: font])
        let textSize = CGSize(width: ceil(measured.width), height: ceil(measured.height))
        let size = CGSize(width: textSize.width + 22, height: textSize.height + 10)
        textLayer.string = string
        textLayer.contentsScale = scale
        textLayer.frame = CGRect(x: 11, y: 5, width: textSize.width, height: textSize.height)
        bounds = CGRect(origin: .zero, size: size)
        return size
    }
}

final class SelectionView: NSView {
    private weak var controller: SelectionController?
    private let dim = CAShapeLayer()
    private let border = CAShapeLayer()
    private let guides = CAShapeLayer()
    private let sizeLabel = PillLayer()
    private let hint = PillLayer()

    var hintBaseline: CGFloat = 28
    private var start: CGPoint?
    private var current: CGPoint?
    private var mouse: CGPoint?

    init(frame: CGRect, controller: SelectionController) {
        self.controller = controller
        super.init(frame: frame)
        // Host our own layer tree; the overlay is pure Core Animation, so
        // it needs no full-screen backing store and tracks the mouse cheaply.
        let layer = CALayer()
        self.layer = layer
        wantsLayer = true

        dim.fillRule = .evenOdd
        dim.fillColor = CGColor(gray: 0, alpha: 0.32)
        guides.strokeColor = CGColor(gray: 1, alpha: 0.55)
        guides.lineWidth = 0.5
        guides.fillColor = nil
        border.strokeColor = CGColor(gray: 1, alpha: 0.95)
        border.lineWidth = 1
        border.fillColor = nil
        border.shadowColor = CGColor(gray: 0, alpha: 1)
        border.shadowOpacity = 0.5
        border.shadowRadius = 2
        border.shadowOffset = .zero
        sizeLabel.anchorPoint = .zero
        hint.anchorPoint = .zero
        [dim, guides, border, sizeLabel, hint].forEach(layer.addSublayer)

        addTrackingArea(NSTrackingArea(rect: .zero,
                                       options: [.mouseMoved, .mouseEnteredAndExited, .cursorUpdate, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }
    override func cursorUpdate(with event: NSEvent) { NSCursor.crosshair.set() }

    private var selection: CGRect? {
        guard let start, let current else { return nil }
        let r = CGRect(x: min(start.x, current.x), y: min(start.y, current.y),
                       width: abs(start.x - current.x), height: abs(start.y - current.y))
        return r.intersection(bounds)
    }

    func refresh() {
        let scale = window?.backingScaleFactor ?? 2
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        [dim, guides, border].forEach { $0.frame = bounds }
        let dimPath = CGMutablePath()
        dimPath.addRect(bounds)

        if let r = selection, r.width > 0, r.height > 0 {
            dimPath.addRect(r)
            border.path = CGPath(rect: r.insetBy(dx: -0.5, dy: -0.5), transform: nil)
            border.isHidden = false
            guides.isHidden = true
            hint.isHidden = true

            let size = sizeLabel.setText("\(Int(r.width)) × \(Int(r.height))", contentsScale: scale)
            var origin = CGPoint(x: r.maxX - size.width, y: r.minY - size.height - 8)
            if origin.y < 6 { origin.y = r.minY + 8 }
            origin.x = min(max(origin.x, 6), bounds.maxX - size.width - 6)
            sizeLabel.position = origin
            sizeLabel.isHidden = false
        } else {
            border.isHidden = true
            sizeLabel.isHidden = true

            if let mouse {
                let lines = CGMutablePath()
                lines.move(to: CGPoint(x: 0, y: mouse.y)); lines.addLine(to: CGPoint(x: bounds.maxX, y: mouse.y))
                lines.move(to: CGPoint(x: mouse.x, y: 0)); lines.addLine(to: CGPoint(x: mouse.x, y: bounds.maxY))
                guides.path = lines
                guides.isHidden = false
            } else {
                guides.isHidden = true
            }

            let seconds = controller?.timerSeconds ?? 0
            let timer = seconds == 0 ? "off" : "\(seconds)s"
            let size = hint.setText("Drag to select   ·   T  timer: \(timer)   ·   esc  cancel", contentsScale: scale)
            hint.position = CGPoint(x: (bounds.width - size.width) / 2, y: hintBaseline)
            hint.isHidden = false
        }
        dim.path = dimPath
    }

    /// Puts the view in a given state and draws it, for `--overlay-test`.
    func debugRender(start: CGPoint?, current: CGPoint?, mouse: CGPoint?, into ctx: CGContext) {
        self.start = start
        self.current = current
        self.mouse = mouse
        refresh()
        layer?.frame = bounds
        layer?.render(in: ctx)
    }

    private func location(_ event: NSEvent) -> CGPoint {
        let p = convert(event.locationInWindow, from: nil)
        return CGPoint(x: min(max(p.x.rounded(), 0), bounds.maxX), y: min(max(p.y.rounded(), 0), bounds.maxY))
    }

    override func mouseMoved(with event: NSEvent) {
        NSCursor.crosshair.set()
        if window?.isKeyWindow == false { window?.makeKey() }
        mouse = location(event)
        refresh()
    }

    override func mouseExited(with event: NSEvent) {
        mouse = nil
        refresh()
    }

    override func mouseDown(with event: NSEvent) {
        start = location(event)
        current = start
        refresh()
    }

    override func mouseDragged(with event: NSEvent) {
        current = location(event)
        refresh()
    }

    override func mouseUp(with event: NSEvent) {
        current = location(event)
        if let r = selection, r.width >= 4, r.height >= 4, let window {
            controller?.finish(rect: r.offsetBy(dx: window.frame.minX, dy: window.frame.minY))
        } else {
            // A plain click is not a selection; stay in the overlay.
            start = nil
            current = nil
            mouse = location(event)
            refresh()
        }
    }

    override func rightMouseDown(with event: NSEvent) { controller?.cancel() }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 {
            controller?.cancel()
        } else if event.charactersIgnoringModifiers?.lowercased() == "t" {
            controller?.cycleTimer()
        }
    }
}

/// After a timed selection: outlines the chosen area, counts down, and
/// stays out of the way so the user can set up the screen underneath.
@MainActor
final class CountdownController {
    private let rect: CGRect
    private var remaining: Int
    private let onDone: (Bool) -> Void
    private var framePanel: OverlayPanel?
    private var badgePanel: OverlayPanel?
    private var timer: Timer?
    private let label = NSTextField(labelWithString: "")

    /// - Parameter onDone: true when the countdown ran out, false if cancelled.
    init(rect: CGRect, seconds: Int, onDone: @escaping (Bool) -> Void) {
        self.rect = rect
        self.remaining = seconds
        self.onDone = onDone
    }

    func begin() {
        let margin: CGFloat = 5
        let frame = OverlayPanel.make(frame: rect.insetBy(dx: -margin, dy: -margin))
        frame.ignoresMouseEvents = true
        frame.contentView = RegionFrameView(margin: margin)
        frame.orderFrontRegardless()
        framePanel = frame

        let size = CGSize(width: 148, height: 42)
        let screen = NSScreen.screens.first { $0.frame.intersects(rect) } ?? NSScreen.main
        let area = screen?.visibleFrame ?? rect
        var origin = CGPoint(x: rect.midX - size.width / 2, y: rect.minY - size.height - 14)
        if origin.y < area.minY + 4 { origin.y = rect.maxY + 14 }
        if origin.y + size.height > area.maxY - 4 { origin.y = rect.minY + 14 }
        origin.x = min(max(origin.x, area.minX + 4), area.maxX - size.width - 4)

        let badge = OverlayPanel.make(frame: CGRect(origin: origin, size: size))
        badge.becomesKeyOnlyIfNeeded = true
        badge.hasShadow = true
        badge.contentView = makeBadge(size: size)
        badge.orderFrontRegardless()
        badgePanel = badge

        updateLabel()
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func makeBadge(size: CGSize) -> NSView {
        let effect = NSVisualEffectView(frame: CGRect(origin: .zero, size: size))
        effect.material = .hudWindow
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.appearance = NSAppearance(named: .darkAqua)
        effect.wantsLayer = true
        effect.layer?.cornerRadius = size.height / 2
        effect.layer?.masksToBounds = true

        let icon = NSImageView(frame: CGRect(x: 14, y: 11, width: 20, height: 20))
        icon.image = NSImage(systemSymbolName: "timer", accessibilityDescription: nil)
        icon.contentTintColor = .white
        effect.addSubview(icon)

        label.font = .monospacedDigitSystemFont(ofSize: 15, weight: .semibold)
        label.textColor = .white
        label.frame = CGRect(x: 40, y: 11, width: 62, height: 20)
        effect.addSubview(label)

        let cancel = NSButton(frame: CGRect(x: size.width - 38, y: 8, width: 26, height: 26))
        cancel.isBordered = false
        cancel.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "Cancel")
        cancel.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 18, weight: .regular)
        cancel.contentTintColor = NSColor(white: 1, alpha: 0.75)
        cancel.toolTip = "Cancel timed capture"
        cancel.target = self
        cancel.action = #selector(cancelClicked)
        effect.addSubview(cancel)
        return effect
    }

    private func updateLabel() { label.stringValue = "in \(remaining)s" }

    private func tick() {
        remaining -= 1
        if remaining > 0 {
            updateLabel()
        } else {
            close()
            // Give the window server a moment to take the outline off screen.
            let done = onDone
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { done(true) }
        }
    }

    @objc private func cancelClicked() { cancel() }

    func cancel() {
        guard timer != nil else { return }
        close()
        let done = onDone
        DispatchQueue.main.async { done(false) }
    }

    private func close() {
        timer?.invalidate()
        timer = nil
        framePanel?.orderOut(nil)
        badgePanel?.orderOut(nil)
        framePanel = nil
        badgePanel = nil
    }
}

/// Dashed outline that sits just outside the area being captured.
final class RegionFrameView: NSView {
    private let margin: CGFloat

    init(margin: CGFloat) {
        self.margin = margin
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func draw(_ dirtyRect: NSRect) {
        let r = bounds.insetBy(dx: margin - 1.5, dy: margin - 1.5)
        let path = NSBezierPath(rect: r)
        path.lineWidth = 2
        NSColor(white: 0, alpha: 0.55).setStroke()
        path.stroke()
        path.setLineDash([6, 5], count: 2, phase: 0)
        NSColor.white.setStroke()
        path.stroke()
    }
}
