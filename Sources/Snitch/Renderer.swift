import AppKit
import ImageIO

/// Remembers the tiny down-sampled image behind each pixelate box so it is
/// not recomputed on every redraw.
final class PixelateCache {
    private var entries: [UUID: (rect: CGRect, image: CGImage)] = [:]

    func image(for id: UUID, rect: CGRect, block: CGFloat, source: CGImage) -> CGImage? {
        if let hit = entries[id], hit.rect == rect { return hit.image }
        guard let made = Renderer.pixelated(source: source, rect: rect, block: block) else { return nil }
        entries[id] = (rect, made)
        return made
    }

    func removeAll() { entries.removeAll() }
}

/// Draws a capture and its annotations. Every function expects a context
/// whose origin is the image's top-left corner, y pointing down, one unit
/// per image pixel.
enum Renderer {

    /// - Parameter unit: device pixels per image pixel in `ctx`; keeps
    ///   shadows the same relative size on screen and in exports.
    static func draw(image: CGImage, state: DocState, scale: CGFloat, unit: CGFloat,
                     in ctx: CGContext, cache: PixelateCache?, skipping hidden: UUID? = nil) {
        let full = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        drawFlipped(image, in: full, ctx: ctx)
        for annotation in state.annotations where annotation.id != hidden {
            draw(annotation, image: image, scale: scale, unit: unit, in: ctx, cache: cache)
        }
    }

    static func draw(_ a: Annotation, image: CGImage, scale s: CGFloat, unit: CGFloat,
                     in ctx: CGContext, cache: PixelateCache?) {
        let w = a.lineWidth * s
        ctx.saveGState()
        defer { ctx.restoreGState() }

        if a.kind != .pixelate {
            ctx.setShadow(offset: .zero, blur: 2.5 * s * unit, color: CGColor(gray: 0, alpha: 0.45))
        }
        ctx.setStrokeColor(a.color.cgColor)
        ctx.setFillColor(a.color.cgColor)
        ctx.setLineWidth(w)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        switch a.kind {
        case .pen:
            guard let first = a.points.first else { return }
            if a.points.count == 1 {
                ctx.fillEllipse(in: CGRect(x: first.x - w / 2, y: first.y - w / 2, width: w, height: w))
            } else {
                ctx.addPath(penPath(a.points))
                ctx.strokePath()
            }

        case .arrow:
            guard a.points.count == 2 else { return }
            ctx.addPath(arrowPath(from: a.points[0], to: a.points[1], width: w))
            ctx.setLineWidth(w * 0.25)
            ctx.drawPath(using: .fillStroke)

        case .rect:
            let r = a.rect
            let radius = min(w, r.width / 2, r.height / 2)
            ctx.addPath(CGPath(roundedRect: r, cornerWidth: radius, cornerHeight: radius, transform: nil))
            ctx.strokePath()

        case .ellipse:
            ctx.strokeEllipse(in: a.rect)

        case .text:
            guard let origin = a.points.first, !a.text.isEmpty else { return }
            let string = attributedText(a, scale: s)
            let previous = NSGraphicsContext.current
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
            string.draw(at: origin)
            NSGraphicsContext.current = previous

        case .pixelate:
            let full = CGRect(x: 0, y: 0, width: image.width, height: image.height)
            let r = a.rect.intersection(full).integral
            guard r.width >= 2, r.height >= 2 else { return }
            let block = max(6, 9 * s)
            let small = cache?.image(for: a.id, rect: r, block: block, source: image)
                ?? pixelated(source: image, rect: r, block: block)
            guard let small else { return }
            ctx.interpolationQuality = .none
            drawFlipped(small, in: r, ctx: ctx)
        }
    }

