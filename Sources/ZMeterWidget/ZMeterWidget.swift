import Foundation
import SwiftUI
import WidgetKit
import ZMeterShared

struct ZMeterWidgetEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetSnapshot?
    let isPlaceholder: Bool
    let selectedProviderKey: String?
    let switcherSlot: WidgetProviderSwitcherSlot
    let showExtendedQuotaDetails: Bool

    init(
        date: Date,
        snapshot: WidgetSnapshot?,
        isPlaceholder: Bool,
        selectedProviderKey: String? = nil,
        switcherSlot: WidgetProviderSwitcherSlot = .defaultSlot,
        showExtendedQuotaDetails: Bool = false
    ) {
        self.date = date
        self.snapshot = snapshot
        self.isPlaceholder = isPlaceholder
        self.selectedProviderKey = selectedProviderKey
        self.switcherSlot = switcherSlot
        self.showExtendedQuotaDetails = showExtendedQuotaDetails
    }
}

struct ZMeterWidgetTimelineLoader {
    private let store: WidgetSnapshotStore

    init(store: WidgetSnapshotStore = .shared) {
        self.store = store
    }

    func placeholder(
        selectedProviderKey: String? = nil,
        switcherSlot: WidgetProviderSwitcherSlot = .defaultSlot,
        showExtendedQuotaDetails: Bool = false,
        now: Date = Date()
    ) -> ZMeterWidgetEntry {
        ZMeterWidgetEntry(
            date: now,
            snapshot: WidgetSnapshot.placeholder(now: now),
            isPlaceholder: true,
            selectedProviderKey: selectedProviderKey,
            switcherSlot: switcherSlot,
            showExtendedQuotaDetails: showExtendedQuotaDetails
        )
    }

    func snapshotEntry(
        isPreview: Bool,
        selectedProviderKey: String? = nil,
        switcherSlot: WidgetProviderSwitcherSlot = .defaultSlot,
        showExtendedQuotaDetails: Bool = false,
        now: Date = Date()
    ) -> ZMeterWidgetEntry {
        if let stored = store.load() {
            AppLanguage.setUserPreference(stored.displaySettings.appLanguage)
            SharedDateFormatter.invalidateFormatterCache()
            return ZMeterWidgetEntry(
                date: now,
                snapshot: stored,
                isPlaceholder: false,
                selectedProviderKey: selectedProviderKey,
                switcherSlot: switcherSlot,
                showExtendedQuotaDetails: showExtendedQuotaDetails
            )
        }
        if isPreview {
            return placeholder(
                selectedProviderKey: selectedProviderKey,
                switcherSlot: switcherSlot,
                showExtendedQuotaDetails: showExtendedQuotaDetails,
                now: now
            )
        }
        return ZMeterWidgetEntry(
            date: now,
            snapshot: nil,
            isPlaceholder: false,
            selectedProviderKey: selectedProviderKey,
            switcherSlot: switcherSlot,
            showExtendedQuotaDetails: showExtendedQuotaDetails
        )
    }

    func timeline(
        family: WidgetFamily,
        selectedProviderKey: String? = nil,
        switcherSlot: WidgetProviderSwitcherSlot = .defaultSlot,
        showExtendedQuotaDetails: Bool = false,
        now: Date = Date()
    ) -> Timeline<ZMeterWidgetEntry> {
        let stored = store.load()
        if let stored {
            AppLanguage.setUserPreference(stored.displaySettings.appLanguage)
            SharedDateFormatter.invalidateFormatterCache()
        }
        let entries = ZMeterWidgetTimelineProvider.makeEntries(
            for: stored,
            selectedProviderKey: selectedProviderKey,
            switcherSlot: switcherSlot,
            showExtendedQuotaDetails: showExtendedQuotaDetails,
            now: now
        )
        let nextRefresh = ZMeterWidgetTimelineProvider.nextRefreshDate(
            for: stored,
            providerKey: selectedProviderKey,
            scope: ZMeterWidgetTimelineProvider.displayScope(for: family),
            now: now
        )
        return Timeline(entries: entries, policy: .after(nextRefresh))
    }
}

struct ZMeterWidgetTimelineProvider: TimelineProvider {
    private let loader: ZMeterWidgetTimelineLoader

    init(store: WidgetSnapshotStore = .shared) {
        loader = ZMeterWidgetTimelineLoader(store: store)
    }

    func placeholder(in _: Context) -> ZMeterWidgetEntry {
        loader.placeholder()
    }

