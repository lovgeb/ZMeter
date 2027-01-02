import Foundation

/// Staged summary comparing a validated incoming portable preferences file
/// against the currently active preferences before committing to `UserDefaults`.
public struct PortablePreferencesImportPreview: Equatable, Sendable {
    public let fileURL: URL
    public let fileName: String
    public let bundle: PortablePreferencesBundle
    public let displayChangeCount: Int
    public let currentSubscriptionCount: Int
    public let incomingSubscriptionCount: Int
    public let strippedCustomProviderEndpoints: [CustomProviderEntry]
    public let preservesMachineLocalKeychainPolicy: Bool

    public var totalSettingChangeCount: Int {
        displayChangeCount
    }

    public var clearsExistingSubscriptions: Bool {
        incomingSubscriptionCount == 0 && currentSubscriptionCount > 0
    }

    public var hasSecuritySensitiveNotices: Bool {
        !strippedCustomProviderEndpoints.isEmpty || preservesMachineLocalKeychainPolicy
    }

    public init(
        fileURL: URL,
        bundle: PortablePreferencesBundle,
        currentSettings: QuotaDisplaySettings,
        currentSubscriptions: [String: [AgentSubscription]]
    ) {
        self.fileURL = fileURL
        fileName = fileURL.lastPathComponent
        let sanitizedBundle = bundle.sanitized
        self.bundle = sanitizedBundle

        let current = currentSettings.sanitized
        let incoming = sanitizedBundle.quotaSettings
        displayChangeCount = Self.countDisplayChanges(from: current, to: incoming)
        strippedCustomProviderEndpoints = incoming.customProviders.filter { $0.endpoint != nil }
        preservesMachineLocalKeychainPolicy = current.disableKeychainAccess != incoming.disableKeychainAccess

        let sanitizedCurrentSubs = SubscriptionPersistence.sanitize(currentSubscriptions)
        currentSubscriptionCount = sanitizedCurrentSubs.values.reduce(0) { $0 + $1.count }
        incomingSubscriptionCount = sanitizedBundle.subscriptions.values.reduce(0) { $0 + $1.count }
    }

    public func settingsChangeSummary(chinese: Bool = prefersChinese) -> String {
        switch totalSettingChangeCount {
        case 0:
            L("Display settings: no changes", chinese: chinese)
        case 1:
            L("Display settings: 1 setting changed", chinese: chinese)
        default:
            String(
                format: L("Display settings: %d settings changed", chinese: chinese),
                totalSettingChangeCount
            )
        }
    }

    public func subscriptionsSummary(chinese: Bool = prefersChinese) -> String {
        if currentSubscriptionCount > 0 {
            return String(
                format: L("Subscriptions: %d in file (replaces %d current)", chinese: chinese),
                incomingSubscriptionCount,
                currentSubscriptionCount
            )
        }
        return String(
            format: L("Subscriptions: %d in file", chinese: chinese),
            incomingSubscriptionCount
        )
    }

    public func emptySubscriptionsWarning(chinese: Bool = prefersChinese) -> String? {
        guard clearsExistingSubscriptions else { return nil }
        if currentSubscriptionCount == 1 {
            let key = "This file has no subscriptions and will clear your 1 saved plan. " +
                "You can undo right after importing."
            return L(key, chinese: chinese)
        }
        let key = "This file has no subscriptions and will clear your %d saved plans. " +
            "You can undo right after importing."
        return String(format: L(key, chinese: chinese), currentSubscriptionCount)
    }

    public func strippedCustomEndpointsWarning(chinese: Bool = prefersChinese) -> String? {
        guard !strippedCustomProviderEndpoints.isEmpty else { return nil }
        let descriptions = strippedCustomProviderEndpoints.map { entry in
            if let urlString = entry.endpoint?.urlString, !urlString.isEmpty {
                return "\(entry.displayName) (\(urlString))"
            }
            return entry.displayName
        }
        let summaryList = descriptions.joined(separator: ", ")
        if strippedCustomProviderEndpoints.count == 1 {
            let key = "1 custom provider endpoint in this file will not be imported for security: %@. " +
                "Re-enter endpoints manually in Providers & Keys if needed."
            return String(format: L(key, chinese: chinese), summaryList)
        }
        let key = "%d custom provider endpoints in this file will not be imported for security: %@. " +
            "Re-enter endpoints manually in Providers & Keys if needed."
        return String(format: L(key, chinese: chinese), strippedCustomProviderEndpoints.count, summaryList)
    }

    public func keychainPolicyPreservedWarning(chinese: Bool = prefersChinese) -> String? {
        guard preservesMachineLocalKeychainPolicy else { return nil }
        let key = "This file specifies a different Keychain access setting. " +
            "Your current Mac's Keychain access preference will be preserved."
        return L(key, chinese: chinese)
    }

