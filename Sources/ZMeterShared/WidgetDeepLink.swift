import Foundation

/// Deep-link routes handled by the host ZMeter app from widgets and external automation.
public enum WidgetDeepLink: Equatable, Sendable {
    /// Targetable sections in the detached macOS Settings window.
    public enum SettingsTab: String, CaseIterable, Equatable, Hashable, Sendable {
        case general
        case menuBar
        case providers
        case alerts
        case cli

        public var pathSegment: String {
            switch self {
            case .general:
                "general"
            case .menuBar:
                "menu-bar"
            case .providers:
                "providers"
            case .alerts:
                "alerts"
            case .cli:
                "cli"
            }
        }

        public static func parse(_ rawValue: String) -> SettingsTab? {
            let normalized = rawValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            switch normalized {
            case "general":
                return .general
            case "menubar", "menu-bar", "menu_bar", "topbar", "top-bar", "top_bar":
                return .menuBar
            case "providers", "provider", "keys", "key":
                return .providers
            case "alerts", "alert", "notifications":
                return .alerts
            case "cli", "statusline", "hooks", "agents":
                return .cli
            default:
                return nil
            }
        }
    }

    /// Structured failure reason returned when a deep-link URL cannot be routed.
    public enum ParseError: Error, Equatable, Sendable {
        case unsupportedScheme(String?)
        case unknownRoute(String)
        case invalidSettingsTab(String)
        case unexpectedPath(String)

        public var reason: String {
            switch self {
            case let .unsupportedScheme(scheme):
                if let scheme, !scheme.isEmpty {
                    return "Unsupported URL scheme: \(scheme)"
                }
                return "Missing URL scheme"
            case let .unknownRoute(route):
                return "Unknown deep-link route: \(route)"
            case let .invalidSettingsTab(tab):
                return "Unknown settings tab: \(tab)"
            case let .unexpectedPath(path):
                return "Unexpected deep-link path: \(path)"
            }
        }

        public var stage: String {
            switch self {
            case .unsupportedScheme:
                "unsupported_scheme"
            case .unknownRoute:
                "unknown_route"
            case .invalidSettingsTab:
                "invalid_settings_tab"
            case .unexpectedPath:
                "unexpected_path"
            }
        }
    }

    case dashboard
    case refresh(silent: Bool = true)
    case settings(tab: SettingsTab? = nil)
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
        case let .settings(tab):
            components.host = "settings"
            if let tab {
                components.percentEncodedPath = "/\(tab.pathSegment)"
            }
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
    public static var silentRefreshURL: URL? { WidgetDeepLink.refresh(silent: true).url }
    public static var settingsURL: URL? { settingsURL(tab: nil) }

    public static func settingsURL(tab: SettingsTab? = nil) -> URL? {
        WidgetDeepLink.settings(tab: tab).url
    }

    public static func subscriptionsURL(year: Int? = nil) -> URL? {
        WidgetDeepLink.subscriptions(year: year).url
    }

    public static func parse(_ url: URL) -> WidgetDeepLink? {
        try? parseResult(url).get()
    }

    public static func parseResult(_ url: URL) -> Result<WidgetDeepLink, ParseError> {
        let normalizedScheme = url.scheme?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard normalizedScheme == scheme else {
            return .failure(.unsupportedScheme(normalizedScheme))
        }

        let (route, subpaths) = parseRouteAndSubpaths(from: url)
        let queryItems = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []

        switch route {
        case "", "dashboard", "open":
            guard subpaths.isEmpty else {
                return .failure(.unexpectedPath(subpaths.joined(separator: "/")))
            }
            return .success(.dashboard)
        case "refresh", "reload":
            guard subpaths.isEmpty else {
                return .failure(.unexpectedPath(subpaths.joined(separator: "/")))
            }
            return .success(.refresh(silent: parseSilentFlag(from: queryItems)))
        case "settings", "preferences":
            return parseSettingsRoute(subpaths: subpaths, queryItems: queryItems)
        case "subscriptions", "ledger":
            return parseSubscriptionsRoute(subpaths: subpaths, queryItems: queryItems)
        default:
            return .failure(.unknownRoute(route))
        }
    }

    /// Strips query values and fragments from a URL before logging so sensitive parameters cannot leak.
    public static func sanitizedURLForLogging(_ url: URL) -> String {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return url.absoluteString
        }
        let queryItems = components.queryItems ?? []
        let hasFragment = components.fragment != nil
        components.queryItems = nil
        components.fragment = nil
        var base = components.string ?? url.absoluteString
        if !queryItems.isEmpty {
            let redactedQuery = queryItems
                .map { "\($0.name)=[REDACTED]" }
                .joined(separator: "&")
            base += "?\(redactedQuery)"
        }
        if hasFragment {
            base += "#[REDACTED]"
        }
        return base
    }

    private static func parseRouteAndSubpaths(from url: URL) -> (route: String, subpaths: [String]) {
        let host = (url.host ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let pathSegments = url.path(percentEncoded: false)
            .split(separator: "/", omittingEmptySubsequences: true)
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        if host.isEmpty {
            let route = pathSegments.first ?? ""
            let subpaths = pathSegments.isEmpty ? [] : Array(pathSegments.dropFirst())
            return (route, subpaths)
        }
        return (host, pathSegments)
    }

    private static func parseSettingsRoute(
        subpaths: [String],
        queryItems: [URLQueryItem]
    ) -> Result<WidgetDeepLink, ParseError> {
        guard subpaths.count <= 1 else {
            return .failure(.unexpectedPath(subpaths.joined(separator: "/")))
        }

        var pathTab: SettingsTab?
        if let rawPathTab = subpaths.first {
            guard let parsed = SettingsTab.parse(rawPathTab) else {
                return .failure(.invalidSettingsTab(rawPathTab))
            }
            pathTab = parsed
        }

        let tabQueryItem = queryItems.first {
            $0.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "tab"
        }
        var queryTab: SettingsTab?
        if let tabQueryItem {
            let rawQueryTab = tabQueryItem.value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard let parsed = SettingsTab.parse(rawQueryTab) else {
                return .failure(.invalidSettingsTab(rawQueryTab))
            }
            queryTab = parsed
        }

        if let pathTab, let queryTab, pathTab != queryTab {
            return .failure(.unexpectedPath(subpaths.joined(separator: "/")))
        }
        return .success(.settings(tab: pathTab ?? queryTab))
    }

    private static func parseSubscriptionsRoute(
        subpaths: [String],
        queryItems: [URLQueryItem]
    ) -> Result<WidgetDeepLink, ParseError> {
        guard subpaths.count <= 1 else {
            return .failure(.unexpectedPath(subpaths.joined(separator: "/")))
        }
        if let rawYear = subpaths.first {
            guard let year = Int(rawYear), validSubscriptionYearRange.contains(year) else {
                return .failure(.unexpectedPath(rawYear))
            }
            return .success(.subscriptions(year: year))
        }
        return .success(.subscriptions(year: parseSubscriptionYear(from: queryItems)))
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
