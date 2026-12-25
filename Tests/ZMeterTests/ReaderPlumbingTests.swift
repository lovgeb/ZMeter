import Foundation
import XCTest
@testable import ZMeterCore

final class ReaderPlumbingTests: XCTestCase {
    private struct StubEntry: Codable, CachedTranscriptEntry, Equatable {
        var mtime: Double
        var size: Int
        var offset: UInt64
        var daily: DailyUsageTable = [:]
        var last: Double?
        var hourTokens: Int
        var hourMessages: Int
        var hourStamp: String
        var tag: String = ""
    }

    private func makeStub(
        mtime: Date,
        size: Int = 100,
        offset: UInt64 = 100,
        hourTokens: Int = 50,
        hourMessages: Int = 1,
        hourStamp: String = "2023-11-14 23",
        tag: String = "v1"
    ) -> StubEntry {
        StubEntry(
            mtime: mtime.timeIntervalSince1970,
            size: size,
            offset: offset,
            hourTokens: hourTokens,
            hourMessages: hourMessages,
            hourStamp: hourStamp,
            tag: tag
        )
    }

    func testResolveExactHitAndHourBoundaryInvalidation() {
        let hourStart = Date(timeIntervalSince1970: 1_700_003_600)
        let inHourMtime = hourStart.addingTimeInterval(120)
        let preHourMtime = hourStart.addingTimeInterval(-120)
        let window = TranscriptCacheWindow(hourStart: hourStart, nowHourStamp: "2023-11-14 23")

        let sameHourCached = makeStub(mtime: inHourMtime)
        var parseCalls = 0
        let hit = ReaderTranscriptCache.resolve(
            cached: sameHourCached,
            stat: TranscriptFileStat(mtime: inHourMtime, size: 100),
            window: window,
            parse: { _ in
                parseCalls += 1
                return nil
            }
        )
        XCTAssertEqual(hit?.entry, sameHourCached)
        XCTAssertEqual(hit?.updated, false)
        XCTAssertEqual(parseCalls, 0)

        // Modified in current hour with stale hourStamp must invalidate and trigger full reparse.
        let staleHourCached = makeStub(mtime: inHourMtime, hourStamp: "2023-11-14 22")
        let reparsed = makeStub(mtime: inHourMtime, hourTokens: 75, hourMessages: 2)
        var passedExisting: StubEntry?
        let invalidated = ReaderTranscriptCache.resolve(
            cached: staleHourCached,
            stat: TranscriptFileStat(mtime: inHourMtime, size: 100),
            window: window,
            parse: { existing in
                passedExisting = existing
                return reparsed
            }
        )
        XCTAssertNil(passedExisting)
        XCTAssertEqual(invalidated?.entry, reparsed)
        XCTAssertEqual(invalidated?.updated, true)

        // Older file modified before hourStart still hits cache even with previous hourStamp.
        let oldFileCached = makeStub(mtime: preHourMtime, hourStamp: "2023-11-14 22")
        let oldHit = ReaderTranscriptCache.resolve(
            cached: oldFileCached,
            stat: TranscriptFileStat(mtime: preHourMtime, size: 100),
            window: window,
            parse: { _ in
                XCTFail("Pre-hour file with matching metadata should not reparse")
                return nil
            }
        )
        XCTAssertEqual(oldHit?.entry, oldFileCached)
        XCTAssertEqual(oldHit?.updated, false)
    }

    func testResolveTailAppendPredicateAndErrorFallbacks() {
        let hourStart = Date(timeIntervalSince1970: 1_700_003_600)
        let mtime = hourStart.addingTimeInterval(60)
        let window = TranscriptCacheWindow(hourStart: hourStart, nowHourStamp: "2023-11-14 23")
        let cached = makeStub(mtime: mtime, hourTokens: 20)

        // Growing file triggers incremental tail parse with existing entry.
        var receivedExisting: StubEntry?
        let appended = makeStub(mtime: mtime, size: 150, offset: 150, hourTokens: 30, hourMessages: 2)
        let tailResult = ReaderTranscriptCache.resolve(
            cached: cached,
            stat: TranscriptFileStat(mtime: mtime, size: 150),
            window: window,
            parse: { existing in
                receivedExisting = existing
                return appended
            }
        )
        XCTAssertEqual(receivedExisting, cached)
        XCTAssertEqual(tailResult?.entry, appended)
        XCTAssertEqual(tailResult?.updated, true)

        // Tail parse error falls back to prior cached entry without marking dirty.
        let tailFallback = ReaderTranscriptCache.resolve(
            cached: cached,
            stat: TranscriptFileStat(mtime: mtime, size: 150),
            window: window,
            parse: { _ in nil }
        )
        XCTAssertEqual(tailFallback?.entry, cached)
        XCTAssertEqual(tailFallback?.updated, false)

        // canReuse == false skips exact hit and tail append, falling back to cached on read error.
        var fullParseExisting: StubEntry? = cached
        let predicateFallback = ReaderTranscriptCache.resolve(
            cached: cached,
            stat: TranscriptFileStat(mtime: mtime, size: 150),
            window: window,
            canReuse: { $0.tag == "v2" },
            parse: { existing in
                fullParseExisting = existing
                return nil
            }
        )
        XCTAssertNil(fullParseExisting)
        XCTAssertEqual(predicateFallback?.entry, cached)
        XCTAssertEqual(predicateFallback?.updated, false)

        // Uncached read error returns nil so cache is not poisoned.
        let uncachedError: (entry: StubEntry, updated: Bool)? = ReaderTranscriptCache.resolve(
            cached: nil,
            stat: TranscriptFileStat(mtime: mtime, size: 100),
            window: window,
            parse: { _ in nil }
        )
        XCTAssertNil(uncachedError)
    }

