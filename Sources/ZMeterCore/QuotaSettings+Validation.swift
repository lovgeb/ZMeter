import Foundation

public extension QuotaDisplaySettings {
    static func sanitizeKeepAwakeCooldown(_ value: Int) -> Int {
        keepAwakeCooldownPresets.contains(value) ? value : defaultKeepAwakeCooldownMinutes
    }

    static func sanitizeLocalAPIPort(_ value: Int) -> Int {
        (minLocalAPIPort ... maxLocalAPIPort).contains(value) ? value : defaultLocalAPIPort
    }

    static func parseLocalAPIPort(_ raw: String) -> Int? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let isASCIIDigits = !trimmed.isEmpty && trimmed.allSatisfy { $0.isASCII && $0.isNumber }
        guard isASCIIDigits, let parsed = Int(trimmed) else { return nil }
        return (minLocalAPIPort ... maxLocalAPIPort).contains(parsed) ? parsed : nil
    }
}
