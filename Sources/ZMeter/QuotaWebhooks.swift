import Foundation
import ZMeterCore

enum WebhookURLValidationError: Error, Equatable, Sendable {
    case empty
    case malformedURL
    case unsupportedScheme(String)
    case insecureRemoteHost
    case keychainSaveFailed

    func localizedMessage(chinese: Bool = prefersChinese) -> String {
        switch self {
        case .empty:
            L("Enter a webhook URL", chinese: chinese)
        case .malformedURL:
            L("Invalid webhook URL", chinese: chinese)
        case .unsupportedScheme:
            L("Only https:// or local http:// URLs are supported", chinese: chinese)
        case .insecureRemoteHost:
            L("Remote endpoints must use https://", chinese: chinese)
        case .keychainSaveFailed:
            L("Failed to save webhook URL to Keychain", chinese: chinese)
        }
    }
}

enum WebhookURLValidator {
    /// Allows `https://` URLs and `http://` URLs targeting local network hosts
    /// (`localhost`, `127.0.0.1`, `::1`, or `*.local`).
    static func validate(_ raw: String) -> Result<URL, WebhookURLValidationError> {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .failure(.empty) }
        guard let components = URLComponents(string: trimmed), let rawScheme = components.scheme?.lowercased(),
              !rawScheme.isEmpty, let url = components.url else { return .failure(.malformedURL) }

        switch rawScheme {
        case "https":
            guard let host = components.host, !host.isEmpty else { return .failure(.malformedURL) }
            return .success(url)
        case "http":
            guard let host = components.host, !host.isEmpty else { return .failure(.malformedURL) }
            guard isLocalNetworkHost(host) else { return .failure(.insecureRemoteHost) }
            return .success(url)
        default:
            return .failure(.unsupportedScheme(rawScheme))
        }
    }

    static func isLocalNetworkHost(_ rawHost: String) -> Bool {
        let host = rawHost
            .trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
            .lowercased()
        if host == "localhost" || host == "127.0.0.1" || host == "::1" {
            return true
        }
        if host.hasSuffix(".local"), host.count > ".local".count, !host.hasPrefix(".") {
            return true
        }
        return false
    }
}

struct SlackWebhookPayload: Codable, Equatable, Sendable {
    let text: String
}

struct JSONWebhookPayload: Codable, Equatable, Sendable {
    let source: String
    let type: String
    let providerKey: String?
    let providerName: String?
    let window: String?
    let remainingPercent: Int?
    let thresholdPercent: Int?
    let resetsAt: String?
    let reauthCommand: String?
    let timestamp: String
    let message: String
}

enum QuotaWebhookPayloadBuilder {
    static func iso8601Timestamp(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        return formatter.string(from: date)
    }

    static func slackPayload(
        for event: QuotaAlertEvent,
        chinese: Bool = prefersChinese,
        calendar: Calendar = .current
    ) -> SlackWebhookPayload {
        SlackWebhookPayload(text: summaryText(for: event, chinese: chinese, calendar: calendar))
    }

    static func slackTestPayload(
        destinationLabel: String,
        thresholdPercent: Int,
        chinese: Bool = prefersChinese
    ) -> SlackWebhookPayload {
        let threshold = QuotaDisplaySettings.sanitizeThreshold(thresholdPercent)
        let trimmedLabel = destinationLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        let text = if chinese {
            if trimmedLabel.isEmpty {
                "[ZMeter] Webhook 测试消息 — 剩余配额 ≤ \(threshold)% 时提醒。"
            } else {
                "[ZMeter] “\(trimmedLabel)” Webhook 测试消息 — 剩余配额 ≤ \(threshold)% 时提醒。"
            }
        } else {
            if trimmedLabel.isEmpty {
                "[ZMeter] Test webhook alert — low-quota warning at \(threshold)%."
            } else {
                "[ZMeter] Test webhook alert for \"\(trimmedLabel)\" — low-quota warning at \(threshold)%."
            }
        }
        return SlackWebhookPayload(text: text)
    }

