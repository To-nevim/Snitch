import AppKit

/// Developer checks that run without Screen Recording permission:
/// `Snitch --render-test out.png` and `Snitch --ui-snapshot out.png`.
enum DebugHarness {
    static func argument(after flag: String) -> String? {
        let args = CommandLine.arguments
        guard let index = args.firstIndex(of: flag), index + 1 < args.count else { return nil }
        return args[index + 1]
    }

    /// A fake 1200×760-point Retina "screenshot".
    static func sampleImage() -> CGImage {
        let width = 2400, height = 1520
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        let colors = [CGColor(srgbRed: 0.16, green: 0.2, blue: 0.32, alpha: 1), CGColor(srgbRed: 0.42, green: 0.5, blue: 0.62, alpha: 1)]
        let gradient = CGGradient(colorsSpace: nil, colors: colors as CFArray, locations: [0, 1])!
        ctx.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: width, y: height), options: [])

        ctx.setFillColor(CGColor(gray: 1, alpha: 0.92))
        ctx.addPath(CGPath(roundedRect: CGRect(x: 240, y: 260, width: 1920, height: 1000), cornerWidth: 36, cornerHeight: 36, transform: nil))
        ctx.fillPath()

        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        let lines = ["Quarterly numbers", "Account: 4929 1234 5678 9012", "Total due: $1,284.50", "Status: overdue"]
        for (index, line) in lines.enumerated() {
            let font = NSFont.systemFont(ofSize: index == 0 ? 76 : 52, weight: index == 0 ? .bold : .regular)
            (line as NSString).draw(at: CGPoint(x: 340, y: 1060 - CGFloat(index) * 150),
                                    withAttributes: [.font: font, .foregroundColor: NSColor(white: 0.12, alpha: 1)])
        }
        NSGraphicsContext.current = nil
        return ctx.makeImage()!
    }

    /// One of every annotation kind, placed over `sampleImage`.
    static func sampleState() -> DocState {
        let pink = RGBA.palette[0], blue = RGBA.palette[5], yellow = RGBA.palette[3], green = RGBA.palette[4]
        var pen: [CGPoint] = []
        for i in 0...60 {
            let t = CGFloat(i) / 60
            pen.append(CGPoint(x: 340 + t * 620, y: 1040 + sin(t * .pi * 5) * 22))
        }
        return DocState(annotations: [
            Annotation(kind: .pixelate, points: [CGPoint(x: 540, y: 540), CGPoint(x: 1080, y: 622)], color: pink, lineWidth: 5),
            Annotation(kind: .arrow, points: [CGPoint(x: 1800, y: 420), CGPoint(x: 1080, y: 790)], color: pink, lineWidth: 5),
            Annotation(kind: .rect, points: [CGPoint(x: 310, y: 685), CGPoint(x: 830, y: 775)], color: blue, lineWidth: 5),
            Annotation(kind: .ellipse, points: [CGPoint(x: 300, y: 830), CGPoint(x: 720, y: 930)], color: green, lineWidth: 3),
            Annotation(kind: .pen, points: pen, color: yellow, lineWidth: 8),
            Annotation(kind: .text, points: [CGPoint(x: 1500, y: 300)], text: "Check this!", color: pink, lineWidth: 8),
            Annotation(kind: .arrow, points: [CGPoint(x: 1500, y: 1150), CGPoint(x: 1960, y: 1150)], color: blue, lineWidth: 3),
        ])
    }

    static func renderTest(to path: String) {
        let image = sampleImage()
        var state = sampleState()
        var failures: [String] = []

        func write(_ cg: CGImage?, format: ExportFormat, suffix: String) {
            let url = URL(fileURLWithPath: path).deletingPathExtension().appendingPathExtension(suffix)
            guard let cg, let data = Renderer.encode(cg, format: format, scale: 2) else {
                failures.append("could not encode \(suffix)")
                return
            }
            try? data.write(to: url)
            print("wrote \(url.path) \(cg.width)x\(cg.height) \(data.count) bytes")
        }

        write(Renderer.renderFinal(image: image, state: state, scale: 2), format: .png, suffix: "png")
        for format in ExportFormat.allCases where format != .png {
            write(Renderer.renderFinal(image: image, state: state, scale: 2), format: format, suffix: format.ext)
        }

        state.crop = CGRect(x: 240, y: 260, width: 1100, height: 700)
        let cropped = Renderer.renderFinal(image: image, state: state, scale: 2)
        if cropped?.width != 1100 || cropped?.height != 700 { failures.append("crop size is wrong") }
        write(cropped, format: .png, suffix: "cropped.png")

        // Every annotation must be hit at a point on it and missed far away.
        for annotation in state.annotations {
            let probe: CGPoint
            switch annotation.kind {
            case .rect: probe = CGPoint(x: annotation.rect.minX, y: annotation.rect.midY)
            case .ellipse: probe = CGPoint(x: annotation.rect.midX, y: annotation.rect.minY)
            case .text: probe = CGPoint(x: annotation.points[0].x + 20, y: annotation.points[0].y + 20)
            case .pixelate: probe = CGPoint(x: annotation.rect.midX, y: annotation.rect.midY)
            default: probe = annotation.points[annotation.points.count / 2]
            }
            if !Renderer.hit(annotation, at: probe, scale: 2) { failures.append("\(annotation.kind) not hit at \(probe)") }
            if Renderer.hit(annotation, at: CGPoint(x: 2390, y: 10), scale: 2) { failures.append("\(annotation.kind) hit far away") }
        }
        // The middle of a rectangle or circle is empty space.
        for annotation in state.annotations where annotation.kind == .rect || annotation.kind == .ellipse {
            let middle = CGPoint(x: annotation.rect.midX, y: annotation.rect.midY)
            if Renderer.hit(annotation, at: middle, scale: 2) { failures.append("\(annotation.kind) hit in its middle") }
        }

        // Saved edits must survive a round trip to disk.
        let meta = CaptureMeta(name: "t", date: Date(), scale: 2, pixelWidth: 1, pixelHeight: 1, state: state)
        let decoded = (try? JSONEncoder().encode(meta)).flatMap { try? JSONDecoder().decode(CaptureMeta.self, from: $0) }
        if decoded?.state != state { failures.append("state did not survive encoding") }

        print(failures.isEmpty ? "render test: OK" : "render test FAILED: \(failures.joined(separator: "; "))")
        exit(failures.isEmpty ? 0 : 1)
    }

    /// Draws the idle crosshair and the moving and settled selection over the sample image.
    @MainActor
    static func overlayTest(to path: String) {
        let size = CGSize(width: 1200, height: 760)
        let background = sampleImage()
        let controller = SelectionController(timerSeconds: 0) { _, _ in }
        let anchor = CGPoint(x: 300, y: 560)
        let corner = CGPoint(x: 820, y: 240)
        let states: [(String, CGPoint?, CGPoint?, Float)] = [
            ("idle", nil, nil, 0), ("cutting", anchor, corner, 1),
            ("cooling", anchor, corner, 0.3), ("drag", anchor, corner, 0),
            ("reversed", corner, anchor, 1)
        ]
        for (suffix, start, current, opacity) in states {
            let view = SelectionView(frame: CGRect(origin: .zero, size: size), controller: controller)
            view.hintBaseline = 60
            let ctx = CGContext(data: nil, width: Int(size.width) * 2, height: Int(size.height) * 2, bitsPerComponent: 8,
                                bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.draw(background, in: CGRect(x: 0, y: 0, width: size.width * 2, height: size.height * 2))
            ctx.scaleBy(x: 2, y: 2)
            view.debugRender(start: start, current: current, pointer: current ?? CGPoint(x: 640, y: 420),
                             washOpacity: opacity, into: ctx)
            let url = URL(fileURLWithPath: path).deletingPathExtension().appendingPathExtension("\(suffix).png")
            if let image = ctx.makeImage(), let data = Renderer.encode(image, format: .png, scale: 2) {
                try? data.write(to: url)
                print("wrote \(url.path)")
            }
        }
        exit(0)
    }

    /// Pictures one of Snitch's own windows, which needs no permission.
    /// The call is hidden from Swift in current SDKs, hence the lookup by name.
    @MainActor
    static func snapshot(window: NSWindow, to path: String) {
        typealias CreateImage = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else {
            print("snapshot failed: capture call not found")
            return
        }
        let createImage = unsafeBitCast(symbol, to: CreateImage.self)
        let onlyThisWindow: UInt32 = 1 << 3, ignoreFraming: UInt32 = 1 << 0, bestResolution: UInt32 = 1 << 3
        guard let image = createImage(.null, onlyThisWindow, UInt32(window.windowNumber), ignoreFraming | bestResolution)?
            .takeRetainedValue(), let data = Renderer.encode(image, format: .png, scale: 2) else {
            print("snapshot failed: no image")
            return
        }
        try? data.write(to: URL(fileURLWithPath: path))
        print("wrote \(path) \(image.width)x\(image.height)")
    }
}
