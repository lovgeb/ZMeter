import AppKit
import Combine
import Foundation
import SwiftUI
import XCTest
@testable import ZMeter
@testable import ZMeterCore

private final class LockedTestBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(_ value: Value) {
        self.value = value
    }

    func withLock<Result>(_ body: (inout Value) -> Result) -> Result {
        lock.lock()
        defer { lock.unlock() }
        return body(&value)
    }
}

final class KeyedIconNotificationTests: XCTestCase {
    private static let bundledKeys = [
        "claude", "gemini", "opencode", "copilot", "qwen",
        "codex", "cursor", "warp", "zed", "kimi"
    ]

    private static let appKeys = [
        "zcode", "codebuddy", "app-alpha", "app-beta", "app-gamma",
        "app-delta", "app-epsilon", "app-zeta", "app-eta", "app-theta"
    ]

    @MainActor
    private func flushIconQueue() {
        let flushed = expectation(description: "flush icon queue")
        AgentIcon.flushQueueForTesting {
            flushed.fulfill()
        }
        wait(for: [flushed], timeout: 5.0)
    }

    private func makeTestImage() -> NSImage {
        NSImage(size: NSSize(width: 16, height: 16))
    }

    @MainActor
    private func configureStandardLoaders(imageBox: LockedTestBox<NSImage>) {
        let bundled = Self.bundledKeys
        let apps = Self.appKeys
        AgentIcon.assetLoader = { resolvedID in
            guard bundled.contains(resolvedID) else { return nil }
            return AgentIcon.TrimmedAsset(image: imageBox.withLock { $0 }, fit: 0.9, isFullBleed: false)
        }
        AgentIcon.appIconLoader = { clientID in
            apps.contains(clientID) ? imageBox.withLock { $0 } : nil
        }
    }

    @MainActor
    func testKeyedNotificationsIsolateRequestLoadsAndBoundChannels() {
        AgentIcon.resetForTesting()
        defer { AgentIcon.resetForTesting() }

        let allKeys = Self.bundledKeys + Self.appKeys
        configureStandardLoaders(imageBox: LockedTestBox(makeTestImage()))

        var counts: [String: Int] = Dictionary(uniqueKeysWithValues: allKeys.map { ($0, 0) })
        var cancellables: Set<AnyCancellable> = []
        for key in allKeys {
            AgentIconStore.shared.publisher(for: key)
                .sink { _ in counts[key, default: 0] += 1 }
                .store(in: &cancellables)
        }
        XCTAssertEqual(AgentIconStore.shared.activeChannelCount, allKeys.count)

        let targetKeys = ["claude", "codex", "kimi", "zcode", "app-alpha"]
        let initialRevision = AgentIconStore.shared.revision
        for key in targetKeys {
            AgentIcon.requestLoad(for: key)
        }
        flushIconQueue()

        XCTAssertEqual(AgentIconStore.shared.revision, initialRevision + UInt64(targetKeys.count))
        for key in allKeys {
            let expected = targetKeys.contains(key) ? 1 : 0
            XCTAssertEqual(counts[key], expected, "Unexpected notification count for \(key)")
        }

        cancellables.removeAll()
        XCTAssertEqual(AgentIconStore.shared.activeChannelCount, 0)

        let activeSubscription = AgentIconStore.shared.publisher(for: "claude").sink { _ in }
        XCTAssertEqual(AgentIconStore.shared.activeChannelCount, 1)
        AgentIcon.resetForTesting()
        XCTAssertEqual(AgentIconStore.shared.activeChannelCount, 0)
        activeSubscription.cancel()
    }

    @MainActor
    func testKeyedNotificationsIsolateBatchPrewarmHelpers() async {
        AgentIcon.resetForTesting()
        defer { AgentIcon.resetForTesting() }

        let allKeys = Self.bundledKeys + Self.appKeys
        configureStandardLoaders(imageBox: LockedTestBox(makeTestImage()))

        var counts: [String: Int] = Dictionary(uniqueKeysWithValues: allKeys.map { ($0, 0) })
        var cancellables: Set<AnyCancellable> = []
        for key in allKeys {
            AgentIconStore.shared.publisher(for: key)
                .sink { _ in counts[key, default: 0] += 1 }
                .store(in: &cancellables)
        }

        let asyncBatchKeys = ["gemini", "app-beta"]
        let revisionBeforeAsync = AgentIconStore.shared.revision
        await AgentIcon.prewarmAsync(clientIDs: asyncBatchKeys)
        XCTAssertEqual(AgentIconStore.shared.revision, revisionBeforeAsync + 1)

        let syncBatchKeys = ["cursor", "app-gamma"]
        let revisionBeforeSync = AgentIconStore.shared.revision
        AgentIcon.prewarmSync(clientIDs: syncBatchKeys)
        XCTAssertEqual(AgentIconStore.shared.revision, revisionBeforeSync + 1)

        let notifiedKeys = Set(asyncBatchKeys + syncBatchKeys)
        for key in allKeys {
            let expected = notifiedKeys.contains(key) ? 1 : 0
            XCTAssertEqual(counts[key], expected, "Unexpected prewarm notification count for \(key)")
        }
    }

