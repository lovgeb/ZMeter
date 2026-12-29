import CoreGraphics
import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore

private func makeExportStateTestCGImage(width: Int = 24, height: Int = 16) throws -> CGImage {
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

final class ExportMenuAndToastTests: XCTestCase {
    @MainActor
    func testSaveImageAsyncTracksExportStateAfterChooseURLOnly() async throws {
        let image = try makeExportStateTestCGImage()
        let targetURL = URL(filePath: "/tmp/zmeter-export-state-test.png")

        var cancelledStates: [Bool] = []
        let cancelledResult = await ExportPipeline.saveImage(
            chooseURL: { nil },
            captureImage: { .success(image) },
            onError: { XCTFail("Unexpected error: \($0)") },
            onExportStateChange: { cancelledStates.append($0) }
        )
        XCTAssertNil(cancelledResult)
        XCTAssertEqual(cancelledStates, [])

        var successStates: [Bool] = []
        var stateDuringCapture: Bool?
        let savedURL = await ExportPipeline.saveImage(
            chooseURL: { targetURL },
            captureImage: {
                stateDuringCapture = successStates.last
                return .success(image)
            },
            writeData: { _, _ in },
            onError: { XCTFail("Unexpected error: \($0)") },
            onExportStateChange: { successStates.append($0) }
        )
        XCTAssertEqual(savedURL, targetURL)
        XCTAssertEqual(stateDuringCapture, true)
        XCTAssertEqual(successStates, [true, false])

        var failureStates: [Bool] = []
        var capturedError: Error?
        let failedResult = await ExportPipeline.saveImage(
            chooseURL: { targetURL },
            captureImage: { .failure(.imageRenderFailed) },
            onError: { capturedError = $0 },
            onExportStateChange: { failureStates.append($0) }
        )
        XCTAssertNil(failedResult)
        XCTAssertEqual(capturedError as? ReportExportError, .imageRenderFailed)
        XCTAssertEqual(failureStates, [true, false])
    }

    @MainActor
    func testSaveCSVAndSaveYearCSVReturnNilImmediatelyForEmptyInput() {
        @MainActor
        final class RecordingSuspender: ModalPanelSuspending {
            var modalCount = 0
            func beginModalPanelSession() { modalCount += 1 }
            func endModalPanelSession() {}
            func activateForModalPanel() {}
        }

        let suspender = RecordingSuspender()
        ModalPanelCoordinator.suspender = suspender
        defer { ModalPanelCoordinator.suspender = nil }

        XCTAssertNil(ReportExporter.saveCSV([]))
        XCTAssertNil(ReportExporter.saveYearCSV([]))
        XCTAssertEqual(suspender.modalCount, 0)
    }

    @MainActor
    func testExportMenuAvailabilityShowsOnlySubscriptionLedgerWhenHistoryEmpty() {
        let subsOnly = BottomDockBarView.exportMenuAvailability(
            monthsCount: 0,
            yearsCount: 0,
            hasSubscriptions: true,
            isExporting: false
        )
        XCTAssertFalse(subsOnly.showMonthlyImage)
        XCTAssertFalse(subsOnly.showYearlyImage)
        XCTAssertFalse(subsOnly.showCSVDetail)
        XCTAssertFalse(subsOnly.showMonthlyCSV)
        XCTAssertFalse(subsOnly.showYearlyCSV)
        XCTAssertFalse(subsOnly.showJSONData)
        XCTAssertFalse(subsOnly.showMonthlyJSON)
        XCTAssertFalse(subsOnly.showYearlyJSON)
        XCTAssertTrue(subsOnly.showCopyImage)
        XCTAssertTrue(subsOnly.showSubscriptionLedger)
        XCTAssertFalse(subsOnly.isDisabled)
    }

    @MainActor
    func testExportMenuAvailabilityGatesMonthsYearsAndBusyState() {
        let monthsOnly = BottomDockBarView.exportMenuAvailability(
            monthsCount: 2,
            yearsCount: 0,
            hasSubscriptions: false,
            isExporting: false
        )
        XCTAssertTrue(monthsOnly.showMonthlyImage)
        XCTAssertFalse(monthsOnly.showYearlyImage)
        XCTAssertTrue(monthsOnly.showCSVDetail)
        XCTAssertTrue(monthsOnly.showMonthlyCSV)
        XCTAssertFalse(monthsOnly.showYearlyCSV)
        XCTAssertTrue(monthsOnly.showJSONData)
        XCTAssertTrue(monthsOnly.showMonthlyJSON)
        XCTAssertFalse(monthsOnly.showYearlyJSON)
        XCTAssertFalse(monthsOnly.showSubscriptionLedger)
        XCTAssertFalse(monthsOnly.isDisabled)

        let yearsOnly = BottomDockBarView.exportMenuAvailability(
            monthsCount: 0,
            yearsCount: 1,
            hasSubscriptions: false,
            isExporting: false
        )
        XCTAssertFalse(yearsOnly.showMonthlyImage)
        XCTAssertTrue(yearsOnly.showYearlyImage)
        XCTAssertTrue(yearsOnly.showCSVDetail)
        XCTAssertFalse(yearsOnly.showMonthlyCSV)
        XCTAssertTrue(yearsOnly.showYearlyCSV)
        XCTAssertFalse(yearsOnly.isDisabled)

        let emptyAll = BottomDockBarView.exportMenuAvailability(
            monthsCount: 0,
            yearsCount: 0,
            hasSubscriptions: false,
            isExporting: false
        )
        XCTAssertFalse(emptyAll.showCopyImage)
        XCTAssertTrue(emptyAll.isDisabled)

        let exporting = BottomDockBarView.exportMenuAvailability(
            monthsCount: 3,
            yearsCount: 1,
            hasSubscriptions: true,
            isExporting: true
        )
        XCTAssertTrue(exporting.isDisabled)
    }
}
