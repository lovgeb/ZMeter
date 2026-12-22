import Foundation
import SwiftUI
import WidgetKit
import ZMeterShared

struct ZMeterWidgetEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetSnapshot?
    let isPlaceholder: Bool
}

struct ZMeterWidgetTimelineProvider: TimelineProvider {
    private let store: WidgetSnapshotStore

    init(store: WidgetSnapshotStore = .shared) {
        self.store = store
    }

    func placeholder(in _: Context) -> ZMeterWidgetEntry {
        let now = Date()
        return ZMeterWidgetEntry(
            date: now,
            snapshot: WidgetSnapshot.placeholder(now: now),
            isPlaceholder: true
        )
    }

    func getSnapshot(in context: Context, completion: @escaping (ZMeterWidgetEntry) -> Void) {
        let now = Date()
        if let stored = store.load() {
            completion(ZMeterWidgetEntry(date: now, snapshot: stored, isPlaceholder: false))
            return
        }
        if context.isPreview {
            completion(placeholder(in: context))
            return
        }
        completion(ZMeterWidgetEntry(date: now, snapshot: nil, isPlaceholder: false))
    }

    func getTimeline(in _: Context, completion: @escaping (Timeline<ZMeterWidgetEntry>) -> Void) {
        let now = Date()
        let stored = store.load()
        let entries = Self.makeEntries(for: stored, now: now)
        let nextRefresh = Self.nextRefreshDate(for: stored, now: now)
        completion(Timeline(entries: entries, policy: .after(nextRefresh)))
    }

    static func makeEntries(
        for snapshot: WidgetSnapshot?,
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
            ZMeterWidgetEntry(date: entryDate, snapshot: snapshot, isPlaceholder: false)
        }
    }

    static func nextRefreshDate(for snapshot: WidgetSnapshot?, now: Date = Date()) -> Date {
        WidgetTimelinePlanner.nextRefreshDate(for: snapshot, now: now)
    }
}

struct ZMeterQuotaWidget: Widget {
    static let kind = "com.zmeter.menubar.widget.quota"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: Self.kind, provider: ZMeterWidgetTimelineProvider()) { entry in
            ZMeterWidgetEntryView(entry: entry)
        }
        .configurationDisplayName("ZMeter")
        .description("Monitor AI coding agent quotas and today's token usage at a glance.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

@main
struct ZMeterWidgetBundle: WidgetBundle {
    var body: some Widget {
        ZMeterQuotaWidget()
    }
}
