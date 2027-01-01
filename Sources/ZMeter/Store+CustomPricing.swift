import AppKit
import Foundation
import ZMeterCore

@MainActor
extension Store {
    /// Inline diagnostic notice surfaced when creating, writing, or opening `custom-pricing.json` fails.
    struct CustomPricingFileNotice: Equatable, Sendable {
        let message: String
        let canRevealInFinder: Bool

        init(message: String, canRevealInFinder: Bool = true) {
            self.message = message
            self.canRevealInFinder = canRevealInFinder
        }
    }

    var customPricingFileNotice: CustomPricingFileNotice? {
        get { usageStore.customPricingFileNotice }
        set { usageStore.customPricingFileNotice = newValue }
    }

    var customPricingFileRevealer: ([URL]) -> Void {
        get { usageStore.customPricingFileRevealer }
        set { usageStore.customPricingFileRevealer = newValue }
    }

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
                if !notifyIfChangedOnly {
                    self.customPricingFileNotice = nil
                }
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
    /// on `@MainActor`. Captures preparation and open failures into `customPricingFileNotice`.
    func openCustomPricingFile() {
        customPricingFileNotice = nil
        let fileURL = customPricingFileURL
        let directoryURL = customPricingDirectoryURL
        let preparer = customPricingFilePreparer
        utilityQueue.async { [weak self] in
            let prepareResult: Result<Bool, Error>
            do {
                prepareResult = .success(try preparer(fileURL, directoryURL))
            } catch {
                prepareResult = .failure(error)
            }
            DispatchQueue.main.async {
                guard let self else { return }
                switch prepareResult {
                case let .success(createdStarterFile):
                    if createdStarterFile {
                        self.reloadCustomPricing()
                    }
                    let opened = self.customPricingFileOpener(fileURL)
                    if !opened {
                        let message = L("Could not open custom-pricing.json with the default editor.")
                        self.customPricingFileNotice = CustomPricingFileNotice(
                            message: message,
                            canRevealInFinder: true
                        )
                        ZMeterLogger.shared.warning(
                            "Failed to open custom-pricing.json with default editor",
                            category: "pricing"
                        )
                    }
                case let .failure(error):
                    let redactedReason = ZMeterLogger.redact(error.localizedDescription)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    let message = String(
                        format: L("Could not create custom-pricing.json: %@"),
                        redactedReason.isEmpty ? L("Unreadable or disallowed file") : redactedReason
                    )
                    self.customPricingFileNotice = CustomPricingFileNotice(
                        message: message,
                        canRevealInFinder: true
                    )
                    ZMeterLogger.shared.warning(
                        "Failed to prepare custom-pricing.json: \(redactedReason)",
                        category: "pricing"
                    )
                }
            }
        }
    }

    /// Reveals `custom-pricing.json` in Finder (falling back to its parent directory when the file does not exist).
    func revealCustomPricingFileInFinder() {
        let filePath = customPricingFileURL.path(percentEncoded: false)
        if FileManager.default.fileExists(atPath: filePath) {
            customPricingFileRevealer([customPricingFileURL])
        } else {
            customPricingFileRevealer([customPricingDirectoryURL])
        }
    }

    func dismissCustomPricingFileNotice() {
        customPricingFileNotice = nil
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

    nonisolated static func prepareCustomPricingFileThrowing(
        fileURL: URL,
        directoryURL: URL
    ) throws -> Bool {
        let fileManager = FileManager.default
        let filePath = fileURL.path(percentEncoded: false)
        try fileManager.createDirectory(
            at: directoryURL,
            withIntermediateDirectories: true
        )
        guard !fileManager.fileExists(atPath: filePath) else { return false }
        let templateData = Data((LocalPricingResolver.starterTemplateJSON + "\n").utf8)
        try templateData.write(to: fileURL, options: .atomic)
        return true
    }

    nonisolated static func defaultPrepareCustomPricingFile(
        fileURL: URL,
        directoryURL: URL
    ) -> Bool {
        (try? prepareCustomPricingFileThrowing(fileURL: fileURL, directoryURL: directoryURL)) ?? false
    }
}
