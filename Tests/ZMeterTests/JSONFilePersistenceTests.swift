import Foundation
import XCTest
import ZMeterCore
import ZMeterShared

final class JSONFilePersistenceTests: XCTestCase {
    private struct SamplePayload: Codable, Equatable, Sendable {
        let zebra: String
        let alpha: Int
        let recordedAt: Date
    }

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(component: "JSONFilePersistenceTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: dir)
        }
        return dir
    }

    func testISO8601CodecSortsKeysAndRoundTripsDates() throws {
        let timestamp = Date(timeIntervalSince1970: 1_742_000_000)
        let payload = SamplePayload(zebra: "last", alpha: 42, recordedAt: timestamp)

        let data = try JSONFilePersistence.makeISO8601Encoder().encode(payload)
        let jsonString = try XCTUnwrap(String(bytes: data, encoding: .utf8))
        XCTAssertEqual(
            jsonString,
            #"{"alpha":42,"recordedAt":"2025-03-15T00:53:20Z","zebra":"last"}"#
        )

        let decoded = try JSONFilePersistence.makeISO8601Decoder().decode(SamplePayload.self, from: data)
        XCTAssertEqual(decoded, payload)

        let quotaData = try QuotaHistoryStore.makeEncoder().encode(payload)
        let cacheData = try SnapshotCache.makeEncoder().encode(payload)
        let widgetData = try WidgetSnapshotStore.makeEncoder().encode(payload)
        XCTAssertEqual(quotaData, data)
        XCTAssertEqual(cacheData, data)
        XCTAssertEqual(widgetData, data)
    }

    func testWriteAtomicallyCreatesParentDirectoriesAndOverwrites() throws {
        let rootDir = try makeTempDir()
        let fileURL = rootDir
            .appending(component: "nested", directoryHint: .isDirectory)
            .appending(component: "store", directoryHint: .isDirectory)
            .appending(component: "payload.json", directoryHint: .notDirectory)

        let first = SamplePayload(
            zebra: "v1",
            alpha: 1,
            recordedAt: Date(timeIntervalSince1970: 1_742_000_000)
        )
        try JSONFilePersistence.writeAtomically(first, to: fileURL)

        let firstBytes = try Data(contentsOf: fileURL)
        let decodedFirst = try JSONFilePersistence.makeISO8601Decoder().decode(
            SamplePayload.self,
            from: firstBytes
        )
        XCTAssertEqual(decodedFirst, first)

        let second = SamplePayload(
            zebra: "v2",
            alpha: 2,
            recordedAt: Date(timeIntervalSince1970: 1_742_003_600)
        )
        try JSONFilePersistence.writeAtomically(second, to: fileURL)

        let secondBytes = try Data(contentsOf: fileURL)
        let decodedSecond = try JSONFilePersistence.makeISO8601Decoder().decode(
            SamplePayload.self,
            from: secondBytes
        )
        XCTAssertEqual(decodedSecond, second)
    }

    func testWriteAsyncPersistsPayloadOnCallerQueue() throws {
        let rootDir = try makeTempDir()
        let fileURL = rootDir
            .appending(component: "async", directoryHint: .isDirectory)
            .appending(component: "payload.json", directoryHint: .notDirectory)
        let queue = DispatchQueue(label: "zmeter.tests.json-persistence.success", qos: .utility)
        let payload = SamplePayload(
            zebra: "async",
            alpha: 7,
            recordedAt: Date(timeIntervalSince1970: 1_742_007_200)
        )

        JSONFilePersistence.writeAsync(
            payload,
            to: fileURL,
            on: queue,
            failureMessagePrefix: "Test async write failed",
            logCategory: "test-json"
        )
        queue.sync {}

        let bytes = try Data(contentsOf: fileURL)
        let decoded = try JSONFilePersistence.makeISO8601Decoder().decode(SamplePayload.self, from: bytes)
        XCTAssertEqual(decoded, payload)
    }

    func testWriteAsyncHandlesUnwritableTargetWithoutCrashing() throws {
        let rootDir = try makeTempDir()
        let blockingFile = rootDir.appending(component: "not-a-directory", directoryHint: .notDirectory)
        try Data("blocker".utf8).write(to: blockingFile)

        let invalidURL = blockingFile.appending(component: "payload.json", directoryHint: .notDirectory)
        let queue = DispatchQueue(label: "zmeter.tests.json-persistence.failure", qos: .utility)
        let payload = SamplePayload(
            zebra: "fail",
            alpha: 9,
            recordedAt: Date(timeIntervalSince1970: 1_742_010_800)
        )

        JSONFilePersistence.writeAsync(
            payload,
            to: invalidURL,
            on: queue,
            failureMessagePrefix: "Test async write failed",
            logCategory: "test-json"
        )
        queue.sync {}

        XCTAssertFalse(FileManager.default.fileExists(atPath: invalidURL.path(percentEncoded: false)))
    }
}
