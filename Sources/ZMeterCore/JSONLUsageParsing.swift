import Foundation

enum JSONLSessionSourceKind: String, Codable, Equatable, Sendable {
    case claude
    case omp
    case codex

    var identifier: String {
        switch self {
        case .claude: "claude"
        case .omp: OmpReader.clientID
        case .codex: "codex"
        }
    }
}

struct ParsedJSONLUsage: Equatable, Sendable {
    let timestamp: Date
    let model: String
    let inputTokens: Int
    let outputTokens: Int
    let cacheReadTokens: Int
    let cacheWriteTokens: Int
    let reasoningTokens: Int
    let explicitCostUSD: Double

    var totalTokens: Int {
        SafeNumerics.sumSaturating(
            inputTokens,
            outputTokens,
            cacheReadTokens,
            cacheWriteTokens,
            reasoningTokens
        )
    }
}

enum JSONLUsageParsing {
    private static let scanNeedles: [Data] = [
        Data("\"usage\"".utf8),
        Data("token_usage".utf8),
        Data("\"model\"".utf8),
        Data("\"cwd\"".utf8),
        Data("\"workingDirectory\"".utf8),
        Data("\"projectDir\"".utf8),
        Data("\"workspace\"".utf8),
        Data("\"gitBranch\"".utf8),
        Data("\"git_branch\"".utf8),
        Data("\"branch\"".utf8)
    ]

    static func mightContainProjectOrUsage(_ lineData: Data) -> Bool {
        scanNeedles.contains { lineData.range(of: $0) != nil }
    }

    static func extractProjectIdentity(from json: [String: Any]) -> ProjectIdentity? {
        firstSessionValue(in: json, extract: extractProjectIdentityFromDictionary)
    }

    static func extractGitBranch(from json: [String: Any]) -> String? {
        firstSessionValue(in: json, extract: extractGitBranchFromDictionary)
    }

    static func extractContextModel(from json: [String: Any], kind: JSONLSessionSourceKind) -> String? {
        guard kind == .codex else { return nil }
        if let payload = json["payload"] as? [String: Any],
           let model = payload["model"] as? String,
           !model.isEmpty
        {
            return model
        }
        if let model = json["model"] as? String, !model.isEmpty {
            return model
        }
        return nil
    }

    static func parseClaudeUsage(
        from json: [String: Any],
        dates: ReaderDateParsers
    ) -> ParsedJSONLUsage? {
        parseMessageUsage(from: json, dates: dates, requireAssistantRole: true)
    }

    static func parseMessageUsage(
        from json: [String: Any],
        dates: ReaderDateParsers,
        requireAssistantRole: Bool
    ) -> ParsedJSONLUsage? {
        guard let stamp = json["timestamp"] as? String, let date = dates.parseISO8601(stamp) else { return nil }
        let message = json["message"] as? [String: Any]
        guard let usageDict = (message?["usage"] as? [String: Any]) ?? (json["usage"] as? [String: Any]) else {
            return nil
        }

        if requireAssistantRole {
            let role = (message?["role"] as? String) ?? (json["type"] as? String)
            if let role, role != "assistant" {
                return nil
            }
        }

        let rawModel = (message?["model"] as? String) ?? (json["model"] as? String)
        guard let model = rawModel, !model.isEmpty else { return nil }

        let usage = ParsedJSONLUsage(
            timestamp: date,
            model: model,
            inputTokens: intValue(usageDict, keys: ["input_tokens", "inputTokens", "input"]),
            outputTokens: intValue(usageDict, keys: ["output_tokens", "outputTokens", "output"]),
            cacheReadTokens: intValue(
                usageDict,
                keys: ["cache_read_input_tokens", "cacheReadInputTokens", "cacheRead"]
            ),
            cacheWriteTokens: intValue(
                usageDict,
                keys: ["cache_creation_input_tokens", "cacheCreationInputTokens", "cacheWrite"]
            ),
            reasoningTokens: intValue(usageDict, keys: ["reasoning_tokens", "reasoningTokens", "reasoning"]),
            explicitCostUSD: explicitCostUSD(from: json, usage: usageDict)
        )
        return usage.totalTokens > 0 ? usage : nil
    }

