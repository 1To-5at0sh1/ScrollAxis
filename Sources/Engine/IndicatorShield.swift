import AppKit
import Foundation

/// Official System Settings navigation helper for Pro Dual-Axis Hook Mode.
/// Zero private container modifications and zero system indicator tampering:
/// - In default `Zero-Capsule Touch-Sense Mode`, ScrollAxis creates zero `CGEventTap` hooks
///   and holds zero Accessibility / Input Monitoring permissions, so macOS natively displays
///   no `"Accessing Keyboard and Mouse"` status for ScrollAxis.
/// - In optional `Pro Dual-Axis Hook Mode`, users manage permissions transparently via Apple's
///   official `System Settings › Privacy & Security › System & App Protection Override` pane.
public final class IndicatorShield {
    public static let shared = IndicatorShield()

    public static var bookmarkFileURL: URL {
        SharedPaths.appSupportDirectory.appendingPathComponent("unused_bookmark.dat", isDirectory: false)
    }

    private init() {}

    public static func openOfficialOverrideSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            _ = NSWorkspace.shared.open(url)
        }
    }
}
