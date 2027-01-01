import Foundation
import ZMeterCore

extension Store {
    private static let frontmostBundleIdentifierMap: [String: String] = {
        var map: [String: String] = [:]
        for agentKey in InstalledAgentDetector.knownSpecs.keys.sorted() {
            guard let spec = InstalledAgentDetector.knownSpecs[agentKey] else { continue }
            let canonical = QuotaParser.canonicalKey(for: agentKey)
            guard !canonical.isEmpty else { continue }
            for rawBundleID in spec.bundleIDs {
                let normalized = rawBundleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                guard !normalized.isEmpty, map[normalized] == nil else { continue }
                map[normalized] = canonical
            }
        }
        return map
    }()

    /// Maps a macOS desktop app bundle identifier to a canonical quota provider key
    /// using `InstalledAgentDetector.knownSpecs`.
    nonisolated static func frontmostProviderKey(forBundleIdentifier bundleIdentifier: String?) -> String? {
        let normalized = bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        guard !normalized.isEmpty else { return nil }
        return frontmostBundleIdentifierMap[normalized]
    }

    func handleFrontmostApplicationChanged(bundleIdentifier: String?) {
        let nextKey = Self.frontmostProviderKey(forBundleIdentifier: bundleIdentifier)
        guard frontmostProviderKey != nextKey else { return }
        frontmostProviderKey = nextKey
        guard quotaSettings.statusBarSourceMode == .frontmostApp else { return }
        let updated = syncStatusBarState()
        if quotaSettings.showsLiveResetCountdownInStatusBar {
            scheduleReadoutCountdownTimer(at: now())
        }
        if updated {
            onUpdate?()
        }
    }
}
