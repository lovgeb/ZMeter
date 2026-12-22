import Foundation

/// Per-day × per-model usage accumulator, shared by readers whose source
/// yields day-level token tables (AutoClaw, DevEco, T3's provider turns, Antigravity).
public struct DayModelUsage: Codable, Equatable, Sendable {
    public var messages = 0
    public var input = 0
    public var output = 0
    public var cacheRead = 0
    public var cacheWrite = 0
    public var reasoning = 0

    public var tokens: Int {
        SafeNumerics.sumSaturating(input, output, cacheRead, cacheWrite, reasoning)
    }

    public mutating func add(_ other: DayModelUsage) {
        messages = messages.addingSaturating(other.messages)
        input = input.addingSaturating(other.input)
        output = output.addingSaturating(other.output)
        cacheRead = cacheRead.addingSaturating(other.cacheRead)
        cacheWrite = cacheWrite.addingSaturating(other.cacheWrite)
        reasoning = reasoning.addingSaturating(other.reasoning)
    }

    public static func merge(_ source: DailyUsageTable, into target: inout DailyUsageTable) {
        for (day, models) in source {
            var dayTarget = target[day] ?? [:]
            for (model, usage) in models {
                dayTarget[model, default: DayModelUsage()].add(usage)
            }
            target[day] = dayTarget
        }
    }
}

/// day key ("yyyy-MM-dd", local) → lowercased raw model id → usage
public typealias DailyUsageTable = [String: [String: DayModelUsage]]

/// Activity in the current local hour for readers whose transcripts are not
/// visible to tokscale's hourly split.
public struct ReaderHourStats: Equatable, Sendable {
    public var tokens = 0
    public var messages = 0

    public mutating func add(_ other: ReaderHourStats) {
        tokens = tokens.addingSaturating(other.tokens)
        messages = messages.addingSaturating(other.messages)
    }
}

/// Dedicated, non-shared date formatters for a single reader queue or parse pass.
/// Never share an instance across threads or queues.
public struct ReaderDateParsers {
    private let dayFormatter: DateFormatter
    private let hourFormatter: DateFormatter
    private let isoWithFraction: ISO8601DateFormatter
    private let iso: ISO8601DateFormatter

    public init() {
        let day = DateFormatter()
        day.dateFormat = "yyyy-MM-dd"
        dayFormatter = day

        let hour = DateFormatter()
        hour.dateFormat = "yyyy-MM-dd HH"
        hourFormatter = hour

        let utc = TimeZone(identifier: "UTC")

        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        withFraction.timeZone = utc
        isoWithFraction = withFraction

        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        plain.timeZone = utc
        iso = plain
    }

    public func syncTimeZone(_ timeZone: TimeZone) {
        dayFormatter.timeZone = timeZone
        hourFormatter.timeZone = timeZone
    }

    public var timeZoneIdentifier: String {
        dayFormatter.timeZone?.identifier ?? Calendar.current.timeZone.identifier
    }

    public func dayKey(for date: Date) -> String {
        dayFormatter.string(from: date)
    }

    public func hourStamp(for date: Date) -> String {
        hourFormatter.string(from: date)
    }

    public func iso8601String(from date: Date) -> String {
        iso.string(from: date)
    }

    public func parseISO8601(_ string: String) -> Date? {
        isoWithFraction.date(from: string) ?? iso.date(from: string)
    }

    public func parseISO8601OrDay(_ string: String?) -> Date? {
        guard let string else { return nil }
        return parseISO8601(string) ?? dayFormatter.date(from: string)
    }
}

protocol CachedTranscriptEntry {
    var mtime: Double { get }
    var size: Int { get }
    var offset: UInt64 { get }
    var daily: DailyUsageTable { get }
    var last: Double? { get }
    var hourTokens: Int { get }
    var hourMessages: Int { get }
    var hourStamp: String { get }
}

