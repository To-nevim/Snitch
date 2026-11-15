import SwiftUI

/// The colours the user can choose in Settings. Views that use them observe
/// this, so a change repaints the chrome without rebuilding the canvas.
@MainActor
final class Theme: ObservableObject {
    static let shared = Theme()
    private let defaults = UserDefaults.standard

    @Published var accent: RGBA { didSet { defaults.set(Int(accent.hex), forKey: "accentColor") } }
    @Published var saber: RGBA { didSet { defaults.set(Int(saber.hex), forKey: "saberColor") } }
    @Published var timedSaber: RGBA { didSet { defaults.set(Int(timedSaber.hex), forKey: "timedSaberColor") } }

    private init() {
        let defaults = UserDefaults.standard
        func load(_ key: String, _ fallback: RGBA) -> RGBA {
            defaults.object(forKey: key) == nil ? fallback : RGBA(hex: UInt32(truncatingIfNeeded: defaults.integer(forKey: key)))
        }
        accent = load("accentColor", .brand)
        saber = load("saberColor", .saber)
        timedSaber = load("timedSaberColor", .timedSaber)
    }

    func reset() {
        accent = .brand
        saber = .saber
        timedSaber = .timedSaber
    }
}

/// Look and motion shared by Snitch's controls: dark trays, squared-off keys
/// with small corner radii, heavy type and a springy answer to every press.
enum Chrome {
    @MainActor static var brand: Color { Color(nsColor: Theme.shared.accent.nsColor) }
    /// Lighter accent for glyphs and text that sit on a dark tray, where the full colour reads too dim.
    @MainActor static var brandInk: Color { Color(nsColor: Theme.shared.accent.lightened(0.45).nsColor) }
    /// Text on a solid accent fill: white, or near-black when the accent is light.
    @MainActor static var onBrand: Color { Theme.shared.accent.luminance > 0.62 ? Color(white: 0.08) : .white }
    static let confirm = Color(red: 0.19, green: 0.82, blue: 0.35)
    static let background = NSColor(white: 0.065, alpha: 1)
    static let surface = Color(white: 0.135)

    static let keyRadius: CGFloat = 10
    static let trayRadius: CGFloat = 14

    /// Icon key in the bars, and the symbol inside it.
    static let keySize = CGSize(width: 40, height: 36)
    static let keyIcon: CGFloat = 17
    /// Text blocks: the main ones in the bars, and the compact ones inside panels.
    static let blockHeight: CGFloat = 42
    static let compactHeight: CGFloat = 32

    /// Going down is quick so even a fast click shows; coming back overshoots a little.
    static let pressDown = Animation.easeOut(duration: 0.07)
    static let pressUp = Animation.spring(response: 0.3, dampingFraction: 0.5)
    static let glide = Animation.spring(response: 0.4, dampingFraction: 0.68)

    static func shape(_ radius: CGFloat = keyRadius) -> RoundedRectangle {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
    }

    /// Hairline that is brighter along the top edge, like a lit bevel.
    static let bevel = LinearGradient(colors: [Color.white.opacity(0.17), Color.white.opacity(0.04)],
                                      startPoint: .top, endPoint: .bottom)
}

extension View {
    /// Apple TV-style focus: under the pointer the view grows, rises on a
    /// shadow, tilts towards the pointer and catches a moving highlight.
    func tvHover(scale: CGFloat = 1.14, tilt: Double = 12, radius: CGFloat = Chrome.keyRadius,
                 glow: Color = .black, enabled: Bool = true, forced: Bool = false) -> some View {
        modifier(TVHover(scale: scale, tilt: tilt, radius: radius, glow: glow, enabled: enabled, forced: forced))
    }

    /// Raised dark panel that groups a few controls.
    func tray(radius: CGFloat = Chrome.trayRadius, outline: Color? = nil) -> some View {
        background {
            Chrome.shape(radius).fill(Chrome.surface)
                .shadow(color: .black.opacity(0.4), radius: 7, y: 3)
        }
        .overlay {
            if let outline {
                Chrome.shape(radius).strokeBorder(outline, lineWidth: 1.5)
            } else {
                Chrome.shape(radius).strokeBorder(Chrome.bevel, lineWidth: 1)
            }
        }
    }
}

// MARK: - Button styles

/// Icon key: lights up under the pointer and sinks when pressed.
struct KeyStyle: ButtonStyle {
    var active = false
    var radius = Chrome.keyRadius
    var pressedScale: CGFloat = 0.84

    func makeBody(configuration: Configuration) -> some View {
        KeyBody(configuration: configuration, style: self)
    }
}

