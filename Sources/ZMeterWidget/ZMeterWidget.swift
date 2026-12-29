import Foundation
import SwiftUI
import WidgetKit
import ZMeterShared

struct ZMeterWidgetEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetSnapshot?
    let isPlaceholder: Bool
    let selectedProviderKey: String?

    init(
        date: Date,
        snapshot: WidgetSnapshot?,
        isPlaceholder: Bool,
        selectedProviderKey: String? = nil
    ) {
        self.date = date
        self.snapshot = snapshot
        self.isPlaceholder = isPlaceholder
        self.selectedProviderKey = selectedProviderKey
    }
}

struct ZMeterWidgetTimelineLoader {
    private let store: WidgetSnapshotStore

    init(store: WidgetSnapshotStore = .shared) {
        self.store = store
    }

    func placeholder(selectedProviderKey: String? = nil, now: Date = Date()) -> ZMeterWidgetEntry {
        ZMeterWidgetEntry(
            date: now,
            snapshot: WidgetSnapshot.placeholder(now: now),
            isPlaceholder: true,
            selectedProviderKey: selectedProviderKey
        )
    }

    func snapshotEntry(
        isPreview: Bool,
        selectedProviderKey: String? = nil,
        now: Date = Date()
    ) -> ZMeterWidgetEntry {
        if let stored = store.load() {
            AppLanguage.setUserPreference(stored.displaySettings.appLanguage)
            return ZMeterWidgetEntry(
                date: now,
                snapshot: stored,
                isPlaceholder: false,
                selectedProviderKey: selectedProviderKey
            )
        }
        if isPreview {
            return placeholder(selectedProviderKey: selectedProviderKey, now: now)
        }
        return ZMeterWidgetEntry(
            date: now,
            snapshot: nil,
            isPlaceholder: false,
            selectedProviderKey: selectedProviderKey
        )
    }

    func timeline(
        family: WidgetFamily,
        selectedProviderKey: String? = nil,
        now: Date = Date()
    ) -> Timeline<ZMeterWidgetEntry> {
        let stored = store.load()
        if let stored {
            AppLanguage.setUserPreference(stored.displaySettings.appLanguage)
        }
        let entries = ZMeterWidgetTimelineProvider.makeEntries(
            for: stored,
            selectedProviderKey: selectedProviderKey,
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
                selectedProviderKey: selectedProviderKey
            )
        }
    }

    static func displayScope(for family: WidgetFamily) -> WidgetDisplayScope {
        switch family {
        case .systemLarge:
            .large
        case .systemMedium:
            .medium
        default:
            .small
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
    static let kind = "com.zmeter.menubar.widget.quota"
    static let displayName = "ZMeter"
    static var widgetDescription: String {
        L("Monitor AI coding agent quotas and today's token usage at a glance.")
    }

    static let supportedWidgetFamilies: [WidgetFamily] = [.systemSmall, .systemMedium, .systemLarge]

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: Self.kind, provider: ZMeterWidgetTimelineProvider()) { entry in
            ZMeterWidgetEntryView(entry: entry)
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
                selectedProviderKey: configuration.provider?.canonicalProviderKey
            )
        }

        func timeline(
            for configuration: ZMeterWidgetConfigurationIntent,
            in context: Context
        ) async -> Timeline<ZMeterWidgetEntry> {
            loader.timeline(
                family: context.family,
                selectedProviderKey: configuration.provider?.canonicalProviderKey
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
    struct ZMeterConfigurableWidgetBundle: WidgetBundle {
        var body: some Widget {
            ZMeterConfigurableQuotaWidget()
        }
    }
#endif

struct ZMeterWidgetBundle: WidgetBundle {
    var body: some Widget {
        ZMeterQuotaWidget()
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
