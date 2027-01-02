import Foundation
import ZMeterCore

extension SessionExplorerViewModel {
    static func computeAvailableAgents(in sessions: [IndexedSession]) -> [String] {
        var totals: [String: Double] = [:]
        for session in sessions {
            totals[session.agentID, default: 0] += session.estimatedCostUSD + Double(session.totalTokens) * 1e-9
        }
        return totals
            .sorted { $0.value > $1.value }
            .prefix(5)
            .map(\.key)
    }

    static func computeAvailableModels(in sessions: [IndexedSession]) -> [String] {
        var totals: [String: Int] = [:]
        for session in sessions {
            totals[session.primaryModel, default: 0] = totals[session.primaryModel, default: 0]
                .addingSaturating(session.totalTokens)
        }
        return totals
            .sorted { $0.value > $1.value }
            .prefix(12)
            .map(\.key)
    }
}
