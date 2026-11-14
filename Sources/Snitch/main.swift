import AppKit

if let path = DebugHarness.argument(after: "--render-test") {
    DebugHarness.renderTest(to: path)
}

MainActor.assumeIsolated {
    if let path = DebugHarness.argument(after: "--overlay-test") {
        DebugHarness.overlayTest(to: path)
    }
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.run()
}