    static func jsonPayload(
        for event: QuotaAlertEvent,
        now: Date = Date(),
        chinese: Bool = prefersChinese,
        calendar: Calendar = .current
    ) -> JSONWebhookPayload {
        let summary = summaryText(for: event, chinese: chinese, calendar: calendar)
        let timestamp = iso8601Timestamp(now)

        switch event.kind {
        case let .low(remainingPercent, thresholdPercent, resetsAt):
            let pct = SafeNumerics.clampedRoundedPercent(remainingPercent) ?? 0
            return JSONWebhookPayload(
                source: "zmeter",
                type: "low",
                providerKey: event.providerKey,
                providerName: event.providerName,
                window: event.window.rawValue,
                remainingPercent: pct,
                thresholdPercent: QuotaDisplaySettings.sanitizeThreshold(thresholdPercent),
                resetsAt: resetsAt.map(iso8601Timestamp),
                reauthCommand: nil,
                timestamp: timestamp,
                message: summary
            )

        case let .pace(remainingPercent, _, _, resetsAt):
            return paceJSONPayload(
                event: event,
                remainingPercent: remainingPercent,
                resetsAt: resetsAt,
                timestamp: timestamp,
                summary: summary
            )

        case let .reset(remainingPercent, resetsAt):
            let pct = SafeNumerics.clampedRoundedPercent(remainingPercent) ?? 0
            return JSONWebhookPayload(
                source: "zmeter",
                type: "reset",
                providerKey: event.providerKey,
                providerName: event.providerName,
                window: event.window.rawValue,
                remainingPercent: pct,
                thresholdPercent: nil,
                resetsAt: resetsAt.map(iso8601Timestamp),
                reauthCommand: nil,
                timestamp: timestamp,
                message: summary
            )

        case let .authExpired(source, reauthCommand):
            return authExpiredJSONPayload(
                source: source,
                reauthCommand: reauthCommand,
                timestamp: timestamp,
                summary: summary,
                chinese: chinese
            )
        }
    }

    static func jsonTestPayload(
        destination: WebhookDestination,
        thresholdPercent: Int,
        now: Date = Date(),
        chinese: Bool = prefersChinese
    ) -> JSONWebhookPayload {
        let threshold = QuotaDisplaySettings.sanitizeThreshold(thresholdPercent)
        let providerName = destination.providerKey.map { QuotaParser.displayName(forProvider: $0) }
        let message = slackTestPayload(
            destinationLabel: destination.label,
            thresholdPercent: threshold,
            chinese: chinese
        ).text
        return JSONWebhookPayload(
            source: "zmeter",
            type: "test",
            providerKey: destination.providerKey,
            providerName: providerName,
            window: nil,
            remainingPercent: nil,
            thresholdPercent: threshold,
            resetsAt: nil,
            reauthCommand: nil,
            timestamp: iso8601Timestamp(now),
            message: message
        )
    }

    static func encodeBody(
        for event: QuotaAlertEvent,
        format: WebhookDestinationFormat,
        now: Date = Date(),
        chinese: Bool = prefersChinese,
        calendar: Calendar = .current
    ) throws -> Data {
        let encoder = makeEncoder()
        switch format {
        case .slack:
            return try encoder.encode(slackPayload(for: event, chinese: chinese, calendar: calendar))
        case .json:
            return try encoder.encode(jsonPayload(for: event, now: now, chinese: chinese, calendar: calendar))
        }
    }

    static func encodeTestBody(
        for destination: WebhookDestination,
        thresholdPercent: Int,
        now: Date = Date(),
        chinese: Bool = prefersChinese
    ) throws -> Data {
        let encoder = makeEncoder()
        switch destination.format {
        case .slack:
            return try encoder.encode(
                slackTestPayload(
                    destinationLabel: destination.label,
                    thresholdPercent: thresholdPercent,
                    chinese: chinese
                )
            )
        case .json:
            return try encoder.encode(
                jsonTestPayload(
                    destination: destination,
                    thresholdPercent: thresholdPercent,
                    now: now,
                    chinese: chinese
                )
            )
        }
    }

    private static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }
}

