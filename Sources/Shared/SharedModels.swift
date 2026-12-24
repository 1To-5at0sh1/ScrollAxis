import Foundation

public enum ScrollEngineMode: String, Codable, CaseIterable {
    /// Zero `CGEventTap`, zero `System & App Protection Override`, zero `Input Monitoring`,
    /// and 100% ZERO `"Accessing Keyboard and Mouse"` indicator in macOS 27.3+!
    /// Uses `MultitouchSupport.framework` capacitive trackpad finger-contact sensing + `PreferencePanesSupport` `setSwipeScrollDirection`.
    case zeroCapsuleNative
    /// Full `< 3μs` `CGEventTap` dual-axis hook engine supporting `0.25x–5.0x` thumb side-wheel speed amplification,
    /// `120Hz` synthetic smooth inertia, and per-HID-device profiles (requires `System & App Protection Override`).
    case proEventTap
}

public enum DeviceCategory: String, Codable, CaseIterable {
    case trackpad
    case mouse
    case app
    case other
}

public enum VerticalScrollMode: String, Codable, CaseIterable {
    case unchanged
    case natural
    case classic
    case reversed
}

public enum HorizontalScrollMode: String, Codable, CaseIterable {
    case unchanged
    case reversed
    case matchVertical
}

public struct DeviceScrollProfile: Codable, Identifiable, Equatable {
    public var id: String { key }
    public var key: String
    public var category: DeviceCategory
    public var reportedName: String
    public var customName: String?
    public var transport: String
    public var vendorID: Int
    public var productID: Int
    public var bundleOrExecPath: String?

    /// Optional target device `key` to inherit settings from (e.g. linking Rapoo MT750PRO Bluetooth + 2.4G USB receiver).
    public var linkedProfileKey: String?

    // Main (Vertical) Wheel Settings
    public var verticalMode: VerticalScrollMode
    public var verticalStepEnabled: Bool
    public var verticalStepLines: Int
    public var verticalSpeedMultiplier: Double
    public var smoothVerticalEnabled: Bool

    // Side (Horizontal / Thumb) Wheel Settings
    public var horizontalMode: HorizontalScrollMode
    public var sideWheelSpeedMultiplier: Double
    public var smoothSideWheelEnabled: Bool
    /// When true, holding Shift + scrolling the main vertical wheel follows the main wheel's direction instead of the thumb side-wheel's direction.
    public var separateShiftScroll: Bool

    public var firstSeenTimestamp: TimeInterval
    public var lastSeenTimestamp: TimeInterval
    public var totalPointsScrolled: Double

    public init(
        key: String,
        category: DeviceCategory,
        reportedName: String,
        customName: String? = nil,
        transport: String = "",
        vendorID: Int = 0,
        productID: Int = 0,
        bundleOrExecPath: String? = nil,
        linkedProfileKey: String? = nil,
        verticalMode: VerticalScrollMode? = nil,
        verticalStepEnabled: Bool? = nil,
        verticalStepLines: Int = 3,
        verticalSpeedMultiplier: Double = 1.0,
        smoothVerticalEnabled: Bool = false,
        horizontalMode: HorizontalScrollMode = .unchanged,
        sideWheelSpeedMultiplier: Double = 1.5,
        smoothSideWheelEnabled: Bool? = nil,
        separateShiftScroll: Bool = true,
        firstSeenTimestamp: TimeInterval = Date().timeIntervalSince1970,
        lastSeenTimestamp: TimeInterval = Date().timeIntervalSince1970,
        totalPointsScrolled: Double = 0
    ) {
        self.key = key
        self.category = category
        self.reportedName = reportedName
        self.customName = customName
        self.transport = transport
        self.vendorID = vendorID
        self.productID = productID
        self.bundleOrExecPath = bundleOrExecPath
        self.linkedProfileKey = linkedProfileKey

        let defaultVertical: VerticalScrollMode
        switch category {
        case .trackpad:
            defaultVertical = .natural
        case .mouse:
            defaultVertical = .classic
        case .app, .other:
            defaultVertical = .unchanged
        }
        self.verticalMode = verticalMode ?? defaultVertical
        self.verticalStepEnabled = verticalStepEnabled ?? false
        self.verticalStepLines = max(1, min(30, verticalStepLines))
        self.verticalSpeedMultiplier = max(0.2, min(5.0, verticalSpeedMultiplier))
        self.smoothVerticalEnabled = smoothVerticalEnabled

        self.horizontalMode = horizontalMode
        self.sideWheelSpeedMultiplier = max(0.2, min(5.0, sideWheelSpeedMultiplier))
        self.smoothSideWheelEnabled = smoothSideWheelEnabled ?? false
        self.separateShiftScroll = separateShiftScroll

        self.firstSeenTimestamp = firstSeenTimestamp
        self.lastSeenTimestamp = lastSeenTimestamp
        self.totalPointsScrolled = totalPointsScrolled
    }

