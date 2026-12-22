import AppKit
import CoreGraphics
import Foundation
import ImageIO
import SwiftUI
import XCTest
@testable import ZMeter
@testable import ZMeterCore

private final class SendableLockBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(_ value: Value) {
        self.value = value
    }

    func withLock<R>(_ body: (inout Value) -> R) -> R {
        lock.lock()
        defer { lock.unlock() }
        return body(&value)
    }
}

private func makeTestCGImage(width: Int = 64, height: Int = 32) throws -> CGImage {
    let colorSpace = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
    let context = try XCTUnwrap(CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: width * 4,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ))
    context.setFillColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1.0)
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    return try XCTUnwrap(context.makeImage())
}

final class AgentIconPrewarmAsyncTests: XCTestCase {
    @MainActor
    func testPrewarmAsyncPopulatesCachesOffMainThreadAndRespectsNegativeCaches() async {
        AgentIcon.resetForTesting()
        defer { AgentIcon.resetForTesting() }

        let assetCalls = SendableLockBox<[String]>([])
        let appCalls = SendableLockBox<[String]>([])
        let loaderOnMain = SendableLockBox(false)
        let claudeImage = NSImage(size: NSSize(width: 16, height: 16))
        let antigravityImage = NSImage(size: NSSize(width: 16, height: 16))
        let zcodeImage = NSImage(size: NSSize(width: 16, height: 16))
        let claudeBox = SendableLockBox(claudeImage)
        let antigravityBox = SendableLockBox(antigravityImage)
        let zcodeBox = SendableLockBox(zcodeImage)

        AgentIcon.assetLoader = { id in
            if Thread.isMainThread { loaderOnMain.withLock { $0 = true } }
            assetCalls.withLock { $0.append(id) }
            switch id {
            case "claude":
                return AgentIcon.TrimmedAsset(image: claudeBox.withLock { $0 }, fit: 0.9, isFullBleed: false)
            case "antigravity":
                return AgentIcon.TrimmedAsset(image: antigravityBox.withLock { $0 }, fit: 0.85, isFullBleed: false)
            default:
                return nil
            }
        }
        AgentIcon.appIconLoader = { id in
            if Thread.isMainThread { loaderOnMain.withLock { $0 = true } }
            appCalls.withLock { $0.append(id) }
            return id == "zcode" ? zcodeBox.withLock { $0 } : nil
        }

        let initialRevision = AgentIconStore.shared.revision
        await AgentIcon.prewarmAsync(clientIDs: ["claude", "antigravity-cli", "antigravity", "zcode", "gjc"])

        XCTAssertFalse(loaderOnMain.withLock { $0 })
        XCTAssertTrue(AgentIcon.cachedAsset("claude")?.image === claudeImage)
        XCTAssertTrue(AgentIcon.cachedAsset("antigravity")?.image === antigravityImage)
        XCTAssertTrue(AgentIcon.cachedAsset("antigravity-cli")?.image === antigravityImage)
        XCTAssertTrue(AgentIcon.cachedAppIcon(for: "zcode") === zcodeImage)
        XCTAssertTrue(AgentIcon.assetMissing.contains("gjc"))
        XCTAssertTrue(AgentIcon.appMissing.contains("gjc"))
        XCTAssertEqual(assetCalls.withLock { $0 }.filter { $0 == "antigravity" }.count, 1)
        XCTAssertEqual(Set(appCalls.withLock { $0 }), Set(["zcode", "gjc"]))
        XCTAssertEqual(AgentIconStore.shared.revision, initialRevision + 1)

        await AgentIcon.prewarmAsync(clientIDs: ["claude", "antigravity-cli", "zcode", "gjc"])
        XCTAssertEqual(assetCalls.withLock { $0 }.count, 3)
        XCTAssertEqual(appCalls.withLock { $0 }.count, 2)
    }

