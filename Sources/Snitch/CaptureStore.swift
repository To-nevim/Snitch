import AppKit
import Combine
import ImageIO

/// Recent captures. Everything lives in the user's Caches folder: a PNG
/// and a small JSON file per capture, so nothing lands on the Desktop
/// unless it is dragged out or saved.
@MainActor
final class CaptureStore: ObservableObject {
    /// Newest first.
    @Published private(set) var items: [CaptureMeta] = []

    let historyDir: URL
    let exportsDir: URL

    private var thumbnails: [UUID: NSImage] = [:]
    /// Captures whose PNG is still being written in the background.
    private var unsaved: [UUID: CGImage] = [:]
    private let io = DispatchQueue(label: "com.tonevim.Snitch.store", qos: .utility)
    private let fm = FileManager.default

    init(root: URL? = nil) {
        let base = root ?? fm.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("com.tonevim.Snitch", isDirectory: true)
        historyDir = base.appendingPathComponent("History", isDirectory: true)
        exportsDir = base.appendingPathComponent("Exports", isDirectory: true)
        try? fm.createDirectory(at: historyDir, withIntermediateDirectories: true)
        try? fm.createDirectory(at: exportsDir, withIntermediateDirectories: true)
        load()
        cleanExports()
    }

    private func pngURL(_ id: UUID) -> URL { historyDir.appendingPathComponent("\(id.uuidString).png") }
    private func metaURL(_ id: UUID) -> URL { historyDir.appendingPathComponent("\(id.uuidString).json") }

    private func load() {
        let files = (try? fm.contentsOfDirectory(at: historyDir, includingPropertiesForKeys: nil)) ?? []
        let decoder = JSONDecoder()
        var loaded: [CaptureMeta] = []
        for file in files where file.pathExtension == "json" {
            guard let data = try? Data(contentsOf: file),
                  let meta = try? decoder.decode(CaptureMeta.self, from: data),
                  fm.fileExists(atPath: pngURL(meta.id).path) else { continue }
            loaded.append(meta)
        }
        items = loaded.sorted { $0.date > $1.date }
        prune()
    }

    /// Dragged-out files must outlive the drop, so they are only cleared
    /// the next time Snitch starts.
    private func cleanExports() {
        let cutoff = Date().addingTimeInterval(-24 * 3600)
        let dirs = (try? fm.contentsOfDirectory(at: exportsDir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for dir in dirs {
            let modified = (try? dir.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            if (modified ?? .distantPast) < cutoff { try? fm.removeItem(at: dir) }
        }
    }

    @discardableResult
    func add(image: CGImage, scale: CGFloat) -> CaptureMeta {
        let now = Date()
        let meta = CaptureMeta(name: CaptureMeta.defaultName(for: now), date: now, scale: scale,
                               pixelWidth: image.width, pixelHeight: image.height)
        items.insert(meta, at: 0)
        thumbnails[meta.id] = Self.makeThumbnail(image)
        unsaved[meta.id] = image

        let url = pngURL(meta.id)
        io.async { [weak self] in
            if let data = Renderer.encode(image, format: .png, scale: scale) {
                try? data.write(to: url, options: .atomic)
            }
            DispatchQueue.main.async { self?.unsaved[meta.id] = nil }
        }
        writeMeta(meta)
        prune()
        return meta
    }

    func image(for id: UUID) -> CGImage? {
        if let pending = unsaved[id] { return pending }
        guard let source = CGImageSourceCreateWithURL(pngURL(id) as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    func thumbnail(for id: UUID) -> NSImage? {
        if let cached = thumbnails[id] { return cached }
        guard let source = CGImageSourceCreateWithURL(pngURL(id) as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 240,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let image = NSImage(cgImage: cg, size: .zero)
        thumbnails[id] = image
        return image
    }

    func update(_ meta: CaptureMeta) {
        guard let index = items.firstIndex(where: { $0.id == meta.id }), items[index] != meta else { return }
        items[index] = meta
        writeMeta(meta)
    }

    func delete(_ id: UUID) {
        items.removeAll { $0.id == id }
        thumbnails[id] = nil
        unsaved[id] = nil
        let urls = [pngURL(id), metaURL(id)]
        io.async { urls.forEach { try? FileManager.default.removeItem(at: $0) } }
    }

    private func prune() {
        let limit = max(Prefs.shared.historyLimit, 1)
        let cutoff = Date().addingTimeInterval(-14 * 24 * 3600)
        let doomed = items.enumerated().filter { $0.offset >= limit || $0.element.date < cutoff }.map(\.element.id)
        doomed.forEach(delete)
    }

    private func writeMeta(_ meta: CaptureMeta) {
        let url = metaURL(meta.id)
        io.async {
            if let data = try? JSONEncoder().encode(meta) { try? data.write(to: url, options: .atomic) }
        }
    }

    private static func makeThumbnail(_ image: CGImage) -> NSImage {
        let longest = CGFloat(max(image.width, image.height))
        let factor = min(1, 240 / longest)
        let w = max(1, Int(CGFloat(image.width) * factor)), h = max(1, Int(CGFloat(image.height) * factor))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            return NSImage(cgImage: image, size: .zero)
        }
        ctx.interpolationQuality = .medium
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let small = ctx.makeImage() else { return NSImage(cgImage: image, size: .zero) }
        return NSImage(cgImage: small, size: .zero)
    }
}