    public var displayName: String {
        if let custom = customName?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
            return custom
        }
        if !reportedName.isEmpty {
            return reportedName
        }
        return key
    }
}

public enum AppLanguage: String, Codable, CaseIterable {
    case system = "system"
    case zhHans = "zh-Hans"
    case zhHant = "zh-Hant"
    case en = "en"
    case ja = "ja"
}

public struct GlobalConfig: Codable, Equatable {
    public var schemaVersion: Int
    public var masterEnabled: Bool
    public var engineMode: ScrollEngineMode
    public var zeroCapsuleMouseNatural: Bool
    public var zeroCapsuleTrackpadNatural: Bool
    public var trackpadCoastHoldSeconds: Double
    public var launchAtLogin: Bool
    public var showMenuBarIcon: Bool
    public var passthroughThirdPartyAppEvents: Bool
    public var indicatorShieldEnabled: Bool
    public var perAppLiveActivityDismissed: Bool
    public var trustedTapBundleIDs: [String]
    public var language: AppLanguage
    public var githubRepo: String
    public var autoCheckOTA: Bool
    public var profiles: [String: DeviceScrollProfile]

    public init(
        schemaVersion: Int = 4,
        masterEnabled: Bool = true,
        engineMode: ScrollEngineMode = .zeroCapsuleNative,
        zeroCapsuleMouseNatural: Bool = false,
        zeroCapsuleTrackpadNatural: Bool = true,
        trackpadCoastHoldSeconds: Double = 1.10,
        launchAtLogin: Bool = true,
        showMenuBarIcon: Bool = false,
        passthroughThirdPartyAppEvents: Bool = true,
        indicatorShieldEnabled: Bool = false,
        perAppLiveActivityDismissed: Bool = false,
        trustedTapBundleIDs: [String] = ["org.scrollaxis.app"],
        language: AppLanguage = .system,
        githubRepo: String = "1To-5at0sh1/ScrollAxis",
        autoCheckOTA: Bool = true,
        profiles: [String: DeviceScrollProfile] = [:]
    ) {
        self.schemaVersion = schemaVersion
        self.masterEnabled = masterEnabled
        self.engineMode = engineMode
        self.zeroCapsuleMouseNatural = zeroCapsuleMouseNatural
        self.zeroCapsuleTrackpadNatural = zeroCapsuleTrackpadNatural
        self.trackpadCoastHoldSeconds = max(0.35, min(2.50, trackpadCoastHoldSeconds))
        self.launchAtLogin = launchAtLogin
        self.showMenuBarIcon = showMenuBarIcon
        self.passthroughThirdPartyAppEvents = passthroughThirdPartyAppEvents
        self.indicatorShieldEnabled = indicatorShieldEnabled
        self.perAppLiveActivityDismissed = perAppLiveActivityDismissed
        self.trustedTapBundleIDs = trustedTapBundleIDs.contains("org.scrollaxis.app")
            ? trustedTapBundleIDs
            : (["org.scrollaxis.app"] + trustedTapBundleIDs)
        self.language = language
        self.githubRepo = githubRepo
        self.autoCheckOTA = autoCheckOTA
        self.profiles = profiles
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 4
        self.masterEnabled = try c.decodeIfPresent(Bool.self, forKey: .masterEnabled) ?? true
        self.engineMode = try c.decodeIfPresent(ScrollEngineMode.self, forKey: .engineMode) ?? .zeroCapsuleNative
        self.zeroCapsuleMouseNatural = try c.decodeIfPresent(Bool.self, forKey: .zeroCapsuleMouseNatural) ?? false
        self.zeroCapsuleTrackpadNatural = try c.decodeIfPresent(Bool.self, forKey: .zeroCapsuleTrackpadNatural) ?? true
        let hold = try c.decodeIfPresent(Double.self, forKey: .trackpadCoastHoldSeconds) ?? 1.10
        self.trackpadCoastHoldSeconds = max(0.35, min(2.50, hold))
        self.launchAtLogin = try c.decodeIfPresent(Bool.self, forKey: .launchAtLogin) ?? true
        self.showMenuBarIcon = try c.decodeIfPresent(Bool.self, forKey: .showMenuBarIcon) ?? false
        self.passthroughThirdPartyAppEvents = try c.decodeIfPresent(Bool.self, forKey: .passthroughThirdPartyAppEvents) ?? true
        self.indicatorShieldEnabled = try c.decodeIfPresent(Bool.self, forKey: .indicatorShieldEnabled) ?? false
        self.perAppLiveActivityDismissed = try c.decodeIfPresent(Bool.self, forKey: .perAppLiveActivityDismissed) ?? false
        let savedTrusted = try c.decodeIfPresent([String].self, forKey: .trustedTapBundleIDs) ?? ["org.scrollaxis.app"]
        self.trustedTapBundleIDs = savedTrusted.contains("org.scrollaxis.app") ? savedTrusted : (["org.scrollaxis.app"] + savedTrusted)
        self.language = try c.decodeIfPresent(AppLanguage.self, forKey: .language) ?? .system
        self.githubRepo = try c.decodeIfPresent(String.self, forKey: .githubRepo) ?? "1To-5at0sh1/ScrollAxis"
        self.autoCheckOTA = try c.decodeIfPresent(Bool.self, forKey: .autoCheckOTA) ?? true
        self.profiles = try c.decodeIfPresent([String: DeviceScrollProfile].self, forKey: .profiles) ?? [:]
    }
}

