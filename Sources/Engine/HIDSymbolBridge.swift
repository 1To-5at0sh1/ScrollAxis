import ApplicationServices
import CoreGraphics
import Darwin
import Foundation

public struct ProtectionOverrideTrustState {
    /// `true` if `AXIsProcessTrusted()` is true (granted either scoped `Choose Apps` or full `Override System Protections`).
    public let anyAXTrusted: Bool
    /// `true` ONLY when full `Override System Protections` (all applications) is granted on macOS 27.3+ (or full AX on macOS 14–27.2).
    public let allAppsOverrideTrusted: Bool
}

/// Dynamic runtime resolver for CoreGraphics <-> IOHIDEvent and macOS 27.3+ `HIServices` symbols so ScrollAxis compiles cleanly
/// with standard macOS Command Line Tools (`swiftc`) across SDK versions without private headers or dyld launch fragility.
public enum HIDSymbolBridge {
    public static let fieldScrollX: UInt32 = (6 << 16) | 0
    public static let fieldScrollY: UInt32 = (6 << 16) | 1

    private typealias CopyIOHIDEventFn = @convention(c) (CGEvent) -> UnsafeMutableRawPointer?
    private typealias GetSenderIDFn = @convention(c) (UnsafeMutableRawPointer) -> UInt64
    private typealias GetFloatValueFn = @convention(c) (UnsafeMutableRawPointer, UInt32) -> Double
    private typealias SetFloatValueFn = @convention(c) (UnsafeMutableRawPointer, UInt32, Double) -> Void

    private typealias CreateEventSystemClientFn = @convention(c) (CFAllocator?) -> UnsafeMutableRawPointer?
    private typealias CopyServicesFn = @convention(c) (UnsafeMutableRawPointer) -> Unmanaged<CFArray>?
    private typealias GetRegistryIDFn = @convention(c) (UnsafeRawPointer) -> Unmanaged<CFNumber>?
    private typealias CopyServicePropertyFn = @convention(c) (UnsafeRawPointer, CFString) -> Unmanaged<CFTypeRef>?
    private typealias ProcPidPathFn = @convention(c) (Int32, UnsafeMutableRawPointer, UInt32) -> Int32

    private static let rtldDefault = UnsafeMutableRawPointer(bitPattern: -2)

    private static let copyIOHIDEventFn: CopyIOHIDEventFn? = {
        guard let sym = dlsym(rtldDefault, "CGEventCopyIOHIDEvent") else { return nil }
        return unsafeBitCast(sym, to: CopyIOHIDEventFn.self)
    }()

    private static let getSenderIDFn: GetSenderIDFn? = {
        guard let sym = dlsym(rtldDefault, "IOHIDEventGetSenderID") else { return nil }
        return unsafeBitCast(sym, to: GetSenderIDFn.self)
    }()

    private static let getFloatValueFn: GetFloatValueFn? = {
        guard let sym = dlsym(rtldDefault, "IOHIDEventGetFloatValue") else { return nil }
        return unsafeBitCast(sym, to: GetFloatValueFn.self)
    }()

    private static let setFloatValueFn: SetFloatValueFn? = {
        guard let sym = dlsym(rtldDefault, "IOHIDEventSetFloatValue") else { return nil }
        return unsafeBitCast(sym, to: SetFloatValueFn.self)
    }()

    private static let createClientFn: CreateEventSystemClientFn? = {
        guard let sym = dlsym(rtldDefault, "IOHIDEventSystemClientCreateSimpleClient") else { return nil }
        return unsafeBitCast(sym, to: CreateEventSystemClientFn.self)
    }()

    private static let copyServicesFn: CopyServicesFn? = {
        guard let sym = dlsym(rtldDefault, "IOHIDEventSystemClientCopyServices") else { return nil }
        return unsafeBitCast(sym, to: CopyServicesFn.self)
    }()

    private static let getRegistryIDFn: GetRegistryIDFn? = {
        guard let sym = dlsym(rtldDefault, "IOHIDServiceClientGetRegistryID") else { return nil }
        return unsafeBitCast(sym, to: GetRegistryIDFn.self)
    }()

    private static let copyServicePropertyFn: CopyServicePropertyFn? = {
        guard let sym = dlsym(rtldDefault, "IOHIDServiceClientCopyProperty") else { return nil }
        return unsafeBitCast(sym, to: CopyServicePropertyFn.self)
    }()

    private static let procPidPathFn: ProcPidPathFn? = {
        guard let sym = dlsym(rtldDefault, "proc_pidpath") else { return nil }
        return unsafeBitCast(sym, to: ProcPidPathFn.self)
    }()