    func testCacheStoreLazyLoadPruningDirtySavesAndClear() {
        let hourStart = Date(timeIntervalSince1970: 1_700_003_600)
        let mtime = hourStart.addingTimeInterval(60)
        let window = TranscriptCacheWindow(hourStart: hourStart, nowHourStamp: "2023-11-14 23")
        let seeded = makeStub(mtime: mtime, tag: "seeded")
        var loadCalls = 0
        var saved: [[String: StubEntry]] = []

        var store = ReaderTranscriptCacheStore<StubEntry>(
            cacheName: "stub.json",
            load: { _ in
                loadCalls += 1
                return ["keep": seeded, "stale": seeded]
            },
            save: { entries, _ in saved.append(entries) }
        )
        store.loadIfNeeded()
        store.loadIfNeeded()
        XCTAssertEqual(loadCalls, 1)

        let hit = store.resolve(key: "keep", stat: TranscriptFileStat(mtime: mtime, size: 100), window: window) { _ in
            XCTFail("Cache hit should not parse")
            return nil
        }
        XCTAssertEqual(hit, seeded)
        store.saveIfDirty()
        XCTAssertTrue(saved.isEmpty)

        let updated = makeStub(mtime: mtime, size: 140, offset: 140, tag: "updated")
        let stat = TranscriptFileStat(mtime: mtime, size: 140)
        _ = store.resolve(key: "keep", stat: stat, window: window) { _ in updated }
        store.prune(keeping: ["keep"])
        store.saveIfDirty()
        store.saveIfDirty()
        XCTAssertEqual(saved, [["keep": updated]])

        store.clearAndSaveIfNeeded()
        store.clearAndSaveIfNeeded()
        XCTAssertEqual(saved, [["keep": updated], [:]])
    }

    func testWindowBootstrapAndTailParseHourResetMalformedRetryAndSaturation() throws {
        var utcCalendar = Calendar(identifier: .gregorian)
        utcCalendar.timeZone = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let now = Date(timeIntervalSince1970: 1_700_050_500) // 2023-11-15 12:15:00 UTC
        let dates = ReaderDateParsers()
        let window = TranscriptCacheWindow.current(using: dates, now: now, calendar: utcCalendar)
        XCTAssertEqual(window.nowHourStamp, "2023-11-15 12")
        XCTAssertEqual(window.hourStart, Date(timeIntervalSince1970: 1_700_049_600))
        XCTAssertEqual(dates.timeZoneIdentifier, utcCalendar.timeZone.identifier)

        let file = FileManager.default.temporaryDirectory.appending(component: "tail-\(UUID().uuidString).jsonl")
        addTeardownBlock { try? FileManager.default.removeItem(at: file) }
        let line1 = "{\"m\":\"ModelA\",\"t\":\"2023-11-15T12:05:00Z\",\"n\":10}\n"
        let partial = "{\"m\":\"ModelA\",\"t\":\"2023-11-15T12:10:00Z\",\"n\":5"
        try (line1 + partial).write(to: file, atomically: true, encoding: .utf8)

        let parser = TranscriptTailParser(dates: dates)
        let extract: ([String: Any]) -> TranscriptTailRecord? = { entry in
            guard let model = entry["m"] as? String, let count = (entry["n"] as? NSNumber)?.intValue else { return nil }
            let date = (entry["t"] as? String).flatMap(dates.parseISO8601)
            guard let date else { return nil }
            return TranscriptTailRecord(date: date, rawModel: model, usage: DayModelUsage(messages: 1, input: count))
        }

        let stale = makeStub(
            mtime: now, size: 1, offset: 0, hourTokens: 999, hourMessages: 9, hourStamp: "2023-11-15 11"
        )
        let first = try XCTUnwrap(parser.parse(file, existing: stale, window: window, extract: extract))
        XCTAssertEqual(first.offset, UInt64(line1.utf8.count))
        XCTAssertEqual(first.hourTokens, 10)
        XCTAssertEqual(first.hourMessages, 1)
        XCTAssertEqual(first.daily["2023-11-15"]?["modela"]?.tokens, 10)

        try (line1 + partial + "}\n").write(to: file, atomically: true, encoding: .utf8)
        let saturated = StubEntry(
            mtime: now.timeIntervalSince1970, size: Int(first.offset), offset: first.offset, daily: first.daily,
            last: first.last, hourTokens: Int.max - 2, hourMessages: Int.max, hourStamp: window.nowHourStamp
        )
        let second = try XCTUnwrap(parser.parse(file, existing: saturated, window: window, extract: extract))
        XCTAssertEqual(second.hourTokens, Int.max)
        XCTAssertEqual(second.hourMessages, Int.max)
        XCTAssertEqual(second.daily["2023-11-15"]?["modela"]?.tokens, 15)

        let missing = file.deletingLastPathComponent().appending(component: "missing-\(UUID().uuidString).jsonl")
        XCTAssertNil(parser.parse(missing, existing: nil, window: window, extract: extract))
    }
}

