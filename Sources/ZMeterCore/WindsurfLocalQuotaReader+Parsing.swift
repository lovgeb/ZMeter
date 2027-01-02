import Foundation

extension WindsurfLocalQuotaReader {
    static func parseQuotaPayload(
        _ root: [String: Any],
        sourcePath: String,
        now: Date
    ) -> (quota: ProviderQuota, metadata: LocalIDEQuotaMetadata)? {
        let payload = unwrapNestedPayload(root)
        let dailyWindow = parseDailyWindow(from: payload)
        let weeklyWindow = parseWeeklyWindow(from: payload)
        let messages = parseMessageCredits(from: payload)
        let flowActions = parseFlowActionCredits(from: payload)

        let metrics = buildMetrics(
            daily: dailyWindow,
            weekly: weeklyWindow,
            messages: messages,
            flowActions: flowActions
        )
        guard !metrics.isEmpty else { return nil }

        let plan = extractPlanName(from: payload) ?? extractPlanName(from: root) ?? "Windsurf"
        let quota = ProviderQuota(
            provider: "Windsurf",
            canonicalKey: "windsurf",
            plan: plan,
            sessionRemainingPercent: dailyWindow?.remainingPercent,
            sessionResetsAt: dailyWindow?.resetsAt,
            sessionWindowDuration: dailyWindow != nil ? dailyWindowDuration : nil,
            weeklyRemainingPercent: weeklyWindow?.remainingPercent,
            weeklyResetsAt: weeklyWindow?.resetsAt,
            weeklyWindowDuration: weeklyWindow != nil ? QuotaWindowDuration.weekly : nil,
            metrics: metrics
        )
        let summary = buildSummary(daily: dailyWindow, weekly: weeklyWindow, messages: messages, flow: flowActions)
        let metadata = LocalIDEQuotaMetadata(
            providerKey: "windsurf",
            sourcePath: sourcePath,
            detectedIDE: "Windsurf",
            lastReadAt: now,
            summary: summary,
            state: .healthy
        )
        return (quota, metadata)
    }

    private struct ParsedWindow {
        let remainingPercent: Double
        let resetsAt: Date?
    }

    private struct ParsedCreditBucket {
        let remaining: Double
        let limit: Double?

        var remainingPercent: Double? {
            guard let limit, limit > 0 else { return nil }
            return SafeNumerics.clampedPercent((remaining / limit) * 100.0)
        }

        var formattedLabel: String {
            let remText = formatCredit(remaining)
            if let limit, limit > 0 {
                return "\(remText) / \(formatCredit(limit))"
            }
            return remText
        }
    }

    private static func parseDailyWindow(from payload: [String: Any]) -> ParsedWindow? {
        parseWindow(
            from: payload,
            nestedKeys: ["daily", "dailyQuota", "daily_quota"],
            percentKeys: ["dailyRemainingPercent", "daily_remaining_percent", "dailyPercentLeft"],
            usedPercentKeys: ["dailyUsedPercent", "daily_used_percent", "dailyPercentUsed"],
            resetKeys: ["dailyResetsAt", "daily_resets_at", "dailyResetAt"]
        )
    }

    private static func parseWeeklyWindow(from payload: [String: Any]) -> ParsedWindow? {
        parseWindow(
            from: payload,
            nestedKeys: ["weekly", "weeklyQuota", "weekly_quota"],
            percentKeys: ["weeklyRemainingPercent", "weekly_remaining_percent", "weeklyPercentLeft"],
            usedPercentKeys: ["weeklyUsedPercent", "weekly_used_percent", "weeklyPercentUsed"],
            resetKeys: ["weeklyResetsAt", "weekly_resets_at", "weeklyResetAt"]
        )
    }

    private static func parseMessageCredits(from payload: [String: Any]) -> ParsedCreditBucket? {
        parseCreditBucket(
            from: payload,
            nestedKeys: ["messages", "messageCredits", "promptCredits", "prompt_credits"],
            usedKeys: ["usedPromptCredits", "used_prompt_credits", "usedMessageCredits"],
            remainingKeys: [
                "remainingPromptCredits",
                "remaining_prompt_credits",
                "remainingMessageCredits",
                "promptCreditsLeft"
            ],
            limitKeys: [
                "availablePromptCredits",
                "available_prompt_credits",
                "totalPromptCredits",
                "promptCreditsTotal",
                "messageCreditLimit"
            ]
        )
    }

