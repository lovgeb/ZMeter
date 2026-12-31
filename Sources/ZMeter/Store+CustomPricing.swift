import AppKit
import Foundation
import ZMeterCore

@MainActor
extension Store {
    /// Whether local inference providers and open-weight models are automatically priced at `$0.00`.
    var autoPriceLocalModels: Bool {
        localPricingResolver.autoPriceLocalModels
    }

    /// Updates the auto-`$0` local-model pricing preference, reloads the pricing resolver,
    /// and recalculates the active snapshot.
    func setAutoPriceLocalModels(_ enabled: Bool) {
        LocalPricingPersistence.saveAutoPriceLocalModels(enabled, to: defaults)
        reloadCustomPricing()
    }

    /// Reloads `custom-pricing.json` from Application Support and recalculates the active snapshot.
    func reloadCustomPricing() {
        let autoZero = LocalPricingPersistence.loadAutoPriceLocalModels(from: defaults)
        localPricingResolver = LocalPricingResolver.load(
            from: customPricingFileURL,
            allowedDirectory: customPricingDirectoryURL,
            autoPriceLocalModels: autoZero
        )
        periodSubscriptionSummaryCache.invalidate()
        rebuildSnapshotForPricingChange()
        refreshSessionIndex(forceFullScan: false)
        onUpdate?()
    }

    /// Ensures `custom-pricing.json` exists under Application Support (seeding a starter
    /// template when missing) and opens it with the user's default editor.
    func openCustomPricingFile() {
        let fileManager = FileManager.default
        let filePath = customPricingFileURL.path(percentEncoded: false)
        try? fileManager.createDirectory(
            at: customPricingDirectoryURL,
            withIntermediateDirectories: true
        )
        if !fileManager.fileExists(atPath: filePath) {
            let templateData = Data((LocalPricingResolver.starterTemplateJSON + "\n").utf8)
            try? templateData.write(to: customPricingFileURL, options: .atomic)
            reloadCustomPricing()
        }
        NSWorkspace.shared.open(customPricingFileURL)
    }
}
