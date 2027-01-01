import SwiftUI
import ZMeterCore

/// Reusable grouped macOS Settings card with a tracked section header above the surface,
/// or an inline collapsible disclosure header when `isExpanded` is provided.
struct SettingsGroupCard<Accessory: View, Content: View>: View {
    let title: String
    var prominence: CardProminence = .standard
    var verticalPadding: CGFloat? = 12
    var isHighlighted: Bool = false
    var isExpanded: Binding<Bool>?
    @ViewBuilder let accessory: () -> Accessory
    @ViewBuilder let content: () -> Content

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(
        _ title: String,
        prominence: CardProminence = .standard,
        verticalPadding: CGFloat? = 12,
        isHighlighted: Bool = false,
        isExpanded: Binding<Bool>? = nil,
        @ViewBuilder accessory: @escaping () -> Accessory = { EmptyView() },
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.title = title
        self.prominence = prominence
        self.verticalPadding = verticalPadding
        self.isHighlighted = isHighlighted
        self.isExpanded = isExpanded
        self.accessory = accessory
        self.content = content
    }

    var body: some View {
        if let isExpanded {
            collapsibleCard(isExpanded: isExpanded)
        } else {
            staticCard
        }
    }

    private var staticCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 6) {
                Text(title)
                    .font(ZType.microSemibold)
                    .tracking(ZType.sectionTracking)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                accessory()
            }
            .padding(.horizontal, 4)
            .frame(minHeight: 18)

            VStack(alignment: .leading, spacing: 10) {
                content()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .cardSurface(prominence, verticalPadding: verticalPadding)
            .overlay {
                if isHighlighted {
                    RoundedRectangle(cornerRadius: ZMetrics.cardRadius, style: .continuous)
                        .strokeBorder(Color.accentColor.opacity(0.55), lineWidth: 1.25)
                }
            }
        }
    }

    private func collapsibleCard(isExpanded: Binding<Bool>) -> some View {
        let expanded = isExpanded.wrappedValue
        let bodyBottomPadding = verticalPadding ?? ZMetrics.cardPadding
        return VStack(alignment: .leading, spacing: 0) {
            collapsibleHeader(isExpanded: isExpanded, expanded: expanded)

            if expanded {
                CardHairline()
                VStack(alignment: .leading, spacing: 10) {
                    content()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 10)
                .padding(.bottom, bodyBottomPadding)
                .transition(ZMotion.shouldReduce(reduceMotion) ? .identity : .opacity)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardSurface(prominence, verticalPadding: 0)
        .overlay {
            if isHighlighted {
                RoundedRectangle(cornerRadius: ZMetrics.cardRadius, style: .continuous)
                    .strokeBorder(Color.accentColor.opacity(0.55), lineWidth: 1.25)
            }
        }
    }

    private func collapsibleHeader(isExpanded: Binding<Bool>, expanded: Bool) -> some View {
        Button {
            let toggle = { isExpanded.wrappedValue.toggle() }
            if let animation = ZMotion.micro(reduceMotion: reduceMotion) {
                withAnimation(animation, toggle)
            } else {
                toggle()
            }
        } label: {
            HStack(alignment: .center, spacing: 6) {
                Text(title)
                    .font(ZType.microSemibold)
                    .tracking(ZType.sectionTracking)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                accessory()
                Image(systemName: "chevron.right")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(expanded ? 90 : 0))
                    .animation(ZMotion.micro(reduceMotion: reduceMotion), value: expanded)
            }
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverRowHighlight()
        .accessibilityLabel(title)
        .accessibilityValue(L(expanded ? "Expanded" : "Collapsed"))
    }
}