extension QuotaWebhookPayloadBuilder {
    private static func summaryText(
        for event: QuotaAlertEvent,
        chinese: Bool,
        calendar: Calendar
    ) -> String {
        let windowLabel = event.window.localizedLabel(chinese: chinese)

        switch event.kind {
        case let .low(remainingPercent, thresholdPercent, resetsAt):
            let pct = SafeNumerics.clampedRoundedPercent(remainingPercent) ?? 0
            let threshold = QuotaDisplaySettings.sanitizeThreshold(thresholdPercent)
            let base = chinese
                ? "[ZMeter] \(event.providerName) \(windowLabel)配额偏低：剩余 \(pct)%（阈值 \(threshold)%）"
                : "[ZMeter] \(event.providerName) \(windowLabel) quota low: \(pct)% left (threshold \(threshold)%)"
            guard let resetsAt else { return base }
            let stamp = QuotaNotificationContentBuilder.formatResetStamp(
                resetsAt,
                chinese: chinese,
                calendar: calendar
            )
            return chinese
                ? "\(base) · \(stamp) \(L("resets", chinese: true))"
                : "\(base) · \(L("Resets at", chinese: false)) \(stamp)"

        case let .pace(remainingPercent, projectedDepletionDate, shortfallBeforeReset, _):
            return paceSummaryText(
                PaceSummaryContext(
                    event: event,
                    remainingPercent: remainingPercent,
                    projectedDepletionDate: projectedDepletionDate,
                    shortfallBeforeReset: shortfallBeforeReset,
                    chinese: chinese,
                    calendar: calendar
                )
            )

        case let .reset(remainingPercent, resetsAt):
            return resetSummaryText(
                event: event,
                remainingPercent: remainingPercent,
                resetsAt: resetsAt,
                chinese: chinese,
                calendar: calendar
            )

        case let .authExpired(source, reauthCommand):
            let sourceName = source.displayName(chinese: chinese)
            let base = chinese
                ? "[ZMeter] \(sourceName) 凭据已过期"
                : "[ZMeter] \(sourceName) credentials expired"
            if let command = reauthCommand, !command.isEmpty {
                return chinese
                    ? "\(base) · 请在终端运行 `\(command)` 重新登录"
                    : "\(base) · Run `\(command)` in Terminal"
            }
            return "\(base) · \(L("Sign in again in Providers & Keys", chinese: chinese))"
        }
    }

    private static func authExpiredJSONPayload(
        source: QuotaSource,
        reauthCommand: String?,
        timestamp: String,
        summary: String,
        chinese: Bool
    ) -> JSONWebhookPayload {
        JSONWebhookPayload(
            source: "zmeter",
            type: "auth_expired",
            providerKey: source.rawValue,
            providerName: source.displayName(chinese: chinese),
            window: nil,
            remainingPercent: nil,
            thresholdPercent: nil,
            resetsAt: nil,
            reauthCommand: reauthCommand,
            timestamp: timestamp,
            message: summary
        )
    }

    private static func resetSummaryText(
        event: QuotaAlertEvent,
        remainingPercent: Double,
        resetsAt: Date?,
        chinese: Bool,
        calendar: Calendar
    ) -> String {
        let windowLabel = event.window.localizedLabel(chinese: chinese)
        let pct = SafeNumerics.clampedRoundedPercent(remainingPercent) ?? 0
        let base = chinese
            ? "[ZMeter] \(event.providerName) \(windowLabel)配额已重置：剩余 \(pct)%"
            : "[ZMeter] \(event.providerName) \(windowLabel) quota reset: \(pct)% left"
        if let resetsAt {
            let stamp = QuotaNotificationContentBuilder.formatResetStamp(
                resetsAt,
                chinese: chinese,
                calendar: calendar
            )
            return "\(base) · \(L("Next reset", chinese: chinese)) \(stamp)"
        }
        return "\(base) · \(L("Quota is available again", chinese: chinese))"
    }

    private static func paceJSONPayload(
        event: QuotaAlertEvent, remainingPercent: Double, resetsAt: Date?, timestamp: String, summary: String
    ) -> JSONWebhookPayload {
        JSONWebhookPayload(
            source: "zmeter", type: "pace", providerKey: event.providerKey, providerName: event.providerName,
            window: event.window.rawValue, remainingPercent: SafeNumerics.clampedRoundedPercent(remainingPercent) ?? 0,
            thresholdPercent: nil, resetsAt: resetsAt.map(iso8601Timestamp), reauthCommand: nil,
            timestamp: timestamp, message: summary
        )
    }

    private struct PaceSummaryContext {
        let event: QuotaAlertEvent
        let remainingPercent: Double
        let projectedDepletionDate: Date
        let shortfallBeforeReset: TimeInterval
        let chinese: Bool
        let calendar: Calendar
    }

    private static func paceSummaryText(_ ctx: PaceSummaryContext) -> String {
        let window = ctx.event.window.localizedLabel(chinese: ctx.chinese)
        let pct = SafeNumerics.clampedRoundedPercent(ctx.remainingPercent) ?? 0
        let stamp = QuotaNotificationContentBuilder.formatResetStamp(
            ctx.projectedDepletionDate, chinese: ctx.chinese, calendar: ctx.calendar
        )
        let shortfall = QuotaPaceFormatter.compactDuration(ctx.shortfallBeforeReset)
        if ctx.chinese {
            return "[ZMeter] \(ctx.event.providerName) \(window)消耗过快：剩余 \(pct)% · 预计 \(stamp) 用尽（早于重置 \(shortfall)）"
        }
        let head = "[ZMeter] \(ctx.event.providerName) \(window) pace warning: \(pct)% left"
        return "\(head) · runs out around \(stamp) (\(shortfall) before reset)"
    }
}
