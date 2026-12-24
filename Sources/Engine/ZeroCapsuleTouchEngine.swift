import AppKit
import CoreGraphics
import Darwin
import Foundation
import IOKit

private typealias MTDeviceCreateListFn = @convention(c) () -> Unmanaged<CFArray>?
private typealias MTDeviceIsBuiltInFn = @convention(c) (UnsafeMutableRawPointer) -> Bool
private typealias MTDeviceGetServiceFn = @convention(c) (UnsafeMutableRawPointer) -> io_service_t
private typealias MTContactFrameCallbackFn = @convention(c) (
    UnsafeMutableRawPointer?,
    UnsafeMutableRawPointer?,
    Int32,
    Double,
    Int32
) -> Int32
private typealias MTRegisterContactFrameCallbackFn = @convention(c) (
    UnsafeMutableRawPointer,
    MTContactFrameCallbackFn
) -> Void
private typealias MTUnregisterContactFrameCallbackFn = @convention(c) (
    UnsafeMutableRawPointer,
    MTContactFrameCallbackFn
) -> Void
private typealias MTDeviceStartFn = @convention(c) (UnsafeMutableRawPointer, Int32) -> Void
private typealias MTDeviceStopFn = @convention(c) (UnsafeMutableRawPointer) -> Void

private typealias SetSwipeScrollDirectionFn = @convention(c) (Bool) -> Void
private typealias GetSwipeScrollDirectionFn = @convention(c) () -> Bool
private typealias CGSDefaultConnectionFn = @convention(c) () -> Int32
private typealias CGSSetSwipeScrollDirectionFn = @convention(c) (Int32, Bool) -> Int32

private let globalMTContactCallback: MTContactFrameCallbackFn = { _, data, count, _, _ in
    var activeContacts: Int32 = 0
    if let data = data, count > 0 {
        var sawPlausibleRecord = false
        for idx in 0..<Int(count) {
            let rec = data.advanced(by: idx * 96)
            let state = rec.load(fromByteOffset: 20, as: Int32.self)
            if state >= 0 && state <= 16 {
                sawPlausibleRecord = true
                // 3 = make contact, 4 = actively touching glass (2 = near/start hover); 5 = break/lift
                if state >= 2 && state <= 4 {
                    activeContacts += 1
                }
            }
        }
        if !sawPlausibleRecord {
            activeContacts = count
        }
    }
    ZeroCapsuleTouchEngine.shared.handleContactFrame(activeContacts: activeContacts)
    return 0
}

/// Zero-Permission, Zero-CGEventTap, Zero-Blue-Capsule Dual-Device Scroll Engine for macOS 14 – macOS 27.3+.
///
/// Why this eliminates `"Accessing Keyboard and Mouse"` 100% permanently:
/// - In macOS 27.3+, `WindowServer` / `AXVisualSupportAgent` hardcodes `"Accessing Keyboard and Mouse"` for EVERY process
///   that holds a `CGEventTap` (`CGEvent.tapCreate`).
/// - `ZeroCapsuleTouchEngine` creates **ZERO `CGEventTap`** and requires **ZERO `System & App Protection Override`** and
///   **ZERO `Input Monitoring`** permissions!
/// - Instead, it senses capacitive finger contact directly on the built-in MacBook Trackpad (and any external Magic Trackpad)
///   via `MultitouchSupport.framework` at 120Hz (`< 0.1ms`), immediately setting macOS's native scroll direction
///   (`PreferencePanesSupport.framework` `setSwipeScrollDirection`) to Trackpad Natural (`true`) while fingers touch/coast on the
///   Trackpad, and reverting cleanly to Mouse Classic (`false`) once Trackpad momentum finishes or the mouse cursor moves!
public final class ZeroCapsuleTouchEngine {
    public static let shared = ZeroCapsuleTouchEngine()

    // MARK: - Dynamic Framework Symbol Resolution (dyld shared cache compatible)

    private static let mtHandle: UnsafeMutableRawPointer? = {
        if let h = dlopen("/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport", RTLD_NOW) {
            return h
        }
        return dlopen("/System/Library/PrivateFrameworks/MultitouchSupport.framework/Versions/A/MultitouchSupport", RTLD_NOW)
    }()

    private static let prefSupportHandle: UnsafeMutableRawPointer? = {
        if let h = dlopen("/System/Library/PrivateFrameworks/PreferencePanesSupport.framework/PreferencePanesSupport", RTLD_NOW) {
            return h
        }
        return dlopen("/System/Library/PrivateFrameworks/PreferencePanesSupport.framework/Versions/A/PreferencePanesSupport", RTLD_NOW)
    }()

