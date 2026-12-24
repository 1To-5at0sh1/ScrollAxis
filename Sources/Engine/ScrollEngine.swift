import AppKit
import ApplicationServices
import CoreGraphics
import Darwin
import Foundation

private let scrollTapCallback: CGEventTapCallBack = { proxy, type, event, userInfo -> Unmanaged<CGEvent>? in
    guard let userInfo = userInfo else {
        return Unmanaged.passUnretained(event)
    }
    let engine = Unmanaged<ScrollEngine>.fromOpaque(userInfo).takeUnretainedValue()
    return engine.processEvent(proxy: proxy, type: type, event: event)
}

/// Dual-Engine macOS Scroll Coordinator:
/// 1. `ScrollEngineMode.zeroCapsuleNative` (Default):
///    - Creates **ZERO `CGEventTap`** and holds **ZERO `Accessibility` / `Input Monitoring`** permissions.
///    - Senses capacitive finger contacts on the built-in MacBook Trackpad (and Magic Trackpad) via `ZeroCapsuleTouchEngine`
///      and toggles macOS's native scroll direction cleanly between Trackpad Natural (`true`) and Mouse Classic (`false`).
///    - Because zero keyboard/mouse event tap exists and any legacy TCC Override grant for `org.scrollaxis.app` is revoked,
///      macOS displays **ZERO `"Accessing Keyboard and Mouse"`** entry for ScrollAxis.
/// 2. `ScrollEngineMode.proEventTap` (Optional):
///    - Full `< 3μs` `CGEventTap` dual-axis engine supporting per-device `0.25x–5.0x` thumb side-wheel amplification,
///      `120Hz` synthetic smooth glide, and `Shift + Main Wheel` smart direction split.
public final class ScrollEngine: NSObject {
    private var tapPort: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private let resolver = HIDDeviceResolver()
    private let smoothAnimator = SmoothThumbWheelAnimator()
    private let persistenceQueue = DispatchQueue(label: "org.scrollaxis.persistence", qos: .utility)

    private var config: GlobalConfig
    private var telemetry: RuntimeTelemetry
    private var cachedSignature: (authority: String, anchored: Bool) = ("Checking…", true)
    private var previousAllAppsTrusted: Bool = false
    private var hasPurgedLegacyTCCInZeroMode: Bool = false
    private var dirtyProfileSavePending = false
    private var dirtyTelemetryPending = false
    private var maintenanceTimer: Timer?
    private var statusItem: NSStatusItem?

    /// CGEventField(137) is `kCGScrollWheelEventDirectionInvertedFromDevice`.
    private static let directionInvertedField = CGEventField(rawValue: 137)

    public override init() {
        self.config = SharedStorage.shared.loadConfig()
        let version = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "1.0.0"
        let build = (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String) ?? "102"
        let trust = HIDSymbolBridge.checkProtectionOverrideStatus()
        self.previousAllAppsTrusted = trust.allAppsOverrideTrusted
        self.telemetry = RuntimeTelemetry(
            daemonPID: getpid(),
            daemonVersion: version,
            daemonBuild: build,
            activeEngineMode: self.config.engineMode,
            zeroCapsuleActive: false,
            trackpadHardwareCount: 0,
            trackpadCurrentlyTouching: false,
            swipeDirectionAPIAvailable: ZeroCapsuleTouchEngine.shared.isDirectionAPIAvailable,
            eventTapActive: false,
            permissionGranted: trust.anyAXTrusted,
            postEventGranted: trust.allAppsOverrideTrusted,
            systemNaturalScrolling: Self.readSystemNaturalScrolling(),
            lastHeartbeat: Date().timeIntervalSince1970,
            detectedPeerDrivers: [],
            activeSystemEventTaps: [],
            codeSigningAuthority: "Local Signer",
            isAnchoredCertificate: true
        )
        super.init()
    }

    deinit {
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        DistributedNotificationCenter.default().removeObserver(self)
    }

