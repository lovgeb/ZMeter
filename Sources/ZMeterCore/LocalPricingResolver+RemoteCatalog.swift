import Foundation

public extension LocalPricingPersistence {
    static func loadAutoSyncPricingCatalog(
        from defaults: UserDefaults = ZMeterDefaults.shared
    ) -> Bool {
        guard defaults.object(forKey: autoSyncPricingCatalogKey) != nil else {
            return true
        }
        return defaults.bool(forKey: autoSyncPricingCatalogKey)
    }

    static func saveAutoSyncPricingCatalog(
        _ enabled: Bool,
        to defaults: UserDefaults = ZMeterDefaults.shared
    ) {
        defaults.set(enabled, forKey: autoSyncPricingCatalogKey)
    }
}

public extension LocalPricingResolver {
    /// Matches rates from the cached `models.dev` catalog using the same key-priority ladder
    /// as `matchCustomRate`.
    func matchRemoteCatalogRate(
        providerId: String?,
        client: String,
        rawModelId: String,
        canonicalModel: String
    ) -> TokenPricingRate? {
        guard let rates = remoteCatalog?.rates, !rates.isEmpty else { return nil }
        return matchRate(
            in: rates,
            providerId: providerId,
            client: client,
            rawModelId: rawModelId,
            canonicalModel: canonicalModel
        )
    }

    /// Returns `true` when any normalized usage row with tokens has no resolved USD cost
    /// and is not a local zero-cost model.
    func hasUnpricedCloudRow(in days: [NormalizedDay]) -> Bool {
        for day in days {
            for row in day.rows where row.tokens.total > 0 {
                if let cost = row.cost, cost.isFinite, cost >= 0 {
                    continue
                }
                if isLocalZeroCostRow(
                    providerId: row.providerId,
                    client: row.client,
                    rawModelId: row.rawModelId,
                    canonicalModel: row.canonicalModel
                ) {
                    continue
                }
                return true
            }
        }
        return false
    }

    /// Returns a copy of this resolver with `remoteCatalog` updated while preserving local settings.
    func withRemoteCatalog(_ catalog: ModelPricingCatalog?) -> LocalPricingResolver {
        LocalPricingResolver(
            customRates: customRates,
            autoPriceLocalModels: autoPriceLocalModels,
            overlayStatus: overlayStatus,
            useBundledFallback: useBundledFallback,
            remoteCatalog: catalog
        )
    }
}

extension LocalPricingResolver {
    func candidateKeys(
        provider: String,
        client: String,
        rawModel: String,
        canonicalModel: String
    ) -> [String] {
        var keys: [String] = []
        if !provider.isEmpty {
            keys.append("\(provider)/\(rawModel)")
            keys.append("\(provider)/\(canonicalModel)")
        }
        if rawModel.contains("/") {
            keys.append(rawModel)
        }
        if !client.isEmpty {
            keys.append("\(client)/\(rawModel)")
            keys.append("\(client)/\(canonicalModel)")
        }
        keys.append(rawModel)
        keys.append(canonicalModel)
        return keys
    }
}
