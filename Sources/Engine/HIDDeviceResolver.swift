import Darwin
import Foundation
import IOKit

public struct ResolvedScrollSource {
    public let key: String
    public let category: DeviceCategory
    public let reportedName: String
    public let transport: String
    public let vendorID: Int
    public let productID: Int
    public let bundleOrExecPath: String?
    public let isHardwareHID: Bool
}

/// Maps incoming scroll events to unified physical device identities in `O(1)` dictionary lookup time.
/// Never re-queries XPC `IOHIDEventSystem` repeatedly on the hot `CGEventTap` path.
public final class HIDDeviceResolver {
    private var senderCache: [UInt64: ResolvedScrollSource] = [:]
    private var retriedOnceSenders: Set<UInt64> = []
    private var senderFirstMissTime: [UInt64: UInt64] = [:]
    private var pidCache: [Int32: ResolvedScrollSource] = [:]

    private let propertyKeys: [String] = [
        "Product",
        "Transport",
        "VendorID",
        "ProductID",
        "SerialNumber",
        "HIDScrollAccelerationType"
    ]

    public init() {}

    public func resolve(hidEvent: UnsafeMutableRawPointer?, sourcePID: Int32) -> ResolvedScrollSource {
        if let hidEvent = hidEvent {
            let senderID = HIDSymbolBridge.senderID(of: hidEvent)
            if senderID != 0 {
                return resolveSender(senderID)
            }
            return ResolvedScrollSource(
                key: "device|unidentified",
                category: .mouse,
                reportedName: "Unidentified HID Device",
                transport: "HID",
                vendorID: 0,
                productID: 0,
                bundleOrExecPath: nil,
                isHardwareHID: true
            )
        }

        if sourcePID > 0 {
            return resolvePID(sourcePID)
        }

        return ResolvedScrollSource(
            key: "virtual|sidecar-or-remote",
            category: .other,
            reportedName: "Remote / Sidecar Input",
            transport: "Virtual",
            vendorID: 0,
            productID: 0,
            bundleOrExecPath: nil,
            isHardwareHID: false
        )
    }

    private func resolveSender(_ senderID: UInt64) -> ResolvedScrollSource {
        if let cached = senderCache[senderID] {
            // Allow at most ONE delayed retry (after 2s) if initial plug-in lookup hit pending state, then cache permanently
            if let missNs = senderFirstMissTime[senderID], !retriedOnceSenders.contains(senderID) {
                let nowNs = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
                if nowNs - missNs < 2_000_000_000 {
                    return cached
                }
                retriedOnceSenders.insert(senderID)
            } else {
                return cached
            }
        }

        if let local = lookupLocalIORegistry(senderID: senderID) {
            senderFirstMissTime.removeValue(forKey: senderID)
            senderCache[senderID] = local
            return local
        }

        if let remoteProps = HIDSymbolBridge.copyRemoteHIDServiceProperties(senderID: senderID, keys: propertyKeys) {
            let remote = buildHardwareSource(prefix: "remote", props: remoteProps, trackpadDriver: false)
            senderFirstMissTime.removeValue(forKey: senderID)
            senderCache[senderID] = remote
            return remote
        }

        let fallback = ResolvedScrollSource(
            key: "device|hid-\(String(format: "%llX", senderID))",
            category: .mouse,
            reportedName: "HID Mouse / Input Device",
            transport: "HID",
            vendorID: 0,
            productID: 0,
            bundleOrExecPath: nil,
            isHardwareHID: true
        )
        if senderFirstMissTime[senderID] == nil {
            senderFirstMissTime[senderID] = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        }
        senderCache[senderID] = fallback
        return fallback
    }

