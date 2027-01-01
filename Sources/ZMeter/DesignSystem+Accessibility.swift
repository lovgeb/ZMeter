import SwiftUI
import ZMeterCore

/// Reusable VoiceOver descriptor carrying localized label, value, and hint strings.
struct AccessibilityDescriptor: Equatable {
    let label: String
    let value: String
    let hint: String

    init(label: String, value: String = "", hint: String = "") {
        self.label = label
        self.value = value
        self.hint = hint
    }
}

/// Sort state announced on sortable table column headers.
enum AccessibilitySortDirection: Equatable {
    case unsorted
    case ascending
    case descending

    init(isActive: Bool, ascending: Bool) {
        if !isActive {
            self = .unsorted
        } else {
            self = ascending ? .ascending : .descending
        }
    }
}

/// Shared disclosure button accessibility modifier binding target label,
/// localized expanded/collapsed state, and action hint.
struct AccessibleDisclosureButtonModifier: ViewModifier {
    let descriptor: AccessibilityDescriptor

    func body(content: Content) -> some View {
        content
            .accessibilityLabel(descriptor.label)
            .accessibilityValue(descriptor.value)
            .accessibilityHint(descriptor.hint)
            .accessibilityAddTraits(.isButton)
    }
}

/// Shared selectable pill/row modifier that sets `.isSelected` when active and clears it when inactive.
struct AccessibleSelectablePillModifier: ViewModifier {
    let isSelected: Bool
    let label: String?
    let hint: String?

    func body(content: Content) -> some View {
        let withTraits = content
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .accessibilityRemoveTraits(isSelected ? [] : .isSelected)
        if let label, !label.isEmpty {
            if let hint, !hint.isEmpty {
                withTraits
                    .accessibilityLabel(label)
                    .accessibilityHint(hint)
            } else {
                withTraits
                    .accessibilityLabel(label)
            }
        } else if let hint, !hint.isEmpty {
            withTraits
                .accessibilityHint(hint)
        } else {
            withTraits
        }
    }
}

/// Shared sortable table header modifier exposing column name and localized sort direction.
struct AccessibleSortableHeaderModifier: ViewModifier {
    let descriptor: AccessibilityDescriptor

    func body(content: Content) -> some View {
        content
            .accessibilityLabel(descriptor.label)
            .accessibilityValue(descriptor.value)
            .accessibilityHint(descriptor.hint)
            .accessibilityAddTraits(.isButton)
    }
}

/// Shared helper for hidden-label `Toggle`, `Picker`, `DatePicker`, and `TextField` controls
/// so every hidden-label control requires a localized accessibility label.
struct AccessibleLabeledControlModifier: ViewModifier {
    let label: String
    let hint: String?
    let hideLabel: Bool

    func body(content: Content) -> some View {
        Group {
            if hideLabel {
                content.labelsHidden()
            } else {
                content
            }
        }
        .accessibilityLabel(label)
        .accessibilityHint(hint ?? "")
    }
}

extension View {
    func accessibilityDescriptor(_ descriptor: AccessibilityDescriptor) -> some View {
        accessibilityLabel(descriptor.label)
            .accessibilityValue(descriptor.value)
            .accessibilityHint(descriptor.hint)
    }

    func accessibleDisclosureButton(descriptor: AccessibilityDescriptor) -> some View {
        modifier(AccessibleDisclosureButtonModifier(descriptor: descriptor))
    }

    func accessibleQuotaHeader(
        provider: String,
        isExpanded: Bool,
        chinese: Bool = prefersChinese
    ) -> some View {
        accessibleDisclosureButton(
            descriptor: AccessibilityDescriptors.quotaHeader(
                provider: provider,
                isExpanded: isExpanded,
                chinese: chinese
            )
        )
    }

    func accessibleDisclosureButton(
        label: String,
        isExpanded: Bool,
        value: String? = nil,
        hint: String? = nil,
        chinese: Bool = prefersChinese
    ) -> some View {
        let stateText = AccessibilityDescriptors.disclosureState(isExpanded: isExpanded, chinese: chinese)
        let combinedValue: String = if let value, !value.isEmpty {
            "\(value), \(stateText)"
        } else {
            stateText
        }
        let resolvedHint = hint ?? L(isExpanded ? "Hide details" : "Show details", chinese: chinese)
        return modifier(
            AccessibleDisclosureButtonModifier(
                descriptor: AccessibilityDescriptor(
                    label: label,
                    value: combinedValue,
                    hint: resolvedHint
                )
            )
        )
    }

