import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import SwiftUI

/// Native ProMotion 120Hz Control Window manager hosted directly inside `ScrollAxis --daemon`.
/// - Keeps `NSApp.activationPolicy == .accessory` (`LSUIElement`) at ALL times:
///   1. ZERO Dock icon clutter.
///   2. ZERO takeover or shrinking of the user's top macOS menu bar.
///   3. Instantaneous (`< 10ms`) open & focus whenever `ScrollAxis` is clicked in `System Settings` sidebar,
///      launched from `/Applications/ScrollAxis.app` / Spotlight, or opened from the optional menu-bar icon.
public final class SettingsWindowManager: NSObject, NSWindowDelegate {
    public static let shared = SettingsWindowManager()

    private var window: NSWindow?
    public var isWindowVisible: Bool { window?.isVisible == true }
    private var keyMenuInstalled = false

    private override init() {
        super.init()
    }

    public func showWindow() {
        DispatchQueue.main.async { [weak self] in
            self?.presentOnMainThread()
        }
    }

    private func presentOnMainThread() {
        NSApp.setActivationPolicy(.accessory)
        installHiddenKeyboardShortcutsMenuIfNeeded()

        let vm = SettingsViewModel.shared
        vm.wakeForPaneSelection(pingDaemon: true)

        if let existing = self.window {
            existing.makeKeyAndOrderFront(nil)
            existing.orderFrontRegardless()
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let hosting = NSHostingView(rootView: ScrollAxisSettingsView(store: vm, isInsideSystemSettings: false))
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 740, height: 680),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        win.isReleasedWhenClosed = false
        win.minSize = NSSize(width: 580, height: 540)
        win.title = "ScrollAxis"
        win.contentView = hosting
        win.delegate = self
        win.center()
        win.makeKeyAndOrderFront(nil)
        win.orderFrontRegardless()
        NSApp.activate(ignoringOtherApps: true)
        self.window = win
    }

    public func windowWillClose(_ notification: Notification) {
        window?.contentView = nil
        window = nil
    }

    private func installHiddenKeyboardShortcutsMenuIfNeeded() {
        guard !keyMenuInstalled else { return }
        keyMenuInstalled = true

        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(NSMenuItem.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        NSApp.mainMenu = mainMenu
    }
}

final class DaemonAppDelegate: NSObject, NSApplicationDelegate {
    private var engine: ScrollEngine?
    private let openWindowOnLaunch: Bool

    init(openWindowOnLaunch: Bool) {
        self.openWindowOnLaunch = openWindowOnLaunch
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let engineInstance = ScrollEngine()
        engineInstance.start()
        self.engine = engineInstance

        if openWindowOnLaunch {
            SettingsWindowManager.shared.showWindow()
        }

        let cfg = SharedStorage.shared.loadConfig()
        if cfg.autoCheckOTA {
            DispatchQueue.main.asyncAfter(deadline: .now() + 5.0) {
                OTAUpdater.shared.checkAndOptionallyInstall(installImmediately: false)
            }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        SettingsWindowManager.shared.showWindow()
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        engine?.stop()
    }
}

@main
struct ScrollAxisEntryPoint {
    static func main() {
        let args = CommandLine.arguments

        if args.contains("--open-override") || args.contains("--request-permission") {
            usleep(100_000)
            if !isAnotherDaemonAlreadyRunning() {
                DeploymentManager.startOrRestartDaemonDirect()
            }
            let opts = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(opts)
            IndicatorShield.openOfficialOverrideSettings()
            usleep(180_000)
            exit(0)
        }

        if args.contains("--daemon") {
            if isAnotherDaemonAlreadyRunning() {
                if args.contains("--show-window") {
                    SharedStorage.shared.sendDaemonCommand("showSettingsWindow")
                    usleep(80_000)
                }
                exit(0)
            }
            let app = NSApplication.shared
            app.setActivationPolicy(.accessory)
            let delegate = DaemonAppDelegate(openWindowOnLaunch: args.contains("--show-window"))
            app.delegate = delegate
            app.run()
            return
        }

        _ = DeploymentManager.installOrUpdatePrefPane(force: false)

        if isAnotherDaemonAlreadyRunning() {
            SharedStorage.shared.sendDaemonCommand("showSettingsWindow")
            usleep(80_000)
            exit(0)
        }

        let config = SharedStorage.shared.loadConfig()
        if config.launchAtLogin {
            _ = DeploymentManager.syncLaunchAgent(enabled: true, startNow: false)
        }

        let execPath = DeploymentManager.resolvedDaemonExecutablePath()
        if FileManager.default.isExecutableFile(atPath: execPath) && execPath != CommandLine.arguments.first {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: execPath)
            proc.arguments = ["--daemon", "--show-window"]
            proc.standardOutput = FileHandle.nullDevice
            proc.standardError = FileHandle.nullDevice
            if (try? proc.run()) != nil {
                exit(0)
            }
        }

        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = DaemonAppDelegate(openWindowOnLaunch: true)
        app.delegate = delegate
        app.run()
    }

    private static func isAnotherDaemonAlreadyRunning() -> Bool {
        let myPID = getpid()
        let telemetry = SharedStorage.shared.loadTelemetry()
        if telemetry.daemonPID > 0, telemetry.daemonPID != myPID, telemetry.isDaemonOnline {
            if kill(telemetry.daemonPID, 0) == 0 {
                return true
            }
        }
        return false
    }
}
