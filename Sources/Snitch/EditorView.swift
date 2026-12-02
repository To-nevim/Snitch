import SwiftUI

/// What the editor chrome can ask the app to do.
struct EditorActions {
    var newCapture: () -> Void = {}
    var timedCapture: (Int) -> Void = { _ in }
    var openSettings: () -> Void = {}
}

struct EditorView: View {
    @ObservedObject var model: EditorModel
    @ObservedObject var store: CaptureStore
    let actions: EditorActions
    @ObservedObject private var theme = Theme.shared
    @FocusState private var nameFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            topBar
            HStack(spacing: 0) {
                ToolPalette(model: model)
                    .padding(.leading, 14)
                VStack(spacing: 0) {
                    cropBar
                    CanvasRepresentable(model: model)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .clipped()
                }
            }
            if model.showHistory && store.items.count > 1 {
                HistoryStrip(model: model, store: store)
            }
            bottomBar
        }
        .background(Color(nsColor: Chrome.background))
        .ignoresSafeArea()
        .preferredColorScheme(.dark)
    }

    // MARK: Top

    private var topBar: some View {
        HStack(spacing: 8) {
            Spacer().frame(width: 72) // traffic lights

            HStack(spacing: 2) {
                IconButton(symbol: "arrow.uturn.backward", help: "Undo (⌘Z)") { model.undo() }
                    .disabled(!model.canUndo)
                IconButton(symbol: "arrow.uturn.forward", help: "Redo (⇧⌘Z)") { model.redo() }
                    .disabled(!model.canRedo)
            }
            .padding(3)
            .tray()

            Spacer()

            HStack(spacing: 2) {
                IconButton(symbol: "square.stack", help: "Show or hide recent captures", active: model.showHistory) {
                    withAnimation(.snappy(duration: 0.2)) { model.showHistory.toggle() }
                }
                IconButton(symbol: "trash", help: "Delete this capture") {
                    if let id = model.meta?.id { model.delete(id) }
                }
                IconButton(symbol: "gearshape", help: "Settings") { actions.openSettings() }
                TimerButton(start: actions.timedCapture)
            }
            .padding(3)
            .tray()

            Button(action: actions.newCapture) {
                Label("New", systemImage: "viewfinder")
            }
            .buttonStyle(BlockStyle(prominent: true))
            .help("Capture a new area (⌘N)")
        }
        .padding(.horizontal, 14)
        .frame(height: 64)
    }

    @ViewBuilder
    private var cropBar: some View {
        if model.tool == .crop {
            HStack(spacing: 6) {
                Text("Drag an edge or corner to trim")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                if model.state.crop != nil {
                    Button("Reset") { model.resetCrop() }
                        .buttonStyle(BlockStyle(height: Chrome.compactHeight, fontSize: 13))
                }
                Button("Cancel") { model.cancelCrop() }
                    .buttonStyle(BlockStyle(height: Chrome.compactHeight, fontSize: 13))
                Button("Apply") { model.applyCrop() }
                    .buttonStyle(BlockStyle(prominent: true, height: Chrome.compactHeight, fontSize: 13))
                    .disabled(model.pendingCrop == nil)
            }
            .padding(5)
            .tray()
            .padding(.top, 4)
        }
    }

    // MARK: Bottom

    private var bottomBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 7) {
                Image(systemName: "pencil")
                    .font(.system(size: 14, weight: .heavy))
                    .foregroundStyle(nameFocused ? AnyShapeStyle(Chrome.brandInk) : AnyShapeStyle(.secondary))
                TextField("Name", text: $model.name)
                    .textFieldStyle(.plain)
                    .font(.system(size: 14, weight: .semibold))
                    .focused($nameFocused)
                    .frame(minWidth: 90, idealWidth: 230, maxWidth: 260)
                    .onSubmit { model.canvas?.window?.makeFirstResponder(model.canvas) }
            }
            .padding(.horizontal, 13)
            .frame(height: Chrome.blockHeight)
            .tray(outline: nameFocused ? Chrome.brand : nil)
            .animation(.easeOut(duration: 0.15), value: nameFocused)
            .help("Rename this capture")

            GlideSwitch(items: ExportFormat.allCases, selection: model.format,
                        help: { "Drag, copy and save as \($0.label)" },
                        select: { model.format = $0 }) { format, chosen, _ in
                Text(format.rawValue.uppercased())
                    .font(.system(size: 13, weight: .heavy))
                    .tracking(0.3)
                    .foregroundStyle(chosen ? Chrome.onBrand : Color.primary.opacity(0.6))
                    .frame(width: 52, height: Chrome.keySize.height)
            }
            .padding(3)
            .tray()

            Text(verbatim: "\(Int(model.outputSize.width)) × \(Int(model.outputSize.height))")
                .font(.system(size: 12, weight: .semibold).monospacedDigit())
                .foregroundStyle(.tertiary)
                .lineLimit(1)
                .layoutPriority(-1)

            Spacer(minLength: 4)

            DragTile(model: model, store: store)

            HStack(spacing: 2) {
                CopyButton(model: model)
                IconButton(symbol: "square.and.arrow.down", help: "Save as… (⌘S)") { model.save() }
            }
            .padding(3)
            .tray()
        }
        .padding(.horizontal, 14)
        .frame(height: 72)
    }
}

