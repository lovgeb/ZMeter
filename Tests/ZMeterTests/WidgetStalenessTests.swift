import Foundation
import XCTest
import ZMeterShared

final class WidgetStalenessTests: XCTestCase {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(component: "ZMeterWidgetStalenessTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: dir)
        }
        return dir
    }

    private func makeSnapshot(now: Date, isQuotaStale: Bool = false) -> WidgetSnapshot {
        WidgetSnapshot(
            generatedAt: now,
            tokenTotals: WidgetTokenTotals(todayTokens: 42_800_000, weekTokens: 312_400_000),
            quotas: WidgetSnapshot.placeholder(now: now).quotas,
            displaySettings: .default,
            isQuotaStale: isQuotaStale,
            lastSuccessfulQuotaFetch: now
        )
    }

    func testWidgetSnapshotStalenessByMaxAgeAndLocalMidnight() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))

        let generatedAt = try XCTUnwrap(
            calendar.date(from: DateComponents(year: 2026, month: 6, day: 15, hour: 10, minute: 0))
        )
        let snapshot = makeSnapshot(now: generatedAt)

        // Fresh before maxAge on the same day.
        let beforeExpiry = generatedAt.addingTimeInterval(29 * 60 + 59)
        XCTAssertFalse(snapshot.isStale(maxAge: 30 * 60, now: beforeExpiry, calendar: calendar))
        XCTAssertFalse(snapshot.hasCrossedLocalMidnight(now: beforeExpiry, calendar: calendar))

        // Stale at and after maxAge.
        let atExpiry = generatedAt.addingTimeInterval(30 * 60)
        XCTAssertTrue(snapshot.isStale(maxAge: 30 * 60, now: atExpiry, calendar: calendar))

        // Stale after local midnight even when maxAge is larger than elapsed time.
        let lateEvening = try XCTUnwrap(
            calendar.date(from: DateComponents(year: 2026, month: 6, day: 15, hour: 23, minute: 50))
        )
        let lateSnapshot = makeSnapshot(now: lateEvening)
        let justAfterMidnight = try XCTUnwrap(
            calendar.date(from: DateComponents(year: 2026, month: 6, day: 16, hour: 0, minute: 0))
        )
        XCTAssertTrue(lateSnapshot.hasCrossedLocalMidnight(now: justAfterMidnight, calendar: calendar))
        XCTAssertTrue(lateSnapshot.isStale(maxAge: 30 * 60, now: justAfterMidnight, calendar: calendar))
    }

    func testWidgetTimelinePlannerEmitsEarlierOfMaxAgeOrLocalMidnightBoundary() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))

        // Midday: max-age expiry (10:30) precedes midnight (next day 00:00).
        let midday = try XCTUnwrap(
            calendar.date(from: DateComponents(year: 2026, month: 6, day: 15, hour: 10, minute: 0))
        )
        let middayNow = midday.addingTimeInterval(5 * 60)
        let middaySnapshot = makeSnapshot(now: midday)
        let middayEntries = WidgetTimelinePlanner.entryDates(
            for: middaySnapshot,
            now: middayNow,
            maxAge: 30 * 60,
            calendar: calendar
        )
        XCTAssertEqual(middayEntries, [middayNow, midday.addingTimeInterval(30 * 60)])

        // Late evening: local midnight (00:00) precedes max-age expiry (00:20).
        let lateEvening = try XCTUnwrap(
            calendar.date(from: DateComponents(year: 2026, month: 6, day: 15, hour: 23, minute: 50))
        )
        let lateNow = lateEvening.addingTimeInterval(2 * 60)
        let lateSnapshot = makeSnapshot(now: lateEvening)
        let nextMidnight = try XCTUnwrap(
            calendar.date(from: DateComponents(year: 2026, month: 6, day: 16, hour: 0, minute: 0))
        )
        let lateEntries = WidgetTimelinePlanner.entryDates(
            for: lateSnapshot,
            now: lateNow,
            maxAge: 30 * 60,
            calendar: calendar
        )
        XCTAssertEqual(lateEntries, [lateNow, nextMidnight])

        // Already stale snapshot emits only the current entry.
        let expiredNow = midday.addingTimeInterval(45 * 60)
        let staleEntries = WidgetTimelinePlanner.entryDates(
            for: middaySnapshot,
            now: expiredNow,
            maxAge: 30 * 60,
            calendar: calendar
        )
        XCTAssertEqual(staleEntries, [expiredNow])
    }

    func testWidgetFreshnessFormatterFormatsCompactAgeAndAccessibilityLabel() {
        let base = Date(timeIntervalSince1970: 1_760_000_000)
        let snapshot = makeSnapshot(now: base)

        XCTAssertEqual(WidgetFreshnessFormatter.compactAge(from: base, to: base.addingTimeInterval(30)), "<1m")
        XCTAssertEqual(WidgetFreshnessFormatter.compactAge(from: base, to: base.addingTimeInterval(45 * 60)), "45m")
        XCTAssertEqual(WidgetFreshnessFormatter.compactAge(from: base, to: base.addingTimeInterval(3 * 3600)), "3h")
        XCTAssertEqual(WidgetFreshnessFormatter.compactAge(from: base, to: base.addingTimeInterval(48 * 3600)), "2d")
        XCTAssertEqual(
            WidgetFreshnessFormatter.staleBadgeText(for: snapshot, now: base.addingTimeInterval(45 * 60)),
            "Stale · 45m"
        )
        XCTAssertEqual(
            WidgetFreshnessFormatter.staleAccessibilityLabel(for: snapshot, now: base.addingTimeInterval(45 * 60)),
            "Stale data, last updated 45m ago"
        )
    }

    func testWidgetSnapshotStoreEmitsDiagnosticsOnContainerUnavailableAndWriteFailure() throws {
        let snapshot = makeSnapshot(now: Date(timeIntervalSince1970: 1_760_000_000))

        // Unavailable App Group container (unentitled group identifier).
        let containerFailures = LockedBox<[WidgetSnapshotSaveFailure]>([])
        let unavailableStore = WidgetSnapshotStore(
            appGroupIdentifier: "invalid.unentitled.group.\(UUID().uuidString)"
        ) { failure in
            containerFailures.append(failure)
        }
        if unavailableStore.snapshotFileURL == nil {
            XCTAssertFalse(unavailableStore.save(snapshot))
            XCTAssertEqual(containerFailures.value.count, 1)
            if case .containerUnavailable = containerFailures.value.first {
                // Expected diagnostic emitted.
            } else {
                XCTFail("Expected containerUnavailable diagnostic, got \(String(describing: containerFailures.value))")
            }
        }

        // Write failure when target path is a directory (atomic rename fails).
        let dir = try makeTempDir()
        let directoryTarget = dir.appending(component: "existing-dir", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directoryTarget, withIntermediateDirectories: true)
        let writeFailures = LockedBox<[WidgetSnapshotSaveFailure]>([])
        let failingStore = WidgetSnapshotStore(fileURL: directoryTarget) { failure in
            writeFailures.append(failure)
        }
        XCTAssertFalse(failingStore.save(snapshot))
        XCTAssertEqual(writeFailures.value.count, 1)
        if case let .writeFailed(stage, _, _) = writeFailures.value.first {
            XCTAssertEqual(stage, "write")
        } else {
            XCTFail("Expected writeFailed diagnostic, got \(String(describing: writeFailures.value))")
        }
    }
}

private final class LockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: Value

    init(_ initial: Value) {
        storage = initial
    }

    var value: Value {
        lock.withLock { storage }
    }

    func append<Element>(_ element: Element) where Value == [Element] {
        lock.withLock {
            storage.append(element)
        }
    }
}