    private static func parseFlowActionCredits(from payload: [String: Any]) -> ParsedCreditBucket? {
        parseCreditBucket(
            from: payload,
            nestedKeys: ["flowActions", "flowCredits", "flow_credits", "flowActionCredits"],
            usedKeys: ["usedFlowCredits", "used_flow_credits", "usedFlowActionCredits"],
            remainingKeys: [
                "remainingFlowCredits",
                "remaining_flow_credits",
                "remainingFlowActionCredits",
                "flowActionCreditsLeft"
            ],
            limitKeys: [
                "availableFlowCredits",
                "available_flow_credits",
                "totalFlowCredits",
                "flowActionCreditsTotal",
                "flowActionCreditLimit"
            ]
        )
    }

    private static func unwrapNestedPayload(_ root: [String: Any]) -> [String: Any] {
        for key in ["planStatus", "plan_status", "userStatus", "user_status", "quota", "data"] {
            if let nested = root[key] as? [String: Any] {
                return nested
            }
        }
        return root
    }

    private static func parseWindow(
        from dict: [String: Any],
        nestedKeys: [String],
        percentKeys: [String],
        usedPercentKeys: [String],
        resetKeys: [String]
    ) -> ParsedWindow? {
        for key in nestedKeys {
            if let nested = dict[key] as? [String: Any],
               let parsed = parseWindowObject(nested)
            {
                return parsed
            }
        }
        if let remaining = firstPercent(in: dict, keys: percentKeys) {
            return ParsedWindow(remainingPercent: remaining, resetsAt: firstDate(in: dict, keys: resetKeys))
        }
        if let used = firstPercent(in: dict, keys: usedPercentKeys),
           let remaining = SafeNumerics.clampedPercent(100.0 - used)
        {
            return ParsedWindow(remainingPercent: remaining, resetsAt: firstDate(in: dict, keys: resetKeys))
        }
        return nil
    }

    private static func parseWindowObject(_ dict: [String: Any]) -> ParsedWindow? {
        let resetsAt = firstDate(in: dict, keys: ["resetsAt", "resets_at", "resetAt", "reset_at", "nextReset"])
        if let rem = firstPercent(in: dict, keys: ["remainingPercent", "remaining_percent", "percentLeft"]) {
            return ParsedWindow(remainingPercent: rem, resetsAt: resetsAt)
        }
        if let used = firstPercent(in: dict, keys: ["usedPercent", "used_percent", "percentUsed"]),
           let rem = SafeNumerics.clampedPercent(100.0 - used)
        {
            return ParsedWindow(remainingPercent: rem, resetsAt: resetsAt)
        }
        if let limit = firstDouble(in: dict, keys: ["limit", "total", "max", "maximum"]), limit > 0 {
            if let remaining = firstDouble(in: dict, keys: ["remaining", "left", "available"]),
               let pct = SafeNumerics.clampedPercent((remaining / limit) * 100.0)
            {
                return ParsedWindow(remainingPercent: pct, resetsAt: resetsAt)
            }
            if let used = firstDouble(in: dict, keys: ["used", "current"]),
               let pct = SafeNumerics.clampedPercent(((limit - used) / limit) * 100.0)
            {
                return ParsedWindow(remainingPercent: pct, resetsAt: resetsAt)
            }
        }
        return nil
    }

    private static func parseCreditBucket(
        from dict: [String: Any],
        nestedKeys: [String],
        usedKeys: [String],
        remainingKeys: [String],
        limitKeys: [String]
    ) -> ParsedCreditBucket? {
        for key in nestedKeys {
            if let nested = dict[key] as? [String: Any] {
                let limit = firstDouble(in: nested, keys: ["limit", "total", "available", "max", "maximum"])
                if let rem = firstDouble(in: nested, keys: ["remaining", "left"]) {
                    return ParsedCreditBucket(remaining: max(0, rem), limit: limit)
                }
                if let used = firstDouble(in: nested, keys: ["used", "current"]), let limit, limit > 0 {
                    return ParsedCreditBucket(remaining: max(0, limit - used), limit: limit)
                }
            }
        }
        let limit = firstDouble(in: dict, keys: limitKeys)
        if let rem = firstDouble(in: dict, keys: remainingKeys) {
            return ParsedCreditBucket(remaining: max(0, rem), limit: limit)
        }
        if let used = firstDouble(in: dict, keys: usedKeys), let limit, limit > 0 {
            return ParsedCreditBucket(remaining: max(0, limit - used), limit: limit)
        }
        return nil
    }

