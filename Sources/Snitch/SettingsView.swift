import SwiftUI
import ServiceManagement

struct SettingsView: View {
    @ObservedObject private var prefs = Prefs.shared
    @ObservedObject private var theme = Theme.shared
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var hasScreenAccess = ScreenCapture.hasPermission
    @State private var loginError: String?

    var body: some View {
        Form {
            Section {
                LabeledContent("Capture area") { HotKeyRecorder(combo: $prefs.captureHotKey) }
                LabeledContent("Timed capture") { HotKeyRecorder(combo: $prefs.timedHotKey) }
                Picker("Timer delay", selection: $prefs.timerSeconds) {
                    ForEach(Prefs.timerChoices, id: \.self) { Text("\($0) seconds").tag($0) }
                }
            } header: {
                Text("Shortcuts")
            } footer: {
                Text("To use a mouse button, point it at the Capture shortcut in your mouse tool (for example Mac Mouse Fix). While selecting, press T to switch the timer on.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Section("After a capture") {
                Toggle("Open editor after capture", isOn: $prefs.openEditorAfterCapture)
                    .help("When off, new screenshots stay in recent captures. Open them with Open Snitch in the menu bar.")
                Toggle("Copy to clipboard", isOn: $prefs.autoCopy)
                Toggle("Mute screenshot sound", isOn: Binding(
                    get: { !prefs.playSound },
                    set: { prefs.playSound = !$0 }
                ))
                Picker("Default format", selection: $prefs.format) {
                    ForEach(ExportFormat.allCases) { Text($0.label).tag($0) }
                }
                Picker("Keep recent captures", selection: $prefs.historyLimit) {
                    ForEach([5, 10, 20, 50], id: \.self) { Text("\($0)").tag($0) }
                }
            }

            Section {
                ColorPicker("Buttons", selection: colorBinding(\.accent), supportsOpacity: false)
                ColorPicker("Selection tint", selection: colorBinding(\.saber), supportsOpacity: false)
                ColorPicker("Timed selection tint", selection: colorBinding(\.timedSaber), supportsOpacity: false)
                Button("Restore default colours") { theme.reset() }
                    .buttonStyle(BlockStyle(height: 30, fontSize: 13))
            } header: {
                Text("Colours")
            } footer: {
                Text("The selection tint appears as you drag. Timed captures also use the tint on the countdown outline.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Section("General") {
                Toggle("Open Snitch at login", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, enabled in setLaunchAtLogin(enabled) }
                if let loginError {
                    Text(loginError).font(.footnote).foregroundStyle(.red)
                }
                LabeledContent("Screen recording") {
                    if hasScreenAccess {
                        Label("Allowed", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    } else {
                        Button("Allow…") {
                            ScreenCapture.requestPermission()
                            ScreenCapture.openPrivacySettings()
                        }
                        .buttonStyle(BlockStyle(prominent: true, height: 30, fontSize: 13))
                    }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 470)
        .fixedSize(horizontal: false, vertical: true)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            hasScreenAccess = ScreenCapture.hasPermission
        }
    }

    private func colorBinding(_ key: ReferenceWritableKeyPath<Theme, RGBA>) -> Binding<Color> {
        Binding {
            Color(nsColor: theme[keyPath: key].nsColor)
        } set: { color in
            if let rgba = RGBA(NSColor(color)) { theme[keyPath: key] = rgba }
        }
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        guard enabled != (SMAppService.mainApp.status == .enabled) else { return }
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            loginError = nil
        } catch {
            loginError = "Could not change the login item: \(error.localizedDescription)"
            launchAtLogin = SMAppService.mainApp.status == .enabled
        }
    }
}

/// A button that records the next key combination pressed.
struct HotKeyRecorder: View {
    @Binding var combo: KeyCombo?
    @State private var recording = false
    @State private var monitor: Any?

    var body: some View {
        HStack(spacing: 6) {
            Button {
                recording ? stop() : start()
            } label: {
                Text(recording ? "Press shortcut…" : (combo?.display ?? "Record shortcut"))
                    .frame(minWidth: 96)
            }
            .buttonStyle(BlockStyle(prominent: recording, height: 30, fontSize: 13))
            .animation(.easeOut(duration: 0.15), value: recording)
            if combo != nil, !recording {
                Button { combo = nil } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .heavy))
                        .foregroundStyle(.secondary)
                        .frame(width: 30, height: 30)
                        .contentShape(Rectangle())
                }
                .buttonStyle(KeyStyle(radius: 7))
                .help("Remove shortcut")
            }
        }
        .onDisappear(perform: stop)
    }

    private func start() {
        recording = true
        // Otherwise pressing the current shortcut would start a capture.
        HotKeyCenter.shared.isPaused = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 {
                stop()
                return nil
            }
            let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
            let code = UInt32(event.keyCode)
            // Require a real modifier unless it is a function key.
            guard !flags.subtracting(.shift).isEmpty || KeyCombo.functionKeys.contains(code) else {
                NSSound.beep()
                return nil
            }
            combo = KeyCombo(keyCode: code, modifiers: KeyCombo.carbonFlags(flags))
            stop()
            return nil
        }
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if recording {
            recording = false
            HotKeyCenter.shared.isPaused = false
        }
    }
}
