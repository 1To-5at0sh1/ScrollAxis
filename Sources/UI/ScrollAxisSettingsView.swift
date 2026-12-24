import AppKit
import Combine
import Foundation
import SwiftUI

public enum SettingsTab: String, CaseIterable {
    case devices
    case bluePill
    case testPad
    case system
}

/// Macro-free ObservableObject ViewModel shared by ScrollAxis Control Window.
/// Compiles cleanly with bare macOS Command Line Tools (`swiftc`).
public final class SettingsViewModel: NSObject, ObservableObject {
    public static let shared = SettingsViewModel()

    @Published public var selectedTab: SettingsTab = .devices
    @Published public var config: GlobalConfig
    @Published public var telemetry: RuntimeTelemetry
    @Published public var otaStatus: OTAReleaseStatus
    @Published public var prefPanePath: String
    @Published public var confirmUninstallArmed: Bool = false
    @Published public var testPadOffsetX: CGFloat = 0
    @Published public var testPadOffsetY: CGFloat = 0
    @Published public var testPadAccumX: Double = 0
    @Published public var testPadAccumY: Double = 0
    @Published public var viewRefreshNonce: UInt64 = 0

    private var pollTimer: Timer?
    private var suppressSave = false
    private var lastDiskReloadTime: CFAbsoluteTime = 0

    private override init() {
        self.config = SharedStorage.shared.loadConfig()
        self.telemetry = SharedStorage.shared.loadTelemetry()
        self.otaStatus = OTAUpdater.loadSavedStatus()
        self.prefPanePath = DeploymentManager.installedPrefPanePath()
        super.init()

        let dnc = DistributedNotificationCenter.default()
        dnc.addObserver(
            self,
            selector: #selector(handleTelemetryNotification(_:)),
            name: IPCConstants.telemetryDidChangeNotification,
            object: nil,
            suspensionBehavior: .deliverImmediately
        )
        dnc.addObserver(
            self,
            selector: #selector(handleConfigNotification(_:)),
            name: IPCConstants.configDidChangeNotification,
            object: nil,
            suspensionBehavior: .deliverImmediately
        )

        let timer = Timer(timeInterval: 2.5, repeats: true) { [weak self] _ in
            self?.reloadRuntimeState(force: false)
        }
        RunLoop.main.add(timer, forMode: .common)
        self.pollTimer = timer
    }

    deinit {
        pollTimer?.invalidate()
        DistributedNotificationCenter.default().removeObserver(self)
    }

    @objc private func handleTelemetryNotification(_ note: Notification) {
        DispatchQueue.main.async { [weak self] in
            self?.reloadRuntimeState(force: false)
        }
    }

    @objc private func handleConfigNotification(_ note: Notification) {
        DispatchQueue.main.async { [weak self] in
            self?.reloadConfigFromDisk()
        }
    }

    public func t(_ key: String) -> String {
        L10n.tr(key, config.language)
    }

    public func wakeForPaneSelection(pingDaemon: Bool) {
        reloadConfigFromDisk()
        reloadRuntimeState(force: true)
        if pingDaemon {
            SharedStorage.shared.sendDaemonCommand("ping")
        }
        viewRefreshNonce &+= 1
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.09) { [weak self] in
            self?.viewRefreshNonce &+= 1
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.26) { [weak self] in
            self?.reloadRuntimeState(force: true)
            self?.viewRefreshNonce &+= 1
        }
    }

    public func reloadConfigFromDisk() {
        let disk = SharedStorage.shared.loadConfig()
        if disk != config {
            suppressSave = true
            config = disk
            suppressSave = false
        }
    }

    public func reloadRuntimeState(force: Bool) {
        let now = CFAbsoluteTimeGetCurrent()
        if !force && (now - lastDiskReloadTime) < 0.25 {
            return
        }
        lastDiskReloadTime = now

        let diskTel = SharedStorage.shared.loadTelemetry()
        if diskTel != telemetry {
            telemetry = diskTel
        }
        let diskOTA = OTAUpdater.loadSavedStatus()
        if diskOTA != otaStatus {
            otaStatus = diskOTA
        }
        let currentPath = DeploymentManager.installedPrefPanePath()
        if currentPath != prefPanePath {
            prefPanePath = currentPath
        }
    }

    public func commitConfigChange() {
        guard !suppressSave else { return }
        SharedStorage.shared.saveConfig(config, broadcast: true)
    }

    public func updateProfile(_ key: String, mutate: (inout DeviceScrollProfile) -> Void) {
        guard var prof = config.profiles[key] else { return }
        mutate(&prof)
        config.profiles[key] = prof
        commitConfigChange()
    }

    public func removeProfile(_ key: String) {
        config.profiles.removeValue(forKey: key)
        for (k, var p) in config.profiles where p.linkedProfileKey == key {
            p.linkedProfileKey = nil
            config.profiles[k] = p
        }
        commitConfigChange()
    }

    public var sortedProfiles: [DeviceScrollProfile] {
        config.profiles.values.sorted { a, b in
            if a.category != b.category {
                if a.category == .mouse { return true }
                if b.category == .mouse { return false }
                if a.category == .trackpad { return true }
                if b.category == .trackpad { return false }
            }
            return a.lastSeenTimestamp > b.lastSeenTimestamp
        }
    }

    public func recordLocalTestPadScroll(dx: CGFloat, dy: CGFloat) {
        testPadAccumX += Double(dx)
        testPadAccumY += Double(dy)
        testPadOffsetX = max(-140, min(140, testPadOffsetX + dx * 0.45))
        testPadOffsetY = max(-75, min(75, testPadOffsetY + dy * 0.45))
    }

    public func resetTestPad() {
        testPadOffsetX = 0
        testPadOffsetY = 0
        testPadAccumX = 0
        testPadAccumY = 0
    }
}