/// Small symbol-only key used throughout the chrome. The symbol hops when clicked.
struct IconButton: View {
    let symbol: String
    let help: String
    var active = false
    let action: () -> Void
    @ObservedObject private var theme = Theme.shared
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var taps = 0
    @State private var hovering = false

    var body: some View {
        Button {
            taps += 1
            action()
        } label: {
            Image(systemName: symbol)
                .font(.system(size: Chrome.keyIcon, weight: .bold))
                .symbolEffect(.bounce, value: taps)
                .symbolEffect(.wiggle, isActive: hovering && isEnabled && !reduceMotion)
                .foregroundStyle(active ? Chrome.brandInk : Color.primary.opacity(isEnabled ? 0.9 : 0.28))
                .frame(width: Chrome.keySize.width, height: Chrome.keySize.height)
                .contentShape(Rectangle())
        }
        .buttonStyle(KeyStyle(active: active))
        .onHover { hovering = $0 }
        .help(help)
    }
}

/// Copies the picture and turns into a tick for a moment to say so.
private struct CopyButton: View {
    let model: EditorModel
    @State private var copied = false
    @State private var revert: Task<Void, Never>?

    var body: some View {
        Button {
            guard model.copyToClipboard() else {
                NSSound.beep()
                return
            }
            copied = true
            revert?.cancel()
            revert = Task {
                try? await Task.sleep(for: .seconds(1.2))
                if !Task.isCancelled { copied = false }
            }
        } label: {
            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                .font(.system(size: Chrome.keyIcon, weight: .bold))
                .contentTransition(.symbolEffect(.replace))
                .foregroundStyle(copied ? Chrome.confirm : Color.primary.opacity(0.9))
                .frame(width: Chrome.keySize.width, height: Chrome.keySize.height)
                .contentShape(Rectangle())
        }
        .buttonStyle(KeyStyle())
        .help("Copy image (⌘C)")
    }
}

/// Opens a small panel of delays for a timed capture.
private struct TimerButton: View {
    let start: (Int) -> Void
    @State private var open = false

    var body: some View {
        IconButton(symbol: "timer", help: "Timed capture", active: open) { open.toggle() }
            .popover(isPresented: $open, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("CAPTURE IN")
                        .font(.system(size: 11, weight: .heavy))
                        .tracking(0.9)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 6) {
                        ForEach(Prefs.timerChoices, id: \.self) { seconds in
                            Button {
                                open = false
                                start(seconds)
                            } label: {
                                Text(verbatim: "\(seconds) s").monospacedDigit()
                            }
                            .buttonStyle(BlockStyle(height: 36, fontSize: 14))
                        }
                    }
                }
                .padding(12)
            }
    }
}

struct ToolPalette: View {
    @ObservedObject var model: EditorModel