    static func parseCodexUsage(
        from json: [String: Any],
        dates: ReaderDateParsers,
        fallbackModel: String? = nil
    ) -> ParsedJSONLUsage? {
        guard let stamp = json["timestamp"] as? String, let date = dates.parseISO8601(stamp) else { return nil }
        let payload = json["payload"] as? [String: Any]
        let info = payload?["info"] as? [String: Any]
        let usageDict = (info?["last_token_usage"] as? [String: Any])
            ?? (payload?["usage"] as? [String: Any])
            ?? (json["usage"] as? [String: Any])
        guard let usageDict else { return nil }

        let model = (payload?["model"] as? String)
            ?? (json["model"] as? String)
            ?? fallbackModel
            ?? "gpt-5-codex"
        let usage = ParsedJSONLUsage(
            timestamp: date,
            model: model,
            inputTokens: intValue(usageDict, keys: ["input_tokens", "inputTokens", "input"]),
            outputTokens: intValue(usageDict, keys: ["output_tokens", "outputTokens", "output"]),
            cacheReadTokens: intValue(
                usageDict,
                keys: ["cached_input_tokens", "cache_read_input_tokens", "cacheReadInputTokens", "cacheRead"]
            ),
            cacheWriteTokens: intValue(
                usageDict,
                keys: ["cache_creation_input_tokens", "cacheCreationInputTokens", "cacheWrite"]
            ),
            reasoningTokens: intValue(
                usageDict,
                keys: ["reasoning_output_tokens", "reasoning_tokens", "reasoningTokens", "reasoning"]
            ),
            explicitCostUSD: explicitCostUSD(from: json, usage: usageDict)
        )
        return usage.totalTokens > 0 ? usage : nil
    }

    static func explicitCostUSD(from json: [String: Any], usage: [String: Any]) -> Double {
        let nestedCost = (usage["cost"] as? [String: Any])?["total"] as? Double
        let rawCost = (json["costUSD"] as? Double) ?? (usage["costUSD"] as? Double) ?? nestedCost ?? 0
        return (rawCost.isFinite && rawCost > 0) ? rawCost : 0
    }

    static func intValue(_ dict: [String: Any], keys: [String]) -> Int {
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

    private static func firstSessionValue<T>(
        in json: [String: Any],
        extract: ([String: Any]) -> T?
    ) -> T? {
        if let direct = extract(json) {
            return direct
        }
        if let meta = json["session"] as? [String: Any],
           let nested = extract(meta)
        {
            return nested
        }
        if let payload = json["payload"] as? [String: Any] {
            if let nested = extract(payload) {
                return nested
            }
            if let payloadSession = payload["session"] as? [String: Any],
               let nested = extract(payloadSession)
            {
                return nested
            }
        }
        return nil
    }

    private static func extractProjectIdentityFromDictionary(_ dict: [String: Any]) -> ProjectIdentity? {
        for key in ["cwd", "workingDirectory", "projectDir", "workspace"] {
            if let raw = dict[key] as? String, let sanitized = ProjectPathSanitizer.sanitize(raw) {
                return sanitized
            }
        }
        return nil
    }

    private static func extractGitBranchFromDictionary(_ dict: [String: Any]) -> String? {
        for key in ["gitBranch", "git_branch", "branch"] {
            if let raw = dict[key] as? String, let sanitized = ProjectPathSanitizer.sanitizeBranch(raw) {
                return sanitized
            }
        }
        if let git = dict["git"] as? [String: Any],
           let raw = git["branch"] as? String,
           let sanitized = ProjectPathSanitizer.sanitizeBranch(raw)
        {
            return sanitized
        }
        return nil
    }
}