    @MainActor
    func testPrewarmAsyncRespectsAppGenerationInvalidationWithoutBlockingMainActor() async {
        AgentIcon.resetForTesting()
        defer { AgentIcon.resetForTesting() }

        let zcodeBox = SendableLockBox(NSImage(size: NSSize(width: 16, height: 16)))
        let invalidationCompleted = SendableLockBox(false)

        AgentIcon.assetLoader = { _ in nil }
        AgentIcon.appIconLoader = { _ in
            let done = DispatchSemaphore(value: 0)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    AgentIcon.invalidateInstalledAppsCache()
                }
                invalidationCompleted.withLock { $0 = true }
                done.signal()
            }
            _ = done.wait(timeout: .now() + 5)
            return zcodeBox.withLock { $0 }
        }

        await AgentIcon.prewarmAsync(clientIDs: ["zcode"])

        XCTAssertTrue(invalidationCompleted.withLock { $0 })
        XCTAssertNil(AgentIcon.cachedAppIcon(for: "zcode"))
        XCTAssertFalse(AgentIcon.appMissing.contains("zcode"))
    }

    @MainActor
    func testPrewarmAsyncRespectsAssetGenerationResetWithoutBlockingMainActor() async {
        AgentIcon.resetForTesting()
        defer { AgentIcon.resetForTesting() }

        let claudeBox = SendableLockBox(NSImage(size: NSSize(width: 16, height: 16)))
        let resetCompleted = SendableLockBox(false)

        AgentIcon.assetLoader = { _ in
            let done = DispatchSemaphore(value: 0)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    AgentIcon.resetForTesting()
                }
                resetCompleted.withLock { $0 = true }
                done.signal()
            }
            _ = done.wait(timeout: .now() + 5)
            return AgentIcon.TrimmedAsset(image: claudeBox.withLock { $0 }, fit: 0.9, isFullBleed: false)
        }

        await AgentIcon.prewarmAsync(clientIDs: ["claude"])

        XCTAssertTrue(resetCompleted.withLock { $0 })
        XCTAssertNil(AgentIcon.cachedAsset("claude"))
        XCTAssertFalse(AgentIcon.assetMissing.contains("claude"))
    }
}

final class AsyncPNGExportPipelineTests: XCTestCase {
    @MainActor
    func testEncodePNGDirectlyFromCGImageMatchesPixelDimensionsOffMainThread() async throws {
        let image = try makeTestCGImage(width: 64, height: 32)
        let encodedOffMain = SendableLockBox(false)

        let result: Result<Data, ReportExportError> = await Task.detached(priority: .userInitiated) {
            encodedOffMain.withLock { $0 = !Thread.isMainThread }
            return ExportPipeline.encodePNG(image)
        }.value

        let pngData = try result.get()
        XCTAssertTrue(encodedOffMain.withLock { $0 })
        XCTAssertEqual(Array(pngData.prefix(4)), [0x89, 0x50, 0x4E, 0x47])

        let source = try XCTUnwrap(CGImageSourceCreateWithData(pngData as CFData, nil))
        let decoded = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        XCTAssertEqual(decoded.width, 64)
        XCTAssertEqual(decoded.height, 32)
    }

    @MainActor
    func testSaveImageAsyncEncodesAndWritesOffMainThread() async throws {
        let image = try makeTestCGImage(width: 40, height: 20)
        let expectedURL = URL(filePath: "/tmp/zmeter-async-export-success.png")
        let encodeOffMain = SendableLockBox(false)
        let writeOffMain = SendableLockBox(false)
        let writtenBytes = SendableLockBox<Data?>(nil)
        var capturedError: Error?

        let savedURL = await ExportPipeline.saveImage(
            chooseURL: {
                XCTAssertTrue(Thread.isMainThread)
                return expectedURL
            },
            captureImage: {
                XCTAssertTrue(Thread.isMainThread)
                return .success(image)
            },
            encodeImage: { cgImage in
                encodeOffMain.withLock { $0 = !Thread.isMainThread }
                return ExportPipeline.encodePNG(cgImage)
            },
            writeData: { data, url in
                writeOffMain.withLock { $0 = !Thread.isMainThread }
                XCTAssertEqual(url, expectedURL)
                writtenBytes.withLock { $0 = data }
            },
            onError: { capturedError = $0 }
        )

        XCTAssertEqual(savedURL, expectedURL)
        XCTAssertNil(capturedError)
        XCTAssertTrue(encodeOffMain.withLock { $0 })
        XCTAssertTrue(writeOffMain.withLock { $0 })
        let bytes = try XCTUnwrap(writtenBytes.withLock { $0 })
        XCTAssertEqual(Array(bytes.prefix(4)), [0x89, 0x50, 0x4E, 0x47])
    }

