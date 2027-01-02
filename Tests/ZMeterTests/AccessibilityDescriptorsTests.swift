import Foundation
import XCTest
@testable import ZMeter
import ZMeterCore

final class AccessibilityDescriptorsTests: XCTestCase {
    func testQuotaHeaderDescriptorPreservesProviderNameInBothLanguages() {
        let enCollapsed = AccessibilityDescriptors.quotaHeader(
            provider: "Claude Code",
            isExpanded: false,
            chinese: false
        )
        XCTAssertEqual(enCollapsed.label, "Claude Code")
        XCTAssertEqual(enCollapsed.value, "Collapsed")
        XCTAssertEqual(enCollapsed.hint, "Show burndown chart")

        let enExpanded = AccessibilityDescriptors.quotaHeader(
            provider: "Claude Code",
            isExpanded: true,
            chinese: false
        )
        XCTAssertEqual(enExpanded.label, "Claude Code")
        XCTAssertEqual(enExpanded.value, "Expanded")
        XCTAssertEqual(enExpanded.hint, "Hide burndown chart")

        let zhCollapsed = AccessibilityDescriptors.quotaHeader(
            provider: "Codex",
            isExpanded: false,
            chinese: true
        )
        XCTAssertEqual(zhCollapsed.label, "Codex")
        XCTAssertEqual(zhCollapsed.value, "已收起")
        XCTAssertEqual(zhCollapsed.hint, "展开消耗趋势图")

        let zhExpanded = AccessibilityDescriptors.quotaHeader(
            provider: "Codex",
            isExpanded: true,
            chinese: true
        )
        XCTAssertEqual(zhExpanded.label, "Codex")
        XCTAssertEqual(zhExpanded.value, "已展开")
        XCTAssertEqual(zhExpanded.hint, "收起消耗趋势图")
    }

    func testSortableHeaderDescriptorCoversAllDirectionsInBothLanguages() {
        XCTAssertEqual(AccessibilitySortDirection(isActive: false, ascending: true), .unsorted)
        XCTAssertEqual(AccessibilitySortDirection(isActive: true, ascending: true), .ascending)
        XCTAssertEqual(AccessibilitySortDirection(isActive: true, ascending: false), .descending)

        let enAsc = AccessibilityDescriptors.sortableHeader(
            columnName: "COST",
            direction: .ascending,
            chinese: false
        )
        XCTAssertEqual(enAsc.label, "COST")
        XCTAssertEqual(enAsc.value, "Sorted ascending")
        XCTAssertEqual(enAsc.hint, "Select to sort descending")

        let enDesc = AccessibilityDescriptors.sortableHeader(
            columnName: "COST",
            direction: .descending,
            chinese: false
        )
        XCTAssertEqual(enDesc.value, "Sorted descending")
        XCTAssertEqual(enDesc.hint, "Select to sort ascending")

        let enUnsorted = AccessibilityDescriptors.sortableHeader(
            columnName: "TOKENS",
            direction: .unsorted,
            chinese: false
        )
        XCTAssertEqual(enUnsorted.value, "Not sorted")
        XCTAssertEqual(enUnsorted.hint, "Select to sort descending")

        let zhAsc = AccessibilityDescriptors.sortableHeader(
            columnName: "费用",
            direction: .ascending,
            chinese: true
        )
        XCTAssertEqual(zhAsc.label, "费用")
        XCTAssertEqual(zhAsc.value, "升序排列")
        XCTAssertEqual(zhAsc.hint, "选择以按降序排列")

        let zhDesc = AccessibilityDescriptors.sortableHeader(
            columnName: "费用",
            direction: .descending,
            chinese: true
        )
        XCTAssertEqual(zhDesc.value, "降序排列")
        XCTAssertEqual(zhDesc.hint, "选择以按升序排列")

        let zhUnsorted = AccessibilityDescriptors.sortableHeader(
            columnName: "费用",
            direction: .unsorted,
            chinese: true
        )
        XCTAssertEqual(zhUnsorted.value, "未排序")
        XCTAssertEqual(zhUnsorted.hint, "选择以按降序排列")
    }