public struct PeerDriverInfo: Codable, Equatable, Identifiable {
    public var id: String { bundleID }
    public var name: String
    public var bundleID: String
    public var pid: Int32

    public init(name: String, bundleID: String, pid: Int32) {
        self.name = name
        self.bundleID = bundleID
        self.pid = pid
    }
}

public struct ActiveEventTapInfo: Codable, Equatable, Identifiable {
    public var id: String { "\(pid)-\(bundleID)" }
    public var pid: Int32
    public var appName: String
    public var bundleID: String
    public var scrollWheelOnly: Bool
    public var isListenOnly: Bool

    public init(
        pid: Int32,
        appName: String,
        bundleID: String,
        scrollWheelOnly: Bool,
        isListenOnly: Bool
    ) {
        self.pid = pid
        self.appName = appName
        self.bundleID = bundleID
        self.scrollWheelOnly = scrollWheelOnly
        self.isListenOnly = isListenOnly
    }
}

public enum LastScrollChannel: String, Codable {
    case none
    case verticalWheel
    case physicalSideWheel
    case shiftMainWheel
    case trackpadContinuous
    case syntheticPassthrough
}

public struct RuntimeTelemetry: Codable, Equatable {
    public var daemonPID: Int32
    public var daemonVersion: String
    public var daemonBuild: String
    public var activeEngineMode: ScrollEngineMode
    public var zeroCapsuleActive: Bool
    public var trackpadHardwareCount: Int
    public var trackpadCurrentlyTouching: Bool
    public var swipeDirectionAPIAvailable: Bool
    public var eventTapActive: Bool
    public var permissionGranted: Bool
    public var postEventGranted: Bool
    public var systemNaturalScrolling: Bool
    public var lastHeartbeat: TimeInterval
    public var lastActiveDeviceKey: String?
    public var lastActiveDeviceName: String?
    public var lastScrollChannel: LastScrollChannel
    public var lastDeltaX: Double
    public var lastDeltaY: Double
    public var lastEventTimestamp: TimeInterval
    public var detectedPeerDrivers: [PeerDriverInfo]
    public var activeSystemEventTaps: [ActiveEventTapInfo]
    public var shieldBookmarkGranted: Bool
    public var shieldCurrentlyHiding: Bool
    public var untrustedTapDetected: Bool
    public var capsuleOptOutDetected: Bool
    public var shieldStatusText: String
    public var codeSigningAuthority: String
    public var isAnchoredCertificate: Bool

