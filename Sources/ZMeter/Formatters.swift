import Foundation

enum Fmt {
    static func tokens(_ n: Int) -> String {
        let d = Double(n)
        switch n {
        case ..<1_000: return "\(n)"
        case ..<1_000_000: return String(format: "%.1fK", d / 1_000)
        case 1_000_000..<100_000_000: return String(format: "%.1fM", d / 1_000_000)
        case 100_000_000..<1_000_000_000: return String(format: "%.0fM", d / 1_000_000)
        default: return String(format: "%.2fB", d / 1_000_000_000)
        }
    }

    static func cost(_ c: Double) -> String {
        switch c {
        case ..<0.005: return "$0"
        case ..<10: return String(format: "$%.2f", c)
        case ..<100: return String(format: "$%.0f", c)
        case ..<1_000: return String(format: "$%.0f", c)
        case ..<1_000_000: return String(format: "$%.1fK", c / 1_000)
        default: return String(format: "$%.1fM", c / 1_000_000)
        }
    }
}