final class ReaderCacheFallbackTests: XCTestCase {
    func testAutoClawHourBoundaryInvalidationAndReadErrorFallbackLastWrite() throws {
        let root = try makeTempDir()
        let runDir = root.appending(path: "acc1/runtime/traces/run1", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: runDir, withIntermediateDirectories: true)
        let transcript = runDir.appending(component: "transcript-1.jsonl")

        let now = Date()
        let dayKey = localDayString(for: now)
        let line1 = autoClawLine(at: now, input: 10, output: 20, cacheRead: 30, cacheWrite: 40)
        try (line1 + "\n").write(to: transcript, atomically: true, encoding: .utf8)

        let values = try transcript.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        let initialMtime = try XCTUnwrap(values.contentModificationDate)
        let size = try XCTUnwrap(values.fileSize)

        let cacheName = "test-autoclaw-hour-\(UUID().uuidString).json"
        let cacheURL = ReaderDiskCache.cacheDir.appending(component: cacheName)
        addTeardownBlock { ReaderDiskCache.removePartitioned(name: cacheName) }
        try writeSeededCache(
            [transcript.path(percentEncoded: false): staleHourEntry(mtime: initialMtime, size: size)],
            to: cacheURL
        )

        let reader = AutoClawReader(traceRoots: [root], cacheName: cacheName)
        let reparsed = reader.summarySync()
        XCTAssertEqual(reparsed.daily[dayKey]?["zai_auto"]?.tokens, 100)
        XCTAssertEqual(reparsed.currentHour?.tokens, 100)
        XCTAssertEqual(reparsed.currentHour?.messages, 1)

        // Advance stat mtime and make file unreadable; fallback keeps cached tokens and stat mtime.
        let newerMtime = initialMtime.addingTimeInterval(30)
        try setAttributes(on: transcript, permissions: 0o000, modificationDate: newerMtime)
        defer { try? setAttributes(on: transcript, permissions: 0o644) }

        let fallback = reader.summarySync()
        XCTAssertEqual(fallback.daily[dayKey]?["zai_auto"]?.tokens, 100)
        XCTAssertEqual(fallback.lastWrite?.timeIntervalSince1970 ?? 0, newerMtime.timeIntervalSince1970, accuracy: 1.0)
    }

