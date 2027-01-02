import Foundation
import ZMeterCore

extension SettingsSearchIndex {
    struct SectionSpec {
        let anchor: SettingsSectionAnchor
        let title: String
        let keywords: [String]
    }

    static func generalSectionSpecs(chinese: Bool) -> [SectionSpec] {
        [
            SectionSpec(
                anchor: .general,
                title: L("General", chinese: chinese),
                keywords: [
                    "General", L("General", chinese: true),
                    "Launch at Login", L("Launch at Login", chinese: true),
                    "Global Shortcut", L("Global Shortcut", chinese: true),
                    "Cycle Provider", L("Cycle Provider", chinese: true),
                    "hotkey", "shortcut",
                    "Language", L("Language", chinese: true),
                    "Refresh", L("Refresh", chinese: true),
                    "Currency", L("Currency", chinese: true),
                    "Provider status checks", L("Provider status checks", chinese: true),
                    "Hide personal info", L("Hide personal info", chinese: true)
                ]
            ),
            SectionSpec(
                anchor: .paceSchedule,
                title: L("PACE SCHEDULE", chinese: chinese),
                keywords: ["Pace Schedule", L("PACE SCHEDULE", chinese: true), "quota pace", "schedule"]
            ),
            SectionSpec(
                anchor: .spendBudget,
                title: L("SPEND BUDGET", chinese: chinese),
                keywords: [
                    "Spend Budget", L("SPEND BUDGET", chinese: true),
                    "budget", "daily cap", "monthly cap",
                    "Budget notifications", L("Budget notifications", chinese: true),
                    "alerts", "notifications"
                ]
            ),
            SectionSpec(
                anchor: .keepAwake,
                title: L("Keep Awake", chinese: chinese),
                keywords: ["Keep Awake", L("Keep Awake", chinese: true), "sleep", "caffeinate", "display sleep"]
            )
        ]
    }

    static func menuBarSectionSpecs(hasHiddenProviders: Bool, chinese: Bool) -> [SectionSpec] {
        var specs: [SectionSpec] = [
            SectionSpec(
                anchor: .menuBar,
                title: L("Menu Bar", chinese: chinese),
                keywords: [
                    "Menu Bar", L("Menu Bar", chinese: true),
                    "Quota", "Remaining", "Used", "Readout", "Reset time", "Default style",
                    "rings", "bars", "layout", "merged", "stacked", "separate"
                ]
            ),
            SectionSpec(
                anchor: .popoverHeader,
                title: L("POPOVER HEADER", chinese: chinese),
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
            title: L("HIDDEN PROVIDERS", chinese: chinese),
            keywords: ["Hidden Providers", L("HIDDEN PROVIDERS", chinese: true), "unhide", "hidden"]
        )
    }

    static func providerSectionSpecs(chinese: Bool) -> [SectionSpec] {
        [
            SectionSpec(
                anchor: .keychainAccess,
                title: L("KEYCHAIN ACCESS", chinese: chinese),
                keywords: ["Keychain Access", L("KEYCHAIN ACCESS", chinese: true), "disable keychain", "credentials"]
            ),
            SectionSpec(
                anchor: .providersAndKeys,
                title: L("PROVIDERS & KEYS", chinese: chinese),
                keywords: ["Providers", L("Providers", chinese: true), "Providers & Keys", "API key", "OAuth"]
            ),
            SectionSpec(
                anchor: .accountProfiles,
                title: L("ACCOUNT PROFILES", chinese: chinese),
                keywords: ["Account Profiles", L("ACCOUNT PROFILES", chinese: true), "multi-account", "profile"]
            ),
            SectionSpec(
                anchor: .localRuntimes,
                title: L("LOCAL RUNTIMES", chinese: chinese),
                keywords: ["Local Runtimes", L("LOCAL RUNTIMES", chinese: true), "local llm", "endpoint"]
            )
        ]
    }

    static func advancedSectionSpecs(chinese: Bool) -> [SectionSpec] {
        [
            SectionSpec(
                anchor: .localAPI,
                title: L("LOCAL API & MCP", chinese: chinese),
                keywords: ["Local API", "MCP", "HTTP", "port", L("LOCAL API & MCP", chinese: true)]
            ),
            SectionSpec(
                anchor: .portablePreferences,
                title: L("PORTABLE PREFERENCES", chinese: chinese),
                keywords: ["Portable Preferences", L("PORTABLE PREFERENCES", chinese: true), "export", "import", "json"]
            ),
            SectionSpec(
                anchor: .localExtensions,
                title: L("LOCAL EXTENSIONS", chinese: chinese),
                keywords: ["Local Extensions", L("LOCAL EXTENSIONS", chinese: true), "plugin", "extension"]
            ),
            SectionSpec(
                anchor: .customPricing,
                title: L("CUSTOM PRICING", chinese: chinese),
                keywords: [
                    "Custom Pricing",
                    L("CUSTOM PRICING", chinese: true),
                    "pricing",
                    "cost",
                    "rates",
                    "models.dev",
                    "live pricing",
                    "auto-sync",
                    "实时定价",
                    "自动同步"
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

    static func makeSectionEntries(_ specs: [SectionSpec], chinese: Bool) -> [Entry] {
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
                subtitle: tab.title(chinese: chinese),
                tab: tab,
                anchor: spec.anchor,
                providerKey: nil,
                normalizedTokens: tokens,
                normalizedTitle: normalize(spec.title)
            )
        }
    }
}
