import SwiftUI

/// Compact monospaced numeric text field shared across Settings port and spend-cap editors.
struct SettingsMonospacedTextField: View {
    @Environment(\.colorScheme) private var colorScheme
    let placeholder: String
    @Binding var text: String
    var accessibilityLabel: String?
    let onSubmit: () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        TextField(placeholder, text: $text)
            .textFieldStyle(.plain)
            .accessibilityLabel(accessibilityLabel ?? placeholder)
            .font(.system(size: 11.5, weight: .regular, design: .monospaced).monospacedDigit())
            .multilineTextAlignment(.trailing)
            .frame(width: 72)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                colorScheme == .dark
                    ? Color.black.opacity(0.32)
                    : Color.primary.opacity(0.05),
                in: shape
            )
            .overlay {
                shape.strokeBorder(
                    Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.10),
                    lineWidth: 0.5
                )
            }
            .onSubmit(onSubmit)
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

/// Titled menu `Picker` row with hover highlight, combined accessibility, and an optional micro footnote.
struct SettingsMenuPickerRow<SelectionValue: Hashable, Content: View>: View {
    let title: String
    @Binding var selection: SelectionValue
    var footnote: String?
    @ViewBuilder let content: () -> Content

    init(
        title: String,
        selection: Binding<SelectionValue>,
        footnote: String? = nil,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.title = title
        _selection = selection
        self.footnote = footnote
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .center, spacing: 8) {
                Text(title)
                    .font(ZType.rowTitle)
                    .foregroundStyle(.primary)
                Spacer(minLength: 6)
                Picker(title, selection: $selection) {
                    content()
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .controlSize(.small)
                .fixedSize()
            }
            .hoverRowHighlight()
            .accessibilityElement(children: .combine)

            if let footnote, !footnote.isEmpty {
                Text(footnote)
                    .font(ZType.micro)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// Shared `Prevent display sleep` toggle row used in Keep Awake Settings and Quick Menu.
struct KeepAwakePreventDisplaySleepRow: View {
    @Binding var isOn: Bool
    let isDisabled: Bool

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            Text(L("Prevent display sleep"))
                .font(ZType.rowTitle)
                .foregroundStyle(isDisabled ? .secondary : .primary)
            Spacer(minLength: 6)
            Toggle("", isOn: $isOn)
                .accessibleLabeledControl(L("Prevent display sleep"))
                .toggleStyle(ZSwitchStyle())
                .fixedSize()
                .disabled(isDisabled)
                .opacity(isDisabled ? 0.45 : 1.0)
        }
        .accessibilityElement(children: .combine)
    }
}
