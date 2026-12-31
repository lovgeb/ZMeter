import Foundation
import XCTest
@testable import ZMeterCore

extension LocalRuntimeCollectorTests {
    func testOMLXStatusRejectsOverflowingMemoryAndSaturatesTotalMemoryBytes() {
        let overflowingJSON = #"{"models":[{"id":"test-model","memory_mb":1e20,"vram_mb":1e305}]}"#
        let overflowing = LocalRuntimeCollector.parseOMLXStatus(from: Data(overflowingJSON.utf8))
        XCTAssertEqual(overflowing.loaded.count, 1)
        XCTAssertEqual(overflowing.loaded.first?.name, "test-model")
        XCTAssertNil(overflowing.loaded.first?.memoryBytes)
        XCTAssertNil(overflowing.loaded.first?.vramBytes)

        let boundaryJSON = """
        {"models":[
          {"id":"exact-upper","memory_mb":8796093022208.0,"vram_mb":8796093022208.0},
          {"id":"non-positive","memory_mb":0,"vram_mb":-42},
          {"id":"normal","memory_mb":18432,"vram_mb":4096}
        ]}
        """
        let boundary = LocalRuntimeCollector.parseOMLXStatus(from: Data(boundaryJSON.utf8))
        XCTAssertEqual(boundary.loaded.count, 3)
        XCTAssertNil(boundary.loaded[0].memoryBytes)
        XCTAssertNil(boundary.loaded[0].vramBytes)
        XCTAssertNil(boundary.loaded[1].memoryBytes)
        XCTAssertNil(boundary.loaded[1].vramBytes)
        XCTAssertEqual(boundary.loaded[2].memoryBytes, 19_327_352_832)
        XCTAssertEqual(boundary.loaded[2].vramBytes, 4_294_967_296)

        let saturatingJSON = """
        {"models":[
          {"id":"a","memory_bytes":9223372036854775807},
          {"id":"b","memory_bytes":9223372036854775807}
        ]}
        """
        let saturating = LocalRuntimeCollector.parseOMLXStatus(from: Data(saturatingJSON.utf8))
        XCTAssertEqual(saturating.loaded.count, 2)
        let snapshot = LocalRuntimeSnapshot(
            kind: .omlx,
            port: 8000,
            isRunning: true,
            loadedModels: saturating.loaded,
            availableModelCount: saturating.availableCount,
            dailyTokens: 0,
            lastPolledAt: Date(timeIntervalSince1970: 1_760_000_000)
        )
        XCTAssertEqual(snapshot.totalMemoryBytes, Int64.max)
    }
}