    var body: some View {
        VStack(spacing: 0) {
            GlideSwitch(items: Tool.allCases, selection: model.tool, axis: .vertical, spacing: 3,
                        help: { "\($0.label) (\($0.key.uppercased()))" },
                        select: { model.tool = $0 }) { tool, chosen, arrivals in
                Image(systemName: tool.symbol)
                    .font(.system(size: 18, weight: .bold))
                    .symbolEffect(.bounce, value: arrivals)
                    .foregroundStyle(chosen ? Chrome.onBrand : Color.primary.opacity(0.75))
                    .frame(width: 46, height: 40)
            }

            divider

            LazyVGrid(columns: [GridItem(.fixed(18), spacing: 8), GridItem(.fixed(18))], spacing: 8) {
                ForEach(RGBA.palette, id: \.self) { swatch in
                    let chosen = model.color == swatch
                    Button { model.color = swatch } label: {
                        Chrome.shape(5.5)
                            .fill(Color(nsColor: swatch.nsColor))
                            .frame(width: 18, height: 18)
                            .overlay(Chrome.shape(5.5).strokeBorder(Color.white.opacity(0.35), lineWidth: 0.5))
                            .overlay(Chrome.shape(8).strokeBorder(Color.white, lineWidth: 1.5).padding(-3)
                                .opacity(chosen ? 1 : 0)
                                .scaleEffect(chosen ? 1 : 0.7))
                            .animation(Chrome.pressUp, value: chosen)
                            .contentShape(Rectangle().inset(by: -3))
                    }
                    .buttonStyle(PressStyle(scale: 0.72, hoverScale: 1.3, radius: 5.5))
                }
            }
            .padding(.vertical, 3)

            divider

            GlideSwitch(items: Array(Prefs.lineWidths.indices), selection: widthIndex, axis: .vertical, spacing: 1, neutral: true, radius: 6,
                        help: { ["Thin", "Medium", "Thick"][min($0, 2)] },
                        select: { model.lineWidth = CGFloat(Prefs.lineWidths[$0]) }) { index, chosen, _ in
                Chrome.shape(1.5)
                    .fill(Color.primary.opacity(chosen ? 1 : 0.45))
                    .frame(width: 24, height: CGFloat(2 + index * 2))
                    .frame(width: 46, height: 22)
            }
        }
        .padding(8)
        .frame(width: 62)
        .tray(radius: 17)
        .fixedSize()
    }

    private var widthIndex: Int? {
        Prefs.lineWidths.firstIndex { abs(Double(model.lineWidth) - $0) < 0.01 }
    }

    private var divider: some View {
        Rectangle().fill(Color.white.opacity(0.1)).frame(width: 32, height: 1).padding(.vertical, 9)
    }
}

struct HistoryStrip: View {
    @ObservedObject var model: EditorModel
    @ObservedObject var store: CaptureStore
    @ObservedObject private var theme = Theme.shared

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(store.items) { item in
                    let selected = item.id == model.meta?.id
                    Button { model.open(item) } label: {
                        thumbnail(item)
                            .frame(width: 76, height: 48)
                            .clipShape(Chrome.shape(8))
                            .overlay(Chrome.shape(8)
                                .strokeBorder(selected ? Chrome.brand : Color.white.opacity(0.14), lineWidth: selected ? 2 : 1))
                            .shadow(color: Chrome.brand.opacity(selected ? 0.45 : 0), radius: 7, y: 2)
                            .opacity(selected ? 1 : 0.7)
                            .animation(.easeOut(duration: 0.18), value: selected)
                    }
                    .buttonStyle(PressStyle(scale: 0.92, hoverScale: 1.1, radius: 8))
                    .help(item.name)
                    .contextMenu {
                        Button("Delete", role: .destructive) { model.delete(item.id) }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
        .frame(height: 64)
    }

    @ViewBuilder
    private func thumbnail(_ item: CaptureMeta) -> some View {
        if let image = store.thumbnail(for: item.id) {
            Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
        } else {
            Color.white.opacity(0.08)
        }
    }
}

/// The handle you drag into another app to attach the finished picture.
/// It lifts under the pointer and sinks while held.
struct DragTile: View {
    @ObservedObject var model: EditorModel
    @ObservedObject var store: CaptureStore
    @ObservedObject private var theme = Theme.shared
    @State private var hovering = false
    @State private var held = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shape = Chrome.shape(Chrome.trayRadius)