    func testProjectShareBarAndRowsDescriptorsInBothLanguages() {
        let emptyEN = AccessibilityDescriptors.projectShareBar(
            attributedCount: 0,
            primaryProjects: [],
            chinese: false
        )
        XCTAssertEqual(emptyEN.label, "Project share breakdown")
        XCTAssertEqual(emptyEN.value, "No attributed projects")

        let emptyZH = AccessibilityDescriptors.projectShareBar(
            attributedCount: 0,
            primaryProjects: [],
            chinese: true
        )
        XCTAssertEqual(emptyZH.label, "项目占比分布")
        XCTAssertEqual(emptyZH.value, "暂无归属项目")

        let barEN = AccessibilityDescriptors.projectShareBar(
            attributedCount: 3,
            primaryProjects: [("ZMeter", 0.62), ("Docs", 0.25)],
            otherShare: 0.08,
            unattributedShare: 0.05,
            chinese: false
        )
        XCTAssertTrue(barEN.value.contains("3 projects"))
        XCTAssertTrue(barEN.value.contains("ZMeter 62%"))
        XCTAssertTrue(barEN.value.contains("Other 8%"))
        XCTAssertTrue(barEN.value.contains("Unattributed 5%"))

        let barZH = AccessibilityDescriptors.projectShareBar(
            attributedCount: 3,
            primaryProjects: [("ZMeter", 0.62)],
            otherShare: 0.08,
            unattributedShare: 0.05,
            chinese: true
        )
        XCTAssertTrue(barZH.value.contains("ZMeter 62%"))
        XCTAssertTrue(barZH.value.contains("其他 8%"))
        XCTAssertTrue(barZH.value.contains("未归属 5%"))
    }

    func testProjectRowDescriptorsInBothLanguages() {
        let expandableEN = AccessibilityDescriptors.projectRow(
            title: "ZMeter",
            metrics: "12.4K · $1.20 · 62%",
            isExpandable: true,
            isExpanded: false,
            chinese: false
        )
        XCTAssertEqual(expandableEN.label, "ZMeter")
        XCTAssertEqual(expandableEN.value, "12.4K · $1.20 · 62%, Collapsed")
        XCTAssertEqual(expandableEN.hint, "Show details")

        let staticZH = AccessibilityDescriptors.projectRow(
            title: "ZMeter",
            metrics: "12.4K · 62%",
            isExpandable: false,
            isExpanded: false,
            chinese: true
        )
        XCTAssertEqual(staticZH.label, "ZMeter")
        XCTAssertEqual(staticZH.value, "12.4K · 62%")
        XCTAssertTrue(staticZH.hint.isEmpty)

        let otherEN = AccessibilityDescriptors.otherProjectsRow(
            count: 4,
            metrics: "3.1K · 12%",
            isExpanded: false,
            chinese: false
        )
        XCTAssertEqual(otherEN.label, "Other (4)")
        XCTAssertEqual(otherEN.value, "3.1K · 12%, Collapsed")
        XCTAssertEqual(otherEN.hint, "Expand other projects")

        let otherZH = AccessibilityDescriptors.otherProjectsRow(
            count: 4,
            metrics: "3.1K · 12%",
            isExpanded: true,
            chinese: true
        )
        XCTAssertEqual(otherZH.label, "其他 (4)")
        XCTAssertEqual(otherZH.value, "3.1K · 12%, 已展开")
        XCTAssertEqual(otherZH.hint, "收起其他项目")
    }