    @MainActor
    func testAliasAssetLoadsNotifyCanonicalAndAliasSubscribers() {
        AgentIcon.resetForTesting()
        defer { AgentIcon.resetForTesting() }

        let imageBox = LockedTestBox(makeTestImage())
        AgentIcon.assetLoader = { resolvedID in
            guard resolvedID == "antigravity" || resolvedID == "micode" else { return nil }
            return AgentIcon.TrimmedAsset(image: imageBox.withLock { $0 }, fit: 0.85, isFullBleed: false)
        }
        AgentIcon.appIconLoader = { _ in nil }

        let watchedKeys = ["antigravity", "antigravity-cli", "micode", "mcode", "claude"]
        var counts: [String: Int] = Dictionary(uniqueKeysWithValues: watchedKeys.map { ($0, 0) })
        var cancellables: Set<AnyCancellable> = []
        for key in watchedKeys {
            AgentIconStore.shared.publisher(for: key)
                .sink { _ in counts[key, default: 0] += 1 }
                .store(in: &cancellables)
        }

        AgentIcon.requestLoad(for: "antigravity")
        flushIconQueue()

        XCTAssertEqual(counts["antigravity"], 1)
        XCTAssertEqual(counts["antigravity-cli"], 1)
        XCTAssertEqual(counts["micode"], 0)
        XCTAssertEqual(counts["mcode"], 0)
        XCTAssertEqual(counts["claude"], 0)

        AgentIcon.requestLoad(for: "mcode")
        flushIconQueue()

        XCTAssertEqual(counts["micode"], 1)
        XCTAssertEqual(counts["mcode"], 1)
        XCTAssertEqual(counts["claude"], 0)
    }

    @MainActor
    func testAliasAppIconFallbackNotifiesOnlyClientChannel() {
        AgentIcon.resetForTesting()
        defer { AgentIcon.resetForTesting() }

        let appImageBox = LockedTestBox(makeTestImage())
        AgentIcon.assetLoader = { _ in nil }
        AgentIcon.appIconLoader = { clientID in
            clientID == "antigravity-cli" ? appImageBox.withLock { $0 } : nil
        }

        var counts = ["antigravity": 0, "antigravity-cli": 0]
        var cancellables: Set<AnyCancellable> = []
        for key in counts.keys {
            AgentIconStore.shared.publisher(for: key)
                .sink { _ in counts[key, default: 0] += 1 }
                .store(in: &cancellables)
        }

        AgentIcon.requestLoad(for: "antigravity-cli")
        // First flush completes the bundled asset miss; second flush completes the app-icon fallback load.
        flushIconQueue()
        flushIconQueue()

        XCTAssertEqual(counts["antigravity-cli"], 1)
        XCTAssertEqual(counts["antigravity"], 0)
    }

    @MainActor
    func testInvalidateInstalledAppsCacheTriggersInvalidationPublisherAndPreservesSyncBody() {
        AgentIcon.resetForTesting()
        defer { AgentIcon.resetForTesting() }

        let imageBox = LockedTestBox(makeTestImage())
        AgentIcon.assetLoader = { _ in nil }
        AgentIcon.appIconLoader = { clientID in
            clientID == "zcode" ? imageBox.withLock { $0 } : nil
        }

        var observedGenerations: [UInt64] = []
        let subscription = AgentIconStore.shared.invalidationPublisher.sink { generation in
            observedGenerations.append(generation)
        }
        defer { subscription.cancel() }

        let baseGen = AgentIconStore.shared.invalidationGeneration
        AgentIcon.invalidateInstalledAppsCache()
        AgentIcon.invalidateInstalledAppsCache()

        XCTAssertEqual(AgentIconStore.shared.invalidationGeneration, baseGen + 2)
        XCTAssertEqual(observedGenerations, [baseGen + 1, baseGen + 2])

        AgentIcon.prewarmSync(clientIDs: ["zcode"])
        XCTAssertNotNil(AgentIcon.cachedAppIcon(for: "zcode"))
        _ = AgentIconView(clientID: "zcode", size: 18).body
    }
}

