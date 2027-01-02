import SwiftUI

/// Shared geometry and color tokens for Session Explorer toolbar controls.
enum SessionExplorerToolbarMetrics {
    static let cornerRadius: CGFloat = 7
    static let segmentCornerRadius: CGFloat = 5
    static let borderWidth: CGFloat = 0.6
    static let pillHorizontalPadding: CGFloat = 8
    static let pillVerticalPadding: CGFloat = 5
    static let segmentHorizontalPadding: CGFloat = 8
    static let segmentVerticalPadding: CGFloat = 4

    static func pillBackground(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.05)
    }

    static func segmentedTrackBackground(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark ? Color.black.opacity(0.32) : Color.black.opacity(0.05)
    }

    static func segmentedSelectionBackground(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark ? Color.white.opacity(0.14) : Color.white
    }
}

/// Shared segmented pill switcher used across Sessions and Compare toolbars.
struct SessionExplorerSegmentedControl<Selection: Hashable>: View {
    struct Option: Identifiable {
        let title: String
        let value: Selection

        var id: Selection { value }
    }

    @Binding var selection: Selection
    let options: [Option]
    let paneBorder: Color

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: SessionExplorerToolbarMetrics.cornerRadius, style: .continuous)
        HStack(spacing: 2) {
            ForEach(options) { option in
                segmentButton(for: option)
            }
        }
        .padding(2)
        .background(
            SessionExplorerToolbarMetrics.segmentedTrackBackground(for: colorScheme),
            in: shape
        )
        .overlay {
            shape.strokeBorder(paneBorder, lineWidth: SessionExplorerToolbarMetrics.borderWidth)
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private func segmentButton(for option: Option) -> some View {
        let isSelected = selection == option.value
        let pillShape = RoundedRectangle(
            cornerRadius: SessionExplorerToolbarMetrics.segmentCornerRadius,
            style: .continuous
        )
        return Button {
            selection = option.value
        } label: {
            Text(option.title)
                .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                .foregroundStyle(isSelected ? .primary : .secondary)
                .lineLimit(1)
                .padding(.horizontal, SessionExplorerToolbarMetrics.segmentHorizontalPadding)
                .padding(.vertical, SessionExplorerToolbarMetrics.segmentVerticalPadding)
                .background(
                    isSelected
                        ? SessionExplorerToolbarMetrics.segmentedSelectionBackground(for: colorScheme)
                        : Color.clear,
                    in: pillShape
                )
        }
        .buttonStyle(.plain)
        .fixedSize(horizontal: true, vertical: false)
        .accessibleSelectablePill(isSelected: isSelected)
    }
}

/// Standardized translucent background and border stroke for Session Explorer toolbar pills.
struct SessionExplorerToolbarPillChrome: ViewModifier {
    let paneBorder: Color

    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: SessionExplorerToolbarMetrics.cornerRadius, style: .continuous)
        content
            .background(
                SessionExplorerToolbarMetrics.pillBackground(for: colorScheme),
                in: shape
            )
            .overlay {
                shape.strokeBorder(paneBorder, lineWidth: SessionExplorerToolbarMetrics.borderWidth)
            }
    }
}

extension View {
    func sessionExplorerToolbarPillChrome(paneBorder: Color) -> some View {
        modifier(SessionExplorerToolbarPillChrome(paneBorder: paneBorder))
    }
}

/// Shared borderless dropdown menu styled with standardized toolbar pill chrome.
struct SessionExplorerToolbarMenu<MenuContent: View>: View {
    let title: String
    let leadingSystemImage: String?
    let isEmphasized: Bool
    let paneBorder: Color
    let content: () -> MenuContent

    init(
        title: String,
        leadingSystemImage: String? = nil,
        isEmphasized: Bool = true,
        paneBorder: Color,
        @ViewBuilder content: @escaping () -> MenuContent
    ) {
        self.title = title
        self.leadingSystemImage = leadingSystemImage
        self.isEmphasized = isEmphasized
        self.paneBorder = paneBorder
        self.content = content
    }

    var body: some View {
        Menu {
            content()
        } label: {
            HStack(spacing: leadingSystemImage == nil ? 4 : 5) {
                if let leadingSystemImage {
                    Image(systemName: leadingSystemImage)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                Text(title)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(isEmphasized ? .primary : .secondary)
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, SessionExplorerToolbarMetrics.pillHorizontalPadding)
            .padding(.vertical, SessionExplorerToolbarMetrics.pillVerticalPadding)
            .sessionExplorerToolbarPillChrome(paneBorder: paneBorder)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
    }
}

/// Shared dismissible orange filter pill for active project and date filters.
struct SessionExplorerDismissibleFilterPill: View {
    let label: String
    var leadingSystemImage: String?
    var truncationMode: Text.TruncationMode?
    var maxLabelWidth: CGFloat?
    var usesMonospacedDigits = false
    let dismissAccessibilityLabel: String
    let onClear: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: SessionExplorerToolbarMetrics.cornerRadius, style: .continuous)
        let fill = Color.orange.opacity(colorScheme == .dark ? 0.14 : 0.10)
        HStack(spacing: 5) {
            if let leadingSystemImage {
                Image(systemName: leadingSystemImage)
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(Color.orange)
            }
            labelView
            Button(action: onClear) {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help(dismissAccessibilityLabel)
            .accessibilityLabel(dismissAccessibilityLabel)
        }
        .padding(.horizontal, SessionExplorerToolbarMetrics.pillHorizontalPadding)
        .padding(.vertical, SessionExplorerToolbarMetrics.pillVerticalPadding)
        .background(fill, in: shape)
        .overlay {
            shape.strokeBorder(
                Color.orange.opacity(0.32),
                lineWidth: SessionExplorerToolbarMetrics.borderWidth
            )
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    @ViewBuilder
    private var labelView: some View {
        let baseFont: Font = usesMonospacedDigits
            ? .system(size: 11, weight: .medium).monospacedDigit()
            : .system(size: 11, weight: .medium)
        let text = Text(label)
            .font(baseFont)
            .foregroundStyle(Color.orange)
            .lineLimit(1)
            .truncationMode(truncationMode ?? .tail)
        if let maxLabelWidth {
            text.frame(maxWidth: maxLabelWidth, alignment: .leading)
        } else {
            text
        }
    }
}
