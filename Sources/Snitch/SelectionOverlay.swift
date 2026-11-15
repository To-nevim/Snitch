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

/// Dims every display and lets the user cut out the area to capture.
@MainActor
final class SelectionController {
    static let timerSteps = [0, 3, 5, 10]

    private(set) var timerSeconds: Int
    private var panels: [OverlayPanel] = []
    private(set) var views: [SelectionView] = []
    private var finished = false
    /// Called once with the chosen rectangle in AppKit screen coordinates,
    /// or nil if the user cancelled, plus the timer delay (0 = none).
    private let onFinish: (CGRect?, Int) -> Void

    init(timerSeconds: Int, onFinish: @escaping (CGRect?, Int) -> Void) {
        self.timerSeconds = timerSeconds
        self.onFinish = onFinish
    }

    /// The selection tint changes when a timer is set.
    var selectionTint: RGBA { timerSeconds > 0 ? Theme.shared.timedSaber : Theme.shared.saber }

    func begin() {
        PointerVisibility.takeOver()
        let mouse = NSEvent.mouseLocation
        for screen in NSScreen.screens {
            let panel = OverlayPanel.make(frame: screen.frame)
            panel.acceptsMouseMovedEvents = true
            let view = SelectionView(frame: CGRect(origin: .zero, size: screen.frame.size), controller: self)
            view.hintBaseline = screen.visibleFrame.minY - screen.frame.minY + 28
            panel.contentView = view
            panel.orderFrontRegardless()
            if screen.frame.contains(mouse) {
                view.pointer = CGPoint(x: mouse.x - screen.frame.minX, y: mouse.y - screen.frame.minY)
            }
            if screen.frame.contains(mouse) || panels.isEmpty {
                panel.makeKey()
                panel.makeFirstResponder(view)
            }
            panels.append(panel)
            views.append(view)
        }
        views.forEach { $0.refresh() }
        PointerVisibility.hidden.set()
    }

    func cycleTimer() {
        let steps = Self.timerSteps
        let index = steps.firstIndex(of: timerSeconds) ?? 0
        timerSeconds = steps[(index + 1) % steps.count]
        views.forEach { $0.refresh() }
    }

    /// The pointer moved to another display: only one shows the reticle.
    func pointerMoved(into view: SelectionView) {
        for other in views where other !== view { other.clearPointer() }
    }

    func cancel() { finish(rect: nil) }

    func finish(rect: CGRect?) {
        guard !finished else { return }
        finished = true
        panels.forEach { $0.orderOut(nil) }
        panels.removeAll()
        views.removeAll()
        PointerVisibility.giveBack()
        let callback = onFinish
        let seconds = timerSeconds
        DispatchQueue.main.async { callback(rect, seconds) }
    }
}

/// The overlay draws its own pointer (the full-screen guides and the reticle
/// where they meet) so all of it moves together in the same frame. The system
/// pointer is swapped for an invisible one meanwhile, never hidden outright,
/// so no way out of the overlay can leave the user without a pointer.
@MainActor
enum PointerVisibility {
    static let hidden: NSCursor = {
        let image = NSImage(size: CGSize(width: 16, height: 16), flipped: false) { _ in true }
        return NSCursor(image: image, hotSpot: .zero)
    }()

    static func takeOver() {
        setBackgroundCursorControl(true)
        hidden.set()
    }

    static func giveBack() {
        NSCursor.arrow.set()
        setBackgroundCursorControl(false)
    }

    /// Snitch stays in the background while selecting; this lets the cursor
    /// it sets stick instead of being reset by the app underneath. Private
    /// window-server call, looked up by name and skipped if it is gone.
    private static func setBackgroundCursorControl(_ on: Bool) {
        typealias DefaultConnection = @convention(c) () -> Int32
        typealias SetProperty = @convention(c) (Int32, Int32, CFString, CFTypeRef) -> Int32
        let handle = UnsafeMutableRawPointer(bitPattern: -2)
        guard let connSym = dlsym(handle, "_CGSDefaultConnection"),
              let setSym = dlsym(handle, "CGSSetConnectionProperty") else { return }
        let connection = unsafeBitCast(connSym, to: DefaultConnection.self)()
        let set = unsafeBitCast(setSym, to: SetProperty.self)
        _ = set(connection, connection, "SetsCursorInBackground" as CFString, (on ? kCFBooleanTrue : kCFBooleanFalse)!)
    }
}

