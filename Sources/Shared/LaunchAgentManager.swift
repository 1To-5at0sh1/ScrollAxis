import AppKit
import Foundation

public enum DeploymentManager {
    public static func resolvedHostAppURL() -> URL {
        let fm = FileManager.default
        if fm.fileExists(atPath: SharedPaths.installedAppURL.path) {
            return SharedPaths.installedAppURL
        }
        let mainURL = Bundle.main.bundleURL
        if mainURL.pathExtension == "app" {
            return mainURL
        }
        return SharedPaths.installedAppURL
    }

    public static func resolvedDaemonExecutablePath() -> String {
        resolvedHostAppURL()
            .appendingPathComponent("Contents/MacOS/ScrollAxis", isDirectory: false)
            .path
    }

    /// Installs or updates `~/Library/PreferencePanes/ScrollAxis.prefPane` from the compressed
    /// `Contents/Resources/ScrollAxisPrefPane.zip` payload inside `ScrollAxis.app`.
    /// IMPORTANT: Never stores an unzipped `.prefPane` bundle inside `ScrollAxis.app`, preventing
    /// LaunchServices (`lsd`) from indexing a duplicate `org.scrollaxis.prefpane` outside `~/Library/PreferencePanes`.
    @discardableResult
    public static func installOrUpdatePrefPane(force: Bool = false) -> Bool {
        let fm = FileManager.default
        let appURL = resolvedHostAppURL()
        let payloadZip = appURL.appendingPathComponent("Contents/Resources/ScrollAxisPrefPane.zip", isDirectory: false)
        guard fm.fileExists(atPath: payloadZip.path) else {
            return fm.fileExists(atPath: SharedPaths.userPrefPaneURL.path) || fm.fileExists(atPath: SharedPaths.systemPrefPaneURL.path)
        }

        if !force && isInstalledPrefPaneMatchingAppBuild(appURL: appURL) {
            return true
        }

        let tempExtractDir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("scrollaxis_pane_\(UUID().uuidString)", isDirectory: true)
        defer {
            try? fm.removeItem(at: tempExtractDir)
        }

        do {
            try fm.createDirectory(at: tempExtractDir, withIntermediateDirectories: true)
            guard runProcess("/usr/bin/ditto", ["-x", "-k", payloadZip.path, tempExtractDir.path]) == 0 else {
                return false
            }
            let extractedPane = tempExtractDir.appendingPathComponent("ScrollAxis.prefPane", isDirectory: true)
            guard fm.fileExists(atPath: extractedPane.path) else {
                return false
            }
            if !fm.fileExists(atPath: SharedPaths.userPrefPaneDirectory.path) {
                try fm.createDirectory(at: SharedPaths.userPrefPaneDirectory, withIntermediateDirectories: true)
            }
            if fm.fileExists(atPath: SharedPaths.userPrefPaneURL.path) {
                _ = try fm.replaceItemAt(SharedPaths.userPrefPaneURL, withItemAt: extractedPane)
            } else {
                try fm.moveItem(at: extractedPane, to: SharedPaths.userPrefPaneURL)
            }
            let lsreg = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
            if fm.isExecutableFile(atPath: lsreg) {
                _ = runProcess(lsreg, ["-f", SharedPaths.userPrefPaneURL.path])
            }
            return true
        } catch {
            return false
        }
    }

    private static func isInstalledPrefPaneMatchingAppBuild(appURL: URL) -> Bool {
        let appPlistURL = appURL.appendingPathComponent("Contents/Info.plist")
        let panePlistURL = SharedPaths.userPrefPaneURL.appendingPathComponent("Contents/Info.plist")
        guard let appDict = NSDictionary(contentsOf: appPlistURL) as? [String: Any],
              let paneDict = NSDictionary(contentsOf: panePlistURL) as? [String: Any],
              let appBuild = appDict["CFBundleVersion"] as? String,
              let paneBuild = paneDict["CFBundleVersion"] as? String else {
            return false
        }
        return appBuild == paneBuild
    }

    public static func isPrefPaneInstalled() -> Bool {
        let fm = FileManager.default
        return fm.fileExists(atPath: SharedPaths.userPrefPaneURL.path) || fm.fileExists(atPath: SharedPaths.systemPrefPaneURL.path)
    }

    public static func installedPrefPanePath() -> String {
        let fm = FileManager.default
        if fm.fileExists(atPath: SharedPaths.systemPrefPaneURL.path) {
            return SharedPaths.systemPrefPaneURL.path
        }
        if fm.fileExists(atPath: SharedPaths.userPrefPaneURL.path) {
            return SharedPaths.userPrefPaneURL.path
        }
        return "Not Installed"
    }