    /// Draws `image` upright in a y-down context.
    static func drawFlipped(_ image: CGImage, in rect: CGRect, ctx: CGContext) {
        ctx.saveGState()
        ctx.translateBy(x: rect.minX, y: rect.maxY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(image, in: CGRect(origin: .zero, size: rect.size))
        ctx.restoreGState()
    }

    static func attributedText(_ a: Annotation, scale s: CGFloat) -> NSAttributedString {
        let size = Annotation.fontPoints(lineWidth: a.lineWidth) * s
        return NSAttributedString(string: a.text, attributes: [
            .font: NSFont.systemFont(ofSize: size, weight: .bold),
            .foregroundColor: a.color.nsColor,
        ])
    }

    // MARK: Shapes

    static func penPath(_ pts: [CGPoint]) -> CGPath {
        let path = CGMutablePath()
        path.move(to: pts[0])
        if pts.count == 2 {
            path.addLine(to: pts[1])
            return path
        }
        for i in 1..<(pts.count - 1) {
            let mid = CGPoint(x: (pts[i].x + pts[i + 1].x) / 2, y: (pts[i].y + pts[i + 1].y) / 2)
            path.addQuadCurve(to: mid, control: pts[i])
        }
        path.addLine(to: pts[pts.count - 1])
        return path
    }

    /// A tapered arrow: thin tail, widening shaft, swept-back head.
    static func arrowPath(from tail: CGPoint, to tip: CGPoint, width w: CGFloat) -> CGPath {
        let dx = tip.x - tail.x, dy = tip.y - tail.y
        let len = max(hypot(dx, dy), 0.001)
        let ux = dx / len, uy = dy / len
        let nx = -uy, ny = ux

        let headLen = min(w * 6, len * 0.55)
        let headW = headLen * 0.95
        let shaftW = min(w * 1.5, headW * 0.45)
        let tailW = shaftW * 0.35

        func point(along d: CGFloat, side: CGFloat) -> CGPoint {
            CGPoint(x: tip.x - ux * d + nx * side, y: tip.y - uy * d + ny * side)
        }

        let path = CGMutablePath()
        path.move(to: CGPoint(x: tail.x + nx * tailW / 2, y: tail.y + ny * tailW / 2))
        path.addLine(to: point(along: headLen * 0.88, side: shaftW / 2))
        path.addLine(to: point(along: headLen, side: headW / 2))
        path.addLine(to: tip)
        path.addLine(to: point(along: headLen, side: -headW / 2))
        path.addLine(to: point(along: headLen * 0.88, side: -shaftW / 2))
        path.addLine(to: CGPoint(x: tail.x - nx * tailW / 2, y: tail.y - ny * tailW / 2))
        path.closeSubpath()
        return path
    }

    static func pixelated(source: CGImage, rect: CGRect, block: CGFloat) -> CGImage? {
        guard let cropped = source.cropping(to: rect) else { return nil }
        let w = max(1, Int(ceil(rect.width / block)))
        let h = max(1, Int(ceil(rect.height / block)))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(cropped, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()
    }

    // MARK: Geometry for selecting

    static func bounds(of a: Annotation, scale s: CGFloat) -> CGRect {
        let w = a.lineWidth * s
        switch a.kind {
        case .pen:
            guard let first = a.points.first else { return .zero }
            var r = CGRect(origin: first, size: .zero)
            for p in a.points { r = r.union(CGRect(origin: p, size: .zero)) }
            return r.insetBy(dx: -w, dy: -w)
        case .arrow:
            guard a.points.count == 2 else { return .zero }
            return a.rect.insetBy(dx: -w * 2.5, dy: -w * 2.5)
        case .rect, .ellipse:
            return a.rect.insetBy(dx: -w / 2, dy: -w / 2)
        case .pixelate:
            return a.rect
        case .text:
            guard let origin = a.points.first else { return .zero }
            return CGRect(origin: origin, size: attributedText(a, scale: s).size())
        }
    }

    static func hit(_ a: Annotation, at p: CGPoint, scale s: CGFloat) -> Bool {
        let w = a.lineWidth * s
        let tolerance = max(w, 7 * s)
        switch a.kind {
        case .pen:
            if a.points.count == 1 { return hypot(p.x - a.points[0].x, p.y - a.points[0].y) <= tolerance }
            for i in 1..<max(a.points.count, 1) where distance(p, a.points[i - 1], a.points[i]) <= tolerance {
                return true
            }
            return false
        case .arrow:
            guard a.points.count == 2 else { return false }
            return distance(p, a.points[0], a.points[1]) <= max(w * 2.2, tolerance)
        case .rect:
            let outer = a.rect.insetBy(dx: -tolerance, dy: -tolerance)
            let inner = a.rect.insetBy(dx: tolerance, dy: tolerance)
            return outer.contains(p) && (inner.isNull || inner.isEmpty || !inner.contains(p))
        case .ellipse:
            let r = a.rect
            let rx = max(r.width / 2, 1), ry = max(r.height / 2, 1)
            let d = sqrt(pow((p.x - r.midX) / rx, 2) + pow((p.y - r.midY) / ry, 2))
            let t = tolerance / min(rx, ry)
            return abs(d - 1) <= t
        case .pixelate, .text:
            return bounds(of: a, scale: s).insetBy(dx: -3 * s, dy: -3 * s).contains(p)
        }
    }

    private static func distance(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x, dy = b.y - a.y
        let lengthSquared = dx * dx + dy * dy
        guard lengthSquared > 0 else { return hypot(p.x - a.x, p.y - a.y) }
        let t = max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / lengthSquared))
        return hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy))
    }

    // MARK: Export

    /// The finished picture: cropped, with annotations burned in.
    static func renderFinal(image: CGImage, state: DocState, scale: CGFloat) -> CGImage? {
        let full = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let crop = (state.crop ?? full).intersection(full).integral
        guard crop.width >= 1, crop.height >= 1 else { return nil }

        let preferred = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil }
        let spaces = [preferred, CGColorSpace(name: CGColorSpace.sRGB)].compactMap { $0 }
        var context: CGContext?
        for space in spaces where context == nil {
            context = CGContext(data: nil, width: Int(crop.width), height: Int(crop.height),
                                bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        }
        guard let ctx = context else { return nil }

        ctx.translateBy(x: 0, y: crop.height)
        ctx.scaleBy(x: 1, y: -1)
        ctx.translateBy(x: -crop.minX, y: -crop.minY)
        draw(image: image, state: state, scale: scale, unit: 1, in: ctx, cache: nil)
        return ctx.makeImage()
    }

    static func encode(_ image: CGImage, format: ExportFormat, scale: CGFloat) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, format.utType.identifier as CFString, 1, nil) else {
            return nil
        }
        // Tag Retina captures as 144 dpi so they open at their on-screen size.
        var props: [CFString: Any] = [
            kCGImagePropertyDPIWidth: 72 * scale,
            kCGImagePropertyDPIHeight: 72 * scale,
        ]
        if format.isLossy { props[kCGImageDestinationLossyCompressionQuality] = 0.9 }
        if format == .tiff { props[kCGImagePropertyTIFFDictionary] = [kCGImagePropertyTIFFCompression: 5] } // LZW
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }
}