    func getSnapshot(in context: Context, completion: @escaping (ZMeterWidgetEntry) -> Void) {
        completion(loader.snapshotEntry(isPreview: context.isPreview))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<ZMeterWidgetEntry>) -> Void) {
        completion(loader.timeline(family: context.family))
    }

    static func makeEntries(
        for snapshot: WidgetSnapshot?,
        selectedProviderKey: String? = nil,
        switcherSlot: WidgetProviderSwitcherSlot = .defaultSlot,
        showExtendedQuotaDetails: Bool = false,
        now: Date = Date(),
        maxAge: TimeInterval = WidgetSnapshot.defaultMaxAge,
        calendar: Calendar = .current
    ) -> [ZMeterWidgetEntry] {
        WidgetTimelinePlanner.entryDates(
            for: snapshot,
            now: now,
            maxAge: maxAge,
            calendar: calendar
        ).map { entryDate in
            ZMeterWidgetEntry(
                date: entryDate,
                snapshot: snapshot,
                isPlaceholder: false,
                selectedProviderKey: selectedProviderKey,
                switcherSlot: switcherSlot,
                showExtendedQuotaDetails: showExtendedQuotaDetails
            )
        }
    }

    static func displayScope(for family: WidgetFamily) -> WidgetDisplayScope {
        if #available(macOS 14.0, *), family == .systemExtraLarge {
            return .extraLarge
        }
        switch family {
        case .systemLarge:
            return .large
        case .systemMedium:
            return .medium
        default:
            return .small
        }
    }

    static func nextRefreshDate(
        for snapshot: WidgetSnapshot?,
        providerKey: String? = nil,
        scope: WidgetDisplayScope = .medium,
        now: Date = Date()
    ) -> Date {
        WidgetRefreshSchedule.nextRefreshDate(
            for: snapshot,
            providerKey: providerKey,
            scope: scope,
            now: now
        )
    }
}

struct ZMeterQuotaWidget: Widget {
    static let kind = ZMeterWidgetKind.quota
    static let displayName = "ZMeter"
    static var widgetDescription: String {
        L("Monitor AI coding agent quotas and today's token usage at a glance.")
    }

    static var supportedWidgetFamilies: [WidgetFamily] {
        if #available(macOS 14.0, *) {
            return [.systemSmall, .systemMedium, .systemLarge, .systemExtraLarge]
        }
        return [.systemSmall, .systemMedium, .systemLarge]
    }

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: Self.kind, provider: ZMeterWidgetTimelineProvider()) { entry in
            ZMeterWidgetEntryView(entry: entry)
        }
        .configurationDisplayName(Self.displayName)
        .description(Self.widgetDescription)
        .supportedFamilies(Self.supportedWidgetFamilies)
    }
}

struct ZMeterUsageHistoryWidget: Widget {
    static let kind = ZMeterWidgetKind.usageHistory
    static var displayName: String { widgetL("Usage History", zh: "用量趋势") }
    static var widgetDescription: String {
        widgetL(
            "Track 14-day or 30-day token usage bars and daily averages on your desktop.",
            zh: "在桌面查看近 14 天或 30 天 Token 用量趋势与日均消耗。"
        )
    }

    static let supportedWidgetFamilies: [WidgetFamily] = [.systemMedium, .systemLarge]

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: Self.kind, provider: ZMeterWidgetTimelineProvider()) { entry in
            ZMeterUsageHistoryWidgetEntryView(entry: entry)
        }
        .configurationDisplayName(Self.displayName)
        .description(Self.widgetDescription)
        .supportedFamilies(Self.supportedWidgetFamilies)
    }
}

struct ZMeterSpendBudgetWidget: Widget {
    static let kind = ZMeterWidgetKind.spendBudget
    static var displayName: String { widgetL("Spend Budget", zh: "费用预算") }
    static var widgetDescription: String {
        widgetL(
            "Monitor daily and monthly spend against configured budget caps.",
            zh: "追踪每日与每月估算费用及预算上限进度。"
        )
    }

    static let supportedWidgetFamilies: [WidgetFamily] = [.systemSmall, .systemMedium]

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: Self.kind, provider: ZMeterWidgetTimelineProvider()) { entry in
            ZMeterSpendBudgetWidgetEntryView(entry: entry)
        }
        .configurationDisplayName(Self.displayName)
        .description(Self.widgetDescription)
        .supportedFamilies(Self.supportedWidgetFamilies)
    }
}