    @discardableResult
    public static func syncLaunchAgent(enabled: Bool, startNow: Bool = true) -> Bool {
        let fm = FileManager.default
        let plistURL = SharedPaths.userLaunchAgentPlistURL
        let uid = getuid()

        if !enabled {
            _ = runProcess("/bin/launchctl", ["bootout", "gui/\(uid)/\(IPCConstants.launchAgentLabel)"])
            if fm.fileExists(atPath: plistURL.path) {
                try? fm.removeItem(at: plistURL)
            }
            return true
        }

        let execPath = resolvedDaemonExecutablePath()
        guard fm.isExecutableFile(atPath: execPath) else {
            return false
        }

        if !fm.fileExists(atPath: SharedPaths.userLaunchAgentDirectory.path) {
            try? fm.createDirectory(at: SharedPaths.userLaunchAgentDirectory, withIntermediateDirectories: true)
        }

        let plistDict: [String: Any] = [
            "Label": IPCConstants.launchAgentLabel,
            "ProgramArguments": [execPath, "--daemon"],
            "RunAtLoad": true,
            "KeepAlive": true,
            "ProcessType": "Interactive",
            "LimitLoadToSessionType": ["Aqua"]
        ]

        guard let data = try? PropertyListSerialization.data(fromPropertyList: plistDict, format: .xml, options: 0) else {
            return false
        }
        do {
            try data.write(to: plistURL, options: .atomic)
        } catch {
            return false
        }

        if startNow {
            _ = runProcess("/bin/launchctl", ["bootout", "gui/\(uid)", plistURL.path])
            _ = runProcess("/bin/launchctl", ["bootstrap", "gui/\(uid)", plistURL.path])
            _ = runProcess("/bin/launchctl", ["kickstart", "-k", "gui/\(uid)/\(IPCConstants.launchAgentLabel)"])
        }
        return true
    }

    public static func startOrRestartDaemonDirect() {
        let appURL = resolvedHostAppURL()
        if FileManager.default.fileExists(atPath: appURL.path) {
            _ = runProcess("/usr/bin/open", ["-a", appURL.path, "--args", "--daemon"])
            return
        }
        spawnDaemonDetached()
    }

    public static func forceRestartDaemonAsync() {
        let tel = SharedStorage.shared.loadTelemetry()
        if tel.isDaemonOnline, tel.daemonPID > 0, kill(tel.daemonPID, 0) == 0 {
            SharedStorage.shared.sendDaemonCommand("restartDaemon")
            return
        }
        DispatchQueue.global(qos: .userInitiated).async {
            startOrRestartDaemonDirect()
        }
    }

    public static func startOrRestartDaemonAsync() {
        DispatchQueue.global(qos: .userInitiated).async {
            let tel = SharedStorage.shared.loadTelemetry()
            if tel.isDaemonOnline, tel.daemonPID > 0, kill(tel.daemonPID, 0) == 0 {
                SharedStorage.shared.sendDaemonCommand("ping")
                return
            }
            startOrRestartDaemonDirect()
        }
    }

    public static func spawnDaemonDetached() {
        let appURL = resolvedHostAppURL()
        if FileManager.default.fileExists(atPath: appURL.path) {
            _ = runProcess("/usr/bin/open", ["-a", appURL.path, "--args", "--daemon"])
        }
    }

    /// Revokes `org.scrollaxis.app`'s own Accessibility / PostEvent / ListenEvent TCC entries via Apple's
    /// standard `/usr/bin/tccutil` CLI so Zero-Capsule Touch-Sense Mode holds zero keyboard/mouse hooks or grants.
    public static func resetStaleTCCEntries() {
        _ = runProcess("/usr/bin/tccutil", ["reset", "Accessibility", IPCConstants.appBundleID])
        _ = runProcess("/usr/bin/tccutil", ["reset", "PostEvent", IPCConstants.appBundleID])
        _ = runProcess("/usr/bin/tccutil", ["reset", "ListenEvent", IPCConstants.appBundleID])
    }

    public static func purgeOverridePermissionsForZeroCapsuleMode() {
        let tel = SharedStorage.shared.loadTelemetry()
        if tel.isDaemonOnline, tel.daemonPID > 0, kill(tel.daemonPID, 0) == 0 {
            SharedStorage.shared.sendDaemonCommand("purgeOverrideForZeroCapsule")
            return
        }
        DispatchQueue.global(qos: .userInitiated).async {
            resetStaleTCCEntries()
            SettingsViewModel.shared.wakeForPaneSelection(pingDaemon: true)
        }
    }

