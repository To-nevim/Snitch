import AppKit
import Combine

/// Shows the capture and handles all drawing with the mouse. The view is
/// flipped, so its coordinates run the same way as image pixels.
final class CanvasView: NSView, NSTextFieldDelegate {
    private let model: EditorModel
    private var subscription: AnyCancellable?
    private let pixelCache = PixelateCache()
    private var zoomFactor: CGFloat = 1
    private var viewOffset = CGPoint.zero
    private var panPoint: CGPoint?
    private var lastVisible: CGRect?

    /// Annotation being drawn right now.
    private var draft: Annotation?
    /// Annotation being dragged with the select tool.
    private var moving: (original: Annotation, live: Annotation, grab: CGPoint)?
    /// Annotation left out of the cached picture because it is drawn live.
    private var hiddenID: UUID?

    private struct CropDrag {
        var horizontal: CGRectEdge?
        var vertical: CGRectEdge?
        var grab: CGPoint
        var original: CGRect

        func resized(to point: CGPoint, within image: CGRect) -> CGRect {
            let dx = (point.x - grab.x).rounded()
            let dy = (point.y - grab.y).rounded()
            let minX = horizontal == .minXEdge ? max(image.minX, min(original.minX + dx, original.maxX - 4)) : original.minX
            let maxX = horizontal == .maxXEdge ? min(image.maxX, max(original.maxX + dx, original.minX + 4)) : original.maxX
            let minY = vertical == .minYEdge ? max(image.minY, min(original.minY + dy, original.maxY - 4)) : original.minY
            let maxY = vertical == .maxYEdge ? min(image.maxY, max(original.maxY + dy, original.minY + 4)) : original.maxY
            return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
        }
    }
    private var cropDrag: CropDrag?
    private static let cropHitMargin: CGFloat = 8

    private var textField: NSTextField?
    private var textOrigin = CGPoint.zero
    private var editingText: Annotation?

    private struct CacheKey: Equatable {
        var version: Int
        var hidden: UUID?
        var visible: CGRect
        var size: CGSize
        var backing: CGFloat
    }
    private var baseCache: (key: CacheKey, image: CGImage)?

