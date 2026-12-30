import Foundation

/// Extends `OmpReader` with per-turn extraction for the detached Session Explorer index,
/// sharing Oh My Pi's session root and JSONL schema without duplicating field parsing.
public extension OmpReader {
    /// Parsed token usage from a single Oh My Pi JSONL reply line.
    struct ParsedSessionTurn: Equatable, Sendable {
        public let timestamp: Date
        public let model: String
        public let inputTokens: Int
        public let outputTokens: Int
        public let cacheReadTokens: Int
        public let cacheWriteTokens: Int
        public let reasoningTokens: Int
        public let explicitCostUSD: Double

        public var totalTokens: Int {
            SafeNumerics.sumSaturating(
                inputTokens,
                outputTokens,
                cacheReadTokens,
                cacheWriteTokens,
                reasoningTokens
            )
        }
    }

    /// Parses a single Oh My Pi JSONL object into zero-PII per-turn token metadata.
    /// Skips zero-token tool/search entries (e.g. `"brave"`, `"exa"`).
    static func parseSessionTurn(
        from json: [String: Any],
        dates: ReaderDateParsers
    ) -> ParsedSessionTurn? {
        guard let stamp = json["timestamp"] as? String,
              let date = dates.parseISO8601(stamp),
              let message = json["message"] as? [String: Any],
              let model = message["model"] as? String,
              !model.isEmpty,
              let usage = message["usage"] as? [String: Any] else { return nil }

        let input = clampInt(usage["input"])
        let output = clampInt(usage["output"])
        let cacheRead = clampInt(usage["cacheRead"])
        let cacheWrite = clampInt(usage["cacheWrite"])
        let reasoning = clampInt(usage["reasoning"])
        let nestedCost = (usage["cost"] as? [String: Any])?["total"] as? Double
        let rawCost = (json["costUSD"] as? Double) ?? (usage["costUSD"] as? Double) ?? nestedCost ?? 0
        let validCost = (rawCost.isFinite && rawCost > 0) ? rawCost : 0

        let turn = ParsedSessionTurn(
            timestamp: date,
            model: model,
            inputTokens: input,
            outputTokens: output,
            cacheReadTokens: cacheRead,
            cacheWriteTokens: cacheWrite,
            reasoningTokens: reasoning,
            explicitCostUSD: validCost
        )
        return turn.totalTokens > 0 ? turn : nil
    }

    private static func clampInt(_ value: Any?) -> Int {
        if let intVal = value as? Int {
            return SafeNumerics.clampNonNegative(intVal)
        }
        if let num = value as? NSNumber {
            return SafeNumerics.clampNonNegative(num.intValue)
        }
        return 0
    }
}