/// Interactive AppKit scroll-capture surface embedded inside the Live Scroll Test tab.
public struct InteractiveScrollCaptureBox: NSViewRepresentable {
    public let onScroll: (CGFloat, CGFloat) -> Void

    public init(onScroll: @escaping (CGFloat, CGFloat) -> Void) {
        self.onScroll = onScroll
    }

    public func makeNSView(context: Context) -> ScrollCaptureNSView {
        let v = ScrollCaptureNSView()
        v.onScroll = onScroll
        return v
    }

    public func updateNSView(_ nsView: ScrollCaptureNSView, context: Context) {
        nsView.onScroll = onScroll
    }

    public final class ScrollCaptureNSView: NSView {
        public var onScroll: ((CGFloat, CGFloat) -> Void)?
        public override var acceptsFirstResponder: Bool { true }
        public override func scrollWheel(with event: NSEvent) {
            onScroll?(event.scrollingDeltaX, event.scrollingDeltaY)
        }
    }
}

public struct ScrollAxisSettingsView: View {
    @ObservedObject public var store: SettingsViewModel
    public let isInsideSystemSettings: Bool

    public init(store: SettingsViewModel, isInsideSystemSettings: Bool = true) {
        self.store = store
        self.isInsideSystemSettings = isInsideSystemSettings
    }