    /// 1-Click Guided Setup for optional Pro Dual-Axis Hook Mode (`System & App Protection Override`):
    /// Highlights `/Applications/ScrollAxis.app` in Finder AND opens `System & App Protection Override` side-by-side.
    public static func runOneClickOverrideGuidedSetup(resetStaleFirst: Bool = false) {
        if resetStaleFirst {
            resetTCCAndReopenOverrideSettings()
            return
        }
        let appURL = resolvedHostAppURL()
        if FileManager.default.fileExists(atPath: appURL.path) {
            NSWorkspace.shared.activateFileViewerSelecting([appURL])
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            openProtectionOverrideSettings()
        }
    }

    public static func resetTCCAndReopenOverrideSettings() {
        let appURL = resolvedHostAppURL()
        if FileManager.default.fileExists(atPath: appURL.path) {
            NSWorkspace.shared.activateFileViewerSelecting([appURL])
        }
        let tel = SharedStorage.shared.loadTelemetry()
        if tel.isDaemonOnline, tel.daemonPID > 0, kill(tel.daemonPID, 0) == 0 {
            SharedStorage.shared.sendDaemonCommand("resetTCCAndOpen")
            return
        }
        DispatchQueue.global(qos: .userInitiated).async {
            resetStaleTCCEntries()
            startOrRestartDaemonDirect()
            usleep(300_000)
            openProtectionOverrideSettings()
        }
    }

    @discardableResult
    public static func openInSystemSettings() -> Bool {
        _ = installOrUpdatePrefPane(force: false)
        if let deepURL = URL(string: "x-apple.systempreferences:\(IPCConstants.prefPaneBundleID)") {
            if NSWorkspace.shared.open(deepURL) {
                return true
            }
        }
        let paneURL = FileManager.default.fileExists(atPath: SharedPaths.systemPrefPaneURL.path)
            ? SharedPaths.systemPrefPaneURL
            : SharedPaths.userPrefPaneURL
        if FileManager.default.fileExists(atPath: paneURL.path) {
            return NSWorkspace.shared.open(paneURL)
        }
        return false
    }

    public static func openProtectionOverrideSettings() {
        let tel = SharedStorage.shared.loadTelemetry()
        if tel.isDaemonOnline, tel.daemonPID > 0, kill(tel.daemonPID, 0) == 0 {
            SharedStorage.shared.sendDaemonCommand("openOverrideSettings")
            return
        }
        IndicatorShield.openOfficialOverrideSettings()
    }

    public static func openStandaloneWindow() {
        SettingsWindowManager.shared.showWindow()
    }

    public static func inspectCodeSignature() -> (authority: String, anchored: Bool) {
        let appPath = resolvedHostAppURL().path
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        proc.arguments = ["-dvv", appPath]
        let pipe = Pipe()
        proc.standardError = pipe
        proc.standardOutput = FileHandle.nullDevice
        do {
            try proc.run()
            proc.waitUntilExit()
            let output = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            for line in output.split(separator: "\n") {
                if line.hasPrefix("Authority=") {
                    let auth = String(line.dropFirst("Authority=".count))
                    return (auth, true)
                }
                if line.contains("Signature=adhoc") {
                    return ("Ad-hoc", false)
                }
            }
        } catch {}
        return ("Unknown", false)
    }

    public static func performCleanUninstall() {
        let fm = FileManager.default
        let uid = getuid()

        SharedStorage.shared.sendDaemonCommand("shutdown")
        usleep(120_000)
        _ = runProcess("/bin/launchctl", ["bootout", "gui/\(uid)/\(IPCConstants.launchAgentLabel)"])
        resetStaleTCCEntries()

        let targetsToTrash: [URL] = [
            SharedPaths.userLaunchAgentPlistURL,
            SharedPaths.userPrefPaneURL,
            SharedPaths.appSupportDirectory,
            SharedPaths.installedAppURL
        ]

        for url in targetsToTrash where fm.fileExists(atPath: url.path) {
            do {
                try fm.trashItem(at: url, resultingItemURL: nil)
            } catch {
                if url != SharedPaths.installedAppURL {
                    try? fm.removeItem(at: url)
                }
            }
        }

        _ = runProcess("/usr/bin/pkill", ["-u", "\(uid)", "-x", "ScrollAxis"])
    }

    @discardableResult
    private static func runProcess(_ path: String, _ args: [String]) -> Int32 {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: path)
        proc.arguments = args
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            proc.waitUntilExit()
            return proc.terminationStatus
        } catch {
            return -1
        }
    }
}
