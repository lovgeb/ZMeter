import Combine
import Foundation
import ZMeterCore

@MainActor
extension SessionExplorerViewModel {
    func installOptimizeStateSubscriptions() {
        state.$mode.dropFirst().removeDuplicates()
            .sink { [weak self] value in
                guard let self, value == .optimize, !self.state.isBatchUpdating else { return }
                scanOptimizeDiagnosticsIfNeeded()
            }
            .store(in: &stateCancellables)

        state.$optimizeTimeWindow.dropFirst().removeDuplicates()
            .sink { [weak self] _ in
                guard let self, !self.state.isBatchUpdating, state.mode == .optimize else { return }
                scanOptimizeDiagnosticsIfNeeded()
            }
            .store(in: &stateCancellables)
    }

    func scanOptimizeDiagnosticsIfNeeded() {
        guard state.mode == .optimize else { return }
        let window = state.optimizeTimeWindow
        if let report = optimizeReport, report.timeWindow == window, !isScanningOptimize {
            return
        }
        runOptimizeDiagnosticsScan(timeWindow: window)
    }

    func rescanOptimizeDiagnostics() {
        runOptimizeDiagnosticsScan(timeWindow: state.optimizeTimeWindow)
    }

    func runOptimizeDiagnosticsScan(timeWindow: TokenWasteTimeWindow) {
        optimizeScanGeneration &+= 1
        let generation = optimizeScanGeneration
        isScanningOptimize = true
        let pricingResolver = store?.localPricingResolver ?? LocalPricingResolver()

        diagnosticsScanner.scan(
            timeWindow: timeWindow,
            pricingResolver: pricingResolver
        ) { [weak self] report in
            DispatchQueue.main.async {
                guard let self, self.isBound, self.optimizeScanGeneration == generation else { return }
                self.optimizeReport = report
                self.isScanningOptimize = false
            }
        }
    }
}
