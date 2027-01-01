import SwiftUI

/// Reusable grouped macOS Settings card with a tracked section header above the surface.
struct SettingsGroupCard<Accessory: View, HeaderDetail: View, Content: View>: View {
    let title: String
    var prominence: CardProminence = .standard
    var verticalPadding: CGFloat? = 12
    var isHighlighted: Bool = false
    @ViewBuilder let accessory: () -> Accessory
    @ViewBuilder let headerDetail: () -> HeaderDetail
    @ViewBuilder let content: () -> Content

    init(
        _ title: String,
        prominence: CardProminence = .standard,
        verticalPadding: CGFloat? = 12,
        isHighlighted: Bool = false,
        @ViewBuilder accessory: @escaping () -> Accessory,
        @ViewBuilder headerDetail: @escaping () -> HeaderDetail,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.title = title
        self.prominence = prominence
        self.verticalPadding = verticalPadding
        self.isHighlighted = isHighlighted
        self.accessory = accessory
        self.headerDetail = headerDetail
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .center, spacing: 6) {
                    Text(title)
                        .font(ZType.microSemibold)
                        .tracking(ZType.sectionTracking)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    accessory()
                }
                .frame(minHeight: 18)

                if HeaderDetail.self != EmptyView.self {
                    headerDetail()
                }
            }
            .padding(.horizontal, 4)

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
}

extension SettingsGroupCard where HeaderDetail == EmptyView {
    init(
        _ title: String,
        prominence: CardProminence = .standard,
        verticalPadding: CGFloat? = 12,
        isHighlighted: Bool = false,
        @ViewBuilder accessory: @escaping () -> Accessory = { EmptyView() },
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.init(
            title,
            prominence: prominence,
            verticalPadding: verticalPadding,
            isHighlighted: isHighlighted,
            accessory: accessory,
            headerDetail: { EmptyView() },
            content: content
        )
    }
}
