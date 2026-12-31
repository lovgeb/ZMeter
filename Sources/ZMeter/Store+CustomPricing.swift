import AppKit
import Foundation
import ZMeterCore

@MainActor
extension Store {
    /// Whether local inference providers and open-weight models are automatically priced at `$0.00`.
    var autoPriceLocalModels: Bool {
        localPricingResolver.autoPriceLocalModels
    }

    /// Updates the auto-`$0` local-model pricing preference, reloads the pricing resolver
    /// asynchronously on a background utility queue, and recalculates the active snapshot.
    func setAutoPriceLocalModels(_ enabled: Bool) {
        LocalPricingPersistence.saveAutoPriceLocalModels(enabled, to: defaults)
        if localPricingResolver.autoPriceLocalModels != enabled {
            localPricingResolver = LocalPricingResolver(
                customRates: localPricingResolver.customRates,
                autoPriceLocalModels: enabled,
                overlayStatus: localPricingResolver.overlayStatus,
                useBundledFallback: localPricingResolver.useBundledFallback
            )
        }
        reloadCustomPricing()
    }

    /// Reloads `custom-pricing.json` from Application Support on a background utility queue
    /// and recalculates the active snapshot on `@MainActor`.
    func reloadCustomPricing(notifyIfChangedOnly: Bool = false) {
        localPricingRevision &+= 1
        let revision = localPricingRevision
        let fileURL = customPricingFileURL
        let directoryURL = customPricingDirectoryURL
        let autoZero = LocalPricingPersistence.loadAutoPriceLocalModels(from: defaults)
        let loader = customPricingLoader
        utilityQueue.async { [weak self] in
            let loaded = loader(fileURL, directoryURL, autoZero)
            DispatchQueue.main.async {
                guard let self, revision == self.localPricingRevision else { return }
                let changed = self.localPricingResolver != loaded
                if changed {
                    self.localPricingResolver = loaded
                }
                guard changed || !notifyIfChangedOnly else { return }
                self.periodSubscriptionSummaryCache.invalidate()
                self.rebuildSnapshotForPricingChange()
                if !notifyIfChangedOnly || self.sessionIndexLastRefreshedAt != nil {
                    self.refreshSessionIndex(forceFullScan: false)
                }
                self.onUpdate?()
            }
        }
    }

    /// Ensures `custom-pricing.json` exists under Application Support on a background utility
    /// queue (seeding a starter template when missing) and opens it with the default editor
    /// on `@MainActor`.
    func openCustomPricingFile() {
        let fileURL = customPricingFileURL
        let directoryURL = customPricingDirectoryURL
        let preparer = customPricingFilePreparer
        utilityQueue.async { [weak self] in
            let createdStarterFile = preparer(fileURL, directoryURL)
            DispatchQueue.main.async {
                guard let self else { return }
                if createdStarterFile {
                    self.reloadCustomPricing()
                }
                _ = self.customPricingFileOpener(fileURL)
            }
        }
    }

    nonisolated static func defaultLoadCustomPricing(
        fileURL: URL,
        directoryURL: URL,
        autoPriceLocalModels: Bool
    ) -> LocalPricingResolver {
        LocalPricingResolver.load(
            from: fileURL,
            allowedDirectory: directoryURL,
            autoPriceLocalModels: autoPriceLocalModels
        )
    }

    nonisolated static func defaultPrepareCustomPricingFile(
        fileURL: URL,
        directoryURL: URL
    ) -> Bool {
        let fileManager = FileManager.default
        let filePath = fileURL.path(percentEncoded: false)
        try? fileManager.createDirectory(
            at: directoryURL,
            withIntermediateDirectories: true
        )
        guard !fileManager.fileExists(atPath: filePath) else { return false }
        let templateData = Data((LocalPricingResolver.starterTemplateJSON + "\n").utf8)
        try? templateData.write(to: fileURL, options: .atomic)
        return true
    }
}
