import SwiftUI
import ServiceManagement

struct SettingsView: View {
    @ObservedObject private var prefs = Prefs.shared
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
                Toggle("Copy to clipboard", isOn: $prefs.autoCopy)
                Toggle("Play sound", isOn: $prefs.playSound)
                Picker("Default format", selection: $prefs.format) {
                    ForEach(ExportFormat.allCases) { Text($0.label).tag($0) }
                }
                Picker("Keep recent captures", selection: $prefs.historyLimit) {
                    ForEach([5, 10, 20, 50], id: \.self) { Text("\($0)").tag($0) }
                }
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
            Button(recording ? "Press shortcut…" : (combo?.display ?? "Record shortcut")) {
                recording ? stop() : start()
            }
            .frame(minWidth: 120)
            if combo != nil, !recording {
                Button { combo = nil } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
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