    public var body: some View {
        VStack(spacing: 11) {
            headerBar

            if store.config.engineMode == .proEventTap
                && store.selectedTab != .bluePill
                && (!store.telemetry.hasFullOverridePermission || (store.config.masterEnabled && !store.telemetry.isDaemonOnline)) {
                topPermissionBanner
                    .padding(.horizontal, 18)
            }

            tabSelectorBar

            ScrollView(.vertical, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 13) {
                    switch store.selectedTab {
                    case .devices:
                        devicesTabContent
                    case .bluePill:
                        modeAndPermissionsTabContent
                    case .testPad:
                        testPadTabContent
                    case .system:
                        systemMaintenanceTabContent
                    }
                }
                .padding(.horizontal, 18)
                .padding(.bottom, 20)
            }
        }
        .padding(.top, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Color.clear.opacity(Double(store.viewRefreshNonce & 1) * 0.0001))
    }

    // MARK: - Header & Status Badge

    private var headerBar: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.accentColor.opacity(0.15))
                    .frame(width: 38, height: 38)
                Image(systemName: "computermouse.fill")
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundColor(.accentColor)
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text(store.t("app.title"))
                        .font(.system(size: 16.5, weight: .bold))
                    Text("v\(store.telemetry.daemonVersion) (\(store.telemetry.daemonBuild))")
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.secondary.opacity(0.15))
                        .cornerRadius(4)
                }
                Text(store.t("app.subtitle"))
                    .font(.system(size: 11.5))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            statusBadge
        }
        .padding(.horizontal, 18)
    }

    private var statusBadge: some View {
        let online = store.telemetry.isDaemonOnline
        let isZeroMode = (store.config.engineMode == .zeroCapsuleNative)
        let zeroLive = online && isZeroMode && store.telemetry.zeroCapsuleActive && store.config.masterEnabled
        let fullPerm = store.telemetry.hasFullOverridePermission
        let partialPerm = store.telemetry.hasPartialChooseAppsOnlyPermission
        let proLive = online && !isZeroMode && fullPerm && store.telemetry.eventTapActive && store.config.masterEnabled

        let dotColor: Color
        let labelKey: String

        if zeroLive {
            dotColor = .green
            labelKey = "status.running"
        } else if proLive {
            dotColor = .green
            labelKey = "status.runningPro"
        } else if online && !isZeroMode && partialPerm {
            dotColor = .orange
            labelKey = "status.partialPerm"
        } else if online && !isZeroMode && !fullPerm {
            dotColor = .orange
            labelKey = "status.waitPerm"
        } else {
            dotColor = online ? .orange : .red
            labelKey = "status.stopped"
        }

        return HStack(spacing: 6) {
            Circle()
                .fill(dotColor)
                .frame(width: 8, height: 8)
            Text(store.t(labelKey))
                .font(.system(size: 11.5, weight: .medium))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(dotColor.opacity(0.13))
        .cornerRadius(12)
    }

    private var topPermissionBanner: some View {
        let partial = store.telemetry.hasPartialChooseAppsOnlyPermission
        return HStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 16))
                .foregroundColor(.orange)
            Text(partial
                 ? "当前处于「双轴增强钩子模式」但仅开启了受限「选取 App」：请改为「覆盖系统保护」，或切回免权限的「零钩子触控感应模式」。"
                 : "当前处于「双轴增强钩子模式」：点击右侧按钮前往系统设置授权，或切回免权限的「零钩子触控感应模式」。")
                .font(.system(size: 12, weight: .medium))
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button("前往授权设置…") {
                store.selectedTab = .bluePill
                DeploymentManager.runOneClickOverrideGuidedSetup(resetStaleFirst: false)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.orange.opacity(0.11))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(Color.orange.opacity(0.55), lineWidth: 1.2)
        )
    }

    private var tabSelectorBar: some View {
        HStack(spacing: 7) {
            tabButton(.devices, icon: "magicmouse", titleKey: "tab.devices")
            tabButton(.bluePill, icon: "slider.horizontal.2.square.on.square", titleKey: "tab.bluepill")
            tabButton(.testPad, icon: "arrow.up.and.down.and.arrow.left.and.right", titleKey: "tab.testpad")
            tabButton(.system, icon: "arrow.triangle.2.circlepath.circle", titleKey: "tab.system")
        }
        .padding(.horizontal, 18)
    }

    private func tabButton(_ tab: SettingsTab, icon: String, titleKey: String) -> some View {
        let selected = (store.selectedTab == tab)
        return Button(action: {
            store.selectedTab = tab
            store.confirmUninstallArmed = false
        }) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 11.5, weight: .semibold))
                Text(store.t(titleKey))
                    .font(.system(size: 11.5, weight: selected ? .semibold : .regular))
                    .lineLimit(1)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity)
            .background(selected ? Color.accentColor : Color.secondary.opacity(0.10))
            .foregroundColor(selected ? .white : .primary)
            .cornerRadius(8)
        }
        .buttonStyle(.plain)
    }

    // MARK: - Shared Engine Architecture Card

    private var engineArchitectureCard: some View {
        let isZero = (store.config.engineMode == .zeroCapsuleNative)
        return cardContainer(highlighted: isZero && store.telemetry.zeroCapsuleActive) {
            VStack(alignment: .leading, spacing: 11) {
                HStack {
                    Label(store.t("engine.card.title"), systemImage: isZero ? "sparkles" : "cpu.fill")
                        .font(.system(size: 13, weight: .bold))
                    Spacer()
                    Picker("", selection: Binding(
                        get: { store.config.engineMode },
                        set: { newMode in
                            store.config.engineMode = newMode
                            store.commitConfigChange()
                            if newMode == .zeroCapsuleNative {
                                DeploymentManager.purgeOverridePermissionsForZeroCapsuleMode()
                            }
                        }
                    )) {
                        Text(store.t("engine.mode.zero")).tag(ScrollEngineMode.zeroCapsuleNative)
                        Text(store.t("engine.mode.pro")).tag(ScrollEngineMode.proEventTap)
                    }
                    .labelsHidden()
                    .frame(maxWidth: 420)
                }

                if isZero {
                    Text(store.t("engine.zero.desc"))
                        .font(.system(size: 11.5))
                        .foregroundColor(.secondary)
                        .lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)

                    // Live Trackpad Contact & Active Direction Banner
                    HStack(spacing: 10) {
                        Circle()
                            .fill(store.telemetry.trackpadCurrentlyTouching ? Color.accentColor : Color.green)
                            .frame(width: 9, height: 9)
                        Text(store.telemetry.trackpadCurrentlyTouching
                             ? store.t("engine.zero.touchLive")
                             : store.t("engine.zero.mouseIdle"))
                            .font(.system(size: 12, weight: .semibold))
                        Spacer()
                        Text("\(store.t("engine.zero.trackpads")): \(store.telemetry.trackpadHardwareCount)")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundColor(.secondary)
                    }
                    .padding(9)
                    .background(Color.accentColor.opacity(0.08))
                    .cornerRadius(8)

                    HStack(spacing: 16) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(store.t("engine.zero.mouseDir"))
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundColor(.secondary)
                            Picker("", selection: Binding(
                                get: { store.config.zeroCapsuleMouseNatural },
                                set: { val in
                                    store.config.zeroCapsuleMouseNatural = val
                                    store.commitConfigChange()
                                }
                            )) {
                                Text(store.t("mode.classic")).tag(false)
                                Text(store.t("mode.natural")).tag(true)
                            }
                            .labelsHidden()
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            Text(store.t("engine.zero.trackpadDir"))
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundColor(.secondary)
                            Picker("", selection: Binding(
                                get: { store.config.zeroCapsuleTrackpadNatural },
                                set: { val in
                                    store.config.zeroCapsuleTrackpadNatural = val
                                    store.commitConfigChange()
                                }
                            )) {
                                Text(store.t("mode.natural")).tag(true)
                                Text(store.t("mode.classic")).tag(false)
                            }
                            .labelsHidden()
                        }
                    }

                    HStack(spacing: 8) {
                        Text(store.t("engine.zero.coast"))
                            .font(.system(size: 11.5))
                            .foregroundColor(.secondary)
                        Slider(value: Binding(
                            get: { store.config.trackpadCoastHoldSeconds },
                            set: { v in
                                store.config.trackpadCoastHoldSeconds = (v * 20).rounded() / 20
                                store.commitConfigChange()
                            }
                        ), in: 0.35...2.50)
                        Text(String(format: "%.2fs", store.config.trackpadCoastHoldSeconds))
                            .font(.system(size: 11.5, design: .monospaced))
                            .frame(width: 48, alignment: .trailing)
                    }

                    if store.telemetry.permissionGranted {
                        Button(action: {
                            DeploymentManager.purgeOverridePermissionsForZeroCapsuleMode()
                        }) {
                            Label(store.t("engine.zero.purgePerm"), systemImage: "checkmark.seal.fill")
                        }
                        .controlSize(.small)
                    }
                }
            }
        }
    }

    // MARK: - Tab 1: Engine & Device Profiles

    private var devicesTabContent: some View {
        VStack(alignment: .leading, spacing: 13) {
            masterSettingsCard
            engineArchitectureCard

            if store.config.engineMode == .proEventTap {
                if !store.telemetry.detectedPeerDrivers.isEmpty {
                    peerDriverConflictCard
                }

                let profiles = store.sortedProfiles
                if profiles.isEmpty {
                    cardContainer {
                        HStack(spacing: 10) {
                            Image(systemName: "hand.draw")
                                .font(.system(size: 18))
                                .foregroundColor(.secondary)
                            Text(store.t("devices.empty"))
                                .font(.system(size: 12.5))
                                .foregroundColor(.secondary)
                        }
                        .padding(.vertical, 6)
                    }
                } else {
                    ForEach(profiles) { profile in
                        deviceProfileCard(profile, allProfiles: profiles)
                    }
                }
            }
        }
    }

    private var masterSettingsCard: some View {
        cardContainer {
            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    Toggle(store.t("master.enable"), isOn: Binding(
                        get: { store.config.masterEnabled },
                        set: { val in
                            store.config.masterEnabled = val
                            store.commitConfigChange()
                            if val && !store.telemetry.isDaemonOnline {
                                DeploymentManager.startOrRestartDaemonAsync()
                            }
                        }
                    ))
                    .font(.system(size: 13, weight: .semibold))

                    Spacer()

                    HStack(spacing: 6) {
                        Text(store.t("master.language"))
                            .font(.system(size: 11.5))
                            .foregroundColor(.secondary)
                        Picker("", selection: Binding(
                            get: { store.config.language },
                            set: { lang in
                                store.config.language = lang
                                store.commitConfigChange()
                            }
                        )) {
                            Text(store.t("lang.system")).tag(AppLanguage.system)
                            Text("简体中文").tag(AppLanguage.zhHans)
                            Text("繁體中文").tag(AppLanguage.zhHant)
                            Text("English").tag(AppLanguage.en)
                            Text("日本語").tag(AppLanguage.ja)
                        }
                        .labelsHidden()
                        .frame(width: 120)
                    }
                }

                Toggle(store.t("master.login"), isOn: Binding(
                    get: { store.config.launchAtLogin },
                    set: { val in
                        store.config.launchAtLogin = val
                        store.commitConfigChange()
                        DispatchQueue.global(qos: .userInitiated).async {
                            _ = DeploymentManager.syncLaunchAgent(enabled: val, startNow: val)
                        }
                    }
                ))
                .font(.system(size: 12))

                if store.config.engineMode == .proEventTap {
                    Toggle(store.t("master.passthrough"), isOn: Binding(
                        get: { store.config.passthroughThirdPartyAppEvents },
                        set: { val in
                            store.config.passthroughThirdPartyAppEvents = val
                            store.commitConfigChange()
                        }
                    ))
                    .font(.system(size: 12))
                }

                Toggle(store.t("master.menubar"), isOn: Binding(
                    get: { store.config.showMenuBarIcon },
                    set: { val in
                        store.config.showMenuBarIcon = val
                        store.commitConfigChange()
                    }
                ))
                .font(.system(size: 12))
            }
        }
    }

    private var peerDriverConflictCard: some View {
        let names = store.telemetry.detectedPeerDrivers.map { $0.name }.joined(separator: " / ")
        return cardContainer {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Image(systemName: "shield.lefthalf.filled")
                        .foregroundColor(.blue)
                    Text("\(store.t("conflict.banner")) \(names)")
                        .font(.system(size: 12, weight: .semibold))
                }
                Text(store.t("conflict.desc"))
                    .font(.system(size: 11.5))
                    .foregroundColor(.secondary)
            }
        }
    }

    private func deviceProfileCard(_ profile: DeviceScrollProfile, allProfiles: [DeviceScrollProfile]) -> some View {
        let recentlyActive = (store.telemetry.lastActiveDeviceKey == profile.key)
            && (Date().timeIntervalSince1970 - store.telemetry.lastEventTimestamp < 3.5)
        let otherDevices = allProfiles.filter { $0.key != profile.key && $0.category == profile.category }
        let linkedTarget = profile.linkedProfileKey.flatMap { store.config.profiles[$0] }

        return cardContainer(highlighted: recentlyActive) {
            VStack(alignment: .leading, spacing: 11) {
                HStack(spacing: 9) {
                    Image(systemName: iconForCategory(profile.category))
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundColor(.accentColor)
                        .frame(width: 24)

                    TextField(profile.reportedName, text: Binding(
                        get: { profile.customName ?? "" },
                        set: { newName in
                            store.updateProfile(profile.key) { p in
                                let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
                                p.customName = trimmed.isEmpty ? nil : newName
                            }
                        }
                    ))
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12.5, weight: .semibold))
                    .frame(maxWidth: 195)

                    Text(categoryTitle(profile.category))
                        .font(.system(size: 10.5, weight: .medium))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.accentColor.opacity(0.12))
                        .cornerRadius(4)

                    if !profile.transport.isEmpty {
                        Text(profile.transport)
                            .font(.system(size: 10.5, design: .monospaced))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.secondary.opacity(0.12))
                            .cornerRadius(4)
                    }

                    if profile.vendorID != 0 || profile.productID != 0 {
                        Text(String(format: "%04X:%04X", profile.vendorID, profile.productID))
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundColor(.secondary)
                    }

                    Spacer()

                    Button(action: {
                        store.removeProfile(profile.key)
                    }) {
                        Image(systemName: "trash")
                            .font(.system(size: 12))
                            .foregroundColor(.secondary)
                    }
                    .buttonStyle(.borderless)
                    .help(store.t("device.remove"))
                }

                if profile.category == .mouse && !otherDevices.isEmpty {
                    HStack(spacing: 8) {
                        Image(systemName: "link")
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                        Text(store.t("device.link"))
                            .font(.system(size: 11.5))
                            .foregroundColor(.secondary)
                        Picker("", selection: Binding(
                            get: { profile.linkedProfileKey ?? "" },
                            set: { newLink in
                                store.updateProfile(profile.key) { p in
                                    p.linkedProfileKey = newLink.isEmpty ? nil : newLink
                                }
                            }
                        )) {
                            Text(store.t("device.link.none")).tag("")
                            ForEach(otherDevices) { candidate in
                                Text("\(candidate.displayName) (\(candidate.transport))").tag(candidate.key)
                            }
                        }
                        .labelsHidden()
                        .frame(maxWidth: 230)
                    }
                }

                if let target = linkedTarget {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.turn.down.right")
                            .foregroundColor(.accentColor)
                        Text("\(store.t("device.linked.badge")) \(target.displayName) (\(target.transport))")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(.accentColor)
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.accentColor.opacity(0.08))
                    .cornerRadius(6)
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Label(store.t("device.v.title"), systemImage: "arrow.up.and.down.circle.fill")
                                .font(.system(size: 12, weight: .semibold))
                            Spacer()
                            Picker(store.t("device.v.mode"), selection: Binding(
                                get: { profile.verticalMode },
                                set: { mode in
                                    store.updateProfile(profile.key) { $0.verticalMode = mode }
                                }
                            )) {
                                if profile.category == .mouse || profile.category == .trackpad {
                                    Text(store.t("mode.natural")).tag(VerticalScrollMode.natural)
                                    Text(store.t("mode.classic")).tag(VerticalScrollMode.classic)
                                }
                                Text(store.t("mode.reversed")).tag(VerticalScrollMode.reversed)
                                Text(store.t("mode.unchanged")).tag(VerticalScrollMode.unchanged)
                            }
                            .labelsHidden()
                            .frame(width: 210)
                        }

                        if profile.category == .mouse {
                            HStack(spacing: 8) {
                                Text(store.t("device.v.speed"))
                                    .font(.system(size: 11.5))
                                    .foregroundColor(.secondary)
                                    .frame(width: 90, alignment: .leading)
                                Slider(value: Binding(
                                    get: { profile.verticalSpeedMultiplier },
                                    set: { v in
                                        store.updateProfile(profile.key) { $0.verticalSpeedMultiplier = (v * 20).rounded() / 20 }
                                    }
                                ), in: 0.25...4.0)
                                Text(String(format: "%.2fx", profile.verticalSpeedMultiplier))
                                    .font(.system(size: 11.5, design: .monospaced))
                                    .frame(width: 44, alignment: .trailing)
                                Button("1.0x") {
                                    store.updateProfile(profile.key) { $0.verticalSpeedMultiplier = 1.0 }
                                }
                                .controlSize(.small)
                            }

                            HStack(spacing: 12) {
                                Toggle(store.t("device.v.smooth"), isOn: Binding(
                                    get: { profile.smoothVerticalEnabled },
                                    set: { v in
                                        store.updateProfile(profile.key) { $0.smoothVerticalEnabled = v }
                                    }
                                ))
                                .font(.system(size: 11.5))

                                Spacer()

                                Toggle(store.t("device.v.step"), isOn: Binding(
                                    get: { profile.verticalStepEnabled },
                                    set: { v in
                                        store.updateProfile(profile.key) { $0.verticalStepEnabled = v }
                                    }
                                ))
                                .font(.system(size: 11.5))

                                if profile.verticalStepEnabled {
                                    Stepper(value: Binding(
                                        get: { profile.verticalStepLines },
                                        set: { lines in
                                            store.updateProfile(profile.key) { $0.verticalStepLines = lines }
                                        }
                                    ), in: 1...30) {
                                        Text("\(profile.verticalStepLines)")
                                            .font(.system(size: 11.5, design: .monospaced))
                                    }
                                }
                            }
                        }
                    }
                    .padding(10)
                    .background(Color.secondary.opacity(0.06))
                    .cornerRadius(8)

                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Label(store.t("device.h.title"), systemImage: "arrow.left.and.right.circle.fill")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundColor(.accentColor)
                            Spacer()
                            Picker(store.t("device.h.mode"), selection: Binding(
                                get: { profile.horizontalMode },
                                set: { mode in
                                    store.updateProfile(profile.key) { $0.horizontalMode = mode }
                                }
                            )) {
                                Text(store.t("mode.unchanged")).tag(HorizontalScrollMode.unchanged)
                                Text(store.t("mode.reversed")).tag(HorizontalScrollMode.reversed)
                                Text(store.t("mode.matchVertical")).tag(HorizontalScrollMode.matchVertical)
                            }
                            .labelsHidden()
                            .frame(width: 210)
                        }

                        if profile.category == .mouse {
                            HStack(spacing: 6) {
                                Text(store.t("device.h.speed"))
                                    .font(.system(size: 11.5))
                                    .foregroundColor(.secondary)
                                    .frame(width: 90, alignment: .leading)
                                Slider(value: Binding(
                                    get: { profile.sideWheelSpeedMultiplier },
                                    set: { v in
                                        store.updateProfile(profile.key) { $0.sideWheelSpeedMultiplier = (v * 20).rounded() / 20 }
                                    }
                                ), in: 0.25...5.0)
                                Text(String(format: "%.2fx", profile.sideWheelSpeedMultiplier))
                                    .font(.system(size: 11.5, design: .monospaced))
                                    .frame(width: 44, alignment: .trailing)

                                ForEach([1.0, 1.5, 2.5], id: \.self) { preset in
                                    Button(String(format: "%.1fx", preset)) {
                                        store.updateProfile(profile.key) { $0.sideWheelSpeedMultiplier = preset }
                                    }
                                    .controlSize(.small)
                                }
                            }

                            Toggle(store.t("device.h.smooth"), isOn: Binding(
                                get: { profile.smoothSideWheelEnabled },
                                set: { v in
                                    store.updateProfile(profile.key) { $0.smoothSideWheelEnabled = v }
                                }
                            ))
                            .font(.system(size: 11.5))

                            Toggle(store.t("device.h.shiftsplit"), isOn: Binding(
                                get: { profile.separateShiftScroll },
                                set: { v in
                                    store.updateProfile(profile.key) { $0.separateShiftScroll = v }
                                }
                            ))
                            .font(.system(size: 11.5))
                        }
                    }
                    .padding(10)
                    .background(Color.accentColor.opacity(0.07))
                    .cornerRadius(8)
                }
            }
        }
    }

    // MARK: - Tab 2: Mode, Official Permissions & Event-Tap Transparency Audit

    private var modeAndPermissionsTabContent: some View {
        let isZero = (store.config.engineMode == .zeroCapsuleNative)
        let fullPerm = store.telemetry.hasFullOverridePermission && store.telemetry.eventTapActive
        let partialPerm = store.telemetry.hasPartialChooseAppsOnlyPermission

        return VStack(alignment: .leading, spacing: 13) {
            engineArchitectureCard

            if isZero {
                cardContainer(highlighted: true) {
                    HStack(spacing: 10) {
                        Image(systemName: "checkmark.shield.fill")
                            .font(.system(size: 18))
                            .foregroundColor(.green)
                        Text(store.t("engine.zero.noPermNeeded"))
                            .font(.system(size: 12.5, weight: .medium))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            } else {
                cardContainer(highlighted: fullPerm) {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 8) {
                            Image(systemName: fullPerm ? "checkmark.circle.fill" : "1.circle.fill")
                                .font(.system(size: 18, weight: .semibold))
                                .foregroundColor(fullPerm ? .green : .accentColor)
                            Text(fullPerm
                                 ? "✓ 系统滚轮权限已就绪 · 双轴增强钩子运行中"
                                 : (partialPerm ? "需要切换为完整的「覆盖系统保护」模式" : "开启双轴增强钩子权限（官方系统设置）"))
                                .font(.system(size: 13.5, weight: .bold))
                        }

                        Text("提示：macOS 27.3+ 会为所有挂载 CGEventTap 事件钩子的软件显示「Accessing Keyboard and Mouse」。如果你希望完全不挂载任何键鼠钩子、菜单栏彻底不出现该提示，请将上方模式切换回默认的「零钩子触控感应模式」。")
                            .font(.system(size: 11.5))
                            .foregroundColor(.secondary)
                            .lineSpacing(2)
                            .fixedSize(horizontal: false, vertical: true)

                        if !fullPerm {
                            HStack(spacing: 12) {
                                Button(action: {
                                    DeploymentManager.runOneClickOverrideGuidedSetup(resetStaleFirst: false)
                                }) {
                                    Label("打开官方「系统与 App 保护覆盖」设置…", systemImage: "gearshape.fill")
                                        .padding(.horizontal, 6)
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.regular)

                                Button("重置旧授权记录并重新打开") {
                                    DeploymentManager.runOneClickOverrideGuidedSetup(resetStaleFirst: true)
                                }
                                .buttonStyle(.link)
                                .font(.system(size: 11.5))
                            }
                        } else {
                            Button("打开官方「系统与 App 保护覆盖」设置…") {
                                DeploymentManager.openProtectionOverrideSettings()
                            }
                            .controlSize(.small)
                        }
                    }
                }
            }

            // Read-Only Live Event-Tap Transparency Audit & Certificate Anchor
            cardContainer {
                VStack(alignment: .leading, spacing: 9) {
                    HStack(spacing: 7) {
                        Image(systemName: "waveform.badge.magnifyingglass")
                            .foregroundColor(.accentColor)
                        Text(store.t("bluepill.taps.title"))
                            .font(.system(size: 12.5, weight: .bold))
                        Spacer()
                        Image(systemName: store.telemetry.isAnchoredCertificate ? "lock.shield.fill" : "signature")
                            .foregroundColor(store.telemetry.isAnchoredCertificate ? .green : .orange)
                        Text(store.telemetry.codeSigningAuthority)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundColor(.secondary)
                    }

                    if store.telemetry.activeSystemEventTaps.isEmpty {
                        Text(store.t("bluepill.taps.empty"))
                            .font(.system(size: 11.5))
                            .foregroundColor(.secondary)
                    } else {
                        ForEach(store.telemetry.activeSystemEventTaps) { tap in
                            HStack(spacing: 8) {
                                Circle()
                                    .fill(tap.scrollWheelOnly ? Color.green : Color.secondary)
                                    .frame(width: 7, height: 7)
                                Text("\(tap.appName)  (\(tap.bundleID))")
                                    .font(.system(size: 11.5, weight: .semibold))
                                Spacer()
                                Text(tap.scrollWheelOnly ? store.t("bluepill.taps.scrollOnly") : store.t("bluepill.taps.broad"))
                                    .font(.system(size: 11))
                                    .foregroundColor(tap.scrollWheelOnly ? .green : .secondary)
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Tab 3: Live Dual-Axis Scroll Test Pad

    private var testPadTabContent: some View {
        VStack(alignment: .leading, spacing: 13) {
            cardContainer {
                VStack(alignment: .leading, spacing: 11) {
                    HStack {
                        Text(store.t("testpad.title"))
                            .font(.system(size: 12.5, weight: .semibold))
                        Spacer()
                        Button(store.t("testpad.reset")) {
                            store.resetTestPad()
                        }
                        .controlSize(.small)
                    }

                    HStack(spacing: 16) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(store.t("testpad.lastDevice"))
                                .font(.system(size: 11))
                                .foregroundColor(.secondary)
                            Text(store.telemetry.lastActiveDeviceName ?? "—")
                                .font(.system(size: 12.5, weight: .semibold))
                        }

                        VStack(alignment: .leading, spacing: 2) {
                            Text(store.t("testpad.channel"))
                                .font(.system(size: 11))
                                .foregroundColor(.secondary)
                            Text(channelDescription(store.telemetry.lastScrollChannel))
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundColor(.accentColor)
                        }

                        Spacer()

                        Text(String(format: "ΔX: %+.1f pt   ΔY: %+.1f pt", store.testPadAccumX, store.testPadAccumY))
                            .font(.system(size: 11.5, design: .monospaced))
                    }

                    ZStack {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Color.secondary.opacity(0.08))
                            .frame(height: 210)

                        Rectangle()
                            .fill(Color.secondary.opacity(0.18))
                            .frame(width: 1, height: 190)
                        Rectangle()
                            .fill(Color.secondary.opacity(0.18))
                            .frame(width: 320, height: 1)

                        Circle()
                            .fill(Color.accentColor)
                            .frame(width: 24, height: 24)
                            .shadow(radius: 3)
                            .offset(x: store.testPadOffsetX, y: store.testPadOffsetY)

                        InteractiveScrollCaptureBox { dx, dy in
                            store.recordLocalTestPadScroll(dx: dx, dy: dy)
                        }
                        .frame(maxWidth: .infinity, maxHeight: 210)
                    }
                }
            }
        }
    }

    // MARK: - Tab 4: OTA Self-Updater & Clean Uninstaller

    private var systemMaintenanceTabContent: some View {
        VStack(alignment: .leading, spacing: 13) {
            cardContainer {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        Image(systemName: "arrow.down.circle.fill")
                            .foregroundColor(.accentColor)
                        Text(store.t("ota.title"))
                            .font(.system(size: 13, weight: .bold))
                        Spacer()
                        Text("\(store.t("ota.current")): v\(store.telemetry.daemonVersion)")
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundColor(.secondary)
                    }

                    HStack(spacing: 8) {
                        Text(store.t("ota.repo"))
                            .font(.system(size: 12))
                            .foregroundColor(.secondary)
                        TextField("1To-5at0sh1/ScrollAxis", text: Binding(
                            get: { store.config.githubRepo },
                            set: { slug in
                                store.config.githubRepo = slug
                                store.commitConfigChange()
                            }
                        ))
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12, design: .monospaced))
                    }

                    HStack(spacing: 10) {
                        Button(store.t("ota.check")) {
                            if store.telemetry.isDaemonOnline {
                                SharedStorage.shared.sendDaemonCommand("checkOTA")
                            } else {
                                OTAUpdater.shared.checkAndOptionallyInstall(installImmediately: false)
                            }
                        }
                        .disabled(store.otaStatus.checking || store.otaStatus.downloading)

                        if store.otaStatus.updateAvailable {
                            Button(store.t("ota.install")) {
                                if store.telemetry.isDaemonOnline {
                                    SharedStorage.shared.sendDaemonCommand("installOTA")
                                } else {
                                    OTAUpdater.shared.checkAndOptionallyInstall(installImmediately: true)
                                }
                            }
                            .disabled(store.otaStatus.downloading)
                        }
                    }

                    if store.otaStatus.downloading {
                        ProgressView(value: store.otaStatus.downloadProgress, total: 1.0)
                    }

                    if !store.otaStatus.statusMessage.isEmpty {
                        Text(store.otaStatus.statusMessage)
                            .font(.system(size: 12))
                            .foregroundColor(store.otaStatus.updateAvailable ? .accentColor : .secondary)
                    }
                }
            }

            cardContainer {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Image(systemName: "gearshape.2.fill")
                            .foregroundColor(.accentColor)
                        Text(store.t("prefpane.title"))
                            .font(.system(size: 12.5, weight: .semibold))
                    }
                    Text(store.prefPanePath)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundColor(.secondary)
                    HStack(spacing: 10) {
                        Button(store.t("prefpane.reinstall")) {
                            _ = DeploymentManager.installOrUpdatePrefPane(force: true)
                            store.reloadRuntimeState(force: true)
                        }
                        .controlSize(.small)

                        Button("在系统设置中查看 ScrollAxis 席位") {
                            _ = DeploymentManager.openInSystemSettings()
                        }
                        .controlSize(.small)
                    }
                }
            }

            cardContainer {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        Image(systemName: "trash.circle.fill")
                            .foregroundColor(.red)
                        Text(store.t("uninstall.title"))
                            .font(.system(size: 13, weight: .bold))
                    }
                    Text(store.t("uninstall.desc"))
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)

                    if !store.confirmUninstallArmed {
                        Button(role: .destructive, action: {
                            store.confirmUninstallArmed = true
                        }) {
                            Text(store.t("uninstall.btn"))
                        }
                    } else {
                        HStack(spacing: 10) {
                            Button(role: .destructive, action: {
                                DeploymentManager.performCleanUninstall()
                            }) {
                                Text(store.t("uninstall.confirm"))
                            }
                            Button(store.t("uninstall.cancel")) {
                                store.confirmUninstallArmed = false
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - Helpers

    private func cardContainer<Content: View>(highlighted: Bool = false, @ViewBuilder content: () -> Content) -> some View {
        content()
            .padding(13)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(Color(NSColor.controlBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .stroke(highlighted ? Color.green.opacity(0.75) : Color.secondary.opacity(0.18), lineWidth: highlighted ? 1.5 : 1.0)
            )
    }

    private func iconForCategory(_ cat: DeviceCategory) -> String {
        switch cat {
        case .trackpad: return "rectangle.and.hand.point.up.left.fill"
        case .mouse: return "computermouse.fill"
        case .app: return "app.connected.to.app.below.fill"
        case .other: return "sparkles.tv"
        }
    }

    private func categoryTitle(_ cat: DeviceCategory) -> String {
        switch cat {
        case .trackpad: return store.t("device.trackpad")
        case .mouse: return store.t("device.mouse")
        case .app: return store.t("device.app")
        case .other: return store.t("device.other")
        }
    }

    private func channelDescription(_ ch: LastScrollChannel) -> String {
        store.t("channel.\(ch.rawValue)")
    }
}
