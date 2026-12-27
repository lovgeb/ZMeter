import SwiftUI

/// Reusable grouped macOS Settings card with a tracked section header above the surface.
struct SettingsGroupCard<Accessory: View, Content: View>: View {
    let title: String
    var prominence: CardProminence = .standard
    var verticalPadding: CGFloat? = 12
    @ViewBuilder let accessory: () -> Accessory
    @ViewBuilder let content: () -> Content

    init(
        _ title: String,
        prominence: CardProminence = .standard,
        verticalPadding: CGFloat? = 12,
        @ViewBuilder accessory: @escaping () -> Accessory = { EmptyView() },
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.title = title
        self.prominence = prominence
        self.verticalPadding = verticalPadding
        self.accessory = accessory
        self.content = content
    }

    var body: some View {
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
        }
    }
}