private struct KeyBody: View {
    let configuration: ButtonStyleConfiguration
    let style: KeyStyle
    @ObservedObject private var theme = Theme.shared
    @State private var hovering = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let pressed = configuration.isPressed
        configuration.label
            .background(Chrome.shape(style.radius).fill(fill(pressed: pressed)))
            .scaleEffect(pressed && !reduceMotion ? style.pressedScale : 1)
            .animation(pressed ? Chrome.pressDown : Chrome.pressUp, value: pressed)
            .animation(.easeOut(duration: 0.14), value: hovering)
            .onHover { hovering = $0 }
            .tvHover(radius: style.radius, glow: style.active ? Chrome.brand : .black, enabled: isEnabled)
    }

    private func fill(pressed: Bool) -> Color {
        if style.active { return Chrome.brand.opacity(pressed ? 0.5 : hovering ? 0.4 : 0.3) }
        guard isEnabled else { return .clear }
        if pressed { return Color.primary.opacity(0.24) }
        // Lifted keys get a solid face so they read as a tile above the tray.
        return hovering ? Color(white: 0.26) : .clear
    }
}

/// Only the press movement, for things that already have their own look.
struct PressStyle: ButtonStyle {
    var scale: CGFloat = 0.88
    var hoverScale: CGFloat = 1.2
    var radius: CGFloat = Chrome.keyRadius

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? scale : 1)
            .animation(configuration.isPressed ? Chrome.pressDown : Chrome.pressUp, value: configuration.isPressed)
            .tvHover(scale: hoverScale, radius: radius)
    }
}

/// Text button as a solid block. `prominent` is the brand-coloured main action,
/// which also throws a streak of light across itself when pressed.
struct BlockStyle: ButtonStyle {
    var prominent = false
    var height = Chrome.blockHeight
    var fontSize: CGFloat = 15

    func makeBody(configuration: Configuration) -> some View {
        BlockBody(configuration: configuration, style: self)
    }
}

private struct BlockBody: View {
    let configuration: ButtonStyleConfiguration
    let style: BlockStyle
    @ObservedObject private var theme = Theme.shared
    @State private var hovering = false
    @State private var sweeps = 0
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let pressed = configuration.isPressed
        let shape = Chrome.shape(min(12, style.height * 0.3))
        let lit = hovering && isEnabled

        configuration.label
            .font(.system(size: style.fontSize, weight: .heavy))
            .tracking(-0.2)
            .lineLimit(1)
            .foregroundStyle(style.prominent ? Chrome.onBrand : Color.primary)
            .padding(.horizontal, (style.height * 0.4).rounded())
            .frame(height: style.height)
            .background {
                if style.prominent {
                    shape.fill(Chrome.brand)
                        .overlay(shape.fill(LinearGradient(colors: [Color.white.opacity(0.24), .clear],
                                                           startPoint: .top, endPoint: .bottom)))
                        .shadow(color: Chrome.brand.opacity(lit ? 0.8 : 0.5), radius: lit ? 16 : 10, y: 3)
                } else {
                    shape.fill(Color.primary.opacity(pressed ? 0.24 : lit ? 0.18 : 0.11))
                }
            }
            .overlay {
                if style.prominent && !reduceMotion {
                    Sheen(trigger: sweeps).clipShape(shape)
                }
            }
            .overlay(shape.strokeBorder(Chrome.bevel, lineWidth: 1))
            .brightness(style.prominent && lit ? 0.05 : 0)
            .scaleEffect(pressed && !reduceMotion ? 0.94 : 1)
            .opacity(isEnabled ? 1 : 0.38)
            .contentShape(shape)
            .animation(pressed ? Chrome.pressDown : Chrome.pressUp, value: pressed)
            .animation(.easeOut(duration: 0.16), value: hovering)
            .onHover { hovering = $0 }
            .tvHover(scale: 1.08, tilt: 8, radius: min(12, style.height * 0.3),
                     glow: style.prominent ? Chrome.brand : .black, enabled: isEnabled)
            .onChange(of: pressed) { _, down in
                if down { sweeps += 1 }
            }
    }
}

/// A band of light that crosses the view once each time `trigger` changes.
struct Sheen: View {
    let trigger: Int

    var body: some View {
        GeometryReader { geo in
            LinearGradient(colors: [.clear, Color.white.opacity(0.55), .clear], startPoint: .leading, endPoint: .trailing)
                .frame(width: geo.size.width * 0.55)
                .keyframeAnimator(initialValue: CGFloat(-0.6), trigger: trigger) { band, x in
                    band.offset(x: x * geo.size.width)
                } keyframes: { _ in
                    KeyframeTrack {
                        CubicKeyframe(1.05, duration: 0.5)
                        // Park it off the leading edge again, out of sight.
                        MoveKeyframe(-0.6)
                    }
                }
        }
        .blendMode(.plusLighter)
        .allowsHitTesting(false)
    }
}

