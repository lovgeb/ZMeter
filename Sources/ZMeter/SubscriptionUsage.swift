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
        let raw = rawModelId.lowercased()
        let canon = canonicalModelId.lowercased()

        let providerTokens: [String] = (providerId ?? "")
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }

        if c == "antigravity" || c == "antigravity-cli" || c == "gemini" {
            return .googleOne
        }

        if providerTokens.contains(where: isGoogleProvider) {
            return .googleOne
        }

        if providerTokens.contains(where: isZhipuProvider) {
            if providerTokens.count == 1 || isGLMModel(raw, canon) {
                return .zhipuGLM
            }
        }

        if c == "zcode" {
            return .zhipuGLM
        }

        if providerTokens.isEmpty {
            if (c == "autoclaw" || c == "deveco" || c == "t3") && isGLMModel(raw, canon) {
                return .zhipuGLM
            }
            if c == "t3" && (canon.hasPrefix("gemini") || canon.hasPrefix("claude")) {
                return .googleOne
            }
        }

        if raw.contains("bigmodel.cn") {
            return .zhipuGLM
        }

        return nil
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

    private static func isGLMModel(_ raw: String, _ canon: String) -> Bool {
        canon.hasPrefix("glm")
            || canon.hasPrefix("zai")
            || canon.contains("glm-")
            || raw.contains("glm")
            || raw.hasPrefix("zai")
            || raw.contains("bigmodel.cn")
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