    private static func buildMetrics(
        daily: ParsedWindow?,
        weekly: ParsedWindow?,
        messages: ParsedCreditBucket?,
        flowActions: ParsedCreditBucket?
    ) -> [QuotaMetricItem] {
        var items: [QuotaMetricItem] = []
        if let daily {
            items.append(QuotaMetricItem(
                label: DirectAPIMetricLabel.daily.rawValue,
                remainingPercent: daily.remainingPercent,
                remainingLabel: nil,
                resetsAt: daily.resetsAt,
                windowDuration: dailyWindowDuration
            ))
        }
        if let weekly {
            items.append(QuotaMetricItem(
                label: "Weekly",
                remainingPercent: weekly.remainingPercent,
                remainingLabel: nil,
                resetsAt: weekly.resetsAt,
                windowDuration: QuotaWindowDuration.weekly
            ))
        }
        if let messages {
            items.append(QuotaMetricItem(
                label: DirectAPIMetricLabel.messages.rawValue,
                remainingPercent: messages.remainingPercent,
                remainingLabel: messages.formattedLabel,
                resetsAt: nil
            ))
        }
        if let flowActions {
            items.append(QuotaMetricItem(
                label: DirectAPIMetricLabel.flowActions.rawValue,
                remainingPercent: flowActions.remainingPercent,
                remainingLabel: flowActions.formattedLabel,
                resetsAt: nil
            ))
        }
        return items
    }

    private static func buildSummary(
        daily: ParsedWindow?,
        weekly: ParsedWindow?,
        messages: ParsedCreditBucket?,
        flow: ParsedCreditBucket?
    ) -> String {
        if daily != nil, weekly != nil {
            return "Daily & Weekly credits"
        }
        if daily != nil {
            return "Daily credits"
        }
        if weekly != nil {
            return "Weekly credits"
        }
        if messages != nil || flow != nil {
            return "Message & Flow credits"
        }
        return "Local IDE state"
    }

    private static func extractPlanName(from dict: [String: Any]) -> String? {
        for key in ["planName", "plan_name", "plan", "tier", "planTier"] {
            if let value = dict[key] as? String {
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    return trimmed
                }
            }
            if let planInfo = dict[key] as? [String: Any],
               let name = planInfo["planName"] as? String ?? planInfo["name"] as? String
            {
                let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    return trimmed
                }
            }
        }
        return nil
    }

    private static func firstPercent(in dict: [String: Any], keys: [String]) -> Double? {
        guard let raw = firstDouble(in: dict, keys: keys) else { return nil }
        return SafeNumerics.clampedPercent(raw)
    }

    private static func firstDouble(in dict: [String: Any], keys: [String]) -> Double? {
        for key in keys {
            guard let raw = dict[key] else { continue }
            if let num = raw as? NSNumber {
                let val = num.doubleValue
                if val.isFinite { return val }
            }
            if let str = raw as? String, let val = Double(str.trimmingCharacters(in: .whitespacesAndNewlines)),
               val.isFinite
            {
                return val
            }
        }
        return nil
    }

    private static func firstDate(in dict: [String: Any], keys: [String]) -> Date? {
        for key in keys {
            guard let raw = dict[key] else { continue }
            if let str = raw as? String, let date = QuotaParser.parseDate(str) {
                return date
            }
            if let num = raw as? NSNumber {
                let seconds = num.doubleValue
                if seconds.isFinite, seconds > 1_000_000_000 {
                    let epoch = seconds > 10_000_000_000 ? seconds / 1000.0 : seconds
                    return Date(timeIntervalSince1970: epoch)
                }
            }
        }
        return nil
    }

    private static func formatCredit(_ value: Double) -> String {
        let clamped = value.isFinite ? max(0, value) : 0
        if clamped.rounded() == clamped {
            return String(format: "%.0f", locale: Locale(identifier: "en_US_POSIX"), clamped)
        }
        return String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), clamped)
    }

    static func parseJSONObject(from raw: String) -> [String: Any]? {
        guard let data = raw.data(using: .utf8) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }
}