    func accessibleSelectablePill(
        isSelected: Bool,
        label: String? = nil,
        hint: String? = nil
    ) -> some View {
        modifier(AccessibleSelectablePillModifier(isSelected: isSelected, label: label, hint: hint))
    }

    func accessibleSortableHeader(
        _ columnName: String,
        direction: AccessibilitySortDirection,
        chinese: Bool = prefersChinese
    ) -> some View {
        modifier(
            AccessibleSortableHeaderModifier(
                descriptor: AccessibilityDescriptors.sortableHeader(
                    columnName: columnName,
                    direction: direction,
                    chinese: chinese
                )
            )
        )
    }

    func accessibleLabeledControl(
        _ label: String,
        hint: String? = nil,
        hideLabel: Bool = true
    ) -> some View {
        modifier(AccessibleLabeledControlModifier(label: label, hint: hint, hideLabel: hideLabel))
    }
}

/// Pure Swift bilingual VoiceOver descriptor builders for complex readouts across ZMeter.
enum AccessibilityDescriptors {
    static func disclosureState(isExpanded: Bool, chinese: Bool = prefersChinese) -> String {
        L(isExpanded ? "Expanded" : "Collapsed", chinese: chinese)
    }

    static func quotaHeader(
        provider: String,
        isExpanded: Bool,
        chinese: Bool = prefersChinese
    ) -> AccessibilityDescriptor {
        AccessibilityDescriptor(
            label: provider,
            value: disclosureState(isExpanded: isExpanded, chinese: chinese),
            hint: L(isExpanded ? "Hide burndown chart" : "Show burndown chart", chinese: chinese)
        )
    }

    static func sortableHeader(
        columnName: String,
        direction: AccessibilitySortDirection,
        chinese: Bool = prefersChinese
    ) -> AccessibilityDescriptor {
        let value: String
        let hint: String
        switch direction {
        case .ascending:
            value = L("Sorted ascending", chinese: chinese)
            hint = L("Select to sort descending", chinese: chinese)
        case .descending:
            value = L("Sorted descending", chinese: chinese)
            hint = L("Select to sort ascending", chinese: chinese)
        case .unsorted:
            value = L("Not sorted", chinese: chinese)
            hint = L("Select to sort descending", chinese: chinese)
        }
        return AccessibilityDescriptor(label: columnName, value: value, hint: hint)
    }

    static func projectShareBar(
        attributedCount: Int,
        primaryProjects: [(name: String, share: Double)],
        otherShare: Double? = nil,
        unattributedShare: Double? = nil,
        chinese: Bool = prefersChinese
    ) -> AccessibilityDescriptor {
        let label = L("Project share breakdown", chinese: chinese)
        guard attributedCount > 0 else {
            return AccessibilityDescriptor(
                label: label,
                value: L("No attributed projects", chinese: chinese)
            )
        }
        let countKey = attributedCount == 1 ? "%d project" : "%d projects"
        var parts = [String(format: L(countKey, chinese: chinese), attributedCount)]
        for project in primaryProjects.prefix(3) where project.share > 0 {
            parts.append("\(project.name) \(ProjectCardDisplayModel.shareText(project.share))")
        }
        if let otherShare, otherShare > 0 {
            parts.append("\(L("Other", chinese: chinese)) \(ProjectCardDisplayModel.shareText(otherShare))")
        }
        if let unattributedShare, unattributedShare > 0 {
            parts.append(
                "\(L("Unattributed", chinese: chinese)) \(ProjectCardDisplayModel.shareText(unattributedShare))"
            )
        }
        return AccessibilityDescriptor(label: label, value: parts.joined(separator: ", "))
    }

    static func projectRow(
        title: String,
        metrics: String,
        isExpandable: Bool,
        isExpanded: Bool,
        chinese: Bool = prefersChinese
    ) -> AccessibilityDescriptor {
        guard isExpandable else {
            return AccessibilityDescriptor(label: title, value: metrics)
        }
        let stateText = disclosureState(isExpanded: isExpanded, chinese: chinese)
        let value = metrics.isEmpty ? stateText : "\(metrics), \(stateText)"
        let hint = L(isExpanded ? "Hide details" : "Show details", chinese: chinese)
        return AccessibilityDescriptor(label: title, value: value, hint: hint)
    }

