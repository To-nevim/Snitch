import AppKit
import Combine

/// The capture currently open in the editor, plus tool and export state.
/// SwiftUI chrome and the AppKit canvas both observe this.
@MainActor
final class EditorModel: ObservableObject {
    let store: CaptureStore
    private let prefs = Prefs.shared
    weak var canvas: CanvasView?
    /// Called when the last capture is deleted and there is nothing to show.
    var onEmpty: (() -> Void)?

    @Published private(set) var meta: CaptureMeta?
    private(set) var image: CGImage?
    @Published private(set) var state = DocState()
    /// Bumped on every change to `state`; the canvas keys its cache on it.
    private(set) var stateVersion = 0

    @Published var tool: Tool = .arrow { didSet { toolChanged(from: oldValue) } }
    @Published var color: RGBA { didSet { styleChanged() } }
    @Published var lineWidth: CGFloat { didSet { styleChanged() } }
    @Published var selectedID: UUID?
    @Published var pendingCrop: CGRect?
    @Published var name = "" { didSet { if !isLoading, name != oldValue { persist() } } }
    @Published var format: ExportFormat { didSet { prefs.format = format } }
    @Published var showHistory = false

    private var undoStack: [DocState] = []
    private var redoStack: [DocState] = []
    private var isLoading = false
    private var preparedExport: (key: String, url: URL)?

    init(store: CaptureStore) {
        self.store = store
        color = RGBA.palette[prefs.colorIndex]
        lineWidth = CGFloat(prefs.lineWidth)
        format = prefs.format
    }

    var scale: CGFloat { meta?.scale ?? 2 }
    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    var fullRect: CGRect {
        guard let image else { return .zero }
        return CGRect(x: 0, y: 0, width: image.width, height: image.height)
    }

    /// Pixel size of what will be exported.
    var outputSize: CGSize { (state.crop ?? fullRect).integral.size }

    // MARK: Loading

    func load(meta: CaptureMeta, image: CGImage) {
        persist()
        isLoading = true
        self.image = image
        self.meta = meta
        state = meta.state
        stateVersion += 1
        name = meta.name
        undoStack.removeAll()
        redoStack.removeAll()
        selectedID = nil
        pendingCrop = nil
        if tool == .crop { tool = .select }
        isLoading = false
        canvas?.documentChanged()
    }

    func open(_ item: CaptureMeta) {
        guard item.id != meta?.id, let image = store.image(for: item.id) else { return }
        // Read the freshest copy: the list may hold newer edits than `item`.
        load(meta: store.items.first { $0.id == item.id } ?? item, image: image)
    }

    func delete(_ id: UUID) {
        let wasCurrent = id == meta?.id
        if wasCurrent { meta = nil }
        store.delete(id)
        guard wasCurrent else { return }
        if let next = store.items.first, let image = store.image(for: next.id) {
            load(meta: next, image: image)
        } else {
            image = nil
            onEmpty?()
        }
    }

    /// Drops the image from memory when the window closes.
    func unload() {
        persist()
        image = nil
        meta = nil
        canvas?.documentChanged()
    }

    func persist() {
        guard var current = meta else { return }
        current.state = state
        current.name = name
        meta = current
        store.update(current)
    }

    // MARK: Editing

    private func commit(_ newState: DocState) {
        guard newState != state else { return }
        undoStack.append(state)
        if undoStack.count > 100 { undoStack.removeFirst() }
        redoStack.removeAll()
        state = newState
        stateVersion += 1
        persist()
    }

    func add(_ annotation: Annotation) {
        var next = state
        next.annotations.append(annotation)
        commit(next)
    }

    func replace(_ annotation: Annotation) {
        guard let index = state.annotations.firstIndex(where: { $0.id == annotation.id }) else { return }
        var next = state
        next.annotations[index] = annotation
        commit(next)
    }

    func remove(_ id: UUID) {
        var next = state
        next.annotations.removeAll { $0.id == id }
        if selectedID == id { selectedID = nil }
        commit(next)
    }

    func deleteSelected() {
        if let id = selectedID { remove(id) }
    }

    func undo() {
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(state)
        restore(previous)
    }

