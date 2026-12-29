import Foundation

extension ProjectSessionScanner {
    struct ParsedUsageRecord {
        let date: Date
        let model: String
        let usage: ProjectDayUsage
    }

    static func mightContainProjectOrUsage(_ lineData: Data) -> Bool {
        lineData.range(of: usageNeedle) != nil
            || lineData.range(of: cwdNeedle) != nil
            || lineData.range(of: workingDirNeedle) != nil
    }

    static func extractProjectIdentity(from json: [String: Any]) -> ProjectIdentity? {
        for key in ["cwd", "workingDirectory", "projectDir", "workspace"] {
            if let raw = json[key] as? String, let sanitized = ProjectPathSanitizer.sanitize(raw) {
                return sanitized
            }
        }
        if let meta = json["session"] as? [String: Any] {
            for key in ["cwd", "workingDirectory"] {
                if let raw = meta[key] as? String, let sanitized = ProjectPathSanitizer.sanitize(raw) {
                    return sanitized
                }
            }
        }
        return nil
    }

    func extractUsageRecord(
        from json: [String: Any],
        kind: SourceKind
    ) -> ParsedUsageRecord? {
        guard let stamp = json["timestamp"] as? String, let date = dates.parseISO8601(stamp) else { return nil }
        let message = json["message"] as? [String: Any]
        guard let usageDict = (message?["usage"] as? [String: Any]) ?? (json["usage"] as? [String: Any]) else {
            return nil
        }

        if kind == .claude {
            let role = (message?["role"] as? String) ?? (json["type"] as? String)
            if let role, role != "assistant" {
                return nil
            }
        }

        let rawModel = (message?["model"] as? String) ?? (json["model"] as? String)
        guard let model = rawModel, !model.isEmpty else { return nil }

        let input = Self.intValue(usageDict, keys: ["input_tokens", "inputTokens", "input"])
        let output = Self.intValue(usageDict, keys: ["output_tokens", "outputTokens", "output"])
        let cacheRead = Self.intValue(usageDict, keys: ["cache_read_input_tokens", "cacheReadInputTokens", "cacheRead"])
        let cacheWrite = Self.intValue(
            usageDict,
            keys: ["cache_creation_input_tokens", "cacheCreationInputTokens", "cacheWrite"]
        )
        let reasoning = Self.intValue(usageDict, keys: ["reasoning_tokens", "reasoningTokens", "reasoning"])

        let nestedCost = (usageDict["cost"] as? [String: Any])?["total"] as? Double
        let rawCost = (json["costUSD"] as? Double) ?? (usageDict["costUSD"] as? Double) ?? nestedCost ?? 0
        let validCost = (rawCost.isFinite && rawCost > 0) ? rawCost : 0
        let usage = ProjectDayUsage(
            input: input,
            output: output,
            cacheRead: cacheRead,
            cacheWrite: cacheWrite,
            reasoning: reasoning,
            explicitCostUSD: validCost,
            explicitPricedTokens: validCost > 0
                ? SafeNumerics.sumSaturating(input, output, cacheRead, cacheWrite, reasoning)
                : 0
        )
        guard usage.tokens > 0 else { return nil }
        return ParsedUsageRecord(date: date, model: model, usage: usage)
    }

    private static func intValue(_ dict: [String: Any], keys: [String]) -> Int {
        for key in keys {
            if let intVal = dict[key] as? Int {
                return SafeNumerics.clampNonNegative(intVal)
            }
            if let num = dict[key] as? NSNumber {
                return SafeNumerics.clampNonNegative(num.intValue)
            }
        }
        return 0
    }
}
