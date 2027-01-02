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

        var metrics: [QuotaMetricItem] = []
        var sessionPercent: Double?
        var sessionResetsAt: Date?
        var weeklyPercent: Double?
        var weeklyResetsAt: Date?

        if let freePool = extractPoolMetric(
            from: payload,
            keys: ["freeTierUsage", "free_tier_usage", "ampFree", "amp_free", "free"],
            label: "Amp Free",
            now: now
        ) {
            metrics.append(freePool)
            sessionPercent = freePool.remainingPercent
            sessionResetsAt = freePool.resetsAt
        }

        if let agentPool = extractPoolMetric(
            from: payload,
            keys: ["agentUsage", "agent_usage", "agent", "monthlyAgent", "monthly_agent"],
            label: "Agent",
            now: now
        ) {
            metrics.append(agentPool)
            if weeklyPercent == nil {
                weeklyPercent = agentPool.remainingPercent
                weeklyResetsAt = agentPool.resetsAt
            }
        }

        if let orbPool = extractPoolMetric(
            from: payload,
            keys: ["orbUsage", "orb_usage", "orb", "monthlyOrb", "monthly_orb"],
            label: "Orb",
            now: now
        ) {
            metrics.append(orbPool)
            if weeklyPercent == nil {
                weeklyPercent = orbPool.remainingPercent
                weeklyResetsAt = orbPool.resetsAt
            }
        }

        if let credits = extractCreditsMetric(from: payload) {
            metrics.append(credits)
        }

        if metrics.isEmpty, let displayText = extractDisplayText(from: payload) {
            return try parseText(displayText, now: now)
        }

        guard !metrics.isEmpty else {
            throw DirectAPIBalanceError.malformedResponse("Amp balance response missing usage metrics")
        }

        let plan = formatPlan(extractString(from: payload, keys: ["plan", "tier", "planName", "plan_name"]))
        return ProviderQuota(
            provider: "Amp",
            canonicalKey: "amp",
            plan: plan,
            sessionRemainingPercent: sessionPercent,
            sessionResetsAt: sessionResetsAt,
            weeklyRemainingPercent: weeklyPercent,
            weeklyResetsAt: weeklyResetsAt,
            metrics: metrics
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
}

private extension AmpUsageParser {
    struct ParsedLine {
        let item: QuotaMetricItem
        let isPrimary: Bool
        let isSecondary: Bool
    }