    func testSessionRowAndInspectorDescriptorsInBothLanguages() {
        let selectedEN = AccessibilityDescriptors.sessionRow(
            AccessibilityDescriptors.SessionRowInput(
                timeText: "14:20",
                agentName: "Claude Code",
                modelName: "claude-sonnet-4",
                tokensText: "45.2K",
                cacheText: "82%",
                turnCount: 6,
                costText: "$0.42",
                isSelected: true
            ),
            chinese: false
        )
        XCTAssertEqual(selectedEN.label, "Claude Code, claude-sonnet-4, 14:20")
        XCTAssertEqual(selectedEN.value, "45.2K, Cache 82%, 6 turns, $0.42, Selected")
        XCTAssertTrue(selectedEN.hint.isEmpty)

        let unselectedZH = AccessibilityDescriptors.sessionRow(
            AccessibilityDescriptors.SessionRowInput(
                timeText: "14:20",
                agentName: "Codex",
                modelName: nil,
                tokensText: "12.0K",
                cacheText: "—",
                turnCount: 1,
                costText: "$0.10",
                isSelected: false
            ),
            chinese: true
        )
        XCTAssertEqual(unselectedZH.label, "Codex, 14:20")
        XCTAssertEqual(unselectedZH.value, "12.0K, 缓存 —, 1轮, $0.10")
        XCTAssertEqual(unselectedZH.hint, "选择以查看会话")
    }

    func testInspectorAndDistributionDescriptorsInBothLanguages() {
        let metric = AccessibilityDescriptors.inspectorMetricCard(title: "Total Cost", value: "$1.25")
        XCTAssertEqual(metric, AccessibilityDescriptor(label: "Total Cost", value: "$1.25"))

        let savingsEN = AccessibilityDescriptors.cacheSavingsStrip(
            cachePercent: 78,
            savedAmount: "$0.84",
            chinese: false
        )
        XCTAssertEqual(savingsEN.label, "Cache")
        XCTAssertEqual(savingsEN.value, "78% cached, saved $0.84")

        let savingsZHNoAmount = AccessibilityDescriptors.cacheSavingsStrip(
            cachePercent: 25,
            savedAmount: nil,
            chinese: true
        )
        XCTAssertEqual(savingsZHNoAmount.label, "缓存")
        XCTAssertEqual(savingsZHNoAmount.value, "25% 已缓存")

        let distEN = AccessibilityDescriptors.tokenDistribution(
            totalTokensText: "100K",
            inputPercent: 20,
            outputPercent: 10,
            cachePercent: 70,
            chinese: false
        )
        XCTAssertEqual(distEN.label, "Token Distribution")
        XCTAssertEqual(distEN.value, "100K total, Input 20%, Output 10%, Cache 70%")

        let distZH = AccessibilityDescriptors.tokenDistribution(
            totalTokensText: "100K",
            inputPercent: 20,
            outputPercent: 10,
            cachePercent: 70,
            chinese: true
        )
        XCTAssertEqual(distZH.label, "Token 分布")
        XCTAssertEqual(distZH.value, "100K 总计, 输入 20%, 输出 10%, 缓存 70%")
    }

    func testBannerAndSettingsControlLabelsInBothLanguages() {
        XCTAssertEqual(AccessibilityDescriptors.dismissBannerLabel(subject: "OpenAI", chinese: false), "Dismiss OpenAI")
        XCTAssertEqual(AccessibilityDescriptors.dismissBannerLabel(subject: "OpenAI", chinese: true), "关闭 OpenAI")
        XCTAssertEqual(AccessibilityDescriptors.dismissBannerLabel(subject: nil, chinese: false), "Dismiss")
        XCTAssertEqual(AccessibilityDescriptors.dismissBannerLabel(subject: "", chinese: true), "关闭")

        XCTAssertEqual(AccessibilityDescriptors.clearCapLabel(for: "Daily cap", chinese: false), "Clear Daily cap")
        XCTAssertEqual(AccessibilityDescriptors.clearCapLabel(for: "每日上限", chinese: true), "清除 每日上限")

        XCTAssertEqual(AccessibilityDescriptors.portFieldLabel(for: "Ollama", chinese: false), "Ollama port")
        XCTAssertEqual(AccessibilityDescriptors.portFieldLabel(for: "Ollama", chinese: true), "Ollama 端口")

        XCTAssertEqual(
            AccessibilityDescriptors.agentCapFieldLabel(for: "Claude Code", chinese: false),
            "Claude Code monthly cap"
        )
        XCTAssertEqual(
            AccessibilityDescriptors.agentCapFieldLabel(for: "Claude Code", chinese: true),
            "Claude Code 月上限"
        )
    }
}