/// A small dark rounded label drawn with layers.
final class PillLayer: CALayer {
    private let textLayer = CATextLayer()
    private let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .bold)
    private(set) var text = ""

    override init() {
        super.init()
        backgroundColor = CGColor(gray: 0.05, alpha: 0.88)
        borderWidth = 1
        cornerRadius = 8
        textLayer.font = font
        textLayer.fontSize = font.pointSize
        textLayer.foregroundColor = CGColor(gray: 1, alpha: 1)
        textLayer.alignmentMode = .center
        // Text changes on every drag step; a cross-fade would leave old numbers showing.
        let still: [String: CAAction] = ["contents": NSNull(), "string": NSNull(), "bounds": NSNull(), "position": NSNull()]
        textLayer.actions = still
        actions = still
        addSublayer(textLayer)
    }

    override init(layer: Any) { super.init(layer: layer) }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func tint(_ color: RGBA) { borderColor = color.cgColor }

    /// Sets the text and returns the size the pill needs.
    @discardableResult
    func setText(_ string: String, contentsScale scale: CGFloat) -> CGSize {
        if string != text {
            text = string
            let measured = (string as NSString).size(withAttributes: [.font: font])
            let textSize = CGSize(width: ceil(measured.width), height: ceil(measured.height))
            textLayer.string = string
            textLayer.frame = CGRect(x: 11, y: 5, width: textSize.width, height: textSize.height)
            bounds = CGRect(origin: .zero, size: CGSize(width: textSize.width + 22, height: textSize.height + 10))
        }
        textLayer.contentsScale = scale
        return bounds.size
    }
}

/// A thin outline for precise sizing, with brighter corners for contrast.
private final class SelectionFrameLayer: CALayer {
    private let edge = CAShapeLayer()
    private let cornerShadow = CAShapeLayer()
    private let corners = CAShapeLayer()

    override init() {
        super.init()
        for stroke in [edge, cornerShadow, corners] {
            stroke.fillColor = nil
            stroke.lineCap = .round
            stroke.lineJoin = .round
            addSublayer(stroke)
        }
        edge.lineWidth = 1
        edge.strokeColor = CGColor(gray: 0.93, alpha: 0.55)
        cornerShadow.lineWidth = 3.75
        cornerShadow.strokeColor = CGColor(gray: 0.06, alpha: 0.42)
        corners.lineWidth = 2
        corners.strokeColor = CGColor(gray: 1, alpha: 0.95)
    }

    override init(layer: Any) { super.init(layer: layer) }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func tint(_ color: RGBA) {
        corners.strokeColor = color.lightened(0.42).cgColor
    }

    func show(around rect: CGRect) {
        frame = rect
        isHidden = rect.width < 4 || rect.height < 4
        guard !isHidden else { return }
        let outline = bounds.insetBy(dx: 1.25, dy: 1.25)
        let length = min(17, outline.width / 3, outline.height / 3)
        let rounding = min(3, length / 2)
        let brackets = CGMutablePath()
        for (x, dx) in [(outline.minX, 1.0), (outline.maxX, -1.0)] {
            for (y, dy) in [(outline.minY, 1.0), (outline.maxY, -1.0)] {
                brackets.move(to: CGPoint(x: x + length * dx, y: y))
                brackets.addLine(to: CGPoint(x: x + rounding * dx, y: y))
                brackets.addQuadCurve(to: CGPoint(x: x, y: y + rounding * dy), control: CGPoint(x: x, y: y))
                brackets.addLine(to: CGPoint(x: x, y: y + length * dy))
            }
        }
        for stroke in [edge, cornerShadow, corners] { stroke.frame = bounds }
        edge.path = CGPath(roundedRect: outline, cornerWidth: rounding, cornerHeight: rounding, transform: nil)
        cornerShadow.path = brackets
        corners.path = brackets
    }
}

/// A soft wash on the newly revealed area. The selection geometry follows the
/// mouse directly; the wash fades on its own after movement stops.
private final class RevealLayer: CAGradientLayer {
    override init() {
        super.init()
        opacity = 0
        locations = [0, 0.34, 0.83]
    }

