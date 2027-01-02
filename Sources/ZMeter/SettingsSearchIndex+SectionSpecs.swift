import Foundation
import ZMeterCore

extension SettingsSearchIndex {
    struct SectionSpec {
        let anchor: SettingsSectionAnchor
        let title: String
        let subtitle: String
        let keywords: [String]
    }

    private static func sectionTitle(
        _ english: String,
        chineseKey: String? = nil,
        chinese: Bool
    ) -> String {
        chinese ? L(chineseKey ?? english, chinese: true) : english
    }

    static func generalSectionSpecs(chinese: Bool) -> [SectionSpec] {
        [
            generalPrimarySectionSpec(chinese: chinese),
            SectionSpec(
                anchor: .paceSchedule,
                title: sectionTitle("Pace Schedule", chineseKey: "PACE SCHEDULE", chinese: chinese),
                subtitle: L("Quota pace · Active hours · Schedule", chinese: chinese),
                keywords: ["Pace Schedule", L("PACE SCHEDULE", chinese: true), "quota pace", "schedule"]
            ),
            SectionSpec(
                anchor: .spendBudget,
                title: sectionTitle("Spend Budget", chineseKey: "SPEND BUDGET", chinese: chinese),
                subtitle: L("Daily & monthly caps · Budget alerts", chinese: chinese),
                keywords: [
                    "Spend Budget", L("SPEND BUDGET", chinese: true),
                    "budget", "daily cap", "monthly cap",
                    "Budget notifications", L("Budget notifications", chinese: true),
                    "alerts", "notifications"
                ]
            ),
            SectionSpec(
                anchor: .keepAwake,
                title: sectionTitle("Keep Awake", chinese: chinese),
                subtitle: L("Prevent sleep · Display sleep", chinese: chinese),
                keywords: ["Keep Awake", L("Keep Awake", chinese: true), "sleep", "caffeinate", "display sleep"]
            )
        ]
    }

    private static func generalPrimarySectionSpec(chinese: Bool) -> SectionSpec {
        SectionSpec(
            anchor: .general,
            title: sectionTitle("General", chinese: chinese),
            subtitle: L("Network proxy · Currency & FX · Refresh", chinese: chinese),
            keywords: [
                "General", L("General", chinese: true),
                "Launch at Login", L("Launch at Login", chinese: true),
                "Global Shortcut", L("Global Shortcut", chinese: true),
                "Cycle Provider", L("Cycle Provider", chinese: true),
                "hotkey", "shortcut",
                "Language", L("Language", chinese: true),
                "Refresh", L("Refresh", chinese: true),
                "low power", "low power mode", "battery", "thermal", "throttling",
                "低电量", "低电量模式", "电池", "电源", "发热", "降频",
                "Currency", L("Currency", chinese: true),
                "Preferred Currency", L("Preferred Currency", chinese: true),
                "fx", "exchange rate", "exchange rates", "forex",
                L("Refresh exchange rates", chinese: true), "汇率", "外汇", "币种",
                "Network proxy", L("Network proxy", chinese: true),
                "proxy", "http proxy", "https proxy", "socks5", "代理",
                "Provider status checks", L("Provider status checks", chinese: true),
                "Hide personal info", L("Hide personal info", chinese: true)
            ]
        )
    }

    static func menuBarSectionSpecs(hasHiddenProviders: Bool, chinese: Bool) -> [SectionSpec] {
        var specs: [SectionSpec] = [
            SectionSpec(
                anchor: .menuBar,
                title: sectionTitle("Menu Bar", chinese: chinese),
                subtitle: L("Quota readout · Layout · Status colors", chinese: chinese),
                keywords: [
                    "Menu Bar", L("Menu Bar", chinese: true),
                    "Quota", "Remaining", "Used", "Readout", "Reset time", "Default style",
                    "rings", "bars", "layout", "merged", "stacked", "separate",
                    "Status colors", L("Status colors", chinese: true),
                    "High contrast", L("High contrast", chinese: true),
                    "contrast", "colors", "对比度", "颜色", "状态色"
                ]
            ),
            SectionSpec(
                anchor: .popoverHeader,
                title: sectionTitle("Popover Header", chineseKey: "POPOVER HEADER", chinese: chinese),
                subtitle: L("Today card · Supplementary quotas", chinese: chinese),
                keywords: ["Popover Header", L("POPOVER HEADER", chinese: true), "Today card", "supplementary"]
            )
        ]
        if hasHiddenProviders {
            specs.append(hiddenProvidersSectionSpec(chinese: chinese))
        }
        return specs
    }

    static func hiddenProvidersSectionSpec(chinese: Bool) -> SectionSpec {
        SectionSpec(
            anchor: .hiddenProviders,
            title: sectionTitle("Hidden Providers", chineseKey: "HIDDEN PROVIDERS", chinese: chinese),
            subtitle: L("Unhide hidden quota cards", chinese: chinese),
            keywords: ["Hidden Providers", L("HIDDEN PROVIDERS", chinese: true), "unhide", "hidden"]
        )
    }