extension AccessibilityDescriptorsTests {
    func testComparePairedDayDescriptorInBothLanguages() {
        let selectedEN = AccessibilityDescriptors.comparePairedDay(
            AccessibilityDescriptors.ComparePairedDayInput(
                dayIndex: 4,
                rangeADateText: "May 4",
                rangeAValueText: "$6.10",
                rangeBDateText: "May 11",
                rangeBValueText: "$9.40",
                isSelected: true
            ),
            chinese: false
        )
        XCTAssertEqual(selectedEN.label, "Day 4")
        XCTAssertEqual(selectedEN.value, "Range A May 4 $6.10, Range B May 11 $9.40, Selected")
        XCTAssertEqual(selectedEN.hint, "Select to clear day selection")

        let missingSlotZH = AccessibilityDescriptors.comparePairedDay(
            AccessibilityDescriptors.ComparePairedDayInput(
                dayIndex: 8,
                rangeADateText: nil,
                rangeAValueText: nil,
                rangeBDateText: "5月15日",
                rangeBValueText: "$4.20",
                isSelected: false
            ),
            chinese: true
        )
        XCTAssertEqual(missingSlotZH.label, "第 8 天")
        XCTAssertEqual(missingSlotZH.value, "范围 A 无对应日期, 范围 B 5月15日 $4.20")
        XCTAssertEqual(missingSlotZH.hint, "选择以查看当日明细")
    }

    func testCompareSummaryCellDescriptorInBothLanguages() {
        let summaryEN = AccessibilityDescriptors.compareSummaryCell(
            title: "Total Cost",
            primaryValue: "$48.20",
            baselineValue: "$39.40",
            deltaPercentText: "+22.3%",
            chinese: false
        )
        XCTAssertEqual(summaryEN.label, "Total Cost")
        XCTAssertEqual(summaryEN.value, "$48.20, vs $39.40, +22.3%")
        XCTAssertTrue(summaryEN.hint.isEmpty)

        let summaryZHNoDelta = AccessibilityDescriptors.compareSummaryCell(
            title: "每百条消息",
            primaryValue: "无",
            baselineValue: "无",
            deltaPercentText: "—",
            chinese: true
        )
        XCTAssertEqual(summaryZHNoDelta.label, "每百条消息")
        XCTAssertEqual(summaryZHNoDelta.value, "无, 对比 无")
    }

    func testCompareMoverAndRangePickerDescriptorsInBothLanguages() {
        let moverEN = AccessibilityDescriptors.compareMoverRow(
            name: "claude-sonnet-4",
            valueAText: "$18.40",
            valueBText: "$24.90",
            deltaText: "+$6.50",
            chinese: false
        )
        XCTAssertEqual(moverEN.label, "claude-sonnet-4")
        XCTAssertEqual(moverEN.value, "Range A $18.40, Range B $24.90, Delta +$6.50")
        XCTAssertEqual(moverEN.hint, "Select to inspect sessions")

        let moverZH = AccessibilityDescriptors.compareMoverRow(
            name: "ZMeter",
            valueAText: "$16.20",
            valueBText: "$22.40",
            deltaText: "+$6.20",
            chinese: true
        )
        XCTAssertEqual(moverZH.label, "ZMeter")
        XCTAssertEqual(moverZH.value, "范围 A $16.20, 范围 B $22.40, 差值 +$6.20")
        XCTAssertEqual(moverZH.hint, "选择以查看对应会话")

        let pickerEN = AccessibilityDescriptors.compareRangePicker(
            rangeLabel: "Range A",
            formattedRange: "May 1 – May 7",
            chinese: false
        )
        XCTAssertEqual(pickerEN.label, "Range A")
        XCTAssertEqual(pickerEN.value, "May 1 – May 7")
        XCTAssertEqual(pickerEN.hint, "Select to choose date range")

        let pickerZH = AccessibilityDescriptors.compareRangePicker(
            rangeLabel: "范围 B",
            formattedRange: "5月8日 – 5月14日",
            chinese: true
        )
        XCTAssertEqual(pickerZH.label, "范围 B")
        XCTAssertEqual(pickerZH.value, "5月8日 – 5月14日")
        XCTAssertEqual(pickerZH.hint, "选择以调整日期范围")
    }
}