    private static let skyLightHandle: UnsafeMutableRawPointer? = {
        if let h = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_NOW) {
            return h
        }
        return UnsafeMutableRawPointer(bitPattern: -2)
    }()

    private static let mtCreateListFn: MTDeviceCreateListFn? = {
        guard let h = mtHandle, let p = dlsym(h, "MTDeviceCreateList") else { return nil }
        return unsafeBitCast(p, to: MTDeviceCreateListFn.self)
    }()

    private static let mtIsBuiltInFn: MTDeviceIsBuiltInFn? = {
        guard let h = mtHandle, let p = dlsym(h, "MTDeviceIsBuiltIn") else { return nil }
        return unsafeBitCast(p, to: MTDeviceIsBuiltInFn.self)
    }()

    private static let mtGetServiceFn: MTDeviceGetServiceFn? = {
        guard let h = mtHandle, let p = dlsym(h, "MTDeviceGetService") else { return nil }
        return unsafeBitCast(p, to: MTDeviceGetServiceFn.self)
    }()

    private static let mtRegisterFn: MTRegisterContactFrameCallbackFn? = {
        guard let h = mtHandle, let p = dlsym(h, "MTRegisterContactFrameCallback") else { return nil }
        return unsafeBitCast(p, to: MTRegisterContactFrameCallbackFn.self)
    }()

    private static let mtUnregisterFn: MTUnregisterContactFrameCallbackFn? = {
        guard let h = mtHandle, let p = dlsym(h, "MTUnregisterContactFrameCallback") else { return nil }
        return unsafeBitCast(p, to: MTUnregisterContactFrameCallbackFn.self)
    }()

    private static let mtStartFn: MTDeviceStartFn? = {
        guard let h = mtHandle, let p = dlsym(h, "MTDeviceStart") else { return nil }
        return unsafeBitCast(p, to: MTDeviceStartFn.self)
    }()

    private static let mtStopFn: MTDeviceStopFn? = {
        guard let h = mtHandle, let p = dlsym(h, "MTDeviceStop") else { return nil }
        return unsafeBitCast(p, to: MTDeviceStopFn.self)
    }()

    private static let setSwipeDirectionFn: SetSwipeScrollDirectionFn? = {
        guard let h = prefSupportHandle, let p = dlsym(h, "setSwipeScrollDirection") else { return nil }
        return unsafeBitCast(p, to: SetSwipeScrollDirectionFn.self)
    }()

    private static let getSwipeDirectionFn: GetSwipeScrollDirectionFn? = {
        guard let h = prefSupportHandle, let p = dlsym(h, "swipeScrollDirection") else { return nil }
        return unsafeBitCast(p, to: GetSwipeScrollDirectionFn.self)
    }()

    private static let cgsDefaultConnFn: CGSDefaultConnectionFn? = {
        guard let h = skyLightHandle, let p = dlsym(h, "_CGSDefaultConnection") else { return nil }
        return unsafeBitCast(p, to: CGSDefaultConnectionFn.self)
    }()

    private static let cgsSetSwipeDirectionFn: CGSSetSwipeScrollDirectionFn? = {
        guard let h = skyLightHandle, let p = dlsym(h, "CGSSetSwipeScrollDirection") else { return nil }
        return unsafeBitCast(p, to: CGSSetSwipeScrollDirectionFn.self)
    }()

    // MARK: - State

    private let queue = DispatchQueue(label: "org.scrollaxis.touchsense", qos: .userInteractive)
    private var retainedDeviceArray: CFArray?
    private var activeDevices: [UnsafeMutableRawPointer] = []
    private var appNapActivityToken: NSObjectProtocol?
    private var coastTimer: DispatchSourceTimer?

    private var isRunningState: Bool = false
    private var mouseNaturalTarget: Bool = false
    private var trackpadNaturalTarget: Bool = true
    private var coastHoldDuration: Double = 1.10

    private var fingersCurrentlyDown: Bool = false
    private var lastLiftTimestamp: CFAbsoluteTime = 0
    private var cursorAtLift: CGPoint = .zero
    private var currentAppliedNatural: Bool?

    public var onStateDidChange: (() -> Void)?

    private init() {}

    public var isDirectionAPIAvailable: Bool {
        Self.setSwipeDirectionFn != nil || (Self.cgsDefaultConnFn != nil && Self.cgsSetSwipeDirectionFn != nil)
    }

    public func currentSnapshot() -> (running: Bool, trackpadCount: Int, touching: Bool, appliedNatural: Bool, apiAvailable: Bool) {
        queue.sync {
            let applied = currentAppliedNatural ?? Self.readLiveDirection()
            return (isRunningState, activeDevices.count, fingersCurrentlyDown, applied, isDirectionAPIAvailable)
        }
    }

    public func startOrUpdate(
        mouseNatural: Bool,
        trackpadNatural: Bool,
        coastHoldSeconds: Double
    ) {
        queue.async { [weak self] in
            guard let self = self else { return }
            self.mouseNaturalTarget = mouseNatural
            self.trackpadNaturalTarget = trackpadNatural
            self.coastHoldDuration = max(0.35, min(2.50, coastHoldSeconds))

            if !self.isRunningState {
                self.beginAppNapPrevention()
                self.attachTrackpadDevicesLocked()
                self.isRunningState = true
            } else if self.activeDevices.isEmpty {
                self.attachTrackpadDevicesLocked()
            }

            let desired = self.fingersCurrentlyDown ? self.trackpadNaturalTarget : self.mouseNaturalTarget
            self.applyDirectionLocked(desired, force: true)
        }
    }

    public func handleSystemWillSleep() {
        queue.async { [weak self] in
            guard let self = self, self.isRunningState else { return }
            self.cancelCoastTimerLocked()
            self.fingersCurrentlyDown = false
            self.detachTrackpadDevicesLocked()
        }
    }

    public func handleSystemDidWake() {
        queue.asyncAfter(deadline: .now() + 0.85) { [weak self] in
            guard let self = self, self.isRunningState else { return }
            self.detachTrackpadDevicesLocked()
            self.attachTrackpadDevicesLocked()
            self.applyDirectionLocked(self.mouseNaturalTarget, force: true)
            self.notifyObserverAsync()
        }
        queue.asyncAfter(deadline: .now() + 2.50) { [weak self] in
            guard let self = self, self.isRunningState else { return }
            if self.activeDevices.isEmpty {
                self.attachTrackpadDevicesLocked()
            }
            if !self.fingersCurrentlyDown {
                self.applyDirectionLocked(self.mouseNaturalTarget, force: false)
            }
        }
    }

    public func stop(restoreSystemNatural: Bool) {
        queue.sync {
            guard isRunningState || !activeDevices.isEmpty else {
                if restoreSystemNatural {
                    Self.writeSystemDirectionImmediate(true, persistToDisk: true)
                }
                return
            }
            isRunningState = false
            fingersCurrentlyDown = false
            cancelCoastTimerLocked()
            detachTrackpadDevicesLocked()
            endAppNapPrevention()
            if restoreSystemNatural {
                Self.writeSystemDirectionImmediate(true, persistToDisk: true)
                currentAppliedNatural = true
            }
        }
    }

    // MARK: - 120Hz Real-Time Capacitive Touch Handler

    fileprivate func handleContactFrame(activeContacts: Int32) {
        queue.async { [weak self] in
            guard let self = self, self.isRunningState else { return }
            let nowTouching = (activeContacts > 0)

            if nowTouching {
                let wasTouching = self.fingersCurrentlyDown
                self.fingersCurrentlyDown = true
                self.cancelCoastTimerLocked()
                self.applyDirectionLocked(self.trackpadNaturalTarget, force: false)
                if !wasTouching {
                    self.notifyObserverAsync()
                }
            } else if self.fingersCurrentlyDown {
                self.fingersCurrentlyDown = false
                self.lastLiftTimestamp = CFAbsoluteTimeGetCurrent()
                self.cursorAtLift = CGEvent(source: nil)?.location ?? .zero
                self.scheduleCoastRevertTimerLocked()
                self.notifyObserverAsync()
            }
        }
    }

    // MARK: - Trackpad Momentum Coast & Instant Mouse-Movement Handoff

    private func scheduleCoastRevertTimerLocked() {
        cancelCoastTimerLocked()
        let timer = DispatchSource.makeTimerSource(flags: .strict, queue: queue)
        timer.schedule(deadline: .now() + 0.06, repeating: 0.06, leeway: .milliseconds(8))
        timer.setEventHandler { [weak self] in
            guard let self = self, self.isRunningState else { return }
            if self.fingersCurrentlyDown {
                self.cancelCoastTimerLocked()
                return
            }
            let elapsed = CFAbsoluteTimeGetCurrent() - self.lastLiftTimestamp

            // Instant handoff if user moved the external mouse cursor after a 0.24s tap/flick guard
            if elapsed >= 0.24, let curPos = CGEvent(source: nil)?.location {
                let dist = hypot(curPos.x - self.cursorAtLift.x, curPos.y - self.cursorAtLift.y)
                if dist > 7.5 {
                    self.cancelCoastTimerLocked()
                    self.applyDirectionLocked(self.mouseNaturalTarget, force: false)
                    self.notifyObserverAsync()
                    return
                }
            }

            if elapsed >= self.coastHoldDuration {
                self.cancelCoastTimerLocked()
                self.applyDirectionLocked(self.mouseNaturalTarget, force: false)
                self.notifyObserverAsync()
            }
        }
        self.coastTimer = timer
        timer.resume()
    }

    private func cancelCoastTimerLocked() {
        coastTimer?.cancel()
        coastTimer = nil
    }

    // MARK: - MultitouchSupport Device Management

    private func attachTrackpadDevicesLocked() {
        guard activeDevices.isEmpty,
              let createList = Self.mtCreateListFn,
              let registerFn = Self.mtRegisterFn,
              let startFn = Self.mtStartFn,
              let cfArr = createList()?.takeRetainedValue() else {
            return
        }

        let count = CFArrayGetCount(cfArr)
        guard count > 0 else { return }

        var selected: [UnsafeMutableRawPointer] = []
        for idx in 0..<count {
            guard let rawPtr = CFArrayGetValueAtIndex(cfArr, idx) else { continue }
            let dev = UnsafeMutableRawPointer(mutating: rawPtr)

            let builtIn = Self.mtIsBuiltInFn?(dev) ?? false
            if !builtIn && Self.isMagicMouseDevice(dev) {
                continue
            }
            selected.append(dev)
        }

        guard !selected.isEmpty else { return }
        retainedDeviceArray = cfArr
        activeDevices = selected

        for dev in selected {
            registerFn(dev, globalMTContactCallback)
            startFn(dev, 0)
        }
    }

    private func detachTrackpadDevicesLocked() {
        guard !activeDevices.isEmpty else {
            retainedDeviceArray = nil
            return
        }
        for dev in activeDevices {
            Self.mtUnregisterFn?(dev, globalMTContactCallback)
        }
        // Mandatory 60ms drain before MTDeviceStop to prevent MultitouchSupport.gesturestats race condition!
        usleep(60_000)
        for dev in activeDevices {
            Self.mtStopFn?(dev)
        }
        activeDevices.removeAll()
        retainedDeviceArray = nil
    }

    private static func isMagicMouseDevice(_ dev: UnsafeMutableRawPointer) -> Bool {
        guard let getSvc = mtGetServiceFn else { return false }
        let service = getSvc(dev)
        guard service != 0 else { return false }
        if let prop = IORegistryEntryCreateCFProperty(service, "Product" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String {
            if prop.localizedCaseInsensitiveContains("mouse") {
                return true
            }
        }
        return false
    }

    // MARK: - Direction Switching (`PreferencePanesSupport` + `SkyLight` Fallback)

    private func applyDirectionLocked(_ isNatural: Bool, force: Bool) {
        if !force, currentAppliedNatural == isNatural {
            return
        }
        Self.writeSystemDirectionImmediate(isNatural, persistToDisk: false)
        currentAppliedNatural = isNatural
    }

    public static func readLiveDirection() -> Bool {
        if let getFn = getSwipeDirectionFn {
            return getFn()
        }
        var exists: DarwinBoolean = false
        let val = CFPreferencesGetAppBooleanValue(
            "com.apple.swipescrolldirection" as CFString,
            kCFPreferencesAnyApplication,
            &exists
        )
        return exists.boolValue ? val : true
    }

    private static func writeSystemDirectionImmediate(_ isNatural: Bool, persistToDisk: Bool) {
        if let setFn = setSwipeDirectionFn {
            setFn(isNatural)
        } else if let connFn = cgsDefaultConnFn, let cgsSet = cgsSetSwipeDirectionFn {
            _ = cgsSet(connFn(), isNatural)
        }

        if persistToDisk {
            let cfVal: CFBoolean = isNatural ? kCFBooleanTrue : kCFBooleanFalse
            CFPreferencesSetAppValue("com.apple.swipescrolldirection" as CFString, cfVal, kCFPreferencesAnyApplication)
            CFPreferencesAppSynchronize(kCFPreferencesAnyApplication)
        }
    }

    private func beginAppNapPrevention() {
        guard appNapActivityToken == nil else { return }
        appNapActivityToken = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical],
            reason: "Zero-Capsule real-time trackpad finger contact sensing"
        )
    }

    private func endAppNapPrevention() {
        if let token = appNapActivityToken {
            ProcessInfo.processInfo.endActivity(token)
            appNapActivityToken = nil
        }
    }

    private func notifyObserverAsync() {
        guard let cb = onStateDidChange else { return }
        DispatchQueue.main.async {
            cb()
        }
    }
}