    private func lookupLocalIORegistry(senderID: UInt64) -> ResolvedScrollSource? {
        let matchingOpt: CFDictionary? = IORegistryEntryIDMatching(senderID)
        guard let matching = matchingOpt else { return nil }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, matching)
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }

        var props: [String: Any] = [:]
        for key in propertyKeys {
            let unmanagedProp: Unmanaged<CFTypeRef>? = IORegistryEntryCreateCFProperty(
                service,
                key as CFString,
                kCFAllocatorDefault,
                0
            )
            if let cfVal = unmanagedProp?.takeRetainedValue() {
                props[key] = cfVal
            }
        }

        let isTrackpadDriver = conformsToTrackpadDriver(service: service)
        return buildHardwareSource(prefix: "device", props: props, trackpadDriver: isTrackpadDriver)
    }

    private func conformsToTrackpadDriver(service: io_service_t) -> Bool {
        if IOObjectConformsTo(service, "AppleMultitouchTrackpadHIDEventDriver") != 0 {
            return true
        }
        var parent: io_registry_entry_t = 0
        if IORegistryEntryGetParentEntry(service, kIOServicePlane, &parent) == KERN_SUCCESS, parent != 0 {
            defer { IOObjectRelease(parent) }
            if IOObjectConformsTo(parent, "AppleMultitouchTrackpadHIDEventDriver") != 0 {
                return true
            }
        }
        return false
    }

    private func buildHardwareSource(prefix: String, props: [String: Any], trackpadDriver: Bool) -> ResolvedScrollSource {
        let product = (props["Product"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let transport = (props["Transport"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let vendorID = (props["VendorID"] as? NSNumber)?.intValue ?? 0
        let productID = (props["ProductID"] as? NSNumber)?.intValue ?? 0
        let serial = (props["SerialNumber"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let accelType = (props["HIDScrollAccelerationType"] as? String) ?? ""

        let isTrackpad = trackpadDriver
            || accelType == "HIDTrackpadScrollAcceleration"
            || product.localizedCaseInsensitiveContains("Trackpad")

        var keyParts: [String] = [
            prefix,
            escapeField(transport),
            vendorID != 0 ? "\(vendorID)" : "",
            productID != 0 ? "\(productID)" : ""
        ]
        if !serial.isEmpty {
            keyParts.append("sn:\(escapeField(serial))")
        } else {
            keyParts.append(escapeField(product))
        }

        let cleanName: String
        if !product.isEmpty {
            cleanName = product
        } else if isTrackpad {
            cleanName = "Apple Trackpad"
        } else if vendorID != 0 || productID != 0 {
            cleanName = String(format: "USB/BLE Mouse (%04X:%04X)", vendorID, productID)
        } else {
            cleanName = "External Mouse"
        }

        return ResolvedScrollSource(
            key: keyParts.joined(separator: "|"),
            category: isTrackpad ? .trackpad : .mouse,
            reportedName: cleanName,
            transport: transport.isEmpty ? (isTrackpad ? "Internal" : "HID") : transport,
            vendorID: vendorID,
            productID: productID,
            bundleOrExecPath: nil,
            isHardwareHID: true
        )
    }

    private func resolvePID(_ pid: Int32) -> ResolvedScrollSource {
        if let cached = pidCache[pid] {
            return cached
        }
        guard let execPath = HIDSymbolBridge.executablePath(forPID: pid), !execPath.isEmpty else {
            return ResolvedScrollSource(
                key: "app|unknown",
                category: .app,
                reportedName: "Synthetic App Event",
                transport: "Software",
                vendorID: 0,
                productID: 0,
                bundleOrExecPath: nil,
                isHardwareHID: false
            )
        }

        let execURL = URL(fileURLWithPath: execPath)
        let macOSDir = execURL.deletingLastPathComponent()
        let contentsDir = macOSDir.deletingLastPathComponent()
        var identifier = execPath
        var displayName = execURL.lastPathComponent
        var bundlePath = execPath

        if macOSDir.lastPathComponent == "MacOS" && contentsDir.lastPathComponent == "Contents" {
            let appBundleURL = contentsDir.deletingLastPathComponent()
            bundlePath = appBundleURL.path
            if let bundle = Bundle(url: appBundleURL) {
                if let bid = bundle.bundleIdentifier, !bid.isEmpty {
                    identifier = bid
                }
                if let name = (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                    ?? (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String),
                   !name.isEmpty {
                    displayName = name
                } else {
                    displayName = appBundleURL.deletingPathExtension().lastPathComponent
                }
            }
        }

        let resolved = ResolvedScrollSource(
            key: "app|\(escapeField(identifier))",
            category: .app,
            reportedName: displayName,
            transport: "Software",
            vendorID: 0,
            productID: 0,
            bundleOrExecPath: bundlePath,
            isHardwareHID: false
        )
        pidCache[pid] = resolved
        return resolved
    }

    private func escapeField(_ str: String) -> String {
        str.replacingOccurrences(of: "%", with: "%25")
           .replacingOccurrences(of: "|", with: "%7C")
    }
}