    override init(layer: Any) { super.init(layer: layer) }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func tint(_ color: RGBA) {
        colors = [0.25, 0.105, 0].map { alpha in
            CGColor(srgbRed: color.r, green: color.g, blue: color.b, alpha: alpha)
        }
    }

    func show(in rect: CGRect, from corner: CGPoint) {
        frame = rect
        let x: CGFloat = corner.x == rect.maxX ? 1 : 0
        let y: CGFloat = corner.y == rect.maxY ? 1 : 0
        startPoint = CGPoint(x: x, y: y)
        endPoint = CGPoint(x: 1 - x, y: 1 - y)
        isHidden = false
    }

    func followDrag() {
        guard !isHidden, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let current = max(0.25, presentation()?.opacity ?? 0)
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [current, 1, 1, 0]
        fade.keyTimes = [0, 0.13, 0.28, 1]
        fade.timingFunctions = [
            CAMediaTimingFunction(name: .easeOut), CAMediaTimingFunction(name: .linear),
            CAMediaTimingFunction(name: .easeInEaseOut)
        ]
        fade.duration = 0.48
        add(fade, forKey: "reveal")
    }
}

final class SelectionView: NSView {
    private weak var controller: SelectionController?
    private let dim = CAShapeLayer()
    private let reveal = RevealLayer()
    private let selectionFrame = SelectionFrameLayer()
    private let guideH = CALayer()
    private let guideV = CALayer()
    private let reticle = CALayer()
    private let sizeLabel = PillLayer()
    private let hint = PillLayer()

    var hintBaseline: CGFloat = 28
    /// Where the pointer is on this display, nil while it is on another one.
    var pointer: CGPoint?
    private var start: CGPoint?
    private var current: CGPoint?
    private var appliedColor: RGBA?
    private var hintTimer = -1

