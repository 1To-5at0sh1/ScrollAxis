import AppKit
import Foundation

public struct OTAReleaseStatus: Codable, Equatable {
    public var checking: Bool
    public var downloading: Bool
    public var downloadProgress: Double
    public var latestVersion: String?
    public var releaseNotes: String?
    public var downloadURL: String?
    public var statusMessage: String
    public var updateAvailable: Bool

    public init(
        checking: Bool = false,
        downloading: Bool = false,
        downloadProgress: Double = 0,
        latestVersion: String? = nil,
        releaseNotes: String? = nil,
        downloadURL: String? = nil,
        statusMessage: String = "",
        updateAvailable: Bool = false
    ) {
        self.checking = checking
        self.downloading = downloading
        self.downloadProgress = downloadProgress
        self.latestVersion = latestVersion
        self.releaseNotes = releaseNotes
        self.downloadURL = downloadURL
        self.statusMessage = statusMessage
        self.updateAvailable = updateAvailable
    }
}

public final class OTAUpdater: NSObject, URLSessionDownloadDelegate {
    public static let shared = OTAUpdater()

    public static var otaStatusFileURL: URL {
        SharedPaths.appSupportDirectory.appendingPathComponent("ota_status.json", isDirectory: false)
    }

    private var status = OTAReleaseStatus()
    private var installCompletionURL: URL?

    private override init() {
        super.init()
    }

    public static func loadSavedStatus() -> OTAReleaseStatus {
        guard let data = try? Data(contentsOf: otaStatusFileURL),
              let decoded = try? JSONDecoder().decode(OTAReleaseStatus.self, from: data) else {
            return OTAReleaseStatus()
        }
        return decoded
    }

    private func persistStatus(_ newStatus: OTAReleaseStatus) {
        self.status = newStatus
        SharedStorage.shared.ensureSupportDirectory()
        if let data = try? JSONEncoder().encode(newStatus) {
            try? data.write(to: Self.otaStatusFileURL, options: .atomic)
        }
        DistributedNotificationCenter.default().postNotificationName(
            IPCConstants.telemetryDidChangeNotification,
            object: nil,
            userInfo: nil,
            deliverImmediately: true
        )
    }

