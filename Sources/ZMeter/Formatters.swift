import Foundation

enum Fmt {
    static func tokens(_ n: Int) -> String {
        let d = Double(n)
        switch n {
        case ..<1000: return "\(n)"
        case ..<1_000_000: return String(format: "%.1fK", d / 1000)
        case 1_000_000 ..< 100_000_000: return String(format: "%.1fM", d / 1_000_000)
        case 100_000_000 ..< 1_000_000_000: return String(format: "%.0fM", d / 1_000_000)
        default: return String(format: "%.2fB", d / 1_000_000_000)
        }
    }
}