    @MainActor
    func testSaveImageAsyncReportsRenderEncodingAndWriteErrorsOnMainActor() async throws {
        let image = try makeTestCGImage()
        let dummyURL = URL(filePath: "/tmp/zmeter-async-export-error.png")

        var renderError: Error?
        var renderErrorOnMain = false
        let renderResult = await ExportPipeline.saveImage(
            chooseURL: { dummyURL },
            captureImage: { .failure(.imageRenderFailed) },
            onError: { error in
                renderError = error
                renderErrorOnMain = Thread.isMainThread
            }
        )
        XCTAssertNil(renderResult)
        XCTAssertEqual(renderError as? ReportExportError, .imageRenderFailed)
        XCTAssertTrue(renderErrorOnMain)

        var encodeError: Error?
        var encodeErrorOnMain = false
        let encodeResult = await ExportPipeline.saveImage(
            chooseURL: { dummyURL },
            captureImage: { .success(image) },
            encodeImage: { _ in .failure(.pngEncodingFailed) },
            onError: { error in
                encodeError = error
                encodeErrorOnMain = Thread.isMainThread
            }
        )
        XCTAssertNil(encodeResult)
        XCTAssertEqual(encodeError as? ReportExportError, .pngEncodingFailed)
        XCTAssertTrue(encodeErrorOnMain)

        let diskError = NSError(domain: "ZMeterExportTest", code: 13)
        var writeError: Error?
        var writeErrorOnMain = false
        let writeResult = await ExportPipeline.saveImage(
            chooseURL: { dummyURL },
            captureImage: { .success(image) },
            writeData: { _, _ in throw diskError },
            onError: { error in
                writeError = error
                writeErrorOnMain = Thread.isMainThread
            }
        )
        XCTAssertNil(writeResult)
        XCTAssertEqual((writeError as NSError?)?.domain, diskError.domain)
        XCTAssertEqual((writeError as NSError?)?.code, diskError.code)
        XCTAssertTrue(writeErrorOnMain)
    }

    @MainActor
    func testSaveImageAsyncShortCircuitsWhenCancelled() async {
        var captureCalled = false
        var errorCalled = false

        let result = await ExportPipeline.saveImage(
            chooseURL: { nil },
            captureImage: {
                captureCalled = true
                return .failure(.imageRenderFailed)
            },
            onError: { _ in errorCalled = true }
        )

        XCTAssertNil(result)
        XCTAssertFalse(captureCalled)
        XCTAssertFalse(errorCalled)
    }

    @MainActor
    func testReportAndLedgerAsyncExportsProduceExpected2xPNGDimensions() async throws {
        AgentIcon.resetForTesting()
        defer { AgentIcon.resetForTesting() }
        AgentIcon.assetLoader = { _ in nil }
        AgentIcon.appIconLoader = { _ in nil }

        let fixedDate = Date(timeIntervalSince1970: 1_767_268_800)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "UTC"))

        let report = MonthReport(key: "2026-01")
        let reportURL = URL(filePath: "/tmp/zmeter-report-2026-01.png")
        let reportWriteOffMain = SendableLockBox(false)
        let reportDataBox = SendableLockBox<Data?>(nil)

        let savedReportURL = await ReportExporter.saveImage(
            report,
            chooseURL: { reportURL },
            writeData: { data, _ in
                reportWriteOffMain.withLock { $0 = !Thread.isMainThread }
                reportDataBox.withLock { $0 = data }
            },
            onError: { XCTFail("Unexpected export error: \($0)") }
        )
        XCTAssertEqual(savedReportURL, reportURL)
        XCTAssertTrue(reportWriteOffMain.withLock { $0 })
        let reportData = try XCTUnwrap(reportDataBox.withLock { $0 })
        XCTAssertEqual(Array(reportData.prefix(4)), [0x89, 0x50, 0x4E, 0x47])
        let reportSource = try XCTUnwrap(CGImageSourceCreateWithData(reportData as CFData, nil))
        let reportImage = try XCTUnwrap(CGImageSourceCreateImageAtIndex(reportSource, 0, nil))
        XCTAssertEqual(reportImage.width, 1280)

        let ledgerCGImage = try await SubscriptionLedgerExporter.captureCGImage(
            year: 2026,
            subscriptions: [:],
            calendar: calendar,
            generatedAt: fixedDate
        ).get()
        XCTAssertEqual(ledgerCGImage.width, 1360)
        let ledgerPNG = try ExportPipeline.encodePNG(ledgerCGImage).get()
        XCTAssertEqual(Array(ledgerPNG.prefix(4)), [0x89, 0x50, 0x4E, 0x47])
    }
}
