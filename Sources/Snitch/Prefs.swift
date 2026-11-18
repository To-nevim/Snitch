import AppKit
import Combine

/// User settings, backed by UserDefaults.
@MainActor
final class Prefs: ObservableObject {
    static let shared = Prefs()
    private let defaults = UserDefaults.standard

    @Published var captureHotKey: KeyCombo? { didSet { save(captureHotKey, key: "captureHotKey") } }
    @Published var timedHotKey: KeyCombo? { didSet { save(timedHotKey, key: "timedHotKey") } }
    @Published var timerSeconds: Int { didSet { defaults.set(timerSeconds, forKey: "timerSeconds") } }
    @Published var format: ExportFormat { didSet { defaults.set(format.rawValue, forKey: "format") } }
    @Published var autoCopy: Bool { didSet { defaults.set(autoCopy, forKey: "autoCopy") } }
    @Published var openEditorAfterCapture: Bool { didSet { defaults.set(openEditorAfterCapture, forKey: "openEditorAfterCapture") } }
    @Published var playSound: Bool { didSet { defaults.set(playSound, forKey: "playSound") } }
    @Published var historyLimit: Int { didSet { defaults.set(historyLimit, forKey: "historyLimit") } }
    @Published var colorIndex: Int { didSet { defaults.set(colorIndex, forKey: "colorIndex") } }
    @Published var lineWidth: Double { didSet { defaults.set(lineWidth, forKey: "lineWidth") } }

    var hasLaunchedBefore: Bool {
        get { defaults.bool(forKey: "hasLaunchedBefore") }
        set { defaults.set(newValue, forKey: "hasLaunchedBefore") }
    }

    var hasAskedForScreenAccess: Bool {
        get { defaults.bool(forKey: "hasAskedForScreenAccess") }
        set { defaults.set(newValue, forKey: "hasAskedForScreenAccess") }
    }

    static let timerChoices = [3, 5, 10]
    static let lineWidths: [Double] = [3, 5, 8]

    private init() {
        defaults.register(defaults: [
            "timerSeconds": 5, "format": ExportFormat.png.rawValue, "autoCopy": true,
            "playSound": true, "openEditorAfterCapture": true,
            "historyLimit": 20, "colorIndex": 0, "lineWidth": 5.0,
        ])
        captureHotKey = Self.loadCombo(defaults, key: "captureHotKey", fallback: .defaultCapture)
        timedHotKey = Self.loadCombo(defaults, key: "timedHotKey", fallback: .defaultTimed)
        timerSeconds = defaults.integer(forKey: "timerSeconds")
        format = ExportFormat(rawValue: defaults.string(forKey: "format") ?? "") ?? .png
        autoCopy = defaults.bool(forKey: "autoCopy")
        openEditorAfterCapture = defaults.bool(forKey: "openEditorAfterCapture")
        playSound = defaults.bool(forKey: "playSound")
        historyLimit = defaults.integer(forKey: "historyLimit")
        colorIndex = min(max(defaults.integer(forKey: "colorIndex"), 0), RGBA.palette.count - 1)
        lineWidth = defaults.double(forKey: "lineWidth")
    }

    /// A stored empty value means the user cleared the shortcut on purpose.
    private static func loadCombo(_ defaults: UserDefaults, key: String, fallback: KeyCombo) -> KeyCombo? {
        guard let data = defaults.data(forKey: key) else { return fallback }
        return try? JSONDecoder().decode(KeyCombo.self, from: data)
    }

    private func save(_ combo: KeyCombo?, key: String) {
        let data = combo.flatMap { try? JSONEncoder().encode($0) } ?? Data()
        defaults.set(data, forKey: key)
    }
}
