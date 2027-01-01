import Foundation

/// Safe, bounded dot-path JSON extractor for declarative custom provider balance endpoints.
/// Traverses JSON objects and simple non-negative array indices without evaluating expressions or scripts.
public enum CustomEndpointJSONExtractor {
    public static let maxPathLength = 256
    public static let maxPathDepth = 16
    public static let maxArrayIndex = 1024

    enum PathSegment: Equatable, Sendable {
        case key(String)
        case index(Int)
    }

    /// Strongly-typed JSON value tree avoiding `NSNumber` / `CFBoolean` bridging ambiguity across Darwin and Linux.
    enum JSONValue: Decodable, Equatable, Sendable {
        case object([String: JSONValue])
        case array([JSONValue])
        case string(String)
        case number(Double)
        case bool(Bool)
        case null

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if container.decodeNil() {
                self = .null
            } else if let boolValue = try? container.decode(Bool.self) {
                self = .bool(boolValue)
            } else if let doubleValue = try? container.decode(Double.self), doubleValue.isFinite {
                self = .number(doubleValue)
            } else if let stringValue = try? container.decode(String.self) {
                self = .string(stringValue)
            } else if let arrayValue = try? container.decode([JSONValue].self) {
                self = .array(arrayValue)
            } else if let objectValue = try? container.decode([String: JSONValue].self) {
                self = .object(objectValue)
            } else {
                throw DecodingError.dataCorruptedError(
                    in: container,
                    debugDescription: "Unsupported JSON value"
                )
            }
        }
    }

    /// Parses a bounded dot-path expression supporting object keys and non-negative array indices
    /// such as `data.remaining_usd`, `balance_infos.0.total_balance`, or `items[0].amount`.
    static func parsePath(_ rawPath: String) -> [PathSegment]? {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= maxPathLength, !trimmed.contains("\r"),
              !trimmed.contains("\n") else { return nil }

        let dotParts = trimmed.split(separator: ".", omittingEmptySubsequences: false)
        guard !dotParts.isEmpty else { return nil }

        var segments: [PathSegment] = []
        for rawPart in dotParts {
            let part = String(rawPart)
            guard !part.isEmpty, let parsed = parseDotPart(part) else { return nil }
            segments.append(contentsOf: parsed)
            if segments.count > maxPathDepth {
                return nil
            }
        }
        return segments.isEmpty ? nil : segments
    }

    /// Extracts a finite `Double` (from a JSON number or numeric string) at `path`,
    /// rejecting booleans and non-finite values.
    public static func extractNumber(at path: String, from data: Data) throws -> Double? {
        let root = try decodeRoot(from: data)
        guard let value = resolveValue(at: path, in: root) else { return nil }
        return numericValue(from: value)
    }

    /// Extracts a trimmed non-empty `String` at `path`.
    public static func extractString(at path: String, from data: Data) throws -> String? {
        let root = try decodeRoot(from: data)
        guard let value = resolveValue(at: path, in: root) else { return nil }
        return stringValue(from: value)
    }

    /// Parses a custom provider JSON payload into a standard `ProviderQuota` using declarative dot-path selectors.
    public static func parseQuota(
        data: Data,
        entry: CustomProviderEntry,
        endpoint: CustomProviderEndpointConfig
    ) throws -> ProviderQuota {
        guard endpoint.hasAnyValuePath else {
            throw DirectAPIBalanceError.malformedResponse("No JSON field paths configured")
        }

        let root = try decodeRoot(from: data)
        let remaining = try resolveOptionalNumber(path: endpoint.remainingPath, in: root)
        let limit = try resolveOptionalNumber(path: endpoint.limitPath, in: root)
        let used = try resolveOptionalNumber(path: endpoint.usedPath, in: root)
        let currency = resolveCurrency(endpoint: endpoint, in: root)

        let metric = try buildMetric(
            remaining: remaining,
            limit: limit,
            used: used,
            currency: currency,
            endpoint: endpoint
        )

        return ProviderQuota(
            provider: entry.displayName,
            canonicalKey: entry.key,
            plan: "Custom",
            sessionRemainingPercent: nil,
            sessionResetsAt: nil,
            weeklyRemainingPercent: nil,
            weeklyResetsAt: nil,
            metrics: [metric]
        )
    }

    public static func formatMetricAmount(_ amount: Double, currency rawCurrency: String) -> String {
        let safeAmount = amount.isFinite ? max(0, amount) : 0
        let code = rawCurrency.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if code == "TOKENS" {
            let rounded = Int(min(safeAmount.rounded(), Double(Int.max / 2)))
            return "\(Formatters.tokens(rounded)) tokens"
        }
        return DirectAPIBalancePoller.formatCurrency(safeAmount, currency: code)
    }
}

private extension CustomEndpointJSONExtractor {
    static func decodeRoot(from data: Data) throws -> JSONValue {
        do {
            return try JSONDecoder().decode(JSONValue.self, from: data)
        } catch {
            throw DirectAPIBalanceError.malformedResponse("Invalid JSON response")
        }
    }