    public func checkAndOptionallyInstall(installImmediately: Bool) {
        let config = SharedStorage.shared.loadConfig()
        let repo = config.githubRepo.trimmingCharacters(in: .whitespacesAndNewlines)
        guard repo.contains("/"),
              let apiURL = URL(string: "https://api.github.com/repos/\(repo)/releases/latest") else {
            persistStatus(OTAReleaseStatus(statusMessage: "Invalid GitHub repository slug: \(repo)"))
            return
        }

        let currentVersion = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "1.0.0"
        persistStatus(OTAReleaseStatus(checking: true, statusMessage: "Checking GitHub Releases (\(repo))…"))

        var req = URLRequest(url: apiURL)
        req.setValue("ScrollAxis-OTA/\(currentVersion) (macOS arm64)", forHTTPHeaderField: "User-Agent")
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.timeoutInterval = 15

        URLSession.shared.dataTask(with: req) { [weak self] data, response, error in
            guard let self = self else { return }
            if let error = error {
                self.persistStatus(OTAReleaseStatus(statusMessage: "OTA check failed: \(error.localizedDescription)"))
                return
            }
            guard let http = response as? HTTPURLResponse, http.statusCode == 200, let data = data,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                let code = (response as? HTTPURLResponse)?.statusCode ?? -1
                self.persistStatus(OTAReleaseStatus(statusMessage: "No published GitHub Release found yet (HTTP \(code))."))
                return
            }

            let rawTag = (json["tag_name"] as? String) ?? ""
            let cleanLatest = rawTag.trimmingCharacters(in: CharacterSet(charactersIn: "vV "))
            let body = (json["body"] as? String) ?? ""
            let assets = (json["assets"] as? [[String: Any]]) ?? []

            // Prefer `.zip` OTA bundle first, then `.dmg`
            var pickedAssetURL: String?
            for asset in assets {
                let name = ((asset["name"] as? String) ?? "").lowercased()
                let urlStr = (asset["browser_download_url"] as? String) ?? ""
                if name.hasSuffix(".zip") && !urlStr.isEmpty {
                    pickedAssetURL = urlStr
                    break
                }
            }
            if pickedAssetURL == nil {
                for asset in assets {
                    let name = ((asset["name"] as? String) ?? "").lowercased()
                    let urlStr = (asset["browser_download_url"] as? String) ?? ""
                    if name.hasSuffix(".dmg") && !urlStr.isEmpty {
                        pickedAssetURL = urlStr
                        break
                    }
                }
            }

            let newer = Self.isVersion(cleanLatest, newerThan: currentVersion)
            let msg = newer ? "New version v\(cleanLatest) available!" : "Up to date (v\(currentVersion))."
            let nextStatus = OTAReleaseStatus(
                checking: false,
                downloading: false,
                downloadProgress: 0,
                latestVersion: cleanLatest,
                releaseNotes: body,
                downloadURL: pickedAssetURL,
                statusMessage: msg,
                updateAvailable: newer && pickedAssetURL != nil
            )
            self.persistStatus(nextStatus)

            if installImmediately, newer, let urlStr = pickedAssetURL, let dlURL = URL(string: urlStr) {
                self.beginDownload(from: dlURL, version: cleanLatest)
            }
        }.resume()
    }

    private func beginDownload(from url: URL, version: String) {
        var st = status
        st.downloading = true
        st.downloadProgress = 0.02
        st.statusMessage = "Downloading ScrollAxis v\(version)…"
        persistStatus(st)

        let session = URLSession(configuration: .default, delegate: self, delegateQueue: nil)
        var req = URLRequest(url: url)
        req.setValue("ScrollAxis-OTA (macOS arm64)", forHTTPHeaderField: "User-Agent")
        session.downloadTask(with: req).resume()
    }

    public func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else { return }
        let progress = min(0.95, max(0.02, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)))
        var st = status
        st.downloading = true
        st.downloadProgress = progress
        st.statusMessage = String(format: "Downloading… %.0f%%", progress * 100)
        persistStatus(st)
    }

    public func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        let fm = FileManager.default
        let stagingDir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("scrollaxis_ota_\(UUID().uuidString)", isDirectory: true)
        do {
            try fm.createDirectory(at: stagingDir, withIntermediateDirectories: true)
            let ext = downloadTask.originalRequest?.url?.pathExtension.lowercased() ?? "zip"
            let archiveURL = stagingDir.appendingPathComponent("payload.\(ext)")
            try fm.moveItem(at: location, to: archiveURL)
            applyDownloadedArchive(archiveURL: archiveURL, stagingDir: stagingDir)
        } catch {
            persistStatus(OTAReleaseStatus(statusMessage: "OTA staging failed: \(error.localizedDescription)"))
        }
    }

    private func applyDownloadedArchive(archiveURL: URL, stagingDir: URL) {
        var st = status
        st.downloading = true
        st.downloadProgress = 0.97
        st.statusMessage = "Extracting & anchoring signature…"
        persistStatus(st)

        let fm = FileManager.default
        let extractDir = stagingDir.appendingPathComponent("extracted", isDirectory: true)
        try? fm.createDirectory(at: extractDir, withIntermediateDirectories: true)

        var newAppURL: URL?
        if archiveURL.pathExtension.lowercased() == "zip" {
            _ = Self.runTool("/usr/bin/ditto", ["-x", "-k", archiveURL.path, extractDir.path])
            newAppURL = Self.findAppBundle(in: extractDir)
        } else if archiveURL.pathExtension.lowercased() == "dmg" {
            let mountDir = stagingDir.appendingPathComponent("mnt", isDirectory: true)
            try? fm.createDirectory(at: mountDir, withIntermediateDirectories: true)
            if Self.runTool("/usr/bin/hdiutil", ["attach", archiveURL.path, "-nobrowse", "-readonly", "-mountpoint", mountDir.path]) == 0 {
                if let mountedApp = Self.findAppBundle(in: mountDir) {
                    let copied = extractDir.appendingPathComponent("ScrollAxis.app", isDirectory: true)
                    try? fm.copyItem(at: mountedApp, to: copied)
                    newAppURL = copied
                }
                _ = Self.runTool("/usr/bin/hdiutil", ["detach", mountDir.path, "-quiet"])
            }
        }

        guard let candidateApp = newAppURL, fm.fileExists(atPath: candidateApp.path) else {
            persistStatus(OTAReleaseStatus(statusMessage: "OTA failed: ScrollAxis.app not found in downloaded archive."))
            return
        }

        // Re-anchor with user's persistent local certificate if the downloaded bundle is ad-hoc signed,
        // preserving macOS 27.3+ `System & App Protection Override` and `Live Activity = OFF` state across updates!
        let certScript = DeploymentManager.resolvedHostAppURL()
            .appendingPathComponent("Contents/Resources/ensure_local_cert.sh").path
        if fm.isExecutableFile(atPath: certScript) {
            _ = Self.runTool("/bin/bash", [certScript, "--resign-bundle", candidateApp.path])
        }

        guard Self.runTool("/usr/bin/codesign", ["--verify", "--deep", "--strict", candidateApp.path]) == 0 else {
            persistStatus(OTAReleaseStatus(statusMessage: "OTA aborted: signature verification failed on downloaded app."))
            return
        }

        do {
            let destURL = SharedPaths.installedAppURL
            if fm.fileExists(atPath: destURL.path) {
                _ = try fm.replaceItemAt(destURL, withItemAt: candidateApp)
            } else {
                try fm.moveItem(at: candidateApp, to: destURL)
            }
            _ = DeploymentManager.installOrUpdatePrefPane(force: true)
            persistStatus(OTAReleaseStatus(
                downloading: false,
                downloadProgress: 1.0,
                latestVersion: status.latestVersion,
                statusMessage: "Updated to v\(status.latestVersion ?? "latest")! Restarting engine…",
                updateAvailable: false
            ))

            // Relaunch daemon smoothly via LaunchServices (`open -n -a`) so TCC responsible identity stays org.scrollaxis.app
            let escapedDest = destURL.path.replacingOccurrences(of: "'", with: "'\\''")
            let relaunchProc = Process()
            relaunchProc.executableURL = URL(fileURLWithPath: "/bin/sh")
            relaunchProc.arguments = [
                "-c",
                "sleep 0.35 && /usr/bin/open -n -a '\(escapedDest)' --args --daemon --show-window"
            ]
            try? relaunchProc.run()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                NSApp.terminate(nil)
            }
        } catch {
            persistStatus(OTAReleaseStatus(statusMessage: "OTA replacement failed: \(error.localizedDescription)"))
        }
    }

    private static func findAppBundle(in dir: URL) -> URL? {
        guard let items = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else {
            return nil
        }
        for item in items where item.pathExtension == "app" {
            return item
        }
        return nil
    }

    private static func isVersion(_ remote: String, newerThan local: String) -> Bool {
        let rParts = remote.split(separator: ".").map { Int($0) ?? 0 }
        let lParts = local.split(separator: ".").map { Int($0) ?? 0 }
        let count = max(rParts.count, lParts.count)
        for i in 0..<count {
            let r = i < rParts.count ? rParts[i] : 0
            let l = i < lParts.count ? lParts[i] : 0
            if r != l { return r > l }
        }
        return false
    }

    @discardableResult
    private static func runTool(_ path: String, _ args: [String]) -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do {
            try p.run()
            p.waitUntilExit()
            return p.terminationStatus
        } catch {
            return -1
        }
    }
}