    public init(
        daemonPID: Int32 = 0,
        daemonVersion: String = "1.0.0",
        daemonBuild: String = "102",
        activeEngineMode: ScrollEngineMode = .zeroCapsuleNative,
        zeroCapsuleActive: Bool = false,
        trackpadHardwareCount: Int = 0,
        trackpadCurrentlyTouching: Bool = false,
        swipeDirectionAPIAvailable: Bool = true,
        eventTapActive: Bool = false,
        permissionGranted: Bool = false,
        postEventGranted: Bool = true,
        systemNaturalScrolling: Bool = true,
        lastHeartbeat: TimeInterval = 0,
        lastActiveDeviceKey: String? = nil,
        lastActiveDeviceName: String? = nil,
        lastScrollChannel: LastScrollChannel = .none,
        lastDeltaX: Double = 0,
        lastDeltaY: Double = 0,
        lastEventTimestamp: TimeInterval = 0,
        detectedPeerDrivers: [PeerDriverInfo] = [],
        activeSystemEventTaps: [ActiveEventTapInfo] = [],
        shieldBookmarkGranted: Bool = false,
        shieldCurrentlyHiding: Bool = false,
        untrustedTapDetected: Bool = false,
        capsuleOptOutDetected: Bool = false,
        shieldStatusText: String = "",
        codeSigningAuthority: String = "Ad-hoc",
        isAnchoredCertificate: Bool = false
    ) {
        self.daemonPID = daemonPID
        self.daemonVersion = daemonVersion
        self.daemonBuild = daemonBuild
        self.activeEngineMode = activeEngineMode
        self.zeroCapsuleActive = zeroCapsuleActive
        self.trackpadHardwareCount = trackpadHardwareCount
        self.trackpadCurrentlyTouching = trackpadCurrentlyTouching
        self.swipeDirectionAPIAvailable = swipeDirectionAPIAvailable
        self.eventTapActive = eventTapActive
        self.permissionGranted = permissionGranted
        self.postEventGranted = postEventGranted
        self.systemNaturalScrolling = systemNaturalScrolling
        self.lastHeartbeat = lastHeartbeat
        self.lastActiveDeviceKey = lastActiveDeviceKey
        self.lastActiveDeviceName = lastActiveDeviceName
        self.lastScrollChannel = lastScrollChannel
        self.lastDeltaX = lastDeltaX
        self.lastDeltaY = lastDeltaY
        self.lastEventTimestamp = lastEventTimestamp
        self.detectedPeerDrivers = detectedPeerDrivers
        self.activeSystemEventTaps = activeSystemEventTaps
        self.shieldBookmarkGranted = shieldBookmarkGranted
        self.shieldCurrentlyHiding = shieldCurrentlyHiding
        self.untrustedTapDetected = untrustedTapDetected
        self.capsuleOptOutDetected = capsuleOptOutDetected
        self.shieldStatusText = shieldStatusText
        self.codeSigningAuthority = codeSigningAuthority
        self.isAnchoredCertificate = isAnchoredCertificate
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.daemonPID = try c.decodeIfPresent(Int32.self, forKey: .daemonPID) ?? 0
        self.daemonVersion = try c.decodeIfPresent(String.self, forKey: .daemonVersion) ?? "1.0.0"
        self.daemonBuild = try c.decodeIfPresent(String.self, forKey: .daemonBuild) ?? "102"
        self.activeEngineMode = try c.decodeIfPresent(ScrollEngineMode.self, forKey: .activeEngineMode) ?? .zeroCapsuleNative
        self.zeroCapsuleActive = try c.decodeIfPresent(Bool.self, forKey: .zeroCapsuleActive) ?? false
        self.trackpadHardwareCount = try c.decodeIfPresent(Int.self, forKey: .trackpadHardwareCount) ?? 0
        self.trackpadCurrentlyTouching = try c.decodeIfPresent(Bool.self, forKey: .trackpadCurrentlyTouching) ?? false
        self.swipeDirectionAPIAvailable = try c.decodeIfPresent(Bool.self, forKey: .swipeDirectionAPIAvailable) ?? true
        self.eventTapActive = try c.decodeIfPresent(Bool.self, forKey: .eventTapActive) ?? false
        self.permissionGranted = try c.decodeIfPresent(Bool.self, forKey: .permissionGranted) ?? false
        self.postEventGranted = try c.decodeIfPresent(Bool.self, forKey: .postEventGranted) ?? true
        self.systemNaturalScrolling = try c.decodeIfPresent(Bool.self, forKey: .systemNaturalScrolling) ?? true
        self.lastHeartbeat = try c.decodeIfPresent(TimeInterval.self, forKey: .lastHeartbeat) ?? 0
        self.lastActiveDeviceKey = try c.decodeIfPresent(String.self, forKey: .lastActiveDeviceKey)
        self.lastActiveDeviceName = try c.decodeIfPresent(String.self, forKey: .lastActiveDeviceName)
        self.lastScrollChannel = try c.decodeIfPresent(LastScrollChannel.self, forKey: .lastScrollChannel) ?? .none
        self.lastDeltaX = try c.decodeIfPresent(Double.self, forKey: .lastDeltaX) ?? 0
        self.lastDeltaY = try c.decodeIfPresent(Double.self, forKey: .lastDeltaY) ?? 0
        self.lastEventTimestamp = try c.decodeIfPresent(TimeInterval.self, forKey: .lastEventTimestamp) ?? 0
        self.detectedPeerDrivers = try c.decodeIfPresent([PeerDriverInfo].self, forKey: .detectedPeerDrivers) ?? []
        self.activeSystemEventTaps = try c.decodeIfPresent([ActiveEventTapInfo].self, forKey: .activeSystemEventTaps) ?? []
        self.shieldBookmarkGranted = try c.decodeIfPresent(Bool.self, forKey: .shieldBookmarkGranted) ?? false
        self.shieldCurrentlyHiding = try c.decodeIfPresent(Bool.self, forKey: .shieldCurrentlyHiding) ?? false
        self.untrustedTapDetected = try c.decodeIfPresent(Bool.self, forKey: .untrustedTapDetected) ?? false
        self.capsuleOptOutDetected = try c.decodeIfPresent(Bool.self, forKey: .capsuleOptOutDetected) ?? false
        self.shieldStatusText = try c.decodeIfPresent(String.self, forKey: .shieldStatusText) ?? ""
        self.codeSigningAuthority = try c.decodeIfPresent(String.self, forKey: .codeSigningAuthority) ?? "Ad-hoc"
        self.isAnchoredCertificate = try c.decodeIfPresent(Bool.self, forKey: .isAnchoredCertificate) ?? false
    }

