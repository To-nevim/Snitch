import AppKit
import Combine

/// Shows the capture and handles all drawing with the mouse. The view is
/// flipped, so its coordinates run the same way as image pixels.
final class CanvasView: NSView, NSTextFieldDelegate {
    private let model: EditorModel
    private var subscription: AnyCancellable?
    private let pixelCache = PixelateCache()

    /// Annotation being drawn right now.
    private var draft: Annotation?
    /// Annotation being dragged with the select tool.
    private var moving: (original: Annotation, live: Annotation, grab: CGPoint)?
    /// Annotation left out of the cached picture because it is drawn live.
    private var hiddenID: UUID?

    private enum CropDrag {
        case new(anchor: CGPoint)
        case move(grab: CGPoint, original: CGRect)
    }
    private var cropDrag: CropDrag?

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
        subscription = model.objectWillChange.sink { [weak self] _ in
            DispatchQueue.main.async {
                guard let self else { return }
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
        let zoom = min(available.width / visible.width, available.height / visible.height, 1 / model.scale)
        let size = CGSize(width: visible.width * zoom, height: visible.height * zoom)
        let origin = CGPoint(x: ((bounds.width - size.width) / 2).rounded(), y: ((bounds.height - size.height) / 2).rounded())
        return Layout(visible: visible, zoom: zoom, origin: origin)
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext, let image = model.image, let layout else { return }
        let frame = layout.drawRect

        ctx.saveGState()
        ctx.setShadow(offset: .zero, blur: 28, color: CGColor(gray: 0, alpha: 0.55))
        ctx.setFillColor(CGColor(gray: 0, alpha: 1))
        ctx.fill(frame)
        ctx.restoreGState()

        if let base = baseImage(image: image, layout: layout) {
            ctx.saveGState()
            ctx.interpolationQuality = .high
            Renderer.drawFlipped(base, in: frame, ctx: ctx)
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

        ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.35))
        ctx.setLineWidth(0.5)
        for i in 1...2 {
            let x = box.minX + box.width * CGFloat(i) / 3, y = box.minY + box.height * CGFloat(i) / 3
            ctx.move(to: CGPoint(x: x, y: box.minY)); ctx.addLine(to: CGPoint(x: x, y: box.maxY))
            ctx.move(to: CGPoint(x: box.minX, y: y)); ctx.addLine(to: CGPoint(x: box.maxX, y: y))
        }
        ctx.strokePath()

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
        ctx.restoreGState()
    }

    override func resetCursorRects() {
        guard let layout else { return }
        let cursor: NSCursor
        switch model.tool {
        case .select: cursor = .arrow
        case .text: cursor = .iBeam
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
            if let crop = model.pendingCrop {
                let tolerance = 10 / layout.zoom
                let corners = [CGPoint(x: crop.minX, y: crop.minY), CGPoint(x: crop.maxX, y: crop.minY),
                               CGPoint(x: crop.minX, y: crop.maxY), CGPoint(x: crop.maxX, y: crop.maxY)]
                if let index = corners.firstIndex(where: { hypot($0.x - p.x, $0.y - p.y) <= tolerance }) {
                    // Dragging a corner is a new rectangle anchored at the opposite one.
                    cropDrag = .new(anchor: corners[3 - index])
                    return
                }
                if crop.contains(p) {
                    cropDrag = .move(grab: p, original: crop)
                    return
                }
            }
            cropDrag = .new(anchor: p)
            model.pendingCrop = nil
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
        } else if let drag = cropDrag {
            switch drag {
            case .new(let anchor):
                model.pendingCrop = CGRect(x: min(anchor.x, p.x), y: min(anchor.y, p.y),
                                           width: abs(anchor.x - p.x), height: abs(anchor.y - p.y))
            case .move(let grab, let original):
                let full = model.fullRect
                var moved = original.offsetBy(dx: p.x - grab.x, dy: p.y - grab.y)
                moved.origin.x = min(max(moved.minX, 0), full.width - moved.width)
                moved.origin.y = min(max(moved.minY, 0), full.height - moved.height)
                model.pendingCrop = moved
            }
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
            cropDrag = nil
            if let crop = model.pendingCrop, crop.width < minimum || crop.height < minimum {
                model.pendingCrop = nil
            }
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
