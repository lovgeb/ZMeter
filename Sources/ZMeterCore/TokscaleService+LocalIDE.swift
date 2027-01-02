import Foundation

public extension TokscaleService {
    /// Reads current local IDE quota status metadata without performing network I/O.
    func readLocalIDEQuotaStatus(forProvider rawProviderKey: String) -> LocalIDEQuotaMetadata? {
        let key = ProviderCatalog.normalizeProviderKey(rawProviderKey)
        let currentTime = now()
        switch key {
        case "windsurf":
            guard let dbURL = windsurfStateDBURL else {
                return LocalIDEQuotaMetadata(
                    providerKey: "windsurf",
                    sourcePath: WindsurfLocalQuotaReader.defaultStateDBURL.path(percentEncoded: false),
                    lastReadAt: currentTime,
                    state: .missing
                )
            }
            return WindsurfLocalQuotaReader.readQuota(at: dbURL, now: currentTime).metadata
        case "jetbrains-ai":
            guard let configRoots = jetBrainsConfigRoots else {
                return LocalIDEQuotaMetadata(
                    providerKey: "jetbrains-ai",
                    sourcePath: nil,
                    lastReadAt: currentTime,
                    state: .missing
                )
            }
            return JetBrainsAIQuotaReader.readQuota(
                configRoots: configRoots,
                logRoots: jetBrainsLogRoots ?? [],
                now: currentTime
            ).metadata
        default:
            return nil
        }
    }
}

extension TokscaleService {
    func pollLocalIDEQuotas() -> [(provider: String, result: Result<[ProviderQuota], Error>)] {
        var results: [(provider: String, result: Result<[ProviderQuota], Error>)] = []
        let currentTime = now()

        if let dbURL = windsurfStateDBURL {
            switch WindsurfLocalQuotaReader.readQuota(at: dbURL, now: currentTime) {
            case let .quota(quota, _):
                results.append((provider: "windsurf", result: .success([quota])))
            case .missing:
                break
            case .encrypted:
                ZMeterLogger.shared.info(
                    "Windsurf local quota state is encrypted; skipping without Keychain prompt",
                    category: "quota",
                    stage: "local_ide:windsurf"
                )
            case let .unreadable(meta):
                ZMeterLogger.shared.info(
                    "Windsurf local quota state unreadable: \(meta.state)",
                    category: "quota",
                    stage: "local_ide:windsurf"
                )
            }
        }

        if let configRoots = jetBrainsConfigRoots {
            switch JetBrainsAIQuotaReader.readQuota(
                configRoots: configRoots,
                logRoots: jetBrainsLogRoots ?? [],
                now: currentTime
            ) {
            case let .quota(quota, _):
                results.append((provider: "jetbrains-ai", result: .success([quota])))
            case .missing:
                break
            case let .unreadable(meta):
                ZMeterLogger.shared.info(
                    "JetBrains AI local quota XML unreadable: \(meta.state)",
                    category: "quota",
                    stage: "local_ide:jetbrains-ai"
                )
            }
        }

        return results
    }

    func runLocalIDEProbe(providerKey: String) -> Result<ProviderConnectionProbeResult, Error> {
        let currentTime = now()
        switch providerKey {
        case "windsurf":
            return runWindsurfLocalProbe(now: currentTime)
        case "jetbrains-ai":
            return runJetBrainsLocalProbe(now: currentTime)
        default:
            return .failure(ProviderConnectionTestError.missingCredential)
        }
    }

    private func runWindsurfLocalProbe(now currentTime: Date) -> Result<ProviderConnectionProbeResult, Error> {
        WindsurfLocalQuotaReader.invalidateCache()
        let dbURL = windsurfStateDBURL ?? WindsurfLocalQuotaReader.defaultStateDBURL
        switch WindsurfLocalQuotaReader.readQuota(at: dbURL, now: currentTime) {
        case let .quota(quota, _):
            return .success(ProviderConnectionProbeResult(
                providerKey: "windsurf",
                source: .localConfig,
                status: .connectedWithQuota,
                quotas: [quota]
            ))
        case .missing:
            return .failure(LocalIDEQuotaError.missing(providerKey: "windsurf"))
        case .encrypted:
            return .failure(LocalIDEQuotaError.encrypted(providerKey: "windsurf"))
        case let .unreadable(meta):
            let detail = if case let .unreadable(reason) = meta.state { reason } else { "" }
            return .failure(LocalIDEQuotaError.unreadable(providerKey: "windsurf", detail: detail))
        }
    }

    private func runJetBrainsLocalProbe(now currentTime: Date) -> Result<ProviderConnectionProbeResult, Error> {
        let configRoots = jetBrainsConfigRoots ?? JetBrainsAIQuotaReader.defaultConfigRoots
        let logRoots = jetBrainsLogRoots ?? JetBrainsAIQuotaReader.defaultLogRoots
        switch JetBrainsAIQuotaReader.readQuota(configRoots: configRoots, logRoots: logRoots, now: currentTime) {
        case let .quota(quota, _):
            return .success(ProviderConnectionProbeResult(
                providerKey: "jetbrains-ai",
                source: .localConfig,
                status: .connectedWithQuota,
                quotas: [quota]
            ))
        case .missing:
            return .failure(LocalIDEQuotaError.missing(providerKey: "jetbrains-ai"))
        case let .unreadable(meta):
            let detail = if case let .unreadable(reason) = meta.state { reason } else { "" }
            return .failure(LocalIDEQuotaError.unreadable(providerKey: "jetbrains-ai", detail: detail))
        }
    }
}