    public func start() {
        ZeroCapsuleTouchEngine.shared.onStateDidChange = { [weak self] in
            guard let self = self else { return }
            self.syncZeroCapsuleSnapshotIntoTelemetry()
            self.telemetry.lastHeartbeat = Date().timeIntervalSince1970
            let snap = self.telemetry
            self.persistenceQueue.async {
                SharedStorage.shared.saveTelemetry(snap, broadcast: true)
            }
        }

        setupNotifications()
        updateMenuBarStatusItem()
        refreshActiveEngineAndTapState()

        persistenceQueue.async { [weak self] in
            let sig = DeploymentManager.inspectCodeSignature()
            DispatchQueue.main.async {
                self?.cachedSignature = sig
                self?.telemetry.codeSigningAuthority = sig.authority
                self?.telemetry.isAnchoredCertificate = sig.anchored
            }
        }

        runMaintenanceCycle(forceBroadcast: true)

        maintenanceTimer = Timer.scheduledTimer(withTimeInterval: 3.0, repeats: true) { [weak self] _ in
            self?.runMaintenanceCycle(forceBroadcast: false)
        }
        if let t = maintenanceTimer {
            RunLoop.main.add(t, forMode: .common)
        }
    }

    public func stop() {
        maintenanceTimer?.invalidate()
        maintenanceTimer = nil
        smoothAnimator.stopAll()
        destroyTap()
        ZeroCapsuleTouchEngine.shared.stop(restoreSystemNatural: true)
        telemetry.eventTapActive = false
        telemetry.zeroCapsuleActive = false
        SharedStorage.shared.saveTelemetry(telemetry, broadcast: true)
    }

    private func setupNotifications() {
        let dnc = DistributedNotificationCenter.default()
        dnc.addObserver(
            self,
            selector: #selector(handleConfigDidChangeNotification(_:)),
            name: IPCConstants.configDidChangeNotification,
            object: nil,
            suspensionBehavior: .deliverImmediately
        )
        dnc.addObserver(
            self,
            selector: #selector(handleDaemonCommandNotification(_:)),
            name: IPCConstants.daemonCommandNotification,
            object: nil,
            suspensionBehavior: .deliverImmediately
        )

        let wsnc = NSWorkspace.shared.notificationCenter
        wsnc.addObserver(self, selector: #selector(handleSystemWillSleep(_:)), name: NSWorkspace.willSleepNotification, object: nil)
        wsnc.addObserver(self, selector: #selector(handleSystemDidWake(_:)), name: NSWorkspace.didWakeNotification, object: nil)
        wsnc.addObserver(self, selector: #selector(handleSystemDidWake(_:)), name: NSWorkspace.screensDidWakeNotification, object: nil)
    }

    @objc private func handleSystemWillSleep(_ note: Notification) {
        if config.engineMode == .zeroCapsuleNative {
            ZeroCapsuleTouchEngine.shared.handleSystemWillSleep()
        }
    }

    @objc private func handleSystemDidWake(_ note: Notification) {
        if config.engineMode == .zeroCapsuleNative && config.masterEnabled {
            ZeroCapsuleTouchEngine.shared.handleSystemDidWake()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.95) { [weak self] in
            self?.runMaintenanceCycle(forceBroadcast: true)
        }
    }

    @objc private func handleConfigDidChangeNotification(_ note: Notification) {
        DispatchQueue.main.async { [weak self] in
            self?.reloadConfig()
        }
    }

    @objc private func handleDaemonCommandNotification(_ note: Notification) {
        let cmd = (note.userInfo?["command"] as? String) ?? ""
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            switch cmd {
            case "showSettingsWindow":
                SettingsWindowManager.shared.showWindow()
                self.runMaintenanceCycle(forceBroadcast: true)
            case "ping":
                self.runMaintenanceCycle(forceBroadcast: true)
            case "promptPermission":
                guard self.config.engineMode == .proEventTap else { return }
                let opts = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
                _ = AXIsProcessTrustedWithOptions(opts)
                self.runMaintenanceCycle(forceBroadcast: true)
            case "openOverrideSettings":
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
                    guard let self = self else { return }
                    if self.config.engineMode == .proEventTap && self.tapPort == nil {
                        let opts = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
                        _ = AXIsProcessTrustedWithOptions(opts)
                    }
                    IndicatorShield.openOfficialOverrideSettings()
                    self.runMaintenanceCycle(forceBroadcast: true)
                }
            case "purgeOverrideForZeroCapsule":
                self.destroyTap()
                self.smoothAnimator.stopAll()
                self.hasPurgedLegacyTCCInZeroMode = true
                self.persistenceQueue.async { [weak self] in
                    DeploymentManager.resetStaleTCCEntries()
                    DispatchQueue.main.async {
                        self?.runMaintenanceCycle(forceBroadcast: true)
                    }
                }
            case "revealAppInFinder":
                let appURL = DeploymentManager.resolvedHostAppURL()
                NSWorkspace.shared.activateFileViewerSelecting([appURL])
            case "resetTCCAndOpen":
                self.destroyTap()
                self.persistenceQueue.async {
                    DeploymentManager.resetStaleTCCEntries()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.20) {
                        Self.respawnFreshDaemonAndExit(alsoOpenOverrideSettings: true)
                    }
                }
            case "restartDaemon":
                Self.respawnFreshDaemonAndExit(alsoOpenOverrideSettings: false)
            case "syncLaunchAgent":
                let cfg = SharedStorage.shared.loadConfig()
                self.persistenceQueue.async {
                    _ = DeploymentManager.syncLaunchAgent(enabled: cfg.launchAtLogin, startNow: false)
                }
            case "checkOTA":
                OTAUpdater.shared.checkAndOptionallyInstall(installImmediately: false)
            case "installOTA":
                OTAUpdater.shared.checkAndOptionallyInstall(installImmediately: true)
            case "cleanUninstall":
                DeploymentManager.performCleanUninstall()
                NSApp.terminate(nil)
            case "shutdown":
                self.stop()
                NSApp.terminate(nil)
            default:
                break
            }
        }
    }

