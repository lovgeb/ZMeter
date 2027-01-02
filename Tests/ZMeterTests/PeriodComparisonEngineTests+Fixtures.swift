import Foundation
import XCTest
@testable import ZMeterCore

extension PeriodComparisonEngineTests {
    func makeParityFixture() throws -> ([NormalizedDay], ProjectUsageSummary) {
        let workZMeter = try XCTUnwrap(ProjectPathSanitizer.sanitize("/Users/dev/work/ZMeter"))
        let personalZMeter = try XCTUnwrap(ProjectPathSanitizer.sanitize("/Users/dev/personal/ZMeter"))
        let apiProj = try XCTUnwrap(ProjectPathSanitizer.sanitize("/Users/dev/code/api"))
        let fallbackProj = try XCTUnwrap(ProjectPathSanitizer.sanitize("/Users/dev/code/fallback"))

        let days = [
            makeDay(date: "2026-12-17", messages: 100, rows: [
                makeRow(client: "claude", model: "claude-sonnet-4", tokens: 2000, cost: 10.0),
                makeRow(client: "codex", model: "gpt-5", tokens: 4000, cost: 20.0)
            ]),
            makeDay(date: "2026-12-18", messages: 80, rows: [
                makeRow(client: "claude", model: "claude-sonnet-4", tokens: 1000, cost: 12.0),
                makeRow(client: "cursor", model: "gpt-5", tokens: 2000, cost: 0.0)
            ])
        ]

        var projectUsage = ProjectUsageSummary()
        for branchIdx in 0 ..< 6 {
            projectUsage.record(
                identity: workZMeter,
                date: "2026-12-17",
                client: "claude",
                model: "anthropic/claude-sonnet-4-20250514",
                branch: "feat/branch-\(branchIdx)",
                usage: ProjectDayUsage(input: 500, explicitCostUSD: 3.5, explicitPricedTokens: 500)
            )
        }
        projectUsage.record(
            identity: personalZMeter, date: "2026-12-17", client: "codex", model: "openai/gpt-5",
            branch: "main", usage: ProjectDayUsage(input: 1000)
        )
        projectUsage.record(
            identity: apiProj, date: "2026-12-18", client: "codex", model: "gpt-5",
            branch: "release/v1", usage: ProjectDayUsage(input: 800)
        )
        projectUsage.record(
            identity: fallbackProj, date: "2026-12-18", client: "cursor", model: "gpt-5",
            branch: "hotfix/rate", usage: ProjectDayUsage(input: 600)
        )
        return (days, projectUsage)
    }

    func legacyDayKeys(
        _ range: ComparisonDateRange,
        calendar: Calendar,
        parsers: ReaderDateParsers
    ) -> [String] {
        let parsedStart = parsers.parseISO8601OrDay(range.startKey)
        let parsedEnd = parsers.parseISO8601OrDay(range.endKey)
        guard let startDate = parsedStart, let endDate = parsedEnd else {
            return range.startKey == range.endKey ? [range.startKey] : [range.startKey, range.endKey]
        }
        let startDay = calendar.startOfDay(for: startDate)
        let endDay = calendar.startOfDay(for: endDate)
        let rawDays = calendar.dateComponents([.day], from: startDay, to: endDay).day ?? 0
        let count = max(1, min(rawDays + 1, 3660))
        var keys: [String] = []
        keys.reserveCapacity(count)
        for offset in 0 ..< count {
            if let date = calendar.date(byAdding: .day, value: offset, to: startDay) {
                keys.append(parsers.dayKey(for: date))
            }
        }
        return keys.isEmpty ? [range.startKey] : keys
    }
}