// MARK: - Segmented control

/// Row or column of options whose highlight glides to the chosen one.
struct GlideSwitch<Item: Hashable, Label: View>: View {
    let items: [Item]
    let selection: Item?
    var axis: Axis = .horizontal
    var spacing: CGFloat = 2
    /// Grey highlight instead of the accent colour.
    var neutral = false
    var radius = Chrome.keyRadius
    var help: (Item) -> String = { _ in "" }
    let select: (Item) -> Void
    /// Item, whether it is chosen, and a counter that goes up each time it becomes chosen.
    @ViewBuilder let label: (Item, Bool, Int) -> Label

    @ObservedObject private var theme = Theme.shared
    @Namespace private var space
    @State private var arrivals: [Item: Int] = [:]

    var body: some View {
        let layout = axis == .horizontal ? AnyLayout(HStackLayout(spacing: spacing)) : AnyLayout(VStackLayout(spacing: spacing))
        layout {
            ForEach(items, id: \.self) { item in
                let chosen = item == selection
                Button { select(item) } label: {
                    label(item, chosen, arrivals[item, default: 0])
                        .background {
                            if chosen { highlight.matchedGeometryEffect(id: "highlight", in: space) }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(KeyStyle(radius: radius, pressedScale: 0.9))
                .help(help(item))
            }
        }
        .animation(Chrome.glide, value: selection)
        .onChange(of: selection) { _, new in
            if let new { arrivals[new, default: 0] += 1 }
        }
    }

    @ViewBuilder
    private var highlight: some View {
        let shape = Chrome.shape(radius)
        if !neutral {
            let tint = Chrome.brand
            shape.fill(tint)
                .overlay(shape.fill(LinearGradient(colors: [Color.white.opacity(0.22), .clear], startPoint: .top, endPoint: .bottom)))
                .shadow(color: tint.opacity(0.65), radius: 9, y: 3)
        } else {
            shape.fill(Color.primary.opacity(0.17))
                .overlay(shape.strokeBorder(Chrome.bevel, lineWidth: 1))
        }
    }
}

// MARK: - Hover

struct TVHover: ViewModifier {
    var scale: CGFloat
    var tilt: Double
    var radius: CGFloat
    var glow: Color
    var enabled: Bool
    /// Lift even without SwiftUI seeing the pointer (for views covered by an AppKit view).
    var forced = false

    @State private var hovering = false
    /// Pointer position inside the view, -1…1 on each axis.
    @State private var pointer = CGPoint.zero
    @State private var size = CGSize.zero
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let lifted = (hovering || forced) && enabled
        let moving = lifted && !reduceMotion
        content
            .overlay {
                // Specular sheen that follows the pointer, like a lit glass tile.
                if lifted {
                    RadialGradient(colors: [Color.white.opacity(0.28), .clear], center: UnitPoint(
                        x: 0.5 + pointer.x * 0.5, y: 0.5 + pointer.y * 0.5), startRadius: 0,
                                   endRadius: max(size.width, size.height) * 0.75)
                        .blendMode(.plusLighter)
                        .clipShape(Chrome.shape(radius))
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
            }
            .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
            .scaleEffect(moving ? scale : 1)
            .rotation3DEffect(.degrees(moving ? Double(-pointer.y) * tilt : 0), axis: (x: 1, y: 0, z: 0), perspective: 0.6)
            .rotation3DEffect(.degrees(moving ? Double(pointer.x) * tilt : 0), axis: (x: 0, y: 1, z: 0), perspective: 0.6)
            .shadow(color: (glow == .black ? Color.black.opacity(0.55) : glow.opacity(0.7)).opacity(lifted ? 1 : 0),
                    radius: lifted ? 12 : 0, y: lifted ? 7 : 0)
            .zIndex(lifted ? 10 : 0)
            .animation(.spring(response: 0.32, dampingFraction: 0.45), value: forced)
            .onContinuousHover { phase in
                switch phase {
                case .active(let at):
                    guard size.width > 0, size.height > 0 else { return }
                    let target = CGPoint(x: (at.x / size.width * 2 - 1).clamped(), y: (at.y / size.height * 2 - 1).clamped())
                    withAnimation(.interactiveSpring(response: 0.22, dampingFraction: 0.75)) { pointer = target }
                    if !hovering {
                        // Pop out with a little wobble, the way a focused tile settles.
                        withAnimation(.spring(response: 0.32, dampingFraction: 0.45)) { hovering = true }
                    }
                case .ended:
                    withAnimation(.spring(response: 0.38, dampingFraction: 0.7)) {
                        hovering = false
                        pointer = .zero
                    }
                }
            }
    }
}

private extension CGFloat {
    func clamped() -> CGFloat { Swift.min(Swift.max(self, -1), 1) }
}