    func testAntigravityHourBoundaryInvalidationAndLastWriteFallbackVsMergedFromCache() throws {
        let root = try makeTempDir()
        let brain = root.appending(component: "brain", directoryHint: .isDirectory)
        let sessDir = brain.appending(path: "sess-a/.system_generated/logs", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: sessDir, withIntermediateDirectories: true)
        let transcript = sessDir.appending(component: "transcript.jsonl")

        let now = Date()
        let dayKey = localDayString(for: now)
        let line1 = antigravityLine(at: now, input: 100, cacheRead: 200, output: 50)
        try (line1 + "\n").write(to: transcript, atomically: true, encoding: .utf8)

        let values = try transcript.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        let initialMtime = try XCTUnwrap(values.contentModificationDate)
        let size = try XCTUnwrap(values.fileSize)

        let cacheName = "test-antigravity-hour-\(UUID().uuidString).json"
        let cacheURL = ReaderDiskCache.cacheDir.appending(component: cacheName)
        addTeardownBlock { ReaderDiskCache.removePartitioned(name: cacheName) }
        try writeSeededCache(["sess-a": staleHourEntry(mtime: initialMtime, size: size)], to: cacheURL)

        let reader = AntigravityReader(
            brainRoot: brain,
            manifestURL: root.appending(component: "missing-manifest.json"),
            summariesDBURL: root.appending(component: "missing.db"),
            cacheName: cacheName
        )
        let reparsed = reader.summarySync()
        XCTAssertEqual(reparsed.daily[dayKey]?["gemini-4-hydrogen-xhigh"]?.tokens, 350)
        XCTAssertEqual(reparsed.currentHour?.tokens, 350)
        XCTAssertEqual(reparsed.currentHour?.messages, 1)

        // Read-error fallback in summarySync preserves stat mtime without mutating cached entry.mtime.
        let newerMtime = initialMtime.addingTimeInterval(30)
        try setAttributes(on: transcript, permissions: 0o000, modificationDate: newerMtime)
        defer {
            try? setAttributes(on: transcript, permissions: 0o644)
            try? setAttributes(on: brain, permissions: 0o755)
        }

        let fallback = reader.summarySync()
        XCTAssertEqual(fallback.daily[dayKey]?["gemini-4-hydrogen-xhigh"]?.tokens, 350)
        XCTAssertEqual(fallback.lastWrite?.timeIntervalSince1970 ?? 0, newerMtime.timeIntervalSince1970, accuracy: 1.0)

        // mergedFromCache (triggered by brainRoot listing error) uses cached entry.mtime, not newerMtime.
        try setAttributes(on: brain, permissions: 0o000)
        let fromCache = reader.summarySync()
        XCTAssertEqual(fromCache.daily[dayKey]?["gemini-4-hydrogen-xhigh"]?.tokens, 350)
        XCTAssertEqual(
            fromCache.lastWrite?.timeIntervalSince1970 ?? 0,
            initialMtime.timeIntervalSince1970,
            accuracy: 1.0
        )
    }

    private func staleHourEntry(mtime: Date, size: Int) -> [String: Any] {
        [
            "mtime": mtime.timeIntervalSince1970,
            "size": size,
            "offset": size,
            "daily": [String: Any](),
            "hourTokens": 0,
            "hourMessages": 0,
            "hourStamp": "2000-01-01 00"
        ]
    }

    private func autoClawLine(at date: Date, input: Int, output: Int, cacheRead: Int, cacheWrite: Int) -> String {
        let iso = utcISOString(for: date)
        let usage = "\"input\":\(input),\"output\":\(output),\"cacheRead\":\(cacheRead),\"cacheWrite\":\(cacheWrite)"
        return "{\"entryType\":\"assistant\",\"committedAt\":\"\(iso)\"," +
            "\"payload\":{\"data\":{\"model\":{\"model\":\"zai_auto\"},\"usage\":{\(usage)}}}}"
    }

    private func antigravityLine(at date: Date, input: Int, cacheRead: Int, output: Int) -> String {
        let iso = utcISOString(for: date)
        let tokens = "\"input_tokens\":\(input),\"cache_read_tokens\":\(cacheRead),\"output_tokens\":\(output)"
        return "{\"step_index\":1,\"source\":\"MODEL\",\"type\":\"PLANNER_RESPONSE\",\"status\":\"DONE\"," +
            "\"created_at\":\"\(iso)\",\"model\":\"gemini-4-hydrogen-xhigh\",\(tokens)}"
    }

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(component: "zmeter-plumbing-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    private func writeSeededCache(_ object: [String: Any], to url: URL) throws {
        try FileManager.default.createDirectory(at: ReaderDiskCache.cacheDir, withIntermediateDirectories: true)
        let data = try JSONSerialization.data(withJSONObject: object)
        try data.write(to: url, options: .atomic)
    }

    private func setAttributes(on url: URL, permissions: Int, modificationDate: Date? = nil) throws {
        var attrs: [FileAttributeKey: Any] = [.posixPermissions: permissions]
        if let modificationDate {
            attrs[.modificationDate] = modificationDate
        }
        try FileManager.default.setAttributes(attrs, ofItemAtPath: url.path(percentEncoded: false))
    }

    private func localDayString(for date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.timeZone = Calendar.current.timeZone
        return formatter.string(from: date)
    }

    private func utcISOString(for date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = TimeZone(identifier: "UTC")
        return formatter.string(from: date)
    }
}
