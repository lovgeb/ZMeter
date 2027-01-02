import SwiftUI

/// Compact monospaced numeric text field shared across Settings port and spend-cap editors.
struct SettingsMonospacedTextField: View {
    let placeholder: String
    @Binding var text: String
    var accessibilityLabel: String?
    let onSubmit: () -> Void

    var body: some View {
        TextField(placeholder, text: $text)
            .textFieldStyle(.plain)
            .accessibilityLabel(accessibilityLabel ?? placeholder)
            .font(.system(size: 11.5, weight: .regular, design: .monospaced).monospacedDigit())
            .multilineTextAlignment(.trailing)
            .frame(width: 72)
            .settingsMonospacedFieldChrome()
            .onSubmit(onSubmit)
    }
}

/// Shared dark/light rounded-border chrome for Settings monospaced text fields.
struct SettingsMonospacedFieldChromeModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    var horizontalPadding: CGFloat
    var verticalPadding: CGFloat
    var isWarning: Bool

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        let borderColor: Color = isWarning
            ? ZColor.warning(for: colorScheme).opacity(0.65)
            : Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.10)
        content
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, verticalPadding)
            .background(
                colorScheme == .dark
                    ? Color.black.opacity(0.32)
                    : Color.primary.opacity(0.05),
                in: shape
            )
            .overlay {
                shape.strokeBorder(borderColor, lineWidth: isWarning ? 0.75 : 0.5)
            }
    }
}

extension View {
    /// Applies shared dark/light rounded-border chrome to Settings monospaced text fields.
    func settingsMonospacedFieldChrome(
        horizontalPadding: CGFloat = 8,
        verticalPadding: CGFloat = 4,
        isWarning: Bool = false
    ) -> some View {
        modifier(
            SettingsMonospacedFieldChromeModifier(
                horizontalPadding: horizontalPadding,
                verticalPadding: verticalPadding,
                isWarning: isWarning
            )
        )
    }
}

/// Accent-filled dirty-state `Apply` capsule button shared by Settings port editors.
struct SettingsApplyButton: View {
    @Environment(\.colorScheme) private var colorScheme
    let isDirty: Bool
    let action: () -> Void

    var body: some View {
        let applyFill: Color = isDirty
            ? Color.accentColor
            : Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.06)
        Button(action: action) {
            Text(L("Apply"))
                .font(ZType.microSemibold)
                .foregroundStyle(isDirty ? Color.white : Color.secondary)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(applyFill, in: Capsule())
        }
        .buttonStyle(.plain)
        .disabled(!isDirty)
        .opacity(isDirty ? 1.0 : 0.6)
    }
}

/// Titled menu `Picker` row with hover highlight, combined accessibility, optional disabled styling,
/// an optional trailing accessory, and an optional micro footnote.
struct SettingsMenuPickerRow<SelectionValue: Hashable, Content: View, Trailing: View>: View {
    let title: String
    @Binding var selection: SelectionValue
    var footnote: String?
    var isDisabled: Bool
    private let hasTrailingAccessory: Bool
    @ViewBuilder let content: () -> Content
    @ViewBuilder let trailing: () -> Trailing

    init(
        title: String,
        selection: Binding<SelectionValue>,
        footnote: String? = nil,
        isDisabled: Bool = false,
        @ViewBuilder content: @escaping () -> Content
    ) where Trailing == EmptyView {
        self.title = title
        _selection = selection
        self.footnote = footnote
        self.isDisabled = isDisabled
        hasTrailingAccessory = false
        self.content = content
        trailing = { EmptyView() }
    }

    init(
        title: String,
        selection: Binding<SelectionValue>,
        footnote: String? = nil,
        isDisabled: Bool = false,
        @ViewBuilder content: @escaping () -> Content,
        @ViewBuilder trailing: @escaping () -> Trailing
    ) {
        self.title = title
        _selection = selection
        self.footnote = footnote
        self.isDisabled = isDisabled
        hasTrailingAccessory = true
        self.content = content
        self.trailing = trailing
    }