protocol ReaderUsageSummary {
    var daily: DailyUsageTable { get set }
    var lastActivity: Date? { get set }
    var lastWrite: Date? { get set }
    var currentHour: ReaderHourStats? { get set }
}

extension ReaderUsageSummary {
    mutating func merge(
        _ entry: some CachedTranscriptEntry,
        mtime: Date,
        nowHourStamp: String
    ) {
        DayModelUsage.merge(entry.daily, into: &daily)
        if entry.hourStamp == nowHourStamp, entry.hourTokens > 0 {
            var current = currentHour ?? ReaderHourStats()
            current.add(ReaderHourStats(tokens: entry.hourTokens, messages: entry.hourMessages))
            currentHour = current
        }
        if let lastSec = entry.last {
            let last = Date(timeIntervalSince1970: lastSec)
            if last > (lastActivity ?? .distantPast) {
                lastActivity = last
            }
        }
        if mtime > (lastWrite ?? .distantPast) {
            lastWrite = mtime
        }
    }
}

struct TranscriptFileStat {
    let mtime: Date
    let size: Int

    var mtimeSec: Double {
        mtime.timeIntervalSince1970
    }
}

struct TranscriptCacheWindow {
    let hourStart: Date
    let nowHourStamp: String
    let now: Date
    let calendar: Calendar

    init(hourStart: Date, nowHourStamp: String, now: Date? = nil, calendar: Calendar = .current) {
        self.hourStart = hourStart
        self.nowHourStamp = nowHourStamp
        self.now = now ?? hourStart
        self.calendar = calendar
    }

    static func current(
        using dates: ReaderDateParsers,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> TranscriptCacheWindow {
        dates.syncTimeZone(calendar.timeZone)
        let hourStart = calendar.dateInterval(of: .hour, for: now)?.start ?? now
        let stamp = dates.hourStamp(for: now)
        return TranscriptCacheWindow(hourStart: hourStart, nowHourStamp: stamp, now: now, calendar: calendar)
    }
}

enum ReaderTranscriptCache {
    static func resolve<Entry: CachedTranscriptEntry>(
        cached: Entry?,
        stat: TranscriptFileStat,
        window: TranscriptCacheWindow,
        canReuse: (Entry) -> Bool = { _ in true },
        parse: (Entry?) -> Entry?
    ) -> (entry: Entry, updated: Bool)? {
        if let cached, isExactHit(cached, stat: stat, window: window), canReuse(cached) {
            return (cached, false)
        }
        if let cached, canTailAppend(cached, size: stat.size), canReuse(cached) {
            if let parsed = parse(cached) {
                return (parsed, true)
            }
            return (cached, false)
        }
        if let parsed = parse(nil) {
            return (parsed, true)
        }
        if let cached {
            return (cached, false)
        }
        return nil
    }

    private static func isExactHit(
        _ cached: some CachedTranscriptEntry,
        stat: TranscriptFileStat,
        window: TranscriptCacheWindow
    ) -> Bool {
        guard stat.size >= 0 else { return false }
        let sameMeta = cached.mtime == stat.mtimeSec && cached.size == stat.size
        let fullOffset = cached.offset == UInt64(stat.size)
        let crossedHour = stat.mtime >= window.hourStart && cached.hourStamp != window.nowHourStamp
        return sameMeta && fullOffset && !crossedHour
    }

    private static func canTailAppend(
        _ cached: some CachedTranscriptEntry,
        size: Int
    ) -> Bool {
        size >= 0 && UInt64(size) > cached.offset && cached.offset > 0
    }
}

struct ReaderTranscriptCacheStore<Entry: Codable & CachedTranscriptEntry> {
    private let cacheName: String?
    private let loadCache: (String) -> [String: Entry]?
    private let saveCache: ([String: Entry], String) -> Void
    private var entries: [String: Entry] = [:]
    private var loaded = false
    private var dirty = false