    init(frame: CGRect, controller: SelectionController?) {
        self.controller = controller
        super.init(frame: frame)
        // Host our own layer tree; the overlay is pure Core Animation, so it
        // needs no full-screen backing store and follows the mouse cheaply.
        let layer = CALayer()
        self.layer = layer
        wantsLayer = true

        dim.fillRule = .evenOdd
        dim.fillColor = CGColor(gray: 0, alpha: 0.4)
        for guide in [guideH, guideV] {
            guide.anchorPoint = .zero
            guide.backgroundColor = CGColor(gray: 0.86, alpha: 0.7)
        }
        buildReticle()
        sizeLabel.anchorPoint = .zero
        sizeLabel.tint(RGBA(hex: 0x888888))
        hint.anchorPoint = .zero
        hint.tint(RGBA(hex: 0x888888))
        reveal.isHidden = true
        selectionFrame.isHidden = true
        [dim, guideH, guideV, reveal, selectionFrame, reticle, sizeLabel, hint].forEach(layer.addSublayer)

        addTrackingArea(NSTrackingArea(rect: .zero,
                                       options: [.mouseMoved, .mouseEnteredAndExited, .cursorUpdate, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Dark cross with a light rim for contrast over the dimmed screen.
    private func buildReticle() {
        let size: CGFloat = 36, mid = size / 2, gap: CGFloat = 3.5, arm: CGFloat = 15
        reticle.bounds = CGRect(x: 0, y: 0, width: size, height: size)
        let cross = CGMutablePath()
        cross.move(to: CGPoint(x: mid - arm, y: mid)); cross.addLine(to: CGPoint(x: mid - gap, y: mid))
        cross.move(to: CGPoint(x: mid + gap, y: mid)); cross.addLine(to: CGPoint(x: mid + arm, y: mid))
        cross.move(to: CGPoint(x: mid, y: mid - arm)); cross.addLine(to: CGPoint(x: mid, y: mid - gap))
        cross.move(to: CGPoint(x: mid, y: mid + gap)); cross.addLine(to: CGPoint(x: mid, y: mid + arm))
        for (color, width) in [(CGColor(gray: 1, alpha: 0.85), 5.5), (CGColor(gray: 0.04, alpha: 1), 3.0)] as [(CGColor, CGFloat)] {
            let stroke = CAShapeLayer()
            stroke.frame = reticle.bounds
            stroke.path = cross
            stroke.strokeColor = color
            stroke.lineWidth = width
            stroke.lineCap = .round
            stroke.fillColor = nil
            reticle.addSublayer(stroke)
        }
        let dot = CALayer()
        dot.bounds = CGRect(x: 0, y: 0, width: 4, height: 4)
        dot.cornerRadius = 2
        dot.position = CGPoint(x: mid, y: mid)
        dot.backgroundColor = CGColor(gray: 0.95, alpha: 1)
        reticle.addSublayer(dot)
    }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: PointerVisibility.hidden) }
    override func cursorUpdate(with event: NSEvent) { PointerVisibility.hidden.set() }

    private var selection: CGRect? {
        guard let start, let current else { return nil }
        let r = CGRect(x: min(start.x, current.x), y: min(start.y, current.y),
                       width: abs(start.x - current.x), height: abs(start.y - current.y))
        return r.intersection(bounds)
    }

    func clearPointer() {
        guard pointer != nil else { return }
        pointer = nil
        movePointer()
    }

    /// Moves only the pointer pieces. Runs on every mouse move, so it changes positions and nothing else.
    private func movePointer() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let p = pointer {
            reticle.position = p
            reticle.isHidden = selection?.isEmpty == false
            let dragging = start != nil
            guideH.isHidden = dragging
            guideV.isHidden = dragging
            guideH.frame = CGRect(x: 0, y: p.y - 0.5, width: bounds.width, height: 1)
            guideV.frame = CGRect(x: p.x - 0.5, y: 0, width: 1, height: bounds.height)
        } else {
            [reticle, guideH, guideV].forEach { $0.isHidden = true }
        }
        CATransaction.commit()
    }

    func refresh() {
        let scale = window?.backingScaleFactor ?? 2
        let color = controller?.selectionTint ?? Theme.shared.saber
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        if color != appliedColor {
            appliedColor = color
            reveal.tint(color)
        }

        dim.frame = bounds
        let dimPath = CGMutablePath()
        dimPath.addRect(bounds)

        if let r = selection, !r.isEmpty, let current {
            dimPath.addRect(r)
            reveal.show(in: r, from: current)
            selectionFrame.show(around: r)
            hint.isHidden = true

            let size = sizeLabel.setText("\(Int(r.width)) × \(Int(r.height))", contentsScale: scale)
            var origin = CGPoint(x: r.maxX - size.width, y: r.minY - size.height - 12)
            if origin.y < 6 { origin.y = r.minY + 12 }
            origin.x = min(max(origin.x, 6), bounds.maxX - size.width - 6)
            sizeLabel.position = origin
            sizeLabel.isHidden = false
        } else {
            reveal.isHidden = true
            selectionFrame.isHidden = true
            sizeLabel.isHidden = true

            let seconds = controller?.timerSeconds ?? 0
            if seconds != hintTimer {
                hintTimer = seconds
                let timer = seconds == 0 ? "off" : "\(seconds)s"
                let size = hint.setText("Drag to select   ·   T  timer: \(timer)   ·   esc  cancel", contentsScale: scale)
                hint.position = CGPoint(x: (bounds.width - size.width) / 2, y: hintBaseline)
            }
            hint.isHidden = false
        }
        dim.path = dimPath
        movePointer()
    }

    /// Puts the view in a given state and draws it, for `--overlay-test`.
    func debugRender(start: CGPoint?, current: CGPoint?, pointer: CGPoint?, washOpacity: Float, into ctx: CGContext) {
        self.start = start
        self.current = current
        self.pointer = pointer
        refresh()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        reveal.opacity = washOpacity
        layer?.frame = bounds
        CATransaction.commit()
        layer?.render(in: ctx)
    }

    /// Drives a real drag without a mouse, for `--overlay-live-test`.
    func debugDrag(from a: CGPoint, to b: CGPoint) {
        pointer = b
        begin(at: a)
        drag(to: b)
    }

    private func location(_ event: NSEvent) -> CGPoint {
        let p = convert(event.locationInWindow, from: nil)
        return CGPoint(x: min(max(p.x.rounded(), 0), bounds.maxX), y: min(max(p.y.rounded(), 0), bounds.maxY))
    }

    private func track(_ event: NSEvent) {
        PointerVisibility.hidden.set()
        pointer = location(event)
        controller?.pointerMoved(into: self)
    }

    override func mouseMoved(with event: NSEvent) {
        if window?.isKeyWindow == false { window?.makeKey() }
        track(event)
        movePointer()
    }

    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }

    override func mouseExited(with event: NSEvent) {
        guard start == nil else { return }
        clearPointer()
    }

    private func begin(at point: CGPoint) {
        reveal.removeAllAnimations()
        start = point
        current = point
        refresh()
    }

    private func drag(to point: CGPoint) {
        guard current != point else { return }
        current = point
        refresh()
        reveal.followDrag()
    }

    override func mouseDown(with event: NSEvent) {
        if window?.isKeyWindow == false { window?.makeKey() }
        track(event)
        begin(at: location(event))
    }

    override func mouseDragged(with event: NSEvent) {
        track(event)
        drag(to: location(event))
    }

    override func mouseUp(with event: NSEvent) {
        current = location(event)
        reveal.removeAllAnimations()
        if let r = selection, r.width >= 4, r.height >= 4, let window {
            controller?.finish(rect: r.offsetBy(dx: window.frame.minX, dy: window.frame.minY))
        } else {
            // A plain click is not a selection; stay in the overlay.
            start = nil
            current = nil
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

/// After a timed selection: marks the chosen area,
/// counts down, and lets clicks through so the screen can be set up.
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
        let color = Theme.shared.timedSaber
        let margin: CGFloat = 4
        let frame = OverlayPanel.make(frame: rect.insetBy(dx: -margin, dy: -margin))
        frame.ignoresMouseEvents = true
        frame.contentView = RegionFrameView(margin: margin, color: color)
        frame.orderFrontRegardless()
        framePanel = frame

        let size = CGSize(width: 148, height: 42)
        let screen = NSScreen.screens.first { $0.frame.intersects(rect) } ?? NSScreen.main
        let area = screen?.visibleFrame ?? rect
        var origin = CGPoint(x: rect.midX - size.width / 2, y: rect.minY - size.height - 22)
        if origin.y < area.minY + 4 { origin.y = rect.maxY + 22 }
        if origin.y + size.height > area.maxY - 4 { origin.y = rect.minY + 22 }
        origin.x = min(max(origin.x, area.minX + 4), area.maxX - size.width - 4)

        let badge = OverlayPanel.make(frame: CGRect(origin: origin, size: size))
        badge.becomesKeyOnlyIfNeeded = true
        badge.hasShadow = true
        badge.contentView = makeBadge(size: size, color: color)
        badge.orderFrontRegardless()
        badgePanel = badge

        updateLabel()
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func makeBadge(size: CGSize, color: RGBA) -> NSView {
        let effect = NSVisualEffectView(frame: CGRect(origin: .zero, size: size))
        effect.material = .hudWindow
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.appearance = NSAppearance(named: .darkAqua)
        effect.wantsLayer = true
        effect.layer?.cornerRadius = 12
        effect.layer?.masksToBounds = true
        effect.layer?.borderColor = color.cgColor
        effect.layer?.borderWidth = 1.5

        let icon = NSImageView(frame: CGRect(x: 14, y: 11, width: 20, height: 20))
        icon.image = NSImage(systemSymbolName: "timer", accessibilityDescription: nil)
        icon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 15, weight: .bold)
        icon.contentTintColor = color.lightened(0.2).nsColor
        effect.addSubview(icon)

        label.font = .monospacedDigitSystemFont(ofSize: 15, weight: .heavy)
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

/// The selection frame stays visible during the timer.
final class RegionFrameView: NSView {
    private let outline = SelectionFrameLayer()
    private let margin: CGFloat

    init(margin: CGFloat, color: RGBA) {
        self.margin = margin
        super.init(frame: .zero)
        let root = CALayer()
        layer = root
        wantsLayer = true
        outline.tint(color)
        root.addSublayer(outline)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let r = bounds.insetBy(dx: margin, dy: margin)
        outline.show(around: r)
        CATransaction.commit()
    }
}