    init(model: EditorModel) {
        self.model = model
        super.init(frame: .zero)
        clipsToBounds = true
        wantsLayer = true
        layer?.masksToBounds = true
        subscription = model.objectWillChange.sink { [weak self] _ in
            DispatchQueue.main.async {
                guard let self else { return }
                let visible = self.model.tool == .crop ? self.model.fullRect : (self.model.state.crop ?? self.model.fullRect)
                if self.lastVisible != visible { self.resetZoom() }
                self.needsDisplay = true
                self.window?.invalidateCursorRects(for: self)
            }
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// A different capture was loaded.
    func documentChanged() {
        endTextEditing()
        pixelCache.removeAll()
        baseCache = nil
        draft = nil
        moving = nil
        hiddenID = nil
        cropDrag = nil
        resetZoom()
        needsDisplay = true
    }

    // MARK: Layout

    /// How image pixels map onto the view.
    struct Layout {
        var visible: CGRect   // image pixels being shown
        var zoom: CGFloat     // view points per image pixel
        var origin: CGPoint   // view position of `visible`'s top-left

        var drawRect: CGRect {
            CGRect(x: origin.x, y: origin.y, width: visible.width * zoom, height: visible.height * zoom)
        }
        func toView(_ p: CGPoint) -> CGPoint {
            CGPoint(x: origin.x + (p.x - visible.minX) * zoom, y: origin.y + (p.y - visible.minY) * zoom)
        }
        func toView(_ r: CGRect) -> CGRect {
            CGRect(origin: toView(r.origin), size: CGSize(width: r.width * zoom, height: r.height * zoom))
        }
        func toImage(_ p: CGPoint) -> CGPoint {
            CGPoint(x: visible.minX + (p.x - origin.x) / zoom, y: visible.minY + (p.y - origin.y) / zoom)
        }
    }

    private var layout: Layout? {
        guard model.image != nil else { return nil }
        let full = model.fullRect
        // While cropping, show the whole picture so the crop can be widened again.
        let visible = model.tool == .crop ? full : (model.state.crop ?? full)
        guard visible.width > 0, visible.height > 0 else { return nil }
        let padding: CGFloat = 24
        let available = CGSize(width: max(bounds.width - padding * 2, 20), height: max(bounds.height - padding * 2, 20))
        let zoom = min(available.width / visible.width, available.height / visible.height, 1 / model.scale) * zoomFactor
        let size = CGSize(width: visible.width * zoom, height: visible.height * zoom)
        let centered = CGPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2)
        let origin = CGPoint(
            x: size.width <= available.width ? centered.x : min(24, max(bounds.width - 24 - size.width, centered.x + viewOffset.x)),
            y: size.height <= available.height ? centered.y : min(24, max(bounds.height - 24 - size.height, centered.y + viewOffset.y))
        )
        return Layout(visible: visible, zoom: zoom, origin: origin)
    }

    private func resetZoom() {
        zoomFactor = 1
        viewOffset = .zero
        panPoint = nil
        lastVisible = model.tool == .crop ? model.fullRect : (model.state.crop ?? model.fullRect)
    }

    private var canNavigate: Bool { draft == nil && moving == nil && cropDrag == nil }

    private func zoom(by multiplier: CGFloat, at point: CGPoint) {
        guard canNavigate, multiplier.isFinite, multiplier > 0, let before = layout else { return }
        endTextEditing()
        let imagePoint = before.toImage(point)
        let next = min(max(zoomFactor * multiplier, 0.1), 16)
        guard next != zoomFactor else { return }
        zoomFactor = next
        guard let after = layout else { return }
        let centeredX = (bounds.width - after.drawRect.width) / 2
        let centeredY = (bounds.height - after.drawRect.height) / 2
        viewOffset = CGPoint(x: point.x - (imagePoint.x - after.visible.minX) * after.zoom - centeredX,
                             y: point.y - (imagePoint.y - after.visible.minY) * after.zoom - centeredY)
        viewportChanged()
    }

    private func viewportChanged() {
        // Keep the stored offset consistent when an image edge reaches the viewport.
        if let layout {
            viewOffset = CGPoint(x: layout.origin.x - (bounds.width - layout.drawRect.width) / 2,
                                 y: layout.origin.y - (bounds.height - layout.drawRect.height) / 2)
        }
        needsDisplay = true
        window?.invalidateCursorRects(for: self)
    }

    override func scrollWheel(with event: NSEvent) {
        guard canNavigate else { return }
        if event.modifierFlags.contains(.option) {
            guard layout != nil else { return }
            endTextEditing()
            let speed: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 16
            viewOffset.x += event.scrollingDeltaX * speed
            viewOffset.y += event.scrollingDeltaY * speed
            viewportChanged()
        } else {
            let direction: CGFloat = event.isDirectionInvertedFromDevice ? 1 : -1
            let sensitivity: CGFloat = event.hasPreciseScrollingDeltas ? 0.008 : 0.12
            let exponent = min(max(event.scrollingDeltaY * direction * sensitivity, -1), 1)
            zoom(by: exp(exponent), at: convert(event.locationInWindow, from: nil))
        }
    }

    override func magnify(with event: NSEvent) {
        zoom(by: max(0.01, 1 + event.magnification), at: convert(event.locationInWindow, from: nil))
    }

    override func otherMouseDown(with event: NSEvent) {
        guard event.buttonNumber == 2, canNavigate else { return super.otherMouseDown(with: event) }
        endTextEditing()
        panPoint = convert(event.locationInWindow, from: nil)
    }

    override func otherMouseDragged(with event: NSEvent) {
        guard event.buttonNumber == 2, let previous = panPoint else { return super.otherMouseDragged(with: event) }
        let point = convert(event.locationInWindow, from: nil)
        viewOffset.x += point.x - previous.x
        viewOffset.y += point.y - previous.y
        panPoint = point
        viewportChanged()
    }

    override func otherMouseUp(with event: NSEvent) {
        guard event.buttonNumber == 2 else { return super.otherMouseUp(with: event) }
        panPoint = nil
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.clip(to: bounds)
        // Clear the previous zoomed frame, including areas now outside the image.
        ctx.setFillColor(Chrome.background.cgColor)
        ctx.fill(bounds)
        guard let image = model.image, let layout else { return }
        let frame = layout.drawRect

        ctx.saveGState()
        ctx.setShadow(offset: .zero, blur: 28, color: CGColor(gray: 0, alpha: 0.55))
        ctx.setFillColor(CGColor(gray: 0, alpha: 1))
        ctx.fill(frame)
        ctx.restoreGState()

        // Rasterize only the on-screen pixels, even at high magnification.
        let viewport = frame.intersection(bounds)
        guard !viewport.isNull, !viewport.isEmpty else { return }
        let visible = CGRect(origin: layout.toImage(viewport.origin),
                             size: CGSize(width: viewport.width / layout.zoom, height: viewport.height / layout.zoom))
        let renderLayout = Layout(visible: visible, zoom: layout.zoom, origin: viewport.origin)
        if let base = baseImage(image: image, layout: renderLayout) {
            ctx.saveGState()
            ctx.interpolationQuality = .high
            Renderer.drawFlipped(base, in: viewport, ctx: ctx)
            ctx.restoreGState()
        }

        // Whatever is being drawn or dragged right now goes on top.
        if let live = draft ?? moving?.live {
            ctx.saveGState()
            ctx.clip(to: frame)
            ctx.translateBy(x: layout.origin.x, y: layout.origin.y)
            ctx.scaleBy(x: layout.zoom, y: layout.zoom)
            ctx.translateBy(x: -layout.visible.minX, y: -layout.visible.minY)
            Renderer.draw(live, image: image, scale: model.scale, unit: layout.zoom, in: ctx, cache: pixelCache)
            ctx.restoreGState()
        }

        drawSelection(ctx, layout: layout)
        if model.tool == .crop { drawCrop(ctx, layout: layout) }
    }

    /// The capture plus all settled annotations, pre-rendered at screen
    /// resolution so dragging stays smooth on large screenshots.
    private func baseImage(image: CGImage, layout: Layout) -> CGImage? {
        let backing = window?.backingScaleFactor ?? 2
        let key = CacheKey(version: model.stateVersion, hidden: hiddenID, visible: layout.visible,
                           size: layout.drawRect.size, backing: backing)
        if let cached = baseCache, cached.key == key { return cached.image }

        let unit = layout.zoom * backing
        let width = max(1, Int((layout.visible.width * unit).rounded()))
        let height = max(1, Int((layout.visible.height * unit).rounded()))
        let space = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.translateBy(x: 0, y: CGFloat(height))
        ctx.scaleBy(x: unit, y: -unit)
        ctx.translateBy(x: -layout.visible.minX, y: -layout.visible.minY)
        Renderer.draw(image: image, state: model.state, scale: model.scale, unit: unit, in: ctx,
                      cache: pixelCache, skipping: hiddenID)
        guard let made = ctx.makeImage() else { return nil }
        baseCache = (key, made)
        return made
    }

    private func drawSelection(_ ctx: CGContext, layout: Layout) {
        let selected: Annotation?
        if let moving {
            selected = moving.live
        } else if let id = model.selectedID {
            selected = model.state.annotations.first { $0.id == id }
        } else {
            selected = nil
        }
        guard let selected else { return }
        let box = layout.toView(Renderer.bounds(of: selected, scale: model.scale)).insetBy(dx: -4, dy: -4)
        let path = CGPath(roundedRect: box, cornerWidth: 4, cornerHeight: 4, transform: nil)
        ctx.saveGState()
        ctx.setLineWidth(1)
        ctx.addPath(path)
        ctx.setStrokeColor(CGColor(gray: 0, alpha: 0.6))
        ctx.strokePath()
        ctx.addPath(path)
        ctx.setLineDash(phase: 0, lengths: [4, 3])
        ctx.setStrokeColor(CGColor(gray: 1, alpha: 1))
        ctx.strokePath()
        ctx.restoreGState()
    }

    private func drawCrop(_ ctx: CGContext, layout: Layout) {
        guard let crop = model.pendingCrop else { return }
        let frame = layout.drawRect
        let box = layout.toView(crop)

        ctx.saveGState()
        ctx.addRect(frame)
        ctx.addRect(box)
        ctx.setFillColor(CGColor(gray: 0, alpha: 0.6))
        ctx.fillPath(using: .evenOdd)

        ctx.setStrokeColor(CGColor(gray: 1, alpha: 1))
        ctx.setLineWidth(1)
        ctx.stroke(box)

        // Corner brackets.
        let arm = min(14, box.width / 3, box.height / 3)
        ctx.setLineWidth(3)
        ctx.setLineCap(.square)
        for (corner, sx, sy) in [(CGPoint(x: box.minX, y: box.minY), 1.0, 1.0), (CGPoint(x: box.maxX, y: box.minY), -1.0, 1.0),
                                 (CGPoint(x: box.minX, y: box.maxY), 1.0, -1.0), (CGPoint(x: box.maxX, y: box.maxY), -1.0, -1.0)] {
            ctx.move(to: CGPoint(x: corner.x + arm * sx, y: corner.y))
            ctx.addLine(to: corner)
            ctx.addLine(to: CGPoint(x: corner.x, y: corner.y + arm * sy))
        }
        ctx.strokePath()

        ctx.setLineCap(.round)
        let grip = min(8, box.width / 8, box.height / 8)
        for y in [box.minY, box.maxY] {
            ctx.move(to: CGPoint(x: box.midX - grip, y: y))
            ctx.addLine(to: CGPoint(x: box.midX + grip, y: y))
        }
        for x in [box.minX, box.maxX] {
            ctx.move(to: CGPoint(x: x, y: box.midY - grip))
            ctx.addLine(to: CGPoint(x: x, y: box.midY + grip))
        }
        ctx.strokePath()
        ctx.restoreGState()
    }

    override func resetCursorRects() {
        guard let layout else { return }
        let cursor: NSCursor
        switch model.tool {
        case .select: cursor = .arrow
        case .text: cursor = .iBeam
        case .crop:
            guard let crop = model.pendingCrop else { return }
            let box = layout.toView(crop)
            let margin = Self.cropHitMargin
            for x in [box.minX, box.maxX] {
                let strip = CGRect(x: x - margin, y: box.minY - margin, width: margin * 2, height: box.height + margin * 2)
                addCursorRect(strip.intersection(bounds), cursor: .columnResize)
            }
            for y in [box.minY, box.maxY] {
                let strip = CGRect(x: box.minX - margin, y: y - margin, width: box.width + margin * 2, height: margin * 2)
                addCursorRect(strip.intersection(bounds), cursor: .rowResize)
            }
            return
        default: cursor = .crosshair
        }
        addCursorRect(layout.drawRect.intersection(bounds), cursor: cursor)
    }

    // MARK: Mouse

    private func imagePoint(_ event: NSEvent, layout: Layout) -> CGPoint {
        let p = layout.toImage(convert(event.locationInWindow, from: nil))
        let v = layout.visible
        return CGPoint(x: min(max(p.x, v.minX), v.maxX), y: min(max(p.y, v.minY), v.maxY))
    }

    override func mouseDown(with event: NSEvent) {
        let wasEditingText = textField != nil
        window?.makeFirstResponder(self)
        guard let layout else { return }
        let p = imagePoint(event, layout: layout)
        let scale = model.scale

        switch model.tool {
        case .select:
            if let target = model.state.annotations.last(where: { Renderer.hit($0, at: p, scale: scale) }) {
                model.selectedID = target.id
                if event.clickCount == 2, target.kind == .text {
                    beginText(editing: target)
                } else {
                    moving = (target, target, p)
                }
            } else {
                model.selectedID = nil
            }

        case .arrow, .rect, .ellipse, .pixelate:
            let kind: Annotation.Kind
            switch model.tool {
            case .arrow: kind = .arrow
            case .rect: kind = .rect
            case .ellipse: kind = .ellipse
            default: kind = .pixelate
            }
            draft = Annotation(kind: kind, points: [p, p], color: model.color, lineWidth: model.lineWidth)

        case .pen:
            draft = Annotation(kind: .pen, points: [p], color: model.color, lineWidth: model.lineWidth)

        case .text:
            // A click while typing only finishes that text.
            if !wasEditingText { beginText(at: p) }

        case .crop:
            cropDrag = nil
            guard let crop = model.pendingCrop else { return }
            let point = convert(event.locationInWindow, from: nil)
            let box = layout.toView(crop)
            let margin = Self.cropHitMargin
            guard box.insetBy(dx: -margin, dy: -margin).contains(point) else { return }
            let xEdge: CGRectEdge = point.x < box.midX ? .minXEdge : .maxXEdge
            let yEdge: CGRectEdge = point.y < box.midY ? .minYEdge : .maxYEdge
            let x = xEdge == .minXEdge ? box.minX : box.maxX
            let y = yEdge == .minYEdge ? box.minY : box.maxY
            let horizontal = abs(point.x - x) <= min(margin, box.width / 3) ? xEdge : nil
            let vertical = abs(point.y - y) <= min(margin, box.height / 3) ? yEdge : nil
            if horizontal != nil || vertical != nil {
                cropDrag = CropDrag(horizontal: horizontal, vertical: vertical, grab: p, original: crop)
            }
        }
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard let layout else { return }
        var p = imagePoint(event, layout: layout)
        let shift = event.modifierFlags.contains(.shift)

        if var annotation = draft {
            if annotation.kind == .pen {
                if let last = annotation.points.last, hypot(last.x - p.x, last.y - p.y) < 1.5 { return }
                annotation.points.append(p)
            } else {
                if shift { p = constrain(p, from: annotation.points[0], kind: annotation.kind) }
                annotation.points[1] = p
            }
            draft = annotation
        } else if let current = moving {
            let dx = p.x - current.grab.x, dy = p.y - current.grab.y
            hiddenID = current.original.id
            moving = (current.original, current.original.offset(dx: dx, dy: dy), current.grab)
        } else if model.tool == .crop, let drag = cropDrag {
            model.pendingCrop = drag.resized(to: p, within: model.fullRect)
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        let minimum = 4 * model.scale

        if let annotation = draft {
            draft = nil
            switch annotation.kind {
            case .pen:
                model.add(annotation)
            case .arrow:
                let a = annotation.points[0], b = annotation.points[1]
                if hypot(a.x - b.x, a.y - b.y) >= minimum { model.add(annotation) }
            default:
                if annotation.rect.width >= minimum, annotation.rect.height >= minimum { model.add(annotation) }
            }
        } else if let current = moving {
            moving = nil
            hiddenID = nil
            if current.live != current.original { model.replace(current.live) }
        } else if cropDrag != nil {
            if model.tool == .crop, let cropDrag, let layout {
                model.pendingCrop = cropDrag.resized(to: imagePoint(event, layout: layout), within: model.fullRect)
            }
            cropDrag = nil
        }
        needsDisplay = true
    }

    /// Shift keeps boxes square and snaps arrows to 45° steps.
    private func constrain(_ p: CGPoint, from origin: CGPoint, kind: Annotation.Kind) -> CGPoint {
        let dx = p.x - origin.x, dy = p.y - origin.y
        if kind == .arrow {
            let step = CGFloat.pi / 4
            let angle = (atan2(dy, dx) / step).rounded() * step
            let length = hypot(dx, dy)
            return CGPoint(x: origin.x + cos(angle) * length, y: origin.y + sin(angle) * length)
        }
        let side = max(abs(dx), abs(dy))
        return CGPoint(x: origin.x + (dx < 0 ? -side : side), y: origin.y + (dy < 0 ? -side : side))
    }

    // MARK: Keyboard

    override func keyDown(with event: NSEvent) {
        if event.modifierFlags.intersection([.command, .control, .option]) == .command,
           event.charactersIgnoringModifiers == "0", canNavigate {
            endTextEditing()
            resetZoom()
            viewportChanged()
            return
        }
        let modifiers = event.modifierFlags.intersection([.command, .control, .option])
        guard modifiers.isEmpty else { return super.keyDown(with: event) }

        switch event.keyCode {
        case 51, 117: // delete, forward delete
            model.deleteSelected()
        case 53: // escape
            if model.tool == .crop { model.cancelCrop() } else { model.selectedID = nil }
        case 36, 76: // return, enter
            if model.tool == .crop { model.applyCrop() }
        default:
            let typed = event.charactersIgnoringModifiers?.lowercased()
            if let tool = Tool.allCases.first(where: { $0.key == typed }) {
                model.tool = tool
            } else {
                super.keyDown(with: event)
            }
        }
    }

    // MARK: Text

    private func beginText(at point: CGPoint) {
        guard let layout else { return }
        let lineHeight = Annotation.fontPoints(lineWidth: model.lineWidth) * model.scale * 1.2
        // Centre the first line on the click.
        textOrigin = CGPoint(x: point.x, y: point.y - lineHeight / 2)
        editingText = nil
        showTextField(text: "", color: model.color, lineWidth: model.lineWidth, layout: layout)
    }

    private func beginText(editing annotation: Annotation) {
        guard let layout, let origin = annotation.points.first else { return }
        textOrigin = origin
        editingText = annotation
        hiddenID = annotation.id
        showTextField(text: annotation.text, color: annotation.color, lineWidth: annotation.lineWidth, layout: layout)
    }

    private func showTextField(text: String, color: RGBA, lineWidth: CGFloat, layout: Layout) {
        let field = NSTextField(string: text)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: Annotation.fontPoints(lineWidth: lineWidth) * model.scale * layout.zoom, weight: .bold)
        field.textColor = color.nsColor
        field.cell?.wraps = false
        field.cell?.isScrollable = true
        field.delegate = self

        let at = layout.toView(textOrigin)
        let height = ceil(field.fittingSize.height)
        // The field insets its text by 2 points.
        field.frame = CGRect(x: at.x - 2, y: at.y, width: max(bounds.maxX - at.x - 8, 80), height: height)
        addSubview(field)
        textField = field
        window?.makeFirstResponder(field)
        needsDisplay = true
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        commitText()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard selector == #selector(NSResponder.cancelOperation(_:)) else { return false }
        textField?.stringValue = editingText?.text ?? ""
        window?.makeFirstResponder(self)
        return true
    }

    private func endTextEditing() {
        if textField != nil { window?.makeFirstResponder(self) }
    }

    private func commitText() {
        guard let field = textField else { return }
        textField = nil
        let string = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        field.isHidden = true
        DispatchQueue.main.async { [weak self] in
            field.removeFromSuperview()
            guard let self, self.window?.firstResponder === self.window else { return }
            self.window?.makeFirstResponder(self)
        }

        let existing = editingText
        editingText = nil
        hiddenID = nil
        if var annotation = existing {
            if string.isEmpty {
                model.remove(annotation.id)
            } else {
                annotation.text = string
                model.replace(annotation)
            }
        } else if !string.isEmpty {
            model.add(Annotation(kind: .text, points: [textOrigin], text: string,
                                 color: model.color, lineWidth: model.lineWidth))
        }
        needsDisplay = true
    }
}