    private func reloadConfig() {
        let prevLaunch = config.launchAtLogin
        let prevMode = config.engineMode
        config = SharedStorage.shared.loadConfig()

        if prevMode != config.engineMode && config.engineMode == .zeroCapsuleNative {
            hasPurgedLegacyTCCInZeroMode = false
        }
        if !config.masterEnabled {
            smoothAnimator.stopAll()
        }
        if prevLaunch != config.launchAtLogin {
            persistenceQueue.async { [enabled = config.launchAtLogin] in
                _ = DeploymentManager.syncLaunchAgent(enabled: enabled, startNow: false)
            }
        }
        updateMenuBarStatusItem()
        refreshActiveEngineAndTapState()
        runMaintenanceCycle(forceBroadcast: true)
    }

    private func syncZeroCapsuleSnapshotIntoTelemetry() {
        let snap = ZeroCapsuleTouchEngine.shared.currentSnapshot()
        telemetry.activeEngineMode = config.engineMode
        telemetry.zeroCapsuleActive = (config.engineMode == .zeroCapsuleNative && config.masterEnabled && snap.running)
        telemetry.trackpadHardwareCount = snap.trackpadCount
        telemetry.trackpadCurrentlyTouching = snap.touching
        telemetry.swipeDirectionAPIAvailable = snap.apiAvailable
        telemetry.systemNaturalScrolling = snap.appliedNatural
        if config.engineMode == .zeroCapsuleNative && snap.running {
            telemetry.lastActiveDeviceName = snap.touching ? "Built-in / Magic Trackpad" : "External Mouse Wheel"
            telemetry.lastScrollChannel = snap.touching ? .trackpadContinuous : .verticalWheel
        }
    }

    private func runMaintenanceCycle(forceBroadcast: Bool) {
        let prevTapActive = telemetry.eventTapActive
        let prevZeroActive = telemetry.zeroCapsuleActive
        let prevPerm = telemetry.permissionGranted
        let prevPost = telemetry.postEventGranted
        let prevMode = telemetry.activeEngineMode

        telemetry.codeSigningAuthority = cachedSignature.authority
        telemetry.isAnchoredCertificate = cachedSignature.anchored
        telemetry.lastHeartbeat = Date().timeIntervalSince1970

        refreshActiveEngineAndTapState()

        let stateChanged = (prevTapActive != telemetry.eventTapActive)
            || (prevZeroActive != telemetry.zeroCapsuleActive)
            || (prevPerm != telemetry.permissionGranted)
            || (prevPost != telemetry.postEventGranted)
            || (prevMode != telemetry.activeEngineMode)

        let cfgSnapshot = self.config
        let profileFlushSnapshot: GlobalConfig? = dirtyProfileSavePending ? cfgSnapshot : nil
        dirtyProfileSavePending = false
        let hadDirtyTelemetry = dirtyTelemetryPending
        dirtyTelemetryPending = false
        let telSnapshot = self.telemetry

        persistenceQueue.async { [weak self] in
            if let profCfg = profileFlushSnapshot {
                SharedStorage.shared.saveConfig(profCfg, broadcast: false)
            }

            let peers = DriverConflictDetector.detectRunningPeerDrivers()
            let activeTaps = Self.inspectActiveSystemEventTaps()

            var updatedTel = telSnapshot
            updatedTel.detectedPeerDrivers = peers
            updatedTel.activeSystemEventTaps = activeTaps

            let structChanged = stateChanged
                || (peers != telSnapshot.detectedPeerDrivers)
                || (activeTaps != telSnapshot.activeSystemEventTaps)

            let shouldBroadcastIPC = forceBroadcast || structChanged || hadDirtyTelemetry
            SharedStorage.shared.saveTelemetry(updatedTel, broadcast: shouldBroadcastIPC)

            DispatchQueue.main.async {
                guard let self = self else { return }
                self.telemetry.detectedPeerDrivers = peers
                self.telemetry.activeSystemEventTaps = activeTaps
            }
        }
    }