    static func stripANSIEscapes(_ text: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: "\\u{001B}\\[[0-9;]*[A-Za-z]") else {
            return text
        }
        let range = NSRange(text.startIndex ..< text.endIndex, in: text)
        return regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: "")
    }

    static func parsePlanLine(_ line: String) -> String? {
        let lowered = line.lowercased()
        guard lowered.hasPrefix("plan:") || lowered.hasPrefix("tier:") else { return nil }
        let value = line.split(separator: ":", maxSplits: 1).dropFirst().first
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
        return value.isEmpty ? nil : value
    }

    static func parseUsageLine(_ line: String, now: Date) -> ParsedLine? {
        let lowered = line.lowercased()
        let resetDate = extractResetDate(from: line, now: now)

        if lowered.contains("amp free") || lowered.hasPrefix("free:") || lowered.hasPrefix("free ") {
            if let metric = buildLinePoolMetric(label: "Amp Free", line: line, resetsAt: resetDate) {
                return ParsedLine(item: metric, isPrimary: true, isSecondary: false)
            }
        }

        if lowered.contains("agent") && !lowered.contains("user-agent") {
            if let metric = buildLinePoolMetric(label: "Agent", line: line, resetsAt: resetDate) {
                return ParsedLine(item: metric, isPrimary: false, isSecondary: true)
            }
        }

        if lowered.contains("orb") {
            if let metric = buildLinePoolMetric(label: "Orb", line: line, resetsAt: resetDate) {
                return ParsedLine(item: metric, isPrimary: false, isSecondary: true)
            }
        }

        if lowered.contains("credit") || lowered.contains("balance") {
            if let amount = firstCurrencyAmount(in: line) {
                let item = QuotaMetricItem(
                    label: "Credits",
                    remainingPercent: nil,
                    remainingLabel: DirectAPIBalancePoller.formatCurrency(amount, currency: "USD"),
                    resetsAt: resetDate
                )
                return ParsedLine(item: item, isPrimary: false, isSecondary: false)
            }
        }

        return nil
    }

    static func buildLinePoolMetric(label: String, line: String, resetsAt: Date?) -> QuotaMetricItem? {
        let lowered = line.lowercased()
        let isUsedRatio = lowered.contains("used") && !lowered.contains("remaining") && !lowered.contains("left")

        if let pair = firstCurrencyRatio(in: line), pair.total > 0 {
            let remaining = isUsedRatio ? max(0, pair.total - pair.amount) : max(0, pair.amount)
            let pct = SafeNumerics.clampedPercent((remaining / pair.total) * 100.0)
            let remStr = DirectAPIBalancePoller.formatCurrency(remaining, currency: "USD")
            let totalStr = DirectAPIBalancePoller.formatCurrency(pair.total, currency: "USD")
            return QuotaMetricItem(
                label: label,
                remainingPercent: pct,
                remainingLabel: "\(remStr) / \(totalStr)",
                resetsAt: resetsAt
            )
        }

        if let pctValue = firstPercentValue(in: line) {
            let remainingPct = isUsedRatio
                ? SafeNumerics.clampedPercent(100.0 - pctValue)
                : SafeNumerics.clampedPercent(pctValue)
            return QuotaMetricItem(
                label: label,
                remainingPercent: remainingPct,
                remainingLabel: nil,
                resetsAt: resetsAt
            )
        }

        if let amount = firstCurrencyAmount(in: line) {
            return QuotaMetricItem(
                label: label,
                remainingPercent: nil,
                remainingLabel: DirectAPIBalancePoller.formatCurrency(max(0, amount), currency: "USD"),
                resetsAt: resetsAt
            )
        }

        return nil
    }

    static func firstCurrencyRatio(in text: String) -> (amount: Double, total: Double)? {
        let pattern = #"\$([0-9]+(?:\.[0-9]+)?)\s*/\s*\$([0-9]+(?:\.[0-9]+)?)"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex ..< text.endIndex, in: text)),
              let r1 = Range(match.range(at: 1), in: text),
              let r2 = Range(match.range(at: 2), in: text),
              let first = Double(text[r1]),
              let second = Double(text[r2]),
              first.isFinite, second.isFinite else { return nil }
        return (first, second)
    }

    static func firstCurrencyAmount(in text: String) -> Double? {
        let pattern = #"\$([0-9]+(?:\.[0-9]+)?)"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex ..< text.endIndex, in: text)),
              let range = Range(match.range(at: 1), in: text),
              let value = Double(text[range]),
              value.isFinite else { return nil }
        return value
    }

    static func firstPercentValue(in text: String) -> Double? {
        let pattern = #"([0-9]+(?:\.[0-9]+)?)\s*%"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex ..< text.endIndex, in: text)),
              let range = Range(match.range(at: 1), in: text),
              let value = Double(text[range]),
              value.isFinite else { return nil }
        return value
    }

    static func extractResetDate(from line: String, now: Date) -> Date? {
        let isoPattern = #"([0-9]{4}-[0-9]{2}-[0-9]{2}"#
            + #"(?:T[0-9]{2}:[0-9]{2}:[0-9]{2}(?:\.[0-9]+)?(?:Z|[+-][0-9]{2}:?[0-9]{2})?)?)"#
        if let regex = try? NSRegularExpression(pattern: isoPattern),
           let match = regex.firstMatch(in: line, range: NSRange(line.startIndex ..< line.endIndex, in: line)),
           let range = Range(match.range(at: 1), in: line),
           let parsed = QuotaParser.parseDate(String(line[range]))
        {
            return parsed
        }
        let relPattern = #"(?i)resets?\s+in\s+(?:(\d+)\s*d)?\s*(?:(\d+)\s*h)?\s*(?:(\d+)\s*m)?"#
        guard let regex = try? NSRegularExpression(pattern: relPattern),
              let match = regex.firstMatch(in: line, range: NSRange(line.startIndex ..< line.endIndex, in: line))
        else { return nil }

        let days = captureInt(match, at: 1, in: line) ?? 0
        let hours = captureInt(match, at: 2, in: line) ?? 0
        let minutes = captureInt(match, at: 3, in: line) ?? 0
        let totalSeconds = TimeInterval((days * 86_400) + (hours * 3600) + (minutes * 60))
        return totalSeconds > 0 ? now.addingTimeInterval(totalSeconds) : nil
    }

    static func captureInt(_ match: NSTextCheckingResult, at index: Int, in text: String) -> Int? {
        guard index < match.numberOfRanges,
              let range = Range(match.range(at: index), in: text) else { return nil }
        return Int(text[range])
    }

    static func extractPoolMetric(
        from payload: [String: Any],
        keys: [String],
        label: String,
        now: Date
    ) -> QuotaMetricItem? {
        for key in keys {
            guard let dict = payload[key] as? [String: Any] else { continue }
            let resetsAt = parseDateValue(
                dict["resetsAt"] ?? dict["resets_at"] ?? dict["resetAt"] ?? dict["reset_at"],
                now: now
            )
            let currency = extractString(from: dict, keys: ["currency"]) ?? "USD"
            let limit = extractDouble(from: dict, keys: ["limit", "quota", "allowance", "total", "max"])
            let remaining = extractDouble(from: dict, keys: ["remaining", "balance", "left"])
            let used = extractDouble(from: dict, keys: ["used", "spent"])
            let pctRemaining = extractDouble(
                from: dict,
                keys: ["remainingPercent", "remaining_percent", "percentRemaining"]
            )
            let pctUsed = extractDouble(from: dict, keys: ["usedPercent", "used_percent", "percentUsed"])

            if let pctRemaining {
                let remainingText = remaining.map {
                    DirectAPIBalancePoller.formatCurrency(max(0, $0), currency: currency)
                }
                return QuotaMetricItem(
                    label: label,
                    remainingPercent: SafeNumerics.clampedPercent(pctRemaining),
                    remainingLabel: remainingText,
                    resetsAt: resetsAt
                )
            }
            if let limit, limit > 0 {
                let effectiveRemaining: Double
                if let remaining {
                    effectiveRemaining = max(0, remaining)
                } else if let used {
                    effectiveRemaining = max(0, limit - used)
                } else {
                    continue
                }
                let pct = SafeNumerics.clampedPercent((effectiveRemaining / limit) * 100.0)
                let remLabel = DirectAPIBalancePoller.formatCurrency(effectiveRemaining, currency: currency)
                let limLabel = DirectAPIBalancePoller.formatCurrency(limit, currency: currency)
                return QuotaMetricItem(
                    label: label,
                    remainingPercent: pct,
                    remainingLabel: "\(remLabel) / \(limLabel)",
                    resetsAt: resetsAt
                )
            }
            if let pctUsed {
                return QuotaMetricItem(
                    label: label,
                    remainingPercent: SafeNumerics.clampedPercent(100.0 - pctUsed),
                    remainingLabel: nil,
                    resetsAt: resetsAt
                )
            }
        }
        return nil
    }

    static func extractCreditsMetric(from payload: [String: Any]) -> QuotaMetricItem? {
        let creditKeys = ["credits", "paidCredits", "paid_credits", "individualCredits", "individual_credits"]
        for key in creditKeys {
            if let amount = numberValue(payload[key]) {
                return QuotaMetricItem(
                    label: "Credits",
                    remainingPercent: nil,
                    remainingLabel: DirectAPIBalancePoller.formatCurrency(max(0, amount), currency: "USD"),
                    resetsAt: nil
                )
            }
            if let dict = payload[key] as? [String: Any],
               let amount = extractDouble(from: dict, keys: ["remaining", "balance", "amount", "available"])
            {
                let currency = extractString(from: dict, keys: ["currency"]) ?? "USD"
                return QuotaMetricItem(
                    label: "Credits",
                    remainingPercent: nil,
                    remainingLabel: DirectAPIBalancePoller.formatCurrency(max(0, amount), currency: currency),
                    resetsAt: nil
                )
            }
        }
        return nil
    }

    static func extractDisplayText(from payload: [String: Any]) -> String? {
        extractString(from: payload, keys: ["displayText", "display_text", "text", "summary"])
    }

    static func extractString(from dict: [String: Any], keys: [String]) -> String? {
        for key in keys {
            if let value = dict[key] as? String {
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { return trimmed }
            }
        }
        return nil
    }

    static func extractDouble(from dict: [String: Any], keys: [String]) -> Double? {
        for key in keys {
            if let value = numberValue(dict[key]) {
                return value
            }
        }
        return nil
    }

    static func numberValue(_ raw: Any?) -> Double? {
        if let num = raw as? Double, num.isFinite { return num }
        if let num = raw as? Int { return Double(num) }
        if let num = raw as? NSNumber {
            let val = num.doubleValue
            return val.isFinite ? val : nil
        }
        if let str = raw as? String,
           let val = Double(str.trimmingCharacters(in: .whitespacesAndNewlines)),
           val.isFinite
        {
            return val
        }
        return nil
    }

    static func parseDateValue(_ raw: Any?, now: Date) -> Date? {
        if let str = raw as? String {
            return QuotaParser.parseDate(str) ?? extractResetDate(from: str, now: now)
        }
        if let num = numberValue(raw), num > 0 {
            let seconds = num > 100_000_000_000 ? num / 1000.0 : num
            return Date(timeIntervalSince1970: seconds)
        }
        return nil
    }

    static func formatPlan(_ raw: String?) -> String {
        guard let raw, !raw.isEmpty else { return "Amp" }
        return raw
    }

    static func defaultPlan(for metrics: [QuotaMetricItem]) -> String {
        if metrics.contains(where: { $0.label == "Agent" || $0.label == "Orb" }) {
            return "Pro"
        }
        if metrics.contains(where: { $0.label == "Amp Free" }) {
            return "Free"
        }
        return "Amp"
    }
}
