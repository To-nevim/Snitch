import AppKit
import ScreenCaptureKit

enum ScreenCapture {
    static var hasPermission: Bool { CGPreflightScreenCaptureAccess() }

    /// Shows the system permission prompt the first time it is called.
    @discardableResult
    static func requestPermission() -> Bool { CGRequestScreenCaptureAccess() }

    static func openPrivacySettings() {
        let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!
        NSWorkspace.shared.open(url)
    }

    /// AppKit measures from the bottom-left of the main display, the
    /// capture API from its top-left.
    static func cgRect(fromCocoa rect: CGRect) -> CGRect {
        let mainHeight = NSScreen.screens.first?.frame.height ?? 0
        return CGRect(x: rect.minX, y: mainHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    /// Captures a rectangle given in AppKit screen coordinates.
    static func capture(cocoaRect: CGRect) async throws -> CGImage {
        try await SCScreenshotManager.captureImage(in: cgRect(fromCocoa: cocoaRect))
    }
}
