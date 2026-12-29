import Foundation

/// How quota reset times are formatted across menu bar, popover, tooltips, and widgets.
public enum ResetTimeDisplayStyle: String, Codable, CaseIterable, Identifiable, Equatable, Hashable, Sendable {
    case countdown
    case clockTime
    case countdownAndClock

    public var id: String { rawValue }

    public var displaysCountdown: Bool {
        self == .countdown || self == .countdownAndClock
    }

    public var shortTitle: String {
        displayTitle()
    }

    public func displayTitle(chinese: Bool = prefersChinese) -> String {
        switch self {
        case .countdown: L("Countdown", chinese: chinese)
        case .clockTime: L("Clock", chinese: chinese)
        case .countdownAndClock: L("Both", chinese: chinese)
        }
    }
}