    private func refreshActiveEngineAndTapState() {
        telemetry.activeEngineMode = config.engineMode

        // Mode 1: Default Zero-Capsule Touch-Sense Engine (ZERO CGEventTap, ZERO Override permission!)
        if config.engineMode == .zeroCapsuleNative {
            if tapPort != nil {
                destroyTap()
            }
            smoothAnimator.stopAll()

            if config.masterEnabled {
                ZeroCapsuleTouchEngine.shared.startOrUpdate(
                    mouseNatural: config.zeroCapsuleMouseNatural,
                    trackpadNatural: config.zeroCapsuleTrackpadNatural,
                    coastHoldSeconds: config.trackpadCoastHoldSeconds
                )
            } else {
                ZeroCapsuleTouchEngine.shared.stop(restoreSystemNatural: true)
            }

            let trust = HIDSymbolBridge.checkProtectionOverrideStatus()
            // If a legacy build left an Override grant active for org.scrollaxis.app, revoke our own unneeded TCC row once
            // so macOS immediately drops any residual "Accessed keyboard and mouse" entry for ScrollAxis!
            if trust.anyAXTrusted && !hasPurgedLegacyTCCInZeroMode {
                hasPurgedLegacyTCCInZeroMode = true
                persistenceQueue.async { [weak self] in
                    DeploymentManager.resetStaleTCCEntries()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                        self?.runMaintenanceCycle(forceBroadcast: true)
                    }
                }
            }

            telemetry.eventTapActive = false
            telemetry.permissionGranted = trust.anyAXTrusted
            telemetry.postEventGranted = trust.allAppsOverrideTrusted
            syncZeroCapsuleSnapshotIntoTelemetry()
            return
        }

        // Mode 2: Optional Pro Dual-Axis Hook Engine (`CGEventTap`)
        ZeroCapsuleTouchEngine.shared.stop(restoreSystemNatural: true)
        telemetry.zeroCapsuleActive = false
        telemetry.trackpadCurrentlyTouching = false
        telemetry.systemNaturalScrolling = Self.readSystemNaturalScrolling()

        let trust = HIDSymbolBridge.checkProtectionOverrideStatus()
        let justTransitionedToFullTrust = (!previousAllAppsTrusted && trust.allAppsOverrideTrusted)
        previousAllAppsTrusted = trust.allAppsOverrideTrusted

        if trust.anyAXTrusted && !trust.allAppsOverrideTrusted {
            if tapPort != nil {
                destroyTap()
            }
            telemetry.eventTapActive = false
            telemetry.permissionGranted = true
            telemetry.postEventGranted = false
            return
        }

        if config.masterEnabled && trust.allAppsOverrideTrusted {
            if tapPort == nil {
                createTap()
            } else if let port = tapPort, !CGEvent.tapIsEnabled(tap: port) {
                CGEvent.tapEnable(tap: port, enable: true)
                if !CGEvent.tapIsEnabled(tap: port) {
                    destroyTap()
                }
            }
        } else {
            if tapPort != nil {
                destroyTap()
            }
        }

