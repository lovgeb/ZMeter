import SwiftUI

/// Tracked subscription sources for token attribution.
enum SubscriptionSource: String, CaseIterable, Identifiable, Equatable {
    case zhipuGLM
    case googleOne

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .zhipuGLM:
            return prefersChinese ? "智谱 GLM" : "Zhipu GLM"
        case .googleOne:
            return "Google One"
        }
    }

    var color: Color {
        switch self {
        case .zhipuGLM:
            return Color(red: 0.23, green: 0.38, blue: 0.90)
        case .googleOne:
            return Color(red: 0.05, green: 0.65, blue: 0.60)
        }
    }

    /// Classifies a usage row to a tracked subscription source based on client,
    /// raw/canonical model id, and tokscale `providerId`.
    ///
    /// Third-party relays (qiniu, siliconflow, clinepass, magpie, standalone wecom_glm,
    /// etc.) and search providers (`web`) return `nil`.
    static func classify(
        client: String,
        rawModelId: String,
        canonicalModelId: String,
        providerId: String?
    ) -> SubscriptionSource? {
        let c = client.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        if c == "antigravity" || c == "antigravity-cli" || c == "gemini" {
            return .googleOne
        }

        var providerTokenCount = 0
        var hasZhipuProvider = false

        if let providerId, !providerId.isEmpty {
            var segmentStart = providerId.startIndex
            while segmentStart <= providerId.endIndex {
                let segmentEnd = providerId[segmentStart...].firstIndex(of: ",") ?? providerId.endIndex
                let trimmed = trimmedSlice(providerId[segmentStart..<segmentEnd])
                if !trimmed.isEmpty {
                    providerTokenCount += 1
                    let token = trimmed.lowercased()
                    if isGoogleProvider(token) {
                        return .googleOne
                    }
                    if !hasZhipuProvider && isZhipuProvider(token) {
                        hasZhipuProvider = true
                    }
                }
                if segmentEnd == providerId.endIndex {
                    break
                }
                segmentStart = providerId.index(after: segmentEnd)
            }
        }

        var lowerRaw: String?
        func rawLower() -> String {
            if let cached = lowerRaw { return cached }
            let value = rawModelId.lowercased()
            lowerRaw = value
            return value
        }

        var lowerCanon: String?
        func canonLower() -> String {
            if let cached = lowerCanon { return cached }
            let value = canonicalModelId.lowercased()
            lowerCanon = value
            return value
        }

        if hasZhipuProvider {
            if providerTokenCount == 1 || isGLMModel(raw: rawLower, canon: canonLower) {
                return .zhipuGLM
            }
        }

        if c == "zcode" {
            return .zhipuGLM
        }

        if providerTokenCount == 0 {
            if (c == "autoclaw" || c == "deveco" || c == "t3") && isGLMModel(raw: rawLower, canon: canonLower) {
                return .zhipuGLM
            }
            if c == "t3" {
                let canon = canonLower()
                if canon.hasPrefix("gemini") || canon.hasPrefix("claude") {
                    return .googleOne
                }
            }
        }

        if rawLower().contains("bigmodel.cn") {
            return .zhipuGLM
        }

        return nil
    }

    private static func trimmedSlice(_ slice: Substring) -> Substring {
        let scalars = slice.unicodeScalars
        var start = scalars.startIndex
        var end = scalars.endIndex
        while start < end, CharacterSet.whitespacesAndNewlines.contains(scalars[start]) {
            start = scalars.index(after: start)
        }
        while end > start {
            let prev = scalars.index(before: end)
            if CharacterSet.whitespacesAndNewlines.contains(scalars[prev]) {
                end = prev
            } else {
                break
            }
        }
        return slice[start..<end]
    }

    private static func isGoogleProvider(_ p: String) -> Bool {
        p == "google"
            || p == "google-antigravity"
            || p == "google-ai-ultra"
            || p == "google_ai_ultra"
            || p == "google-one"
            || p == "google_one"
            || p == "antigravity"
            || p.hasPrefix("google-antigravity")
            || p.hasPrefix("google-ai-")
            || p.hasPrefix("google_ai_")
            || p.hasPrefix("google-one")
            || p.hasPrefix("google_one")
            || p.hasPrefix("antigravity")
    }

    private static func isZhipuProvider(_ p: String) -> Bool {
        p == "zhipu"
            || p == "zhipuai"
            || p == "zai"
            || p == "bigmodel"
            || p.hasPrefix("zhipu")
            || p.hasPrefix("zai-")
            || p.hasPrefix("zai_")
    }

    private static func isGLMModel(raw: () -> String, canon: () -> String) -> Bool {
        let c = canon()
        if c.hasPrefix("glm") || c.hasPrefix("zai") || c.contains("glm-") {
            return true
        }
        let r = raw()
        return r.contains("glm") || r.hasPrefix("zai") || r.contains("bigmodel.cn")
    }
}

/// Aggregated usage under a single tracked subscription source within a period.
struct SubscriptionSourceUsage: Identifiable {
    var id: String { source.id }
    let source: SubscriptionSource
    let bucket: Bucket
    /// Sorted by tokens descending; `model` holds the client/agent ID.
    let agents: [ModelSegment]
    /// Sorted by tokens descending; canonical model names.
    let models: [ModelSegment]
    /// clientID -> top canonical model names sorted by tokens descending under this source.
    let agentModels: [String: [String]]

    static func empty(_ source: SubscriptionSource) -> SubscriptionSourceUsage {
        SubscriptionSourceUsage(
            source: source,
            bucket: Bucket(),
            agents: [],
            models: [],
            agentModels: [:]
        )
    }
}
