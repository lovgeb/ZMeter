import Foundation

public enum OutageBadgeShapeKind: Equatable, Hashable, CaseIterable, Sendable {
    case octagon
    case diamond
    case upwardTriangle
    case roundedSquare
}

public struct UnpinnedIncidentSummary: Equatable, Sendable {
    public let highestSeverity: ProviderServiceSeverity
    public let count: Int

    public init(highestSeverity: ProviderServiceSeverity, count: Int) {
        self.highestSeverity = highestSeverity
        self.count = count
    }
}

#if canImport(SwiftUI)
    import SwiftUI

    public struct OutageBadgeShape: Shape {
        public let kind: OutageBadgeShapeKind

        public init(kind: OutageBadgeShapeKind) {
            self.kind = kind
        }

        public func path(in rect: CGRect) -> Path {
            switch kind {
            case .octagon:
                octagonPath(in: rect)
            case .diamond:
                diamondPath(in: rect)
            case .upwardTriangle:
                upwardTrianglePath(in: rect)
            case .roundedSquare:
                roundedSquarePath(in: rect)
            }
        }

        private func octagonPath(in rect: CGRect) -> Path {
            let cut = min(rect.width, rect.height) * 0.293
            var path = Path()
            path.move(to: CGPoint(x: rect.minX + cut, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX - cut, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + cut))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - cut))
            path.addLine(to: CGPoint(x: rect.maxX - cut, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.minX + cut, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY - cut))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + cut))
            path.closeSubpath()
            return path
        }

        private func diamondPath(in rect: CGRect) -> Path {
            var path = Path()
            path.move(to: CGPoint(x: rect.midX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
            path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.midY))
            path.closeSubpath()
            return path
        }

        private func upwardTrianglePath(in rect: CGRect) -> Path {
            var path = Path()
            path.move(to: CGPoint(x: rect.midX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
            path.closeSubpath()
            return path
        }

        private func roundedSquarePath(in rect: CGRect) -> Path {
            let radius = min(rect.width, rect.height) * 0.24
            return RoundedRectangle(cornerRadius: radius, style: .continuous).path(in: rect)
        }
    }

    extension StatusBarQuotaGauge {
        public static let outageBadgeSize: CGFloat = 4.7
        public static let outageBadgeStrokeWidth: CGFloat = 0.8
        public static let outageBadgeOffset = CGSize(width: 0.6, height: -1.0)
        public static let outageBadgeOpacity: Double = 1.0
        public static let overflowBadgeSize: CGFloat = 6.0
        public static let overflowIndicatorSpacing: CGFloat = 4.0

        public static var outageBadgeVisualEnvelope: CGFloat {
            outageBadgeSize + outageBadgeStrokeWidth
        }

        public static var outageBadgeTrailingProtrusion: CGFloat {
            max(0, outageBadgeOffset.width + outageBadgeStrokeWidth / 2)
        }

        public static var outageBadgeTopProtrusion: CGFloat {
            max(0, -outageBadgeOffset.height + outageBadgeStrokeWidth / 2)
        }

        public static func gaugeBaseOpacity(isStale: Bool, showsStaleBadge: Bool) -> Double {
            isStale ? (showsStaleBadge ? 0.45 : 0.65) : 1.0
        }

        public static func outageBadgeShape(for severity: ProviderServiceSeverity) -> OutageBadgeShapeKind? {
            switch severity {
            case .operational:
                nil
            case .maintenance:
                .roundedSquare
            case .degraded:
                .upwardTriangle
            case .partialOutage:
                .diamond
            case .majorOutage:
                .octagon
            }
        }

        public static func placeholderIncidentSeverity(
            mode: StatusBarQuotaMode,
            providerSeverities: [String: ProviderServiceSeverity]
        ) -> ProviderServiceSeverity? {
            guard mode.items.isEmpty else { return nil }
            return normalizedActiveIncidents(from: providerSeverities).values.max()
        }

        public static func unpinnedIncidentSummary(
            mode: StatusBarQuotaMode,
            providerSeverities: [String: ProviderServiceSeverity]
        ) -> UnpinnedIncidentSummary? {
            let displayedItems = Array(mode.items.prefix(QuotaDisplaySettings.maxStatusBarProviders))
            guard !displayedItems.isEmpty else { return nil }
            let displayedKeys = Set(displayedItems.map { QuotaParser.canonicalKey(for: $0.quota.canonicalKey) })
            let unpinned = normalizedActiveIncidents(from: providerSeverities)
                .filter { !displayedKeys.contains($0.key) }
            guard let highest = unpinned.values.max() else { return nil }
            return UnpinnedIncidentSummary(highestSeverity: highest, count: unpinned.count)
        }

        public static func badgeSeverity(
            for quota: ProviderQuota?,
            mode: StatusBarQuotaMode,
            providerSeverities: [String: ProviderServiceSeverity]
        ) -> ProviderServiceSeverity? {
            if let quota {
                let canonicalKey = QuotaParser.canonicalKey(for: quota.canonicalKey)
                return normalizedActiveIncidents(from: providerSeverities)[canonicalKey]
            }
            return placeholderIncidentSeverity(mode: mode, providerSeverities: providerSeverities)
        }

        static func normalizedActiveIncidents(
            from providerSeverities: [String: ProviderServiceSeverity]
        ) -> [String: ProviderServiceSeverity] {
            var incidents: [String: ProviderServiceSeverity] = [:]
            for (rawKey, severity) in providerSeverities where severity.isIncident {
                let key = QuotaParser.canonicalKey(for: rawKey)
                if let existing = incidents[key] {
                    incidents[key] = max(existing, severity)
                } else {
                    incidents[key] = severity
                }
            }
            return incidents
        }

        @ViewBuilder
        func outageBadge(for severity: ProviderServiceSeverity, colorScheme: ColorScheme) -> some View {
            if let shapeKind = Self.outageBadgeShape(for: severity) {
                let fill = SharedQuotaColors.outageColor(for: severity, colorScheme: colorScheme)
                let stroke = colorScheme == .dark ? Color.black.opacity(0.8) : Color.white.opacity(0.95)
                OutageBadgeShape(kind: shapeKind)
                    .fill(fill)
                    .overlay {
                        OutageBadgeShape(kind: shapeKind)
                            .stroke(
                                stroke,
                                style: StrokeStyle(lineWidth: Self.outageBadgeStrokeWidth, lineJoin: .round)
                            )
                    }
                    .frame(width: Self.outageBadgeSize, height: Self.outageBadgeSize)
                    .offset(x: Self.outageBadgeOffset.width, y: Self.outageBadgeOffset.height)
                    .opacity(Self.outageBadgeOpacity)
            }
        }

        @ViewBuilder
        func unpinnedOverflowBadge(
            for summary: UnpinnedIncidentSummary,
            colorScheme: ColorScheme
        ) -> some View {
            if let shapeKind = Self.outageBadgeShape(for: summary.highestSeverity) {
                let fill = SharedQuotaColors.outageColor(for: summary.highestSeverity, colorScheme: colorScheme)
                let stroke = colorScheme == .dark ? Color.black.opacity(0.8) : Color.white.opacity(0.95)
                OutageBadgeShape(kind: shapeKind)
                    .fill(fill)
                    .overlay {
                        OutageBadgeShape(kind: shapeKind)
                            .stroke(
                                stroke,
                                style: StrokeStyle(lineWidth: Self.outageBadgeStrokeWidth, lineJoin: .round)
                            )
                    }
                    .frame(width: Self.overflowBadgeSize, height: Self.overflowBadgeSize)
                    .overlay(alignment: .bottomTrailing) {
                        if summary.count > 1 {
                            Circle()
                                .fill(fill)
                                .frame(width: 2.5, height: 2.5)
                                .overlay {
                                    Circle()
                                        .stroke(stroke, lineWidth: 0.7)
                                }
                                .offset(x: 1.4, y: 1.2)
                        }
                    }
                    .opacity(Self.outageBadgeOpacity)
            }
        }
    }
#endif