    private static let axTargetBundleOptionKey: String? = {
        guard let sym = dlsym(rtldDefault, "kAXTrustedCheckOptionTargetBundleIdentifier") else { return nil }
        guard let cf = sym.assumingMemoryBound(to: Optional<Unmanaged<CFString>>.self).pointee?.takeUnretainedValue() else {
            return nil
        }
        return cf as String
    }()

    private static let axTargetAllAppsValue: CFString? = {
        guard let sym = dlsym(rtldDefault, "kAXTrustedCheckTargetAllApplications") else { return nil }
        return sym.assumingMemoryBound(to: Optional<Unmanaged<CFString>>.self).pointee?.takeUnretainedValue()
    }()

    private static let sharedHIDClient: UnsafeMutableRawPointer? = {
        createClientFn?(kCFAllocatorDefault)
    }()

    /// Accurately distinguishes macOS 27.3+ full `Override System Protections` (`allAppsOverrideTrusted == true`)
    /// from partial `Choose Apps` (`anyAXTrusted == true && allAppsOverrideTrusted == false`) and ungranted (`false, false`).
    public static func checkProtectionOverrideStatus() -> ProtectionOverrideTrustState {
        let anyAX = AXIsProcessTrusted()
        guard anyAX else {
            return ProtectionOverrideTrustState(anyAXTrusted: false, allAppsOverrideTrusted: false)
        }
        if let optKey = axTargetBundleOptionKey, let allVal = axTargetAllAppsValue {
            let opts = [optKey: allVal] as CFDictionary
            let fullAllApps = AXIsProcessTrustedWithOptions(opts)
            return ProtectionOverrideTrustState(anyAXTrusted: true, allAppsOverrideTrusted: fullAllApps)
        }
        return ProtectionOverrideTrustState(anyAXTrusted: true, allAppsOverrideTrusted: true)
    }

    /// Copies the underlying `IOHIDEventRef` (+1 retained; caller must call `releaseHIDEvent`).
    public static func copyHIDEvent(from cgEvent: CGEvent) -> UnsafeMutableRawPointer? {
        copyIOHIDEventFn?(cgEvent)
    }

    public static func releaseHIDEvent(_ hidEvent: UnsafeMutableRawPointer?) {
        guard let hidEvent = hidEvent else { return }
        Unmanaged<CFTypeRef>.fromOpaque(hidEvent).release()
    }

    public static func senderID(of hidEvent: UnsafeMutableRawPointer?) -> UInt64 {
        guard let hidEvent = hidEvent else { return 0 }
        return getSenderIDFn?(hidEvent) ?? 0
    }

    public static func floatValue(of hidEvent: UnsafeMutableRawPointer?, field: UInt32) -> Double {
        guard let hidEvent = hidEvent else { return 0 }
        return getFloatValueFn?(hidEvent, field) ?? 0
    }

    public static func setFloatValue(_ value: Double, of hidEvent: UnsafeMutableRawPointer?, field: UInt32) {
        guard let hidEvent = hidEvent else { return }
        setFloatValueFn?(hidEvent, field, value)
    }

    /// Queries user-space virtual HID services (e.g. Universal Control) when not present in IORegistry.
    public static func copyRemoteHIDServiceProperties(senderID: UInt64, keys: [String]) -> [String: Any]? {
        guard let client = sharedHIDClient,
              let cfArr = copyServicesFn?(client)?.takeRetainedValue() else {
            return nil
        }
        let servicesRef = (cfArr as NSArray) as [AnyObject]
        for serviceObj in servicesRef {
            let servicePtr = Unmanaged.passUnretained(serviceObj).toOpaque()
            if let cfNum = getRegistryIDFn?(servicePtr)?.takeUnretainedValue(),
               (cfNum as NSNumber).uint64Value == senderID {
                var props: [String: Any] = [:]
                for key in keys {
                    if let val = copyServicePropertyFn?(servicePtr, key as CFString)?.takeRetainedValue() {
                        props[key] = val
                    }
                }
                return props
            }
        }
        return nil
    }

    public static func executablePath(forPID pid: Int32) -> String? {
        guard pid > 0, let fn = procPidPathFn else { return nil }
        var buffer = [CChar](repeating: 0, count: 4096)
        let len = buffer.withUnsafeMutableBytes { rawBuf -> Int32 in
            guard let base = rawBuf.baseAddress else { return 0 }
            return fn(pid, base, UInt32(rawBuf.count))
        }
        guard len > 0 else { return nil }
        return String(cString: buffer)
    }
}
