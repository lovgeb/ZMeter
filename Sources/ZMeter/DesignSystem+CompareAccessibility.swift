import Foundation
import ZMeterCore

extension AccessibilityDescriptors {
    struct ComparePairedDayInput {
        let dayIndex: Int
        let rangeADateText: String?
        let rangeAValueText: String?
        let rangeBDateText: String?
        let rangeBValueText: String?
        let isSelected: Bool
    }

    static func comparePairedDay(
        _ input: ComparePairedDayInput,
        chinese: Bool = prefersChinese
    ) -> AccessibilityDescriptor {
        let label = String(format: L("Day %d", chinese: chinese), input.dayIndex)
        let rangeAText: String = if let date = input.rangeADateText, let val = input.rangeAValueText {
            "\(L("Range A", chinese: chinese)) \(date) \(val)"
        } else {
            "\(L("Range A", chinese: chinese)) \(L("No day", chinese: chinese))"
        }
        let rangeBText: String = if let date = input.rangeBDateText, let val = input.rangeBValueText {
            "\(L("Range B", chinese: chinese)) \(date) \(val)"
        } else {
            "\(L("Range B", chinese: chinese)) \(L("No day", chinese: chinese))"
        }
        var valueParts = [rangeAText, rangeBText]
        if input.isSelected {
            valueParts.append(L("Selected", chinese: chinese))
        }
        let hint = L(
            input.isSelected ? "Select to clear day selection" : "Select to inspect day details",
            chinese: chinese
        )
        return AccessibilityDescriptor(
            label: label,
            value: valueParts.joined(separator: ", "),
            hint: hint
        )
    }

    static func compareSummaryCell(
        title: String,
        primaryValue: String,
        baselineValue: String,
        deltaPercentText: String,
        chinese: Bool = prefersChinese
    ) -> AccessibilityDescriptor {
        var valueParts = [primaryValue, "\(L("vs", chinese: chinese)) \(baselineValue)"]
        if !deltaPercentText.isEmpty, deltaPercentText != "—" {
            valueParts.append(deltaPercentText)
        }
        return AccessibilityDescriptor(
            label: title,
            value: valueParts.joined(separator: ", ")
        )
    }

    static func compareMoverRow(
        name: String,
        valueAText: String,
        valueBText: String,
        deltaText: String,
        chinese: Bool = prefersChinese
    ) -> AccessibilityDescriptor {
        let value = [
            "\(L("Range A", chinese: chinese)) \(valueAText)",
            "\(L("Range B", chinese: chinese)) \(valueBText)",
            "\(L("Delta", chinese: chinese)) \(deltaText)"
        ].joined(separator: ", ")
        return AccessibilityDescriptor(
            label: name,
            value: value,
            hint: L("Select to inspect sessions", chinese: chinese)
        )
    }

    static func compareRangePicker(
        rangeLabel: String,
        formattedRange: String,
        chinese: Bool = prefersChinese
    ) -> AccessibilityDescriptor {
        AccessibilityDescriptor(
            label: rangeLabel,
            value: formattedRange,
            hint: L("Select to choose date range", chinese: chinese)
        )
    }
}
