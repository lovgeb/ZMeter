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

    var modelPricingCatalog: ModelPricingCatalog? {
        get { usageStore.modelPricingCatalog }
        set { usageStore.modelPricingCatalog = newValue }
    }

    var autoSyncPricingCatalog: Bool {
        get { usageStore.autoSyncPricingCatalog }
        set { usageStore.autoSyncPricingCatalog = newValue }
    }

    var isSyncingPricingCatalog: Bool {
        get { usageStore.isSyncingPricingCatalog }
        set { usageStore.isSyncingPricingCatalog = newValue }
    }

    var pricingCatalogSyncFailure: ModelPricingCatalogSyncFailure? {
        get { usageStore.pricingCatalogSyncFailure }
        set { usageStore.pricingCatalogSyncFailure = newValue }
    }

    func refreshBackgroundPricingMetadata() {
        maybeRefreshExchangeRates(force: false)
        maybeRefreshModelPricingCatalog(reason: .automatic)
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
                useBundledFallback: localPricingResolver.useBundledFallback,
                remoteCatalog: localPricingResolver.remoteCatalog
            )
        }
        reloadCustomPricing()
    }

    /// Enables or disables automatic background syncing of `models.dev/api.json`.
    /// Manual "Sync now" remains available even when automatic syncing is disabled.
    func setAutoSyncPricingCatalog(_ enabled: Bool) {
        LocalPricingPersistence.saveAutoSyncPricingCatalog(enabled, to: defaults)
        autoSyncPricingCatalog = enabled
        if enabled {
            maybeRefreshModelPricingCatalog(reason: .automatic)
        }
        onUpdate?()
    }

    /// Forces an immediate conditional sync of `models.dev/api.json` regardless of
    /// auto-sync setting, 24-hour cache TTL, or 15-minute unpriced-model cooldown.
    func syncPricingCatalogNow() {
        maybeRefreshModelPricingCatalog(reason: .manual)
    }

    func dismissPricingCatalogSyncFailure() {
        pricingCatalogSyncFailure = nil
    }

    /// Refreshes `models.dev/api.json` asynchronously off `@MainActor`.
    /// Automatic and unpriced-model triggers honor `autoSyncPricingCatalog`, the 24-hour TTL,
    /// and the 15-minute unpriced-model cooldown. Unchanged HTTP 304 responses update freshness
    /// metadata without triggering snapshot rebuilds or session-index rescans.
    func maybeRefreshModelPricingCatalog(reason: ModelPricingCatalogRefreshReason = .automatic) {
        guard !isSyncingPricingCatalog else { return }
        let currentNow = now()
        switch reason {
        case .automatic:
            guard autoSyncPricingCatalog else { return }
            if let cached = modelPricingCatalog, !cached.isStale(now: currentNow) {
                return
            }
        case .unpricedModel:
            guard autoSyncPricingCatalog else { return }
            if modelPricingCatalogStore.isUnpricedModelRefreshInCooldown(now: currentNow) {
                return
            }
        case .manual:
            pricingCatalogSyncFailure = nil
        }

        isSyncingPricingCatalog = true
        let catalogStore = modelPricingCatalogStore
        pricingCatalogSyncTask?.cancel()
        pricingCatalogSyncTask = Task { [weak self] in
            let result = await catalogStore.refreshIfNeeded(reason: reason, now: currentNow)
            guard !Task.isCancelled else { return }
            self?.applyModelPricingCatalogRefreshResult(
                result,
                surfaceFailure: reason == .manual || result.failure != nil
            )
        }
    }

    func applyModelPricingCatalogRefreshResult(
        _ result: ModelPricingCatalogRefreshResult,
        surfaceFailure: Bool = true
    ) {
        isSyncingPricingCatalog = false
        if let failure = result.failure {
            if surfaceFailure {
                pricingCatalogSyncFailure = failure
            }
        } else if !result.wasSkipped {
            pricingCatalogSyncFailure = nil
        }

        let previousFingerprint = localPricingResolver.pricingFingerprint
        let previousCatalog = modelPricingCatalog
        if let updatedCatalog = result.catalog {
            modelPricingCatalog = updatedCatalog
            localPricingResolver = localPricingResolver.withRemoteCatalog(updatedCatalog)
        }
        let nextFingerprint = localPricingResolver.pricingFingerprint

        if nextFingerprint != previousFingerprint {
            periodSubscriptionSummaryCache.invalidate()
            rebuildSnapshotForPricingChange()
            if sessionIndexLastRefreshedAt != nil {
                refreshSessionIndex(forceFullScan: false)
            }
            onUpdate?()
        } else if modelPricingCatalog != previousCatalog || result.failure != nil {
            onUpdate?()
        }
    }

    /// Reloads `custom-pricing.json` from Application Support (and hydrates the cached `models.dev`
    /// catalog when not yet loaded) on a background utility queue, then recalculates on `@MainActor`.
    func reloadCustomPricing(notifyIfChangedOnly: Bool = false) {
        localPricingRevision &+= 1
        let revision = localPricingRevision
        let fileURL = customPricingFileURL
        let directoryURL = customPricingDirectoryURL
        let autoZero = LocalPricingPersistence.loadAutoPriceLocalModels(from: defaults)
        let loader = customPricingLoader
        let existingCatalog = modelPricingCatalog
        let catalogStore = modelPricingCatalogStore
        utilityQueue.async { [weak self] in
            let cachedCatalog = existingCatalog ?? catalogStore.loadCached()
            let loaded = loader(fileURL, directoryURL, autoZero).withRemoteCatalog(cachedCatalog)
            DispatchQueue.main.async {
                guard let self, revision == self.localPricingRevision else { return }
                if !notifyIfChangedOnly {
                    self.customPricingFileNotice = nil
                }
                if self.modelPricingCatalog == nil, let cachedCatalog {
                    self.modelPricingCatalog = cachedCatalog
                }
                let previousFingerprint = self.localPricingResolver.pricingFingerprint
                let changed = self.localPricingResolver != loaded
                if changed {
                    self.localPricingResolver = loaded
                }
                guard changed || !notifyIfChangedOnly else { return }
                let fingerprintChanged = self.localPricingResolver.pricingFingerprint != previousFingerprint
                if fingerprintChanged || !notifyIfChangedOnly {
                    self.periodSubscriptionSummaryCache.invalidate()
                    self.rebuildSnapshotForPricingChange()
                    if !notifyIfChangedOnly || self.sessionIndexLastRefreshedAt != nil {
                        self.refreshSessionIndex(forceFullScan: false)
                    }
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
                prepareResult = try .success(preparer(fileURL, directoryURL))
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
