import Foundation

/// How the menu bar selects which quota provider(s) and window to display.
public enum StatusBarQuotaSourceMode: String, Codable, CaseIterable, Identifiable, Equatable, Hashable, Sendable {
    case pinned
    case autoLimiting
    case frontmostApp

    public var id: String { rawValue }
}