        if tapPort != nil && trust.allAppsOverrideTrusted {
            telemetry.eventTapActive = true
            telemetry.permissionGranted = true
            telemetry.postEventGranted = true
        } else if !config.masterEnabled {
            telemetry.eventTapActive = false
            telemetry.permissionGranted = trust.anyAXTrusted
            telemetry.postEventGranted = trust.allAppsOverrideTrusted
        } else if justTransitionedToFullTrust && tapPort == nil {
            telemetry.eventTapActive = false
            telemetry.permissionGranted = true
            telemetry.postEventGranted = false
            Self.respawnFreshDaemonAndExit(alsoOpenOverrideSettings: false)
        } else {
            telemetry.eventTapActive = false
            telemetry.permissionGranted = trust.anyAXTrusted
            telemetry.postEventGranted = false
        }
    }

    private static func respawnFreshDaemonAndExit(alsoOpenOverrideSettings: Bool) {
        let appPath = DeploymentManager.resolvedHostAppURL().path
        let keepWinFlag = SettingsWindowManager.shared.isWindowVisible ? " --show-window" : ""
        let openCmd = alsoOpenOverrideSettings
            ? " && /usr/bin/open 'x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility'"
            : ""
        let escapedApp = appPath.replacingOccurrences(of: "'", with: "'\\''")
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/sh")
        proc.arguments = [
            "-c",
            "sleep 0.20 && /usr/bin/open -n -a '\(escapedApp)' --args --daemon\(keepWinFlag)\(openCmd)"
        ]
        try? proc.run()
        exit(0)
    }

    private func createTap() {
        destroyTap()
        let scrollMask: CGEventMask = (1 << CGEventType.scrollWheel.rawValue)
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()

        guard let port = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .tailAppendEventTap,
            options: .defaultTap,
            eventsOfInterest: scrollMask,
            callback: scrollTapCallback,
            userInfo: selfPtr
        ) else {
            telemetry.eventTapActive = false
            return
        }

        let sourceOpt: CFRunLoopSource? = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0)
        guard let source = sourceOpt else {
            CFMachPortInvalidate(port)
            telemetry.eventTapActive = false
            return
        }

        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        self.tapPort = port
        self.runLoopSource = source
        telemetry.eventTapActive = true
    }

    private func destroyTap() {
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            runLoopSource = nil
        }
        if let port = tapPort {
            CFMachPortInvalidate(port)
            tapPort = nil
        }
        telemetry.eventTapActive = false
    }

    public static func inspectActiveSystemEventTaps() -> [ActiveEventTapInfo] {
        var count: UInt32 = 0
        guard CGGetEventTapList(0, nil, &count) == .success, count > 0 else {
            return []
        }
        let capacity = Int(min(count + 8, 128))
        var rawTaps = [CGEventTapInformation](repeating: CGEventTapInformation(), count: capacity)
        var actualCount: UInt32 = 0
        guard CGGetEventTapList(UInt32(capacity), &rawTaps, &actualCount) == .success else {
            return []
        }

        let scrollOnlyMask: CGEventMask = (1 << CGEventType.scrollWheel.rawValue)
        var byPID: [Int32: (scrollOnly: Bool, listenOnly: Bool)] = [:]

        for idx in 0..<Int(actualCount) {
            let info = rawTaps[idx]
            guard info.enabled, info.tappingProcess > 0 else { continue }
            let isScrollOnly = (info.eventsOfInterest == scrollOnlyMask)
            let isListen = (info.options == .listenOnly)
            if let existing = byPID[info.tappingProcess] {
                byPID[info.tappingProcess] = (
                    scrollOnly: existing.scrollOnly && isScrollOnly,
                    listenOnly: existing.listenOnly && isListen
                )
            } else {
                byPID[info.tappingProcess] = (scrollOnly: isScrollOnly, listenOnly: isListen)
            }
        }

        var results: [ActiveEventTapInfo] = []
        for (pid, flags) in byPID {
            let running = NSRunningApplication(processIdentifier: pid)
            let appName: String
            let bundleID: String
            if let r = running {
                bundleID = r.bundleIdentifier ?? "pid:\(pid)"
                appName = r.localizedName ?? r.executableURL?.lastPathComponent ?? bundleID
            } else {
                var pathBuf = [CChar](repeating: 0, count: Int(MAXPATHLEN))
                let len = proc_pidpath(pid, &pathBuf, UInt32(MAXPATHLEN))
                if len > 0 {
                    let fullPath = String(cString: pathBuf)
                    appName = URL(fileURLWithPath: fullPath).lastPathComponent
                    bundleID = fullPath
                } else {
                    appName = "PID \(pid)"
                    bundleID = "pid:\(pid)"
                }
            }
            if bundleID == "com.apple.accessibility.AXVisualSupportAgent" {
                continue
            }
            results.append(ActiveEventTapInfo(
                pid: pid,
                appName: appName,
                bundleID: bundleID,
                scrollWheelOnly: flags.scrollOnly,
                isListenOnly: flags.listenOnly
            ))
        }

        return results.sorted { a, b in
            if a.bundleID == IPCConstants.appBundleID { return true }
            if b.bundleID == IPCConstants.appBundleID { return false }
            return a.appName.localizedCaseInsensitiveCompare(b.appName) == .orderedAscending
        }
    }

    fileprivate func processEvent(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if config.masterEnabled && config.engineMode == .proEventTap, let port = tapPort {
                CGEvent.tapEnable(tap: port, enable: true)
                if !CGEvent.tapIsEnabled(tap: port) {
                    destroyTap()
                    runMaintenanceCycle(forceBroadcast: true)
                }
            } else {
                runMaintenanceCycle(forceBroadcast: true)
            }
            return Unmanaged.passUnretained(event)
        }

        guard type == .scrollWheel, config.masterEnabled, config.engineMode == .proEventTap else {
            return Unmanaged.passUnretained(event)
        }

        if event.getIntegerValueField(.eventSourceUserData) == IPCConstants.syntheticSmoothEventTag {
            return Unmanaged.passUnretained(event)
        }

        let hidEvent = HIDSymbolBridge.copyHIDEvent(from: event)
        defer { HIDSymbolBridge.releaseHIDEvent(hidEvent) }

        let sourcePID = Int32(event.getIntegerValueField(.eventSourceUnixProcessID))
        let resolved = resolver.resolve(hidEvent: hidEvent, sourcePID: sourcePID)

        if !resolved.isHardwareHID && config.passthroughThirdPartyAppEvents && resolved.category == .app {
            recordTelemetryInMemory(source: resolved, channel: .syntheticPassthrough, dx: 0, dy: 0)
            return Unmanaged.passUnretained(event)
        }

        let isNaturalApplied: Bool
        if let field = Self.directionInvertedField {
            isNaturalApplied = (event.getIntegerValueField(field) != 0)
        } else {
            isNaturalApplied = telemetry.systemNaturalScrolling
        }

        let isContinuous = event.getIntegerValueField(.scrollWheelEventIsContinuous) != 0
        let axis1 = event.getIntegerValueField(.scrollWheelEventDeltaAxis1)
        let axis2 = event.getIntegerValueField(.scrollWheelEventDeltaAxis2)
        let ptAxis1 = event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1)
        let ptAxis2 = event.getIntegerValueField(.scrollWheelEventPointDeltaAxis2)
        let fpAxis1 = event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1)
        let fpAxis2 = event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2)
        let iohidY = HIDSymbolBridge.floatValue(of: hidEvent, field: HIDSymbolBridge.fieldScrollY)
        let iohidX = HIDSymbolBridge.floatValue(of: hidEvent, field: HIDSymbolBridge.fieldScrollX)

        let rawMagY = fpAxis1 != 0 ? abs(fpAxis1) : (ptAxis1 != 0 ? Double(abs(ptAxis1)) : Double(abs(axis1) * 10))
        let rawMagX = fpAxis2 != 0 ? abs(fpAxis2) : (ptAxis2 != 0 ? Double(abs(ptAxis2)) : Double(abs(axis2) * 10))

        var ownProfile = config.profiles[resolved.key] ?? DeviceScrollProfile(
            key: resolved.key,
            category: resolved.category,
            reportedName: resolved.reportedName,
            transport: resolved.transport,
            vendorID: resolved.vendorID,
            productID: resolved.productID,
            bundleOrExecPath: resolved.bundleOrExecPath
        )
        let isNewProfile = (config.profiles[resolved.key] == nil)
        ownProfile.reportedName = resolved.reportedName
        ownProfile.lastSeenTimestamp = Date().timeIntervalSince1970
        ownProfile.totalPointsScrolled += (rawMagX + rawMagY)
        config.profiles[resolved.key] = ownProfile
        if isNewProfile {
            let newCfg = config
            persistenceQueue.async {
                SharedStorage.shared.saveConfig(newCfg, broadcast: true)
            }
        } else {
            dirtyProfileSavePending = true
        }

        let effectiveProfile: DeviceScrollProfile
        if let linkedKey = ownProfile.linkedProfileKey,
           linkedKey != ownProfile.key,
           let target = config.profiles[linkedKey] {
            effectiveProfile = target
        } else {
            effectiveProfile = ownProfile
        }

        let hasVertical = (axis1 != 0 || ptAxis1 != 0 || fpAxis1 != 0)
        let hasHorizontal = (axis2 != 0 || ptAxis2 != 0 || fpAxis2 != 0)
        let isShiftHeld = event.flags.contains(.maskShift)

        let reverseVertical = Self.shouldReverseVertical(
            mode: effectiveProfile.verticalMode,
            systemAppliedNatural: isNaturalApplied,
            hasHardwareDirection: resolved.isHardwareHID
        )

        let isShiftConvertedMainWheel = hasHorizontal && !hasVertical && isShiftHeld && effectiveProfile.separateShiftScroll

        let reverseHorizontal: Bool
        let horizontalSpeed: Double
        let useSmoothHorizontal: Bool

        if isShiftConvertedMainWheel {
            reverseHorizontal = reverseVertical
            horizontalSpeed = effectiveProfile.verticalSpeedMultiplier
            useSmoothHorizontal = !isContinuous && effectiveProfile.smoothVerticalEnabled
        } else {
            switch effectiveProfile.horizontalMode {
            case .unchanged:
                reverseHorizontal = false
            case .reversed:
                reverseHorizontal = true
            case .matchVertical:
                reverseHorizontal = reverseVertical
            }
            horizontalSpeed = effectiveProfile.sideWheelSpeedMultiplier
            useSmoothHorizontal = !isContinuous && effectiveProfile.smoothSideWheelEnabled
        }

        let useSmoothVertical = !isContinuous && effectiveProfile.smoothVerticalEnabled

        let channel: LastScrollChannel
        if resolved.category == .trackpad && isContinuous {
            channel = .trackpadContinuous
        } else if isShiftConvertedMainWheel {
            channel = .shiftMainWheel
        } else if hasHorizontal && !hasVertical {
            channel = .physicalSideWheel
        } else {
            channel = .verticalWheel
        }

        var consumedVertical = false
        var consumedHorizontal = false

        if hasHorizontal && useSmoothHorizontal {
            let signH: Double = reverseHorizontal ? -1.0 : 1.0
            let notchesH: Double
            if axis2 != 0 {
                notchesH = Double(axis2)
            } else if fpAxis2 != 0 {
                notchesH = fpAxis2 / 10.0
            } else {
                notchesH = Double(ptAxis2) / 10.0
            }
            let targetPxX = notchesH * SmoothThumbWheelAnimator.basePixelsPerSideNotch * horizontalSpeed * signH
            smoothAnimator.enqueueHorizontalPixels(targetPxX)
            consumedHorizontal = true
            recordTelemetryInMemory(source: resolved, channel: channel, dx: targetPxX, dy: 0)
        }

        if hasVertical && useSmoothVertical {
            let signV: Double = reverseVertical ? -1.0 : 1.0
            let notchesV: Double
            if axis1 != 0 {
                notchesV = Double(axis1)
            } else if fpAxis1 != 0 {
                notchesV = fpAxis1 / 10.0
            } else {
                notchesV = Double(ptAxis1) / 10.0
            }
            let stepFactor = effectiveProfile.verticalStepEnabled
                ? (Double(effectiveProfile.verticalStepLines) / 3.0)
                : 1.0
            let targetPxY = notchesV * SmoothThumbWheelAnimator.basePixelsPerVerticalNotch * effectiveProfile.verticalSpeedMultiplier * stepFactor * signV
            smoothAnimator.enqueueVerticalPixels(targetPxY)
            consumedVertical = true
            recordTelemetryInMemory(source: resolved, channel: channel, dx: 0, dy: targetPxY)
        }

        if (consumedHorizontal || !hasHorizontal) && (consumedVertical || !hasVertical) && (consumedHorizontal || consumedVertical) {
            return nil
        }

        var outDX = fpAxis2 != 0 ? fpAxis2 : Double(ptAxis2)
        var outDY = fpAxis1 != 0 ? fpAxis1 : Double(ptAxis1)

        if hasVertical {
            if consumedVertical {
                event.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: 0)
                event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: 0)
                event.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: 0)
                HIDSymbolBridge.setFloatValue(0, of: hidEvent, field: HIDSymbolBridge.fieldScrollY)
            } else {
                let signV: Double = reverseVertical ? -1.0 : 1.0
                if !isContinuous && effectiveProfile.verticalStepEnabled && abs(axis1) >= 1 {
                    let lines = Int64(Double(axis1 * Int64(effectiveProfile.verticalStepLines)) * effectiveProfile.verticalSpeedMultiplier * signV)
                    let nonZeroLines = (lines == 0) ? (reverseVertical ? -axis1 : axis1) : lines
                    event.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: nonZeroLines)
                    outDY = Double(nonZeroLines * 8)
                } else {
                    let vFactor = signV * (resolved.category == .trackpad ? 1.0 : effectiveProfile.verticalSpeedMultiplier)
                    if vFactor != 1.0 {
                        let newAxis1 = Int64((Double(axis1) * vFactor).rounded())
                        let baseFP1 = fpAxis1 != 0 ? fpAxis1 : (ptAxis1 != 0 ? Double(ptAxis1) : Double(axis1) * 10.0)
                        let newFP1 = baseFP1 * vFactor
                        event.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: newAxis1)
                        event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: newFP1)
                        event.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: Int64(newFP1.rounded()))
                        HIDSymbolBridge.setFloatValue(iohidY * vFactor, of: hidEvent, field: HIDSymbolBridge.fieldScrollY)
                        outDY = newFP1
                    }
                }
            }
        }

        if hasHorizontal {
            if consumedHorizontal {
                event.setIntegerValueField(.scrollWheelEventDeltaAxis2, value: 0)
                event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: 0)
                event.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: 0)
                HIDSymbolBridge.setFloatValue(0, of: hidEvent, field: HIDSymbolBridge.fieldScrollX)
            } else {
                let signH: Double = reverseHorizontal ? -1.0 : 1.0
                let hFactor = signH * (resolved.category == .trackpad ? 1.0 : horizontalSpeed)
                if hFactor != 1.0 {
                    let newAxis2 = Int64((Double(axis2) * hFactor).rounded())
                    let baseFP2 = fpAxis2 != 0 ? fpAxis2 : (ptAxis2 != 0 ? Double(ptAxis2) : Double(axis2) * 10.0)
                    let newFP2 = baseFP2 * hFactor
                    event.setIntegerValueField(.scrollWheelEventDeltaAxis2, value: newAxis2)
                    event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: newFP2)
                    event.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: Int64(newFP2.rounded()))
                    HIDSymbolBridge.setFloatValue(iohidX * hFactor, of: hidEvent, field: HIDSymbolBridge.fieldScrollX)
                    outDX = newFP2
                }
            }
        }

        recordTelemetryInMemory(source: resolved, channel: channel, dx: outDX, dy: outDY)
        return Unmanaged.passUnretained(event)
    }

    private static func shouldReverseVertical(mode: VerticalScrollMode, systemAppliedNatural: Bool, hasHardwareDirection: Bool) -> Bool {
        switch mode {
        case .unchanged:
            return false
        case .reversed:
            return true
        case .natural:
            return hasHardwareDirection ? !systemAppliedNatural : false
        case .classic:
            return hasHardwareDirection ? systemAppliedNatural : true
        }
    }

    private static func readSystemNaturalScrolling() -> Bool {
        var exists: DarwinBoolean = false
        let val = CFPreferencesGetAppBooleanValue(
            "com.apple.swipescrolldirection" as CFString,
            kCFPreferencesAnyApplication,
            &exists
        )
        return exists.boolValue ? val : true
    }

    private func recordTelemetryInMemory(source: ResolvedScrollSource, channel: LastScrollChannel, dx: Double, dy: Double) {
        telemetry.lastActiveDeviceKey = source.key
        telemetry.lastActiveDeviceName = config.profiles[source.key]?.displayName ?? source.reportedName
        telemetry.lastScrollChannel = channel
        telemetry.lastDeltaX = dx
        telemetry.lastDeltaY = dy
        telemetry.lastEventTimestamp = Date().timeIntervalSince1970
        telemetry.lastHeartbeat = telemetry.lastEventTimestamp
        dirtyTelemetryPending = true
    }

    private func updateMenuBarStatusItem() {
        if config.showMenuBarIcon {
            if statusItem == nil {
                let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
                if let btn = item.button {
                    btn.image = NSImage(systemSymbolName: "computermouse.fill", accessibilityDescription: "ScrollAxis")
                }
                statusItem = item
            }
            let menu = NSMenu()
            let toggleTitle = config.masterEnabled ? "✓ ScrollAxis Enabled" : "ScrollAxis Disabled"
            let toggleItem = NSMenuItem(title: toggleTitle, action: #selector(handleMenuToggle), keyEquivalent: "")
            toggleItem.target = self
            menu.addItem(toggleItem)
            menu.addItem(NSMenuItem.separator())
            let openItem = NSMenuItem(title: "Open ScrollAxis Control Window…", action: #selector(handleMenuOpenSettings), keyEquivalent: ",")
            openItem.target = self
            menu.addItem(openItem)
            statusItem?.menu = menu
        } else if let item = statusItem {
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
        }
    }

    @objc private func handleMenuToggle() {
        config.masterEnabled.toggle()
        SharedStorage.shared.saveConfig(config, broadcast: true)
        reloadConfig()
    }

    @objc private func handleMenuOpenSettings() {
        SettingsWindowManager.shared.showWindow()
    }
}