final class KeyedIconNotificationBenchmarkTests: XCTestCase {
    private static let agentIDs = [
        "claude", "gemini", "opencode", "copilot", "qwen",
        "codex", "cursor", "warp", "zed", "kimi",
        "zcode", "codebuddy", "app-alpha", "app-beta", "app-gamma",
        "app-delta", "app-epsilon", "app-zeta", "app-eta", "app-theta"
    ]

    @MainActor
    private func flushIconQueue() {
        let flushed = expectation(description: "flush benchmark icon queue")
        AgentIcon.flushQueueForTesting {
            flushed.fulfill()
        }
        wait(for: [flushed], timeout: 5.0)
    }

    private func build200RowLedgerModel() throws -> SubscriptionHeatmapYear {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        calendar.firstWeekday = 2

        var subscriptions: [String: [AgentSubscription]] = [:]
        for (agentIndex, agentID) in Self.agentIDs.enumerated() {
            var rows: [AgentSubscription] = []
            for rowIndex in 0 ..< 8 {
                let month = (rowIndex % 12) + 1
                let day = ((agentIndex + rowIndex) % 28) + 1
                let dateKey = String(format: "2026-%02d-%02d", month, day)
                rows.append(AgentSubscription(amount: 20, currency: .usd, cycle: .monthly, startDate: dateKey))
            }
            for _ in 0 ..< 2 {
                rows.append(AgentSubscription(amount: 15, currency: .usd, cycle: .monthly))
            }
            subscriptions[agentID] = rows
        }
        return SubscriptionLedgerBuilder.buildYear(2026, from: subscriptions, calendar: calendar)
    }

    @MainActor
    private func runNotificationPass(
        rows: [SubscriptionLedgerEntry],
        targets: [String],
        keyed: Bool
    ) -> (notifications: Int, elapsed: Double) {
        AgentIcon.resetForTesting()
        let imageBox = LockedTestBox(NSImage(size: NSSize(width: 16, height: 16)))
        AgentIcon.assetLoader = { resolvedID in
            targets.contains(resolvedID)
                ? AgentIcon.TrimmedAsset(image: imageBox.withLock { $0 }, fit: 0.9, isFullBleed: false)
                : nil
        }
        AgentIcon.appIconLoader = { _ in nil }

        var notifications = 0
        var cancellables: Set<AnyCancellable> = []
        for entry in rows {
            if keyed {
                AgentIconStore.shared.publisher(for: entry.agentID)
                    .sink { _ in notifications += 1 }
                    .store(in: &cancellables)
            } else {
                AgentIconStore.shared.$revision.dropFirst()
                    .sink { _ in notifications += 1 }
                    .store(in: &cancellables)
            }
        }

        let start = CFAbsoluteTimeGetCurrent()
        for targetID in targets {
            AgentIcon.requestLoad(for: targetID)
        }
        flushIconQueue()
        let elapsed = CFAbsoluteTimeGetCurrent() - start
        cancellables.removeAll()
        return (notifications, elapsed)
    }

    @MainActor
    func testKeyedNotificationAndLazyLedgerBenchmarkFor200RowsAnd10UncachedIcons() throws {
        defer { AgentIcon.resetForTesting() }

        let model = try build200RowLedgerModel()
        let allRows = model.entries + model.undatedEntries
        XCTAssertEqual(model.entries.count, 160)
        XCTAssertEqual(model.undatedEntries.count, 40)
        XCTAssertEqual(allRows.count, 200)

        let uncachedTargets = Array(Self.agentIDs.prefix(10))
        let baseline = runNotificationPass(rows: allRows, targets: uncachedTargets, keyed: false)
        let postFix = runNotificationPass(rows: allRows, targets: uncachedTargets, keyed: true)

        XCTAssertEqual(baseline.notifications, 2000)
        XCTAssertEqual(postFix.notifications, 100)
        XCTAssertLessThan(postFix.notifications, baseline.notifications)
        XCTAssertGreaterThanOrEqual(baseline.elapsed, 0)
        XCTAssertGreaterThanOrEqual(postFix.elapsed, 0)
    }
}