    init(
        cacheName: String?,
        load: @escaping (String) -> [String: Entry]? = { ReaderDiskCache.load([String: Entry].self, name: $0) },
        save: @escaping ([String: Entry], String) -> Void = { ReaderDiskCache.save($0, name: $1) }
    ) {
        self.cacheName = cacheName
        loadCache = load
        saveCache = save
    }

    var values: [String: Entry].Values { entries.values }

    mutating func loadIfNeeded() {
        guard !loaded else { return }
        loaded = true
        if let cacheName, let decoded = loadCache(cacheName) { entries = decoded }
    }

    mutating func resolve(
        key: String,
        stat: TranscriptFileStat,
        window: TranscriptCacheWindow,
        canReuse: (Entry) -> Bool = { _ in true },
        parse: (Entry?) -> Entry?
    ) -> Entry? {
        guard let resolved = ReaderTranscriptCache.resolve(
            cached: entries[key], stat: stat, window: window, canReuse: canReuse, parse: parse
        ) else { return nil }
        if resolved.updated {
            entries[key] = resolved.entry
            dirty = true
        }
        return resolved.entry
    }

    mutating func prune(keeping activeKeys: Set<String>) {
        for key in entries.keys where !activeKeys.contains(key) {
            entries.removeValue(forKey: key)
            dirty = true
        }
    }

    mutating func clearAndSaveIfNeeded() {
        guard !entries.isEmpty else { return }
        entries.removeAll()
        dirty = false
        if let cacheName { saveCache(entries, cacheName) }
    }

    mutating func saveIfDirty() {
        guard dirty else { return }
        dirty = false
        if let cacheName { saveCache(entries, cacheName) }
    }
}

struct TranscriptTailRecord {
    let date: Date
    let rawModel: String
    let usage: DayModelUsage
}

struct TranscriptTailResult: Equatable {
    let offset: UInt64
    let daily: DailyUsageTable
    let last: Double?
    let hourTokens: Int
    let hourMessages: Int
    let hourStamp: String
}

struct TranscriptTailParser {
    let dates: ReaderDateParsers

    func parse(
        _ file: URL,
        existing: (any CachedTranscriptEntry)?,
        window: TranscriptCacheWindow,
        prefilter: (Data) -> Bool = { _ in true },
        extract: ([String: Any]) -> TranscriptTailRecord?
    ) -> TranscriptTailResult? {
        var daily = existing?.daily ?? [:]
        var lastSec = existing?.last
        let sameHour = existing?.hourStamp == window.nowHourStamp
        var hourTokens = sameHour ? (existing?.hourTokens ?? 0) : 0
        var hourMessages = sameHour ? (existing?.hourMessages ?? 0) : 0
        let newOffset: UInt64
        do {
            newOffset = try JSONLStream.forEachLine(in: file, fromOffset: existing?.offset ?? 0) { lineData in
                guard prefilter(lineData) else { return true }
                guard let entry = (try? JSONSerialization.jsonObject(with: lineData)) as? [String: Any] else {
                    return false
                }
                guard let record = extract(entry) else { return true }
                let dayKey = dates.dayKey(for: record.date)
                daily[dayKey, default: [:]][record.rawModel.lowercased(), default: DayModelUsage()].add(record.usage)
                let tsSec = record.date.timeIntervalSince1970
                if tsSec > (lastSec ?? -Double.infinity) { lastSec = tsSec }
                if window.calendar.isDate(record.date, equalTo: window.now, toGranularity: .hour) {
                    hourTokens = hourTokens.addingSaturating(record.usage.tokens)
                    hourMessages = hourMessages.addingSaturating(record.usage.messages)
                }
                return true
            }
        } catch {
            return nil
        }
        return TranscriptTailResult(
            offset: newOffset, daily: daily, last: lastSec,
            hourTokens: hourTokens, hourMessages: hourMessages, hourStamp: window.nowHourStamp
        )
    }
}
