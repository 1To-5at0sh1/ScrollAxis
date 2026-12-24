import Foundation

public enum SharedPaths {
    public static var appSupportDirectory: URL {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return home.appendingPathComponent("Library/Application Support/ScrollAxis", isDirectory: true)
    }

    public static var configFileURL: URL {
        appSupportDirectory.appendingPathComponent("config.json", isDirectory: false)
    }

    public static var telemetryFileURL: URL {
        appSupportDirectory.appendingPathComponent("telemetry.json", isDirectory: false)
    }

    public static var userPrefPaneDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/PreferencePanes", isDirectory: true)
    }

    public static var userPrefPaneURL: URL {
        userPrefPaneDirectory.appendingPathComponent("ScrollAxis.prefPane", isDirectory: true)
    }

    public static var systemPrefPaneURL: URL {
        URL(fileURLWithPath: "/Library/PreferencePanes/ScrollAxis.prefPane", isDirectory: true)
    }

    public static var userLaunchAgentDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents", isDirectory: true)
    }

    public static var userLaunchAgentPlistURL: URL {
        userLaunchAgentDirectory.appendingPathComponent("\(IPCConstants.launchAgentLabel).plist", isDirectory: false)
    }

    public static var installedAppURL: URL {
        URL(fileURLWithPath: "/Applications/ScrollAxis.app", isDirectory: true)
    }
}

public final class SharedStorage {
    public static let shared = SharedStorage()
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder
    private let lock = NSLock()

    private init() {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        self.encoder = enc
        self.decoder = JSONDecoder()
    }

    public func ensureSupportDirectory() {
        let fm = FileManager.default
        if !fm.fileExists(atPath: SharedPaths.appSupportDirectory.path) {
            try? fm.createDirectory(at: SharedPaths.appSupportDirectory, withIntermediateDirectories: true)
        }
    }

    public func loadConfig() -> GlobalConfig {
        lock.lock()
        defer { lock.unlock() }
        let url = SharedPaths.configFileURL
        guard let data = try? Data(contentsOf: url),
              let decoded = try? decoder.decode(GlobalConfig.self, from: data) else {
            return GlobalConfig()
        }
        return decoded
    }

    @discardableResult
    public func saveConfig(_ config: GlobalConfig, broadcast: Bool = true) -> Bool {
        lock.lock()
        ensureSupportDirectory()
        let ok: Bool
        do {
            let data = try encoder.encode(config)
            try data.write(to: SharedPaths.configFileURL, options: .atomic)
            ok = true
        } catch {
            ok = false
        }
        lock.unlock()

        if ok && broadcast {
            DistributedNotificationCenter.default().postNotificationName(
                IPCConstants.configDidChangeNotification,
                object: nil,
                userInfo: nil,
                deliverImmediately: true
            )
        }
        return ok
    }

    public func loadTelemetry() -> RuntimeTelemetry {
        lock.lock()
        defer { lock.unlock() }
        let url = SharedPaths.telemetryFileURL
        guard let data = try? Data(contentsOf: url),
              let decoded = try? decoder.decode(RuntimeTelemetry.self, from: data) else {
            return RuntimeTelemetry()
        }
        return decoded
    }

    public func saveTelemetry(_ telemetry: RuntimeTelemetry, broadcast: Bool = true) {
        lock.lock()
        ensureSupportDirectory()
        if let data = try? encoder.encode(telemetry) {
            try? data.write(to: SharedPaths.telemetryFileURL, options: .atomic)
        }
        lock.unlock()

        if broadcast {
            DistributedNotificationCenter.default().postNotificationName(
                IPCConstants.telemetryDidChangeNotification,
                object: nil,
                userInfo: nil,
                deliverImmediately: true
            )
        }
    }

    public func sendDaemonCommand(_ command: String, payload: [String: String] = [:]) {
        var info = payload
        info["command"] = command
        DistributedNotificationCenter.default().postNotificationName(
            IPCConstants.daemonCommandNotification,
            object: nil,
            userInfo: info,
            deliverImmediately: true
        )
    }
}
