import Foundation

/// Semantic metric label keys emitted by direct API balance adapters (DeepSeek, OpenRouter).
/// Raw values remain canonical English keys for storage and wire compatibility while UI layers
/// translate them via `localizedLabel(for:chinese:)`.
public enum DirectAPIMetricLabel: String, CaseIterable, Codable, Equatable, Sendable {
    case balance = "Balance"
    case paid = "Paid"
    case granted = "Granted"
    case used = "Used"
    case monthly = "Monthly"
    case daily = "Daily"
    case topUp = "Top-up"
    case messages = "Messages"
    case flowActions = "Flow Actions"
    case bonus = "Bonus"
    case addOn = "Add-on"
    case overage = "Overage"

    public func localized(chinese: Bool = prefersChinese) -> String {
        if chinese, let translated = diagnosticsZhMap[rawValue] {
            return translated
        }
        return L(rawValue, chinese: chinese)
    }

    public static func localizedLabel(for rawLabel: String, chinese: Bool = prefersChinese) -> String {
        let trimmed = rawLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        if let semantic = DirectAPIMetricLabel(rawValue: trimmed) {
            return semantic.localized(chinese: chinese)
        }
        return rawLabel
    }
}

public extension DirectAPIBalanceError {
    /// Plain-language, user-facing localized diagnostic message with sensitive tokens and paths redacted.
    func localizedUserMessage(chinese: Bool = prefersChinese) -> String {
        switch self {
        case .invalidURL:
            L("Invalid API endpoint URL", chinese: chinese)
        case let .authenticationFailed(statusCode):
            String(
                format: L("API key rejected (HTTP %d) — check your key in Settings", chinese: chinese),
                statusCode
            )
        case .rateLimited:
            L("Rate limited by provider — try again shortly", chinese: chinese)
        case let .httpStatus(code):
            Self.httpStatusUserMessage(code, chinese: chinese)
        case .timedOut:
            L("Request timed out — check network and retry", chinese: chinese)
        case .disallowedRedirect:
            L("Blocked unexpected redirect from provider", chinese: chinese)
        case .responseTooLarge:
            L("Provider response exceeded safety size limit", chinese: chinese)
        case .malformedResponse:
            L("Unexpected response format from provider", chinese: chinese)
        case .networkError:
            L("Network connection failed — check your connection", chinese: chinese)
        }
    }

    private static func httpStatusUserMessage(_ code: Int, chinese: Bool) -> String {
        if code == 429 {
            return L("Rate limited by provider — try again shortly", chinese: chinese)
        }
        if (500 ... 599).contains(code) {
            return String(
                format: L("Provider service error (HTTP %d) — try again later", chinese: chinese),
                code
            )
        }
        return String(
            format: L("Provider returned HTTP %d", chinese: chinese),
            code
        )
    }
}

public extension DirectAPIBalancePoller {
    /// Maps a failed direct API `SourceHealth` record into plain-language localized guidance.
    static func localizedSourceFailureReason(
        errorCategory: QuotaErrorCategory?,
        exitCode: Int32?,
        message: String?,
        chinese: Bool = prefersChinese
    ) -> String {
        if let statusMessage = localizedExitCodeMessage(exitCode: exitCode, chinese: chinese) {
            return statusMessage
        }
        if let hintMessage = localizedMessageHint(message, chinese: chinese) {
            return hintMessage
        }

        switch errorCategory ?? .unknown {
        case .authExpired:
            return L("API key rejected — check your key in Settings", chinese: chinese)
        case .rateLimited:
            return L("Rate limited by provider — try again shortly", chinese: chinese)
        case .timeout:
            return DirectAPIBalanceError.timedOut.localizedUserMessage(chinese: chinese)
        case .invalidOutput:
            return DirectAPIBalanceError.malformedResponse("").localizedUserMessage(chinese: chinese)
        case .executionFailed:
            return L("Provider API request failed — try again shortly", chinese: chinese)
        case .binaryNotFound:
            return L("CLI not found", chinese: chinese)
        case .unknown:
            return DirectAPIBalanceError.networkError("").localizedUserMessage(chinese: chinese)
        }
    }

    private static func localizedExitCodeMessage(exitCode: Int32?, chinese: Bool) -> String? {
        guard let exitCode else { return nil }
        let code = Int(exitCode)
        if code == 401 || code == 403 {
            return DirectAPIBalanceError.authenticationFailed(statusCode: code)
                .localizedUserMessage(chinese: chinese)
        }
        if code >= 400 {
            return DirectAPIBalanceError.httpStatus(code).localizedUserMessage(chinese: chinese)
        }
        return nil
    }

    private static func localizedMessageHint(_ message: String?, chinese: Bool) -> String? {
        let lower = (message ?? "").lowercased()
        if lower.contains("redirect") {
            return DirectAPIBalanceError.disallowedRedirect.localizedUserMessage(chinese: chinese)
        }
        if lower.contains("invalid https endpoint") {
            return DirectAPIBalanceError.invalidURL.localizedUserMessage(chinese: chinese)
        }
        if lower.contains("exceeded") {
            return DirectAPIBalanceError.responseTooLarge(maxBytes: 0).localizedUserMessage(chinese: chinese)
        }
        return nil
    }
}
