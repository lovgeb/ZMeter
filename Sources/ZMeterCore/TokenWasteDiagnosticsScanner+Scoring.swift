import Foundation

extension TokenWasteDiagnosticsScanner {
    func sortFindings(_ findings: [TokenWasteFinding]) -> [TokenWasteFinding] {
        findings.sorted { lhs, rhs in
            if lhs.severity != rhs.severity {
                return lhs.severity > rhs.severity
            }
            if abs(lhs.estimatedSavingsUSD - rhs.estimatedSavingsUSD) > 1e-6 {
                return lhs.estimatedSavingsUSD > rhs.estimatedSavingsUSD
            }
            if lhs.estimatedWastedTokens != rhs.estimatedWastedTokens {
                return lhs.estimatedWastedTokens > rhs.estimatedWastedTokens
            }
            return lhs.id < rhs.id
        }
    }

    func computeHealthScore(
        findings: [TokenWasteFinding],
        totalSpendUSD: Double,
        totalSavingsUSD: Double
    ) -> Int {
        guard !findings.isEmpty else { return 100 }
        var penalty = 0
        for finding in findings {
            switch finding.severity {
            case .high:
                penalty += 14
            case .medium:
                penalty += 7
            case .low:
                penalty += 3
            }
        }
        if totalSpendUSD > 0.01, totalSavingsUSD > 0 {
            let wasteRatio = min(1.0, totalSavingsUSD / totalSpendUSD)
            penalty += Int((wasteRatio * 20.0).rounded())
        }
        return max(0, min(100, 100 - penalty))
    }
}