struct ZMeterBurnDownWidget: Widget {
    static let kind = ZMeterWidgetKind.burnDown
    static var displayName: String { widgetL("Burn Down", zh: "配额燃尽") }
    static var widgetDescription: String {
        widgetL(
            "Compare remaining quota trajectory against the even-use pace guide.",
            zh: "对比当前窗口配额变化曲线与均匀消耗参考线。"
        )
    }

    static let supportedWidgetFamilies: [WidgetFamily] = [.systemMedium, .systemLarge]

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: Self.kind, provider: ZMeterWidgetTimelineProvider()) { entry in
            ZMeterBurnDownWidgetEntryView(entry: entry)
        }
        .configurationDisplayName(Self.displayName)
        .description(Self.widgetDescription)
        .supportedFamilies(Self.supportedWidgetFamilies)
    }
}

#if canImport(AppIntents)
    @available(macOS 14.0, *)
    struct ZMeterAppIntentTimelineProvider: AppIntentTimelineProvider {
        private let loader: ZMeterWidgetTimelineLoader

        init(store: WidgetSnapshotStore = .shared) {
            loader = ZMeterWidgetTimelineLoader(store: store)
        }

        func placeholder(in _: Context) -> ZMeterWidgetEntry {
            loader.placeholder()
        }

        func snapshot(
            for configuration: ZMeterWidgetConfigurationIntent,
            in context: Context
        ) async -> ZMeterWidgetEntry {
            loader.snapshotEntry(
                isPreview: context.isPreview,
                selectedProviderKey: configuration.provider?.canonicalProviderKey,
                showExtendedQuotaDetails: configuration.showExtendedQuotaDetails
            )
        }

        func timeline(
            for configuration: ZMeterWidgetConfigurationIntent,
            in context: Context
        ) async -> Timeline<ZMeterWidgetEntry> {
            loader.timeline(
                family: context.family,
                selectedProviderKey: configuration.provider?.canonicalProviderKey,
                showExtendedQuotaDetails: configuration.showExtendedQuotaDetails
            )
        }
    }

    @available(macOS 14.0, *)
    struct ZMeterConfigurableQuotaWidget: Widget {
        var body: some WidgetConfiguration {
            AppIntentConfiguration(
                kind: ZMeterQuotaWidget.kind,
                intent: ZMeterWidgetConfigurationIntent.self,
                provider: ZMeterAppIntentTimelineProvider()
            ) { entry in
                ZMeterWidgetEntryView(entry: entry)
            }
            .configurationDisplayName(ZMeterQuotaWidget.displayName)
            .description(ZMeterQuotaWidget.widgetDescription)
            .supportedFamilies(ZMeterQuotaWidget.supportedWidgetFamilies)
        }
    }

    @available(macOS 14.0, *)
    struct ZMeterConfigurableBurnDownWidget: Widget {
        var body: some WidgetConfiguration {
            AppIntentConfiguration(
                kind: ZMeterBurnDownWidget.kind,
                intent: ZMeterWidgetConfigurationIntent.self,
                provider: ZMeterAppIntentTimelineProvider()
            ) { entry in
                ZMeterBurnDownWidgetEntryView(entry: entry)
            }
            .configurationDisplayName(ZMeterBurnDownWidget.displayName)
            .description(ZMeterBurnDownWidget.widgetDescription)
            .supportedFamilies(ZMeterBurnDownWidget.supportedWidgetFamilies)
        }
    }

    @available(macOS 14.0, *)
    struct ZMeterConfigurableWidgetBundle: WidgetBundle {
        var body: some Widget {
            ZMeterConfigurableQuotaWidget()
            ZMeterUsageHistoryWidget()
            ZMeterSpendBudgetWidget()
            ZMeterConfigurableBurnDownWidget()
            ZMeterProviderSwitcherWidget()
        }
    }
#endif

struct ZMeterWidgetBundle: WidgetBundle {
    var body: some Widget {
        ZMeterQuotaWidget()
        ZMeterUsageHistoryWidget()
        ZMeterSpendBudgetWidget()
        ZMeterBurnDownWidget()
    }
}

@main
enum ZMeterWidgetEntryPoint {
    static func main() {
        #if canImport(AppIntents)
            if #available(macOS 14.0, *) {
                ZMeterConfigurableWidgetBundle.main()
                return
            }
        #endif
        ZMeterWidgetBundle.main()
    }
}
