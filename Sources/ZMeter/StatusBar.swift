import SwiftUI

/// Menu bar item content: quota rings on the left (inner = 5h session,
/// outer = weekly), today's token total on the right.
struct StatusBarView: View {
    @EnvironmentObject var store: Store

    var body: some View {
        HStack(spacing: 5) {
            QuotaRings(
                session: store.quota?.sessionRemainingPercent,
                weekly: store.quota?.weeklyRemainingPercent
            )
            .frame(width: 17, height: 17)
            Text(store.snapshot.map { Fmt.tokens($0.today.tokens) } ?? "—")
                .font(.system(size: 12, weight: .medium).monospacedDigit())
                .lineLimit(1)
                .fixedSize()
        }
        .padding(.horizontal, 4)
    }
}

/// Concentric remaining-quota rings in the menu-bar battery's idiom:
/// black (label-color) fill arcs on gray tracks. Outer = 5h session,
/// inner = weekly; both show remaining fraction.
struct QuotaRings: View {
    let session: Double?
    let weekly: Double?

    var body: some View {
        ZStack {
            ring(inset: 0.5, lineWidth: 1.6, fraction: (session ?? 0) / 100)
            ring(inset: 3.2, lineWidth: 1.4, fraction: (weekly ?? 0) / 100)
        }
    }

    @ViewBuilder
    private func ring(inset: CGFloat, lineWidth: CGFloat, fraction: Double) -> some View {
        ZStack {
            Circle()
                .stroke(Color.secondary.opacity(0.45), lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: max(0, min(1, fraction)))
                .stroke(Color.primary, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .padding(inset)
    }
}