    static func otherProjectsRow(
        count: Int,
        metrics: String,
        isExpanded: Bool,
        chinese: Bool = prefersChinese
    ) -> AccessibilityDescriptor {
        let label = String(format: L("Other (%d)", chinese: chinese), count)
        let stateText = disclosureState(isExpanded: isExpanded, chinese: chinese)
        let value = metrics.isEmpty ? stateText : "\(metrics), \(stateText)"
        let hint = L(isExpanded ? "Collapse other projects" : "Expand other projects", chinese: chinese)
        return AccessibilityDescriptor(label: label, value: value, hint: hint)
    }

    struct SessionRowInput {
        let timeText: String
        let agentName: String
        let modelName: String?
        let tokensText: String
        let cacheText: String
        let turnCount: Int
        let costText: String
        let isSelected: Bool
    }

    static func sessionRow(
        _ input: SessionRowInput,
        chinese: Bool = prefersChinese
    ) -> AccessibilityDescriptor {
        var labelParts = [input.agentName]
        if let modelName = input.modelName, !modelName.isEmpty {
            labelParts.append(modelName)
        }
        labelParts.append(input.timeText)

        let turnUnit = L(input.turnCount == 1 ? "turn" : "turns", chinese: chinese)
        let turnSummary = chinese ? "\(input.turnCount)\(turnUnit)" : "\(input.turnCount) \(turnUnit)"
        let cacheLabel = "\(L("Cache", chinese: chinese)) \(input.cacheText)"
        var valueParts = [input.tokensText, cacheLabel, turnSummary, input.costText]
        if input.isSelected {
            valueParts.append(L("Selected", chinese: chinese))
        }
        let hint = input.isSelected ? "" : L("Select to inspect session", chinese: chinese)
        return AccessibilityDescriptor(
            label: labelParts.joined(separator: ", "),
            value: valueParts.joined(separator: ", "),
            hint: hint
        )
    }

    static func inspectorMetricCard(title: String, value: String) -> AccessibilityDescriptor {
        AccessibilityDescriptor(label: title, value: value)
    }

    static func cacheSavingsStrip(
        cachePercent: Int,
        savedAmount: String?,
        chinese: Bool = prefersChinese
    ) -> AccessibilityDescriptor {
        let base = "\(cachePercent)% \(L("cached", chinese: chinese))"
        let value: String = if let savedAmount, !savedAmount.isEmpty {
            "\(base), \(L("saved", chinese: chinese)) \(savedAmount)"
        } else {
            base
        }
        return AccessibilityDescriptor(label: L("Cache", chinese: chinese), value: value)
    }

    static func tokenDistribution(
        totalTokensText: String,
        inputPercent: Int,
        outputPercent: Int,
        cachePercent: Int,
        chinese: Bool = prefersChinese
    ) -> AccessibilityDescriptor {
        let label = L("Token Distribution", chinese: chinese)
        let value = [
            "\(totalTokensText) \(L("total", chinese: chinese))",
            "\(L("Input", chinese: chinese)) \(inputPercent)%",
            "\(L("Output", chinese: chinese)) \(outputPercent)%",
            "\(L("Cache", chinese: chinese)) \(cachePercent)%"
        ].joined(separator: ", ")
        return AccessibilityDescriptor(label: label, value: value)
    }

    static func dismissBannerLabel(subject: String? = nil, chinese: Bool = prefersChinese) -> String {
        if let subject, !subject.isEmpty {
            return String(format: L("Dismiss %@", chinese: chinese), subject)
        }
        return L("Dismiss", chinese: chinese)
    }

    static func clearCapLabel(for target: String, chinese: Bool = prefersChinese) -> String {
        String(format: L("Clear %@", chinese: chinese), target)
    }

    static func portFieldLabel(for runtimeName: String, chinese: Bool = prefersChinese) -> String {
        String(format: L("%@ port", chinese: chinese), runtimeName)
    }

    static func agentCapFieldLabel(for agentName: String, chinese: Bool = prefersChinese) -> String {
        String(format: L("%@ monthly cap", chinese: chinese), agentName)
    }
}
