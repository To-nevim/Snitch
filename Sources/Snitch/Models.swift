import AppKit
import UniformTypeIdentifiers

/// A colour that can be stored on disk.
struct RGBA: Codable, Equatable, Hashable {
    var r: CGFloat
    var g: CGFloat
    var b: CGFloat
    var a: CGFloat = 1

    init(hex: UInt32) {
        r = CGFloat((hex >> 16) & 0xFF) / 255
        g = CGFloat((hex >> 8) & 0xFF) / 255
        b = CGFloat(hex & 0xFF) / 255
    }

    init?(_ color: NSColor) {
        guard let c = color.usingColorSpace(.sRGB) else { return nil }
        r = c.redComponent; g = c.greenComponent; b = c.blueComponent
    }

    var hex: UInt32 {
        func byte(_ v: CGFloat) -> UInt32 { UInt32((min(max(v, 0), 1) * 255).rounded()) }
        return byte(r) << 16 | byte(g) << 8 | byte(b)
    }

    /// Blends towards white; 1 gives white.
    func lightened(_ amount: CGFloat) -> RGBA {
        var c = self
        c.r += (1 - r) * amount; c.g += (1 - g) * amount; c.b += (1 - b) * amount
        return c
    }

    /// Perceived brightness, 0…1.
    var luminance: CGFloat { 0.2126 * r + 0.7152 * g + 0.0722 * b }

    var cgColor: CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: a) }
    var nsColor: NSColor { NSColor(srgbRed: r, green: g, blue: b, alpha: a) }

    /// Accent of the app's own controls (not a drawing colour).
    static let brand = RGBA(hex: 0xB026FF)
    /// Default tints for area selection and timed selection.
    static let saber = RGBA(hex: 0x609DE5)
    static let timedSaber = RGBA(hex: 0xE8AA63)
    static let palette: [RGBA] = [
        RGBA(hex: 0xFF2D78), RGBA(hex: 0xFF3B30),
        RGBA(hex: 0xFF9500), RGBA(hex: 0xFFD60A),
        RGBA(hex: 0x30D158), RGBA(hex: 0x0A84FF),
        RGBA(hex: 0xFFFFFF), RGBA(hex: 0x1C1C1E),
    ]
}

/// One thing drawn on top of a screenshot. Coordinates are image pixels,
/// origin top-left. `lineWidth` is in screen points and is multiplied by
/// the capture's pixel scale when drawn.
struct Annotation: Codable, Equatable, Identifiable {
    enum Kind: String, Codable { case pen, arrow, rect, ellipse, text, pixelate }

    var id = UUID()
    var kind: Kind
    /// pen: the stroke. arrow: [tail, tip]. rect/ellipse/pixelate: two
    /// opposite corners. text: [top-left].
    var points: [CGPoint]
    var text: String = ""
    var color: RGBA
    var lineWidth: CGFloat

    var rect: CGRect {
        guard points.count >= 2 else { return .zero }
        let a = points[0], b = points[1]
        return CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
    }

    func offset(dx: CGFloat, dy: CGFloat) -> Annotation {
        var copy = self
        copy.points = points.map { CGPoint(x: $0.x + dx, y: $0.y + dy) }
        return copy
    }

    /// Text size in points for a given stroke size.
    static func fontPoints(lineWidth: CGFloat) -> CGFloat { 10 + lineWidth * 3.2 }
}

/// Everything the user did to a capture. Undo works by swapping whole states.
struct DocState: Codable, Equatable {
    var annotations: [Annotation] = []
    var crop: CGRect?
}

enum ExportFormat: String, CaseIterable, Codable, Identifiable {
    case png, jpg, heic, tiff

    var id: String { rawValue }
    var ext: String { rawValue }
    var label: String { "." + rawValue }
    var utType: UTType {
        switch self {
        case .png: return .png
        case .jpg: return .jpeg
        case .heic: return .heic
        case .tiff: return .tiff
        }
    }
    var isLossy: Bool { self == .jpg || self == .heic }
}

/// What is stored on disk next to each capture's PNG.
struct CaptureMeta: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var date: Date
    /// Pixels per screen point at capture time (2 on Retina displays).
    var scale: CGFloat
    var pixelWidth: Int
    var pixelHeight: Int
    var state = DocState()

    static func defaultName(for date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        return "Snitch " + f.string(from: date)
    }
}

enum Tool: String, CaseIterable, Identifiable {
    case select, arrow, pen, rect, ellipse, text, pixelate, crop

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .select: return "cursorarrow"
        case .arrow: return "arrow.up.right"
        case .pen: return "scribble.variable"
        case .rect: return "rectangle"
        case .ellipse: return "circle"
        case .text: return "textformat"
        case .pixelate: return "checkerboard.rectangle"
        case .crop: return "crop"
        }
    }

    var label: String {
        switch self {
        case .select: return "Select & move"
        case .arrow: return "Arrow"
        case .pen: return "Freehand"
        case .rect: return "Rectangle"
        case .ellipse: return "Circle"
        case .text: return "Text"
        case .pixelate: return "Pixelate"
        case .crop: return "Crop"
        }
    }

    /// Single-key shortcut while the canvas has focus.
    var key: String {
        switch self {
        case .select: return "v"
        case .arrow: return "a"
        case .pen: return "p"
        case .rect: return "r"
        case .ellipse: return "o"
        case .text: return "t"
        case .pixelate: return "b"
        case .crop: return "c"
        }
    }
}