    var body: some View {
        let row = HStack(alignment: .center, spacing: 8) {
            Text(title)
                .font(ZType.rowTitle)
                .foregroundStyle(isDisabled ? .secondary : .primary)
            Spacer(minLength: 6)
            Picker(title, selection: $selection) {
                content()
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .controlSize(.small)
            .fixedSize()
            .disabled(isDisabled)
            .opacity(isDisabled ? 0.45 : 1.0)
            trailing()
        }
        .hoverRowHighlight()

        VStack(alignment: .leading, spacing: 4) {
            if hasTrailingAccessory {
                row.accessibilityElement(children: .contain)
            } else {
                row.accessibilityElement(children: .combine)
            }

            if let footnote, !footnote.isEmpty {
                Text(footnote)
                    .font(ZType.micro)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// Bordered menu `Picker` styled for inline Settings forms (e.g. custom provider endpoint editors).
struct SettingsBorderedMenuPicker<SelectionValue: Hashable, Content: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    let accessibilityLabel: String
    @Binding var selection: SelectionValue
    @ViewBuilder let content: () -> Content

    init(
        accessibilityLabel: String,
        selection: Binding<SelectionValue>,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.accessibilityLabel = accessibilityLabel
        _selection = selection
        self.content = content
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        Picker("", selection: $selection) {
            content()
        }
        .accessibleLabeledControl(accessibilityLabel)
        .pickerStyle(.menu)
        .controlSize(.small)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(
            Color.primary.opacity(colorScheme == .dark ? 0.065 : 0.045),
            in: shape
        )
        .overlay {
            shape.strokeBorder(
                Color.primary.opacity(colorScheme == .dark ? 0.11 : 0.09),
                lineWidth: 0.5
            )
        }
    }
}

/// Shared titled `ZSwitchStyle` toggle row with optional subtitle, disabled styling,
/// hover highlight, and combined VoiceOver grouping.
struct SettingsToggleRow: View {
    enum SubtitleBehavior: Equatable {
        case wrap
        case singleLineTail
    }

    let title: String
    var subtitle: String?
    @Binding var isOn: Bool
    var isDisabled: Bool
    var subtitleBehavior: SubtitleBehavior
    var showsHoverHighlight: Bool

    init(
        title: String,
        subtitle: String? = nil,
        isOn: Binding<Bool>,
        isDisabled: Bool = false,
        subtitleBehavior: SubtitleBehavior = .wrap,
        showsHoverHighlight: Bool = true
    ) {
        self.title = title
        self.subtitle = subtitle
        _isOn = isOn
        self.isDisabled = isDisabled
        self.subtitleBehavior = subtitleBehavior
        self.showsHoverHighlight = showsHoverHighlight
    }

    var body: some View {
        let row = HStack(alignment: .center, spacing: 8) {
            labelContent
            Spacer(minLength: 6)
            Toggle("", isOn: $isOn)
                .accessibleLabeledControl(title)
                .toggleStyle(ZSwitchStyle())
                .fixedSize()
                .disabled(isDisabled)
                .opacity(isDisabled ? 0.45 : 1.0)
        }

        if showsHoverHighlight {
            row
                .hoverRowHighlight()
                .accessibilityElement(children: .combine)
        } else {
            row
                .accessibilityElement(children: .combine)
        }
    }

    @ViewBuilder
    private var labelContent: some View {
        if let subtitle, !subtitle.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(ZType.rowTitle)
                    .foregroundStyle(isDisabled ? .secondary : .primary)
                subtitleText(subtitle)
            }
        } else {
            Text(title)
                .font(ZType.rowTitle)
                .foregroundStyle(isDisabled ? .secondary : .primary)
        }
    }

    @ViewBuilder
    private func subtitleText(_ text: String) -> some View {
        switch subtitleBehavior {
        case .wrap:
            Text(text)
                .font(ZType.micro)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        case .singleLineTail:
            Text(text)
                .font(ZType.micro)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
        }
    }
}

/// Shared `Prevent display sleep` toggle row used in Keep Awake Settings and Quick Menu.
struct KeepAwakePreventDisplaySleepRow: View {
    @Binding var isOn: Bool
    let isDisabled: Bool

    var body: some View {
        SettingsToggleRow(
            title: L("Prevent display sleep"),
            isOn: $isOn,
            isDisabled: isDisabled,
            showsHoverHighlight: false
        )
    }
}
