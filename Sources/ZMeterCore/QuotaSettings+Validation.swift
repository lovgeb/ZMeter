import Foundation

public extension QuotaDisplaySettings {
    static func sanitizeKeepAwakeCooldown(_ value: Int) -> Int {
        keepAwakeCooldownPresets.contains(value) ? value : defaultKeepAwakeCooldownMinutes
    }

    static func sanitizeLocalAPIPort(_ value: Int) -> Int {
        (minLocalAPIPort ... maxLocalAPIPort).contains(value) ? value : defaultLocalAPIPort
    }

    static func parseLocalAPIPort(_ raw: String) -> Int? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let isASCIIDigits = !trimmed.isEmpty && trimmed.allSatisfy { $0.isASCII && $0.isNumber }
        guard isASCIIDigits, let parsed = Int(trimmed) else { return nil }
        return (minLocalAPIPort ... maxLocalAPIPort).contains(parsed) ? parsed : nil
    }

    mutating func setNetworkProxyURL(_ rawValue: String?) {
        networkProxyURL = NetworkProxyConfiguration.sanitize(rawValue)
    }

    static func sanitizeClaudeOrganizationID(_ rawValue: String?) -> String? {
        let trimmed = rawValue?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (trimmed?.isEmpty == false) ? trimmed : nil
    }

    mutating func setClaudeOrganizationID(_ rawValue: String?) {
        claudeOrganizationID = Self.sanitizeClaudeOrganizationID(rawValue)
    }

    @discardableResult
    mutating func updateCustomProviderEndpoint(
        _ endpoint: CustomProviderEndpointConfig?,
        forKey rawKey: String
    ) -> CustomProviderEntry? {
        let key = ProviderCatalog.normalizeProviderKey(rawKey)
        guard !key.isEmpty,
              let index = customProviders.firstIndex(where: { $0.key == key }) else { return nil }
        customProviders[index].endpoint = endpoint?.sanitized
        return customProviders[index]
    }
}

extension QuotaDisplaySettings {
    static func sanitizeProviderStyles(
        _ raw: [String: StatusBarProviderStyle]
    ) -> [String: StatusBarProviderStyle] {
        var result: [String: StatusBarProviderStyle] = [:]
        let orderedKeys = raw.keys.sorted { lhs, rhs in
            let lhsCanonical = QuotaParser.accountKey(for: lhs) == lhs
            let rhsCanonical = QuotaParser.accountKey(for: rhs) == rhs
            if lhsCanonical != rhsCanonical {
                return lhsCanonical
            }
            return lhs < rhs
        }
        for rawKey in orderedKeys {
            let key = QuotaParser.accountKey(for: rawKey)
            guard !key.isEmpty, result[key] == nil else { continue }
            result[key] = raw[rawKey]
        }
        return result
    }

    static func sanitizeKeys(_ raw: [String], limit: Int?) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for item in raw {
            let key = QuotaParser.accountKey(for: item)
            guard !key.isEmpty, seen.insert(key).inserted else { continue }
            result.append(key)
            if let limit, result.count >= limit { break }
        }
        return result
    }

    static func sanitizeProviderKeys(_ raw: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for item in raw {
            let key = ProviderCatalog.normalizeProviderKey(item)
            guard !key.isEmpty, seen.insert(key).inserted else { continue }
            result.append(key)
        }
        return result
    }

    static func sanitizeCustomProviders(_ raw: [CustomProviderEntry]) -> [CustomProviderEntry] {
        var seen = Set<String>()
        var result: [CustomProviderEntry] = []
        for item in raw {
            guard let clean = item.sanitized,
                  !ProviderCatalog.isReservedProviderKey(clean.key),
                  seen.insert(clean.key).inserted else { continue }
            result.append(clean)
        }
        return result
    }
}
