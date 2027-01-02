import SwiftUI

/// Semantic status tone resolved through `ZColor` with contrast and user overrides.
enum SettingsInlineNoticeTone: Equatable {
    case positive
    case warning
    case critical

    func color(
        for colorScheme: ColorScheme,
        contrast: ColorSchemeContrast,
        preferences: StatusColorPreferences
    ) -> Color {
        switch self {
        case .positive:
            ZColor.positive(for: colorScheme, contrast: contrast, preferences: preferences)
        case .warning:
            ZColor.warning(for: colorScheme, contrast: contrast, preferences: preferences)
        case .critical:
            ZColor.critical(for: colorScheme, contrast: contrast, preferences: preferences)
        }
    }
}

/// Layout mode for `SettingsInlineNoticeStrip`.
enum SettingsInlineNoticeLayout: Equatable {
    case inline
    case stacked
}

/// Shared tinted inline notice strip for Settings views.
/// Supports compact single-row notices and two-tier stacked notices with consistent
/// corner radius, padding, contrast-aware tint resolution, and border chrome.
struct SettingsInlineNoticeStrip<Actions: View>: View {
    let tone: SettingsInlineNoticeTone
    let iconName: String
    let title: String
    var detail: String?
    var layout: SettingsInlineNoticeLayout = .inline
    var statusColors: StatusColorPreferences?
    @ViewBuilder let actions: (Color) -> Actions

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.statusColorPreferences) private var environmentStatusColors

    init(
        tone: SettingsInlineNoticeTone,
        iconName: String,
        title: String,
        detail: String? = nil,
        layout: SettingsInlineNoticeLayout = .inline,
        statusColors: StatusColorPreferences? = nil,
        @ViewBuilder actions: @escaping (Color) -> Actions
    ) {
        self.tone = tone
        self.iconName = iconName
        self.title = title
        self.detail = detail
        self.layout = layout
        self.statusColors = statusColors
        self.actions = actions
    }

    init(
        tone: SettingsInlineNoticeTone,
        iconName: String,
        title: String,
        detail: String? = nil,
        layout: SettingsInlineNoticeLayout = .inline,
        statusColors: StatusColorPreferences? = nil,
        @ViewBuilder actions: @escaping () -> Actions
    ) {
        self.init(
            tone: tone,
            iconName: iconName,
            title: title,
            detail: detail,
            layout: layout,
            statusColors: statusColors,
            actions: { _ in actions() }
        )
    }

    var body: some View {
        let tint = tone.color(
            for: colorScheme,
            contrast: colorSchemeContrast,
            preferences: statusColors ?? environmentStatusColors
        )
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)

        Group {
            switch layout {
            case .inline:
                inlineContent(tint: tint)
            case .stacked:
                stackedContent(tint: tint)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(tint.opacity(colorScheme == .dark ? 0.12 : 0.08), in: shape)
        .overlay {
            shape.strokeBorder(tint.opacity(colorScheme == .dark ? 0.28 : 0.22), lineWidth: 0.5)
        }
    }

    private var trimmedDetail: String? {
        guard let detail else { return nil }
        let trimmed = detail.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func inlineContent(tint: Color) -> some View {
        HStack(alignment: .center, spacing: 6) {
            Image(systemName: iconName)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(tint)
            Text(title)
                .font(ZType.micro)
                .foregroundStyle(tint)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            actions(tint)
        }
    }

    private func stackedContent(tint: Color) -> some View {
        let resolvedDetail = trimmedDetail
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 5) {
                Image(systemName: iconName)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(tint)
                    .padding(.top, 1)
                if detail != nil {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title)
                            .font(ZType.microSemibold)
                            .foregroundStyle(tint)
                        if let resolvedDetail {
                            Text(resolvedDetail)
                                .font(ZType.micro)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                } else {
                    Text(title)
                        .font(ZType.micro)
                        .foregroundStyle(tint)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack(alignment: .center, spacing: 6) {
                actions(tint)
            }
        }
    }
}

/// Compact hover-pill action button used inside Settings inline notice strips.
struct SettingsNoticePillButton: View {
    let title: String
    var font: Font = ZType.microMedium
    var foreground: Color = .primary
    var horizontalPadding: CGFloat = 7
    var verticalPadding: CGFloat = 3
    var baseOpacity: Double = 0.10
    var isDisabled: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(font)
                .foregroundStyle(foreground)
        }
        .buttonStyle(
            HoverPillButtonStyle(
                horizontalPadding: horizontalPadding,
                verticalPadding: verticalPadding,
                cornerRadius: 999,
                baseOpacity: baseOpacity
            )
        )
        .disabled(isDisabled)
        .opacity(isDisabled ? 0.55 : 1.0)
    }
}

/// Tinted capsule action button used inside single-row warning and recovery notice strips.
struct SettingsNoticeCapsuleButton: View {
    let title: String
    let tint: Color
    var isDisabled: Bool = false
    let action: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(ZType.microSemibold)
                .foregroundStyle(tint)
                .lineLimit(1)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(
                    tint.opacity(colorScheme == .dark ? 0.20 : 0.14),
                    in: Capsule()
                )
                .overlay {
                    Capsule().strokeBorder(
                        tint.opacity(colorScheme == .dark ? 0.36 : 0.28),
                        lineWidth: 0.5
                    )
                }
        }
        .buttonStyle(.plain)
        .fixedSize()
        .disabled(isDisabled)
        .opacity(isDisabled ? 0.55 : 1.0)
    }
}

/// Executes `action` with the standard micro-interaction animation unless Reduce Motion is enabled.
func performSettingsMicroAction(reduceMotion: Bool, _ action: () -> Void) {
    if let anim = ZMotion.micro(reduceMotion: reduceMotion) {
        withAnimation(anim, action)
    } else {
        action()
    }
}