    public func securityWarnings(chinese: Bool = prefersChinese) -> [String] {
        [
            strippedCustomEndpointsWarning(chinese: chinese),
            keychainPolicyPreservedWarning(chinese: chinese)
        ].compactMap { $0 }
    }

    private static func countDisplayChanges(
        from current: QuotaDisplaySettings,
        to incoming: QuotaDisplaySettings
    ) -> Int {
        let diffs = [
            current.statusBarLayoutMode != incoming.statusBarLayoutMode,
            current.statusBarStyle != incoming.statusBarStyle,
            current.ringStyle != incoming.ringStyle,
            current.effectiveReadoutLayout != incoming.effectiveReadoutLayout,
            current.providerReadoutLayouts != incoming.providerReadoutLayouts,
            current.quotaOrientation != incoming.quotaOrientation,
            current.resetTimeDisplayStyle != incoming.resetTimeDisplayStyle,
            current.providerStyles != incoming.providerStyles,
            current.statusBarProviderKeys != incoming.statusBarProviderKeys,
            current.todayCardProviderKeys != incoming.todayCardProviderKeys,
            current.hiddenProviderKeys != incoming.hiddenProviderKeys,
            current.hasCustomized != incoming.hasCustomized,
            current.appLanguage != incoming.appLanguage,
            current.refreshInterval != incoming.refreshInterval,
            current.addedProviderKeys != incoming.addedProviderKeys,
            current.customProviders != incoming.customProviders,
            current.customProviderEnvVars != incoming.customProviderEnvVars,
            current.dailySpendCapUSD != incoming.dailySpendCapUSD,
            current.monthlySpendCapUSD != incoming.monthlySpendCapUSD,
            current.agentMonthlySpendCapsUSD != incoming.agentMonthlySpendCapsUSD,
            current.preferredCurrency != incoming.preferredCurrency,
            current.disableKeychainAccess != incoming.disableKeychainAccess,
            current.highContrastStatusColors != incoming.highContrastStatusColors,
            current.statusColorOverrides != incoming.statusColorOverrides
        ]
        return diffs.filter(\.self).count
    }
}

public extension PortablePreferencesError {
    /// Plain-language localized message suitable for the Settings popover,
    /// avoiding raw schema identifiers and raw byte counts while `errorDescription`
    /// retains technical diagnostics for CLI output and logs.
    func userFacingMessage(chinese: Bool = prefersChinese) -> String {
        if let fileMessage = fileIOUserMessage(chinese: chinese) {
            return fileMessage
        }
        return schemaUserMessage(chinese: chinese)
    }

    private func fileIOUserMessage(chinese: Bool) -> String? {
        switch self {
        case .fileNotFound:
            L("The selected file couldn’t be found.", chinese: chinese)
        case let .fileTooLarge(maxBytes):
            String(
                format: L("This file is too large to import (maximum %@).", chinese: chinese),
                Self.formatSizeLimit(maxBytes)
            )
        case .fileReadFailed:
            L("Couldn’t read the selected file. Check file permissions and try again.", chinese: chinese)
        case .fileWriteFailed:
            L("Couldn’t save the preferences file. Check folder permissions and try again.", chinese: chinese)
        default:
            nil
        }
    }

    private func schemaUserMessage(chinese: Bool) -> String {
        switch self {
        case .emptyInput:
            return L("This file is empty. Choose a ZMeter preferences backup file.", chinese: chinese)
        case .malformedJSON:
            return L("This file isn’t valid JSON. Choose a ZMeter preferences backup file.", chinese: chinese)
        case .invalidRootObject, .missingSchemaVersion:
            return L("This file isn’t a valid ZMeter preferences backup.", chinese: chinese)
        case .unknownTopLevelKeys:
            return L("This file contains unrecognized settings and couldn’t be imported.", chinese: chinese)
        case let .unsupportedSchemaVersion(found, supported):
            let key = found > supported
                ? "This backup was created by a newer version of ZMeter and isn’t supported yet."
                : "This backup version isn’t supported by this version of ZMeter."
            return L(key, chinese: chinese)
        case .missingRequiredField:
            return L("This backup is incomplete and missing required preference data.", chinese: chinese)
        case .invalidField:
            return L("Some settings in this backup have an invalid format and couldn’t be imported.", chinese: chinese)
        case .fileNotFound, .fileTooLarge, .fileReadFailed, .fileWriteFailed:
            return fileIOUserMessage(chinese: chinese) ?? ""
        }
    }

    private static func formatSizeLimit(_ bytes: Int) -> String {
        let bytesPerMB = 1024 * 1024
        if bytes >= bytesPerMB, bytes % bytesPerMB == 0 {
            return "\(bytes / bytesPerMB) MB"
        }
        let bytesPerKB = 1024
        if bytes >= bytesPerKB, bytes % bytesPerKB == 0 {
            return "\(bytes / bytesPerKB) KB"
        }
        return ByteCountFormatter.string(fromByteCount: Int64(max(0, bytes)), countStyle: .binary)
    }
}