    static func providerSectionSpecs(chinese: Bool) -> [SectionSpec] {
        [
            SectionSpec(
                anchor: .keychainAccess,
                title: sectionTitle("Keychain Access", chineseKey: "KEYCHAIN ACCESS", chinese: chinese),
                subtitle: L("Credential storage · Disable Keychain", chinese: chinese),
                keywords: ["Keychain Access", L("KEYCHAIN ACCESS", chinese: true), "disable keychain", "credentials"]
            ),
            providersAndKeysSectionSpec(chinese: chinese),
            SectionSpec(
                anchor: .accountProfiles,
                title: sectionTitle("Account Profiles", chineseKey: "ACCOUNT PROFILES", chinese: chinese),
                subtitle: L("Multi-account profiles · Active workspace", chinese: chinese),
                keywords: ["Account Profiles", L("ACCOUNT PROFILES", chinese: true), "multi-account", "profile"]
            ),
            SectionSpec(
                anchor: .localRuntimes,
                title: sectionTitle("Local Runtimes", chineseKey: "LOCAL RUNTIMES", chinese: chinese),
                subtitle: L("Local LLM endpoints · Proxy bypass", chinese: chinese),
                keywords: [
                    "Local Runtimes", L("LOCAL RUNTIMES", chinese: true),
                    "local llm", "endpoint", "proxy bypass", "代理直连"
                ]
            )
        ]
    }

    private static func providersAndKeysSectionSpec(chinese: Bool) -> SectionSpec {
        SectionSpec(
            anchor: .providersAndKeys,
            title: sectionTitle("Providers & Keys", chineseKey: "PROVIDERS & KEYS", chinese: chinese),
            subtitle: L("API keys · Runtime env vars · Custom JSON endpoints", chinese: chinese),
            keywords: [
                "Providers", L("Providers", chinese: true),
                "Providers & Keys", L("PROVIDERS & KEYS", chinese: true),
                "API key", "OAuth",
                "Runtime Env Var", L("Runtime Env Var", chinese: true),
                "env", "env var", "env vars", "environment variable", "tokscale", "环境变量",
                "Quota Endpoint", L("Quota Endpoint", chinese: true),
                "quota endpoint", "custom endpoint", "json endpoint", "json", "json path",
                L("Custom Endpoint", chinese: true), L("JSON Path", chinese: true),
                "自定义接口", "端点"
            ]
        )
    }

    static func advancedSectionSpecs(chinese: Bool) -> [SectionSpec] {
        [
            SectionSpec(
                anchor: .localAPI,
                title: sectionTitle("Local API & MCP", chineseKey: "LOCAL API & MCP", chinese: chinese),
                subtitle: L("Local HTTP server · MCP port", chinese: chinese),
                keywords: ["Local API", "MCP", "HTTP", "port", L("LOCAL API & MCP", chinese: true)]
            ),
            SectionSpec(
                anchor: .portablePreferences,
                title: sectionTitle("Portable Preferences", chineseKey: "PORTABLE PREFERENCES", chinese: chinese),
                subtitle: L("Export & import JSON settings", chinese: chinese),
                keywords: ["Portable Preferences", L("PORTABLE PREFERENCES", chinese: true), "export", "import", "json"]
            ),
            SectionSpec(
                anchor: .localExtensions,
                title: sectionTitle("Local Extensions", chineseKey: "LOCAL EXTENSIONS", chinese: chinese),
                subtitle: L("Local plugins · Extension secrets", chinese: chinese),
                keywords: ["Local Extensions", L("LOCAL EXTENSIONS", chinese: true), "plugin", "extension"]
            ),
            SectionSpec(
                anchor: .customPricing,
                title: sectionTitle("Custom Pricing", chineseKey: "CUSTOM PRICING", chinese: chinese),
                subtitle: L("Model rates · Live pricing auto-sync", chinese: chinese),
                keywords: [
                    "Custom Pricing", L("CUSTOM PRICING", chinese: true),
                    "pricing", "cost", "rates", "models.dev",
                    "live pricing", "auto-sync", "实时定价", "自动同步"
                ]
            )
        ]
    }

    static func sectionEntries(hasHiddenProviders: Bool, chinese: Bool) -> [Entry] {
        let specs = generalSectionSpecs(chinese: chinese)
            + menuBarSectionSpecs(hasHiddenProviders: hasHiddenProviders, chinese: chinese)
            + providerSectionSpecs(chinese: chinese)
            + advancedSectionSpecs(chinese: chinese)
        return makeSectionEntries(specs, chinese: chinese)
    }

    static func makeSectionEntries(_ specs: [SectionSpec], chinese _: Bool) -> [Entry] {
        specs.map { spec in
            let tab = spec.anchor.tab
            let tokens = ([
                spec.title,
                tab.title(chinese: false),
                tab.title(chinese: true),
                spec.anchor.rawValue
            ] + spec.keywords).map(normalize).filter { !$0.isEmpty }
            return Entry(
                id: "section:\(spec.anchor.rawValue)",
                kind: .section,
                title: spec.title,
                subtitle: spec.subtitle,
                tab: tab,
                anchor: spec.anchor,
                providerKey: nil,
                normalizedTokens: tokens,
                normalizedTitle: normalize(spec.title)
            )
        }
    }
}