        HStack(spacing: 9) {
            Group {
                if let id = model.meta?.id, let image = store.thumbnail(for: id) {
                    Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
                } else {
                    Color.white.opacity(0.1)
                }
            }
            .frame(width: 44, height: 32)
            .clipShape(Chrome.shape(6))
            .overlay(Chrome.shape(6).strokeBorder(Color.white.opacity(0.25), lineWidth: 0.5))

            VStack(alignment: .leading, spacing: 0) {
                Text("Drag me")
                    .font(.system(size: 14, weight: .heavy))
                    .tracking(-0.2)
                Text(model.fileName)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 130, alignment: .leading)
            }
            Image(systemName: "hand.draw.fill")
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(hovering ? Chrome.brandInk : Color.primary.opacity(0.55))
                .symbolEffect(.wiggle, isActive: hovering && !reduceMotion)
        }
        .padding(.leading, 8)
        .padding(.trailing, 14)
        .frame(height: 48)
        .background {
            shape.fill(Chrome.surface)
                .overlay(shape.fill(LinearGradient(colors: [Chrome.brand.opacity(hovering ? 0.42 : 0.3), Chrome.brand.opacity(0.12)],
                                                   startPoint: .top, endPoint: .bottom)))
                .shadow(color: Chrome.brand.opacity(hovering ? 0.7 : 0.35), radius: hovering ? 16 : 9, y: 3)
        }
        .overlay(shape.strokeBorder(Chrome.brandInk.opacity(hovering ? 0.95 : 0.6), lineWidth: 1))
        .scaleEffect(reduceMotion ? 1 : held ? 0.94 : 1)
        .animation(held ? Chrome.pressDown : Chrome.pressUp, value: held)
        .animation(Chrome.pressUp, value: hovering)
        .overlay(DragSourceRepresentable(model: model, hovering: $hovering, held: $held))
        .tvHover(scale: 1.08, tilt: 9, radius: Chrome.trayRadius, glow: Chrome.brand, forced: hovering)
        .help("Drag into any app or folder to drop it there as \(model.format.label)")
    }
}

struct CanvasRepresentable: NSViewRepresentable {
    let model: EditorModel

    func makeNSView(context: Context) -> CanvasView {
        let view = CanvasView(model: model)
        model.canvas = view
        return view
    }

    func updateNSView(_ nsView: CanvasView, context: Context) {}
}

struct DragSourceRepresentable: NSViewRepresentable {
    let model: EditorModel
    @Binding var hovering: Bool
    @Binding var held: Bool

    func makeNSView(context: Context) -> DragSourceView {
        let view = DragSourceView(model: model)
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ nsView: DragSourceView, context: Context) {
        nsView.onHover = { hovering = $0 }
        nsView.onHold = { held = $0 }
    }
}

/// Invisible AppKit view that starts a real file drag.
final class DragSourceView: NSView, NSDraggingSource {
    private let model: EditorModel
    private var pressEvent: NSEvent?
    /// Tell the SwiftUI tile underneath what the pointer is doing, since this view takes its events.
    var onHover: (Bool) -> Void = { _ in }
    var onHold: (Bool) -> Void = { _ in }

    init(model: EditorModel) {
        self.model = model
        super.init(frame: .zero)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }

    override func mouseEntered(with event: NSEvent) {
        onHover(true)
        model.prepareExport()
    }

    override func mouseExited(with event: NSEvent) { onHover(false) }

    override func mouseDown(with event: NSEvent) {
        pressEvent = event
        onHold(true)
        model.prepareExport()
    }

    override func mouseUp(with event: NSEvent) {
        pressEvent = nil
        onHold(false)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let press = pressEvent else { return }
        let from = press.locationInWindow, to = event.locationInWindow
        guard hypot(to.x - from.x, to.y - from.y) > 3 else { return }
        pressEvent = nil

        guard let url = model.exportToTempFile() else {
            NSSound.beep()
            onHold(false)
            return
        }
        let item = NSDraggingItem(pasteboardWriter: url as NSURL)
        let preview = dragPreview()
        let at = convert(to, from: nil)
        item.setDraggingFrame(CGRect(x: at.x - preview.size.width / 2, y: at.y - preview.size.height / 2,
                                     width: preview.size.width, height: preview.size.height), contents: preview)
        beginDraggingSession(with: [item], event: press, source: self)
    }

    private func dragPreview() -> NSImage {
        guard let id = model.meta?.id, let thumbnail = model.store.thumbnail(for: id),
              thumbnail.size.width > 0, thumbnail.size.height > 0 else {
            return NSImage(systemSymbolName: "photo", accessibilityDescription: nil) ?? NSImage()
        }
        let factor = min(140 / thumbnail.size.width, 100 / thumbnail.size.height, 1)
        let size = CGSize(width: thumbnail.size.width * factor, height: thumbnail.size.height * factor)
        return NSImage(size: size, flipped: false) { rect in
            thumbnail.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 0.9)
            return true
        }
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }

    // A drag swallows the mouse-up, so let go of the tile here instead.
    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        onHold(false)
        if let window, !bounds.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil)) { onHover(false) }
    }
}
