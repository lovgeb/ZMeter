import Foundation

/// Parses `amp usage` CLI output and `POST https://ampcode.com/api/internal?userDisplayBalanceInfo`
/// JSON payloads into `ProviderQuota` covering Amp Free, monthly Agent and Orb pools, and paid credits.
public enum AmpUsageParser {
    public static func parse(data: Data, now: Date = Date()) throws -> ProviderQuota {
        if let quota = try? parseBalanceJSON(data: data, now: now) {
            return quota
        }
        guard let text = String(bytes: data, encoding: .utf8) else {
            throw DirectAPIBalanceError.malformedResponse("Invalid Amp usage output encoding")
        }
        return try parseText(text, now: now)
    }

    public static func parseBalanceJSON(data: Data, now: Date = Date()) throws -> ProviderQuota {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw DirectAPIBalanceError.malformedResponse("Invalid Amp balance JSON")
        }
        let payload = (root["result"] as? [String: Any])
            ?? (root["data"] as? [String: Any])
            ?? root

        let collected = collectJSONMetrics(from: payload, now: now)
        if collected.metrics.isEmpty, let displayText = extractDisplayText(from: payload) {
            return try parseText(displayText, now: now)
        }
        guard !collected.metrics.isEmpty else {
            throw DirectAPIBalanceError.malformedResponse("Amp balance response missing usage metrics")
        }

        let plan = formatPlan(extractString(from: payload, keys: ["plan", "tier", "planName", "plan_name"]))
        return ProviderQuota(
            provider: "Amp",
            canonicalKey: "amp",
            plan: plan,
            sessionRemainingPercent: collected.sessionPercent,
            sessionResetsAt: collected.sessionResetsAt,
            weeklyRemainingPercent: collected.weeklyPercent,
            weeklyResetsAt: collected.weeklyResetsAt,
            metrics: collected.metrics
        )
    }

    public static func parseText(_ rawText: String, now: Date = Date()) throws -> ProviderQuota {
        let cleaned = stripANSIEscapes(rawText)
        let lines = cleaned
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        var metrics: [QuotaMetricItem] = []
        var seenLabels = Set<String>()
        var sessionPercent: Double?
        var sessionResetsAt: Date?
        var weeklyPercent: Double?
        var weeklyResetsAt: Date?
        var detectedPlan: String?

        for line in lines {
            if let plan = parsePlanLine(line) {
                detectedPlan = plan
            }
            guard let parsed = parseUsageLine(line, now: now) else { continue }
            let dedupKey = parsed.item.label.lowercased()
            guard seenLabels.insert(dedupKey).inserted else { continue }
            metrics.append(parsed.item)
            if parsed.isPrimary, sessionPercent == nil {
                sessionPercent = parsed.item.remainingPercent
                sessionResetsAt = parsed.item.resetsAt
            } else if parsed.isSecondary, weeklyPercent == nil {
                weeklyPercent = parsed.item.remainingPercent
                weeklyResetsAt = parsed.item.resetsAt
            }
        }

        guard !metrics.isEmpty else {
            throw DirectAPIBalanceError.malformedResponse("Unrecognized Amp usage output")
        }

        return ProviderQuota(
            provider: "Amp",
            canonicalKey: "amp",
            plan: detectedPlan ?? defaultPlan(for: metrics),
            sessionRemainingPercent: sessionPercent,
            sessionResetsAt: sessionResetsAt,
            weeklyRemainingPercent: weeklyPercent,
            weeklyResetsAt: weeklyResetsAt,
            metrics: metrics
        )
    }

    static func firstNumericRatio(in text: String) -> (amount: Double, total: Double)? {
        let pattern = #"(?<!\$)\b([0-9]+(?:\.[0-9]+)?)\s*/\s*(?!\$)([0-9]+(?:\.[0-9]+)?)\b"#
        return firstNumberPair(in: text, pattern: pattern)
    }

    static func firstCurrencyRatio(in text: String) -> (amount: Double, total: Double)? {
        firstNumberPair(in: text, pattern: #"\$([0-9]+(?:\.[0-9]+)?)\s*/\s*\$([0-9]+(?:\.[0-9]+)?)"#)
    }

    static func firstNumberPair(in text: String, pattern: String) -> (amount: Double, total: Double)? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex ..< text.endIndex, in: text)),
              let firstRange = Range(match.range(at: 1), in: text),
              let secondRange = Range(match.range(at: 2), in: text),
              let first = Double(text[firstRange]),
              let second = Double(text[secondRange]),
              first.isFinite, second.isFinite else { return nil }
        return (first, second)
    }
}
