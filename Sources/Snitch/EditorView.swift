import SwiftUI

/// What the editor chrome can ask the app to do.
struct EditorActions {
    var newCapture: () -> Void = {}
    var timedCapture: (Int) -> Void = { _ in }
    var openSettings: () -> Void = {}
}

private let brand = Color(nsColor: RGBA.brand.nsColor)

struct EditorView: View {
    @ObservedObject var model: EditorModel
    @ObservedObject var store: CaptureStore
    let actions: EditorActions

    var body: some View {
        VStack(spacing: 0) {
            topBar
            HStack(spacing: 0) {
                ToolPalette(model: model)
                    .padding(.leading, 14)
                CanvasRepresentable(model: model)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .overlay(alignment: .top) { cropBar }
            }
            if model.showHistory && store.items.count > 1 {
                HistoryStrip(model: model, store: store)
            }
            bottomBar
        }
        .background(Color(nsColor: NSColor(white: 0.105, alpha: 1)))
        .ignoresSafeArea()
        .preferredColorScheme(.dark)
    }

    // MARK: Top

    private var topBar: some View {
        HStack(spacing: 10) {
            Spacer().frame(width: 72) // traffic lights

            HStack(spacing: 2) {
                IconButton(symbol: "arrow.uturn.backward", help: "Undo (⌘Z)") { model.undo() }
                    .disabled(!model.canUndo)
                IconButton(symbol: "arrow.uturn.forward", help: "Redo (⇧⌘Z)") { model.redo() }
                    .disabled(!model.canRedo)
            }
            .padding(.horizontal, 4)
            .glassEffect(.regular, in: .capsule)

            Spacer()

            HStack(spacing: 2) {
                IconButton(symbol: "square.stack", help: "Show or hide recent captures", active: model.showHistory) {
                    withAnimation(.snappy(duration: 0.2)) { model.showHistory.toggle() }
                }
                IconButton(symbol: "trash", help: "Delete this capture") {
                    if let id = model.meta?.id { model.delete(id) }
                }
                IconButton(symbol: "gearshape", help: "Settings") { actions.openSettings() }
            }
            .padding(.horizontal, 4)
            .glassEffect(.regular, in: .capsule)

            HStack(spacing: 2) {
                Menu {
                    ForEach(Prefs.timerChoices, id: \.self) { seconds in
                        Button("In \(seconds) seconds") { actions.timedCapture(seconds) }
                    }
                } label: {
                    Image(systemName: "timer")
                        .font(.system(size: 14, weight: .medium))
                        .frame(width: 30, height: 30)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Timed capture")

                Button(action: actions.newCapture) {
                    Label("New", systemImage: "viewfinder")
                        .font(.system(size: 13, weight: .semibold))
                        .padding(.horizontal, 10)
                        .frame(height: 30)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Capture a new area")
            }
            .padding(.horizontal, 4)
            .glassEffect(.regular.tint(brand.opacity(0.55)), in: .capsule)
        }
        .padding(.horizontal, 14)
        .frame(height: 52)
    }

    @ViewBuilder
    private var cropBar: some View {
        if model.tool == .crop {
            HStack(spacing: 8) {
                Text(model.pendingCrop == nil ? "Drag to choose the area to keep" : "Adjust, then apply")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                if model.state.crop != nil {
                    Button("Reset") { model.resetCrop() }
                }
                Button("Cancel") { model.cancelCrop() }
                Button("Apply") { model.applyCrop() }
                    .buttonStyle(.borderedProminent)
                    .tint(brand)
                    .disabled(model.pendingCrop == nil)
            }
            .controlSize(.small)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .glassEffect(.regular, in: .capsule)
            .padding(.top, 4)
        }
    }

    // MARK: Bottom

    private var bottomBar: some View {
        HStack(spacing: 12) {
            HStack(spacing: 6) {
                Image(systemName: "pencil")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                TextField("Name", text: $model.name)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .frame(minWidth: 120, idealWidth: 230, maxWidth: 260)
                    .onSubmit { model.canvas?.window?.makeFirstResponder(model.canvas) }
                Divider().frame(height: 16)
                Picker("Format", selection: $model.format) {
                    ForEach(ExportFormat.allCases) { format in
                        Text(format.label).tag(format)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .buttonStyle(.borderless)
                .fixedSize()
                .help("File format used when you drag, copy or save")
            }
            .padding(.leading, 12)
            .padding(.trailing, 6)
            .frame(height: 36)
            .glassEffect(.regular, in: .capsule)
            .help("Rename this capture")

            Text(verbatim: "\(Int(model.outputSize.width)) × \(Int(model.outputSize.height))")
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(.tertiary)

            Spacer(minLength: 8)

            DragPill(model: model, store: store)

            HStack(spacing: 2) {
                IconButton(symbol: "doc.on.doc", help: "Copy image (⌘C)") { model.copyToClipboard() }
                IconButton(symbol: "square.and.arrow.down", help: "Save as… (⌘S)") { model.save() }
            }
            .padding(.horizontal, 4)
            .glassEffect(.regular, in: .capsule)
        }
        .padding(.horizontal, 14)
        .frame(height: 60)
    }
}

/// Small symbol-only button used throughout the chrome.
struct IconButton: View {
    let symbol: String
    let help: String
    var active = false
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(active ? brand : Color.primary.opacity(isEnabled ? 0.9 : 0.3))
                .frame(width: 32, height: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

struct ToolPalette: View {
    @ObservedObject var model: EditorModel

    var body: some View {
        VStack(spacing: 3) {
            ForEach(Tool.allCases) { tool in
                let selected = model.tool == tool
                Button { model.tool = tool } label: {
                    Image(systemName: tool.symbol)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(selected ? Color.white : Color.primary.opacity(0.8))
                        .frame(width: 36, height: 32)
                        .background(selected ? brand : Color.clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("\(tool.label) (\(tool.key.uppercased()))")
            }

            Divider().frame(width: 26).padding(.vertical, 5)

            LazyVGrid(columns: [GridItem(.fixed(15), spacing: 6), GridItem(.fixed(15))], spacing: 6) {
                ForEach(RGBA.palette, id: \.self) { swatch in
                    Button { model.color = swatch } label: {
                        Circle()
                            .fill(Color(nsColor: swatch.nsColor))
                            .frame(width: 15, height: 15)
                            .overlay(Circle().strokeBorder(Color.white.opacity(0.35), lineWidth: 0.5))
                            .overlay(Circle().strokeBorder(Color.white, lineWidth: 1.5).padding(-3)
                                .opacity(model.color == swatch ? 1 : 0))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 3)

            Divider().frame(width: 26).padding(.vertical, 5)

            HStack(spacing: 2) {
                ForEach(Array(Prefs.lineWidths.enumerated()), id: \.offset) { index, width in
                    let selected = abs(Double(model.lineWidth) - width) < 0.01
                    Button { model.lineWidth = CGFloat(width) } label: {
                        Circle()
                            .fill(selected ? Color(nsColor: model.color.nsColor) : Color.primary.opacity(0.45))
                            .frame(width: CGFloat(4 + index * 3), height: CGFloat(4 + index * 3))
                            .frame(width: 13, height: 22)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(["Thin", "Medium", "Thick"][index])
                }
            }
        }
        .padding(7)
        .frame(width: 52)
        .glassEffect(.regular, in: .rect(cornerRadius: 18))
        .fixedSize()
    }
}

struct HistoryStrip: View {
    @ObservedObject var model: EditorModel
    @ObservedObject var store: CaptureStore

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(store.items) { item in
                    let selected = item.id == model.meta?.id
                    Button { model.open(item) } label: {
                        thumbnail(item)
                            .frame(width: 76, height: 48)
                            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(selected ? brand : Color.white.opacity(0.14), lineWidth: selected ? 2 : 1))
                            .opacity(selected ? 1 : 0.7)
                    }
                    .buttonStyle(.plain)
                    .help(item.name)
                    .contextMenu {
                        Button("Delete", role: .destructive) { model.delete(item.id) }
                    }
                }
            }
            .padding(.horizontal, 16)
        }
        .frame(height: 60)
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
struct DragPill: View {
    @ObservedObject var model: EditorModel
    @ObservedObject var store: CaptureStore

    var body: some View {
        HStack(spacing: 9) {
            Group {
                if let id = model.meta?.id, let image = store.thumbnail(for: id) {
                    Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
                } else {
                    Color.white.opacity(0.1)
                }
            }
            .frame(width: 34, height: 24)
            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))

            VStack(alignment: .leading, spacing: 0) {
                Text("Drag me")
                    .font(.system(size: 12, weight: .semibold))
                Text(model.fileName)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 150, alignment: .leading)
            }
            Image(systemName: "hand.draw")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
        }
        .padding(.leading, 8)
        .padding(.trailing, 12)
        .frame(height: 40)
        .glassEffect(.regular.tint(brand.opacity(0.35)).interactive(), in: .capsule)
        .overlay(DragSourceRepresentable(model: model))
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

    func makeNSView(context: Context) -> DragSourceView { DragSourceView(model: model) }
    func updateNSView(_ nsView: DragSourceView, context: Context) {}
}

/// Invisible AppKit view that starts a real file drag.
final class DragSourceView: NSView, NSDraggingSource {
    private let model: EditorModel
    private var pressEvent: NSEvent?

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

    override func mouseEntered(with event: NSEvent) { model.prepareExport() }

    override func mouseDown(with event: NSEvent) {
        pressEvent = event
        model.prepareExport()
    }

    override func mouseUp(with event: NSEvent) { pressEvent = nil }

    override func mouseDragged(with event: NSEvent) {
        guard let press = pressEvent else { return }
        let from = press.locationInWindow, to = event.locationInWindow
        guard hypot(to.x - from.x, to.y - from.y) > 3 else { return }
        pressEvent = nil

        guard let url = model.exportToTempFile() else {
            NSSound.beep()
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
}
