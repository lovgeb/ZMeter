import XCTest
@testable import ZMeter

final class SubscriptionViewHelpersTests: XCTestCase {
    private func utcCalendar() throws -> Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        return cal
    }

    @MainActor
    private func makeComposer(
        calendar: Calendar,
        initialAgentID: String = "claude",
        initialAmount: String = "",
        initialDateKey: String? = nil
    ) -> SubscriptionEntryComposerView {
        let refDate = calendar.date(from: DateComponents(year: 2026, month: 6, day: 15, hour: 12)) ?? Date()
        return SubscriptionEntryComposerView(
            mode: .quickAdd,
            calendar: calendar,
            referenceDate: refDate,
            initialAgentID: initialAgentID,
            initialAmount: initialAmount,
            initialDateKey: initialDateKey,
            onCancel: {},
            onSaved: { _ in }
        )
    }

    @MainActor
    func testCurrentComposerValidationMatchesStaticValidateComposerForValidDatedDraft() throws {
        let cal = try utcCalendar()
        let composer = makeComposer(
            calendar: cal,
            initialAgentID: "  Claude ",
            initialAmount: "1,200.50",
            initialDateKey: "2026-12-15"
        )

        let actual = composer.currentComposerValidation()
        let expected = SubscriptionSectionView.validateComposer(
            draftAgentID: "  Claude ",
            showCustomAgentField: false,
            customAgentInput: "",
            draftAmount: "1,200.50",
            draftDateText: "2026-12-15",
            calendar: cal
        )

        XCTAssertEqual(actual, expected)
        XCTAssertEqual(actual.resolvedAgentID, "claude")
        XCTAssertEqual(actual.parsedAmount, 1200.5)
        XCTAssertEqual(actual.parsedDate, "2026-12-15")
        XCTAssertTrue(actual.canSave)
        XCTAssertNil(actual.primaryIssue)
    }

    @MainActor
    func testCurrentComposerValidationAllowsEvergreenUndatedDraft() throws {
        let cal = try utcCalendar()
        let composer = makeComposer(
            calendar: cal,
            initialAgentID: "codex",
            initialAmount: "20",
            initialDateKey: nil
        )

        let actual = composer.currentComposerValidation()
        XCTAssertEqual(actual.resolvedAgentID, "codex")
        XCTAssertEqual(actual.parsedAmount, 20)
        XCTAssertNil(actual.parsedDate)
        XCTAssertFalse(actual.isDateInvalid)
        XCTAssertFalse(actual.isAmountInvalid)
        XCTAssertTrue(actual.canSave)
        XCTAssertNil(actual.primaryIssue)
    }

    @MainActor
    func testCurrentComposerValidationFlagsInvalidAmountAndDatePriority() throws {
        let cal = try utcCalendar()

        let emptyAmount = makeComposer(
            calendar: cal,
            initialAgentID: "claude",
            initialAmount: "",
            initialDateKey: "2026-06-15"
        ).currentComposerValidation()
        XCTAssertFalse(emptyAmount.canSave)
        XCTAssertFalse(emptyAmount.isAmountInvalid)
        XCTAssertNil(emptyAmount.primaryIssue)

        let invalidAmount = makeComposer(
            calendar: cal,
            initialAgentID: "claude",
            initialAmount: "0",
            initialDateKey: "2026-06-15"
        ).currentComposerValidation()
        XCTAssertFalse(invalidAmount.canSave)
        XCTAssertTrue(invalidAmount.isAmountInvalid)
        XCTAssertEqual(invalidAmount.primaryIssue, .invalidAmount)

        let invalidBoth = makeComposer(
            calendar: cal,
            initialAgentID: "claude",
            initialAmount: "1,23,456",
            initialDateKey: "2026-02-30"
        ).currentComposerValidation()
        XCTAssertFalse(invalidBoth.canSave)
        XCTAssertTrue(invalidBoth.isDateInvalid)
        XCTAssertTrue(invalidBoth.isAmountInvalid)
        XCTAssertEqual(invalidBoth.primaryIssue, .invalidDate)
    }
}