    public var isDaemonOnline: Bool {
        daemonPID > 0 && (Date().timeIntervalSince1970 - lastHeartbeat) < 8.5
    }

    public var hasFullOverridePermission: Bool {
        permissionGranted && postEventGranted
    }

    public var hasPartialChooseAppsOnlyPermission: Bool {
        permissionGranted && !postEventGranted
    }

    public var isEngineHealthyAndRunning: Bool {
        guard isDaemonOnline else { return false }
        switch activeEngineMode {
        case .zeroCapsuleNative:
            return zeroCapsuleActive
        case .proEventTap:
            return hasFullOverridePermission && eventTapActive
        }
    }
}

public enum IPCConstants {
    public static let appBundleID = "org.scrollaxis.app"
    public static let prefPaneBundleID = "org.scrollaxis.prefpane"
    public static let launchAgentLabel = "org.scrollaxis.daemon"

    public static let configDidChangeNotification = Notification.Name("org.scrollaxis.notification.configDidChange")
    public static let telemetryDidChangeNotification = Notification.Name("org.scrollaxis.notification.telemetryDidChange")
    public static let daemonCommandNotification = Notification.Name("org.scrollaxis.notification.daemonCommand")

    /// Magic marker tagged on smooth synthetic scroll events emitted by SmoothThumbWheelAnimator so ScrollEngine passes them straight through.
    public static let syntheticSmoothEventTag: Int64 = 0x5341_5853 // "SAXS"
}