    func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(state)
        restore(next)
    }

    private func restore(_ other: DocState) {
        state = other
        stateVersion += 1
        if let id = selectedID, !other.annotations.contains(where: { $0.id == id }) { selectedID = nil }
        if tool == .crop { pendingCrop = other.crop ?? fullRect }
        persist()
    }

    private func toolChanged(from old: Tool) {
        guard tool != old else { return }
        if tool != .select { selectedID = nil }
        pendingCrop = tool == .crop ? (state.crop ?? fullRect) : nil
    }

    /// Picking a colour or size restyles the selected annotation too.
    private func styleChanged() {
        if let index = RGBA.palette.firstIndex(of: color) { prefs.colorIndex = index }
        prefs.lineWidth = Double(lineWidth)
        guard !isLoading, let id = selectedID,
              var annotation = state.annotations.first(where: { $0.id == id }) else { return }
        annotation.color = color
        annotation.lineWidth = lineWidth
        replace(annotation)
    }

    // MARK: Crop

    func applyCrop() {
        guard tool == .crop else { return }
        if let rect = pendingCrop?.integral.intersection(fullRect), rect.width >= 4, rect.height >= 4 {
            var next = state
            next.crop = rect == fullRect ? nil : rect
            commit(next)
        }
        tool = .select
    }

    func cancelCrop() {
        if tool == .crop { tool = .select }
    }

    func resetCrop() {
        pendingCrop = tool == .crop ? fullRect : nil
        var next = state
        next.crop = nil
        commit(next)
    }

    // MARK: Export

    var fileName: String {
        let cleaned = name.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        return (cleaned.isEmpty ? "Snitch" : cleaned) + "." + format.ext
    }

    func renderedImage() -> CGImage? {
        guard let image else { return nil }
        return Renderer.renderFinal(image: image, state: state, scale: scale)
    }

    private var exportKey: String { "\(meta?.id.uuidString ?? "")|\(stateVersion)|\(fileName)" }

    /// Writes the finished picture to a temporary file and returns it.
    func exportToTempFile() -> URL? {
        if let prepared = preparedExport, prepared.key == exportKey,
           FileManager.default.fileExists(atPath: prepared.url.path) {
            return prepared.url
        }
        guard let rendered = renderedImage(),
              let data = Renderer.encode(rendered, format: format, scale: scale) else { return nil }
        let dir = store.exportsDir.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let url = dir.appendingPathComponent(fileName)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
        } catch {
            return nil
        }
        preparedExport = (exportKey, url)
        return url
    }

    /// Encodes ahead of time (when the pointer nears the drag handle) so
    /// the drag itself starts without a hitch.
    func prepareExport() {
        guard let image, preparedExport?.key != exportKey else { return }
        let key = exportKey, state = state, scale = scale, format = format
        let url = store.exportsDir.appendingPathComponent(UUID().uuidString, isDirectory: true)
            .appendingPathComponent(fileName)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let rendered = Renderer.renderFinal(image: image, state: state, scale: scale),
                  let data = Renderer.encode(rendered, format: format, scale: scale) else { return }
            do {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: url, options: .atomic)
            } catch {
                return
            }
            DispatchQueue.main.async {
                guard let self, self.exportKey == key else { return }
                self.preparedExport = (key, url)
            }
        }
    }

    /// - Returns: false when there was nothing to copy.
    @discardableResult
    func copyToClipboard() -> Bool {
        guard let rendered = renderedImage() else { return false }
        Self.copy(rendered, scale: scale)
        return true
    }

    static func copy(_ image: CGImage, scale: CGFloat) {
        let size = CGSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale)
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.writeObjects([NSImage(cgImage: image, size: size)])
    }

    func save() {
        guard let window = canvas?.window, let rendered = renderedImage() else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = fileName
        panel.allowedContentTypes = [format.utType]
        panel.canCreateDirectories = true
        let format = format, scale = scale
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let url = panel.url,
                  let data = Renderer.encode(rendered, format: format, scale: scale) else { return }
            do {
                try data.write(to: url, options: .atomic)
            } catch {
                NSAlert(error: error).runModal()
            }
        }
    }
}
