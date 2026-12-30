import Foundation

/// Layout mode for rendering multiple providers in the macOS menu bar.
public enum StatusBarLayoutMode: String, Codable, CaseIterable, Identifiable, Equatable, Hashable, Sendable {
    case mergedHorizontal
    case mergedStacked
    case separateItems

    public var id: String { rawValue }
}

public extension QuotaDisplaySettings {
    mutating func setStatusBarLayoutMode(_ mode: StatusBarLayoutMode) {
        statusBarLayoutMode = mode
    }
}