    static func parseDotPart(_ part: String) -> [PathSegment]? {
        if !part.contains("["), !part.contains("]") {
            if let index = parseBoundedIndex(part) {
                return [.index(index)]
            }
            return [.key(part)]
        }

        var segments: [PathSegment] = []
        var cursor = part.startIndex

        if let firstBracket = part.firstIndex(of: "[") {
            if firstBracket > cursor {
                let prefix = String(part[cursor ..< firstBracket])
                guard !prefix.contains("]") else { return nil }
                segments.append(.key(prefix))
            }
            cursor = firstBracket
        } else {
            return nil
        }

        while cursor < part.endIndex {
            guard part[cursor] == "[" else { return nil }
            let indexStart = part.index(after: cursor)
            guard let closeBracket = part[indexStart...].firstIndex(of: "]") else { return nil }
            let rawIndex = String(part[indexStart ..< closeBracket])
            guard let index = parseBoundedIndex(rawIndex) else { return nil }
            segments.append(.index(index))
            cursor = part.index(after: closeBracket)
        }

        return segments
    }

    static func parseBoundedIndex(_ raw: String) -> Int? {
        guard !raw.isEmpty, raw.allSatisfy(\.isASCII), raw.allSatisfy(\.isNumber), let value = Int(raw), value >= 0,
              value <= maxArrayIndex else { return nil }
        return value
    }

    static func resolveValue(at path: String, in root: JSONValue) -> JSONValue? {
        guard let segments = parsePath(path) else { return nil }
        var current = root
        for segment in segments {
            switch (current, segment) {
            case let (.object(dict), .key(key)):
                guard let next = dict[key] else { return nil }
                current = next
            case let (.object(dict), .index(index)):
                guard let next = dict[String(index)] else { return nil }
                current = next
            case let (.array(items), .index(index)):
                guard items.indices.contains(index) else { return nil }
                current = items[index]
            default:
                return nil
            }
        }
        return current
    }

    static func resolveOptionalNumber(path: String?, in root: JSONValue) throws -> Double? {
        guard let path else { return nil }
        guard parsePath(path) != nil else {
            throw DirectAPIBalanceError.malformedResponse("Invalid JSON path: \(path)")
        }
        guard let value = resolveValue(at: path, in: root) else { return nil }
        return numericValue(from: value)
    }

    static func resolveCurrency(endpoint: CustomProviderEndpointConfig, in root: JSONValue) -> String {
        if let currencyPath = endpoint.currencyPath,
           let value = resolveValue(at: currencyPath, in: root),
           let extracted = stringValue(from: value)
        {
            return extracted.uppercased()
        }
        return endpoint.currencyCode ?? CustomProviderEndpointConfig.defaultCurrencyCode
    }

    static func numericValue(from value: JSONValue) -> Double? {
        switch value {
        case let .number(num):
            return num.isFinite ? num : nil
        case let .string(raw):
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let parsed = Double(trimmed), parsed.isFinite else { return nil }
            return parsed
        case .object, .array, .bool, .null:
            return nil
        }
    }

    static func stringValue(from value: JSONValue) -> String? {
        guard case let .string(raw) = value else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    static func buildMetric(
        remaining: Double?,
        limit: Double?,
        used: Double?,
        currency: String,
        endpoint: CustomProviderEndpointConfig
    ) throws -> QuotaMetricItem {
        if let remaining {
            let clampedRemaining = max(0, remaining)
            let remainingPercent: Double? = if let limit, limit > 0 {
                SafeNumerics.clampedPercent((clampedRemaining / limit) * 100.0)
            } else if let used, used >= 0, (clampedRemaining + used) > 0 {
                SafeNumerics.clampedPercent((clampedRemaining / (clampedRemaining + used)) * 100.0)
            } else {
                nil
            }
            return QuotaMetricItem(
                label: "Balance",
                remainingPercent: remainingPercent,
                remainingLabel: formatMetricAmount(clampedRemaining, currency: currency),
                resetsAt: nil
            )
        }

        if let limit, let used {
            let clampedRemaining = max(0, limit - used)
            let remainingPercent: Double? = limit > 0
                ? SafeNumerics.clampedPercent((clampedRemaining / limit) * 100.0)
                : nil
            return QuotaMetricItem(
                label: "Balance",
                remainingPercent: remainingPercent,
                remainingLabel: formatMetricAmount(clampedRemaining, currency: currency),
                resetsAt: nil
            )
        }

        if let used {
            return QuotaMetricItem(
                label: "Used",
                remainingPercent: nil,
                remainingLabel: formatMetricAmount(max(0, used), currency: currency),
                resetsAt: nil
            )
        }

        if let limit {
            return QuotaMetricItem(
                label: "Limit",
                remainingPercent: nil,
                remainingLabel: formatMetricAmount(max(0, limit), currency: currency),
                resetsAt: nil
            )
        }

        let configuredPaths = [endpoint.remainingPath, endpoint.limitPath, endpoint.usedPath]
            .compactMap { $0 }
            .joined(separator: ", ")
        throw DirectAPIBalanceError.malformedResponse("Missing JSON path: \(configuredPaths)")
    }
}
