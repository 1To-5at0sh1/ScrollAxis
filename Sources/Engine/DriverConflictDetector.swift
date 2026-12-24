import AppKit
import Foundation

/// Non-intrusively inspects running processes to detect coexisting mouse/scroll utilities
/// (Logi Options+, Mos, LinearMouse, SteerMouse, BetterMouse, Mac Mouse Fix) so ScrollAxis
/// never fights with them and informs the user cleanly inside System Settings.
public enum DriverConflictDetector {
    private static let knownPeerMatchers: [(substring: String, friendlyName: String)] = [
        ("com.logi.cp-dev-mgr", "Logi Options+"),
        ("com.logitech.manager", "Logitech Options"),
        ("com.caldis.Mos", "Mos"),
        ("com.lujjjh.LinearMouse", "LinearMouse"),
        ("jp.plentycom.boa.SteerMouse", "SteerMouse"),
        ("com.naotanhaocan.BetterMouse", "BetterMouse"),
        ("com.nuebling.mac-mouse-fix", "Mac Mouse Fix"),
        ("com.razer.rzupdater", "Razer Synapse")
    ]

    public static func detectRunningPeerDrivers() -> [PeerDriverInfo] {
        var found: [PeerDriverInfo] = []
        var seenIDs = Set<String>()

        for app in NSWorkspace.shared.runningApplications {
            let bid = app.bundleIdentifier ?? ""
            let execName = app.executableURL?.lastPathComponent ?? ""

            for matcher in knownPeerMatchers {
                if bid.localizedCaseInsensitiveContains(matcher.substring) {
                    let key = bid.isEmpty ? matcher.substring : bid
                    if seenIDs.insert(key).inserted {
                        found.append(PeerDriverInfo(name: matcher.friendlyName, bundleID: key, pid: app.processIdentifier))
                    }
                }
            }

            if execName.localizedCaseInsensitiveContains("logioptionsplus_agent") && seenIDs.insert("logioptionsplus_agent").inserted {
                found.append(PeerDriverInfo(name: "Logi Options+ Agent", bundleID: "logioptionsplus_agent", pid: app.processIdentifier))
            }
        }
        return found
    }
}
