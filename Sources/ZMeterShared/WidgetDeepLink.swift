import Foundation

/// Deep-link routes handled by the host ZMeter app from widgets and external automation.
public enum WidgetDeepLink: Equatable, Sendable {
    case dashboard
    case refresh(silent: Bool = true)
    case settings
    case subscriptions(year: Int? = nil)

    public static let scheme = "zmeter"
    public static let validSubscriptionYearRange = 2000 ... 2100

    public var url: URL? {
        var components = URLComponents()
        components.scheme = Self.scheme
        switch self {
        case .dashboard:
            components.host = "dashboard"
        case let .refresh(silent):
            components.host = "refresh"
            if !silent {
                components.queryItems = [URLQueryItem(name: "silent", value: "0")]
            }
        case .settings:
            components.host = "settings"
        case let .subscriptions(year):
            components.host = "subscriptions"
            if let year, Self.validSubscriptionYearRange.contains(year) {
                components.queryItems = [URLQueryItem(name: "year", value: String(year))]
            }
        }
        return components.url
    }

    public static var dashboardURL: URL? { WidgetDeepLink.dashboard.url }
    public static var refreshURL: URL? { WidgetDeepLink.refresh().url }
    public static var silentRefreshURL: URL? { URL(string: "\(scheme)://refresh?silent=1") }
    public static var settingsURL: URL? { WidgetDeepLink.settings.url }

    public static func subscriptionsURL(year: Int? = nil) -> URL? {
        WidgetDeepLink.subscriptions(year: year).url
    }

    public static func parse(_ url: URL) -> WidgetDeepLink? {
        guard url.scheme?.lowercased() == scheme else { return nil }
        let host = (url.host ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let path = url.path(percentEncoded: false)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            .lowercased()
        let target = host.isEmpty ? path : host
        let queryItems = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []

        switch target {
        case "", "dashboard", "open":
            return .dashboard
        case "refresh", "reload":
            return .refresh(silent: parseSilentFlag(from: queryItems))
        case "settings", "preferences":
            return .settings
        case "subscriptions", "ledger":
            return .subscriptions(year: parseSubscriptionYear(from: queryItems))
        default:
            return nil
        }
    }

    private static func parseSilentFlag(from queryItems: [URLQueryItem]) -> Bool {
        for item in queryItems {
            let name = item.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard name == "silent" || name == "background" else { continue }
            guard let rawValue = item.value else { return true }
            let normalized = rawValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if normalized == "0" || normalized == "false" || normalized == "no" || normalized == "off" {
                return false
            }
            if normalized == "1" || normalized == "true" || normalized == "yes" || normalized == "on" {
                return true
            }
        }
        return true
    }

    private static func parseSubscriptionYear(from queryItems: [URLQueryItem]) -> Int? {
        let item = queryItems.first { $0.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "year" }
        let trimmed = item?.value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard let year = Int(trimmed), validSubscriptionYearRange.contains(year) else { return nil }
        return year
    }
}
