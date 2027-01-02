import Foundation
import ZMeterCore

extension Store {
    var settingsNetworkProxyDraft: String? {
        get { settingsStore.settingsNetworkProxyDraft }
        set { settingsStore.settingsNetworkProxyDraft = newValue }
    }

    var networkProxyProbeState: NetworkProxyProbeState {
        get { settingsStore.networkProxyProbeState }
        set { settingsStore.networkProxyProbeState = newValue }
    }

    var savedNetworkProxyURL: String {
        quotaSettings.networkProxyURL ?? ""
    }

    var networkProxyInput: String {
        settingsNetworkProxyDraft ?? savedNetworkProxyURL
    }

    var hasUnsavedNetworkProxyDraft: Bool {
        guard let draft = settingsNetworkProxyDraft else { return false }
        return draft.trimmingCharacters(in: .whitespacesAndNewlines) != savedNetworkProxyURL
    }

    var hasUnsavedGeneralDrafts: Bool {
        hasUnsavedNetworkProxyDraft
    }

    func setNetworkProxyDraft(_ rawValue: String) {
        let nextDraft: String? = (rawValue == savedNetworkProxyURL) ? nil : rawValue
        if settingsNetworkProxyDraft != nextDraft {
            settingsNetworkProxyDraft = nextDraft
        }
        cancelNetworkProxyProbe()
        if networkProxyProbeState != .idle {
            networkProxyProbeState = .idle
        }
    }

    func cancelNetworkProxyProbe() {
        networkProxyProbeGeneration &+= 1
        networkProxyProbeTask?.cancel()
        networkProxyProbeTask = nil
    }

    func testNetworkProxyDraft() {
        cancelNetworkProxyProbe()
        let rawValue = networkProxyInput
        switch NetworkProxyConfiguration.parse(rawValue) {
        case let .success(endpoint):
            guard let endpoint else {
                networkProxyProbeState = .idle
                return
            }
            let generation = networkProxyProbeGeneration
            let runner = networkProxyProbeRunner
            networkProxyProbeState = .probing
            networkProxyProbeTask = Task { @MainActor [weak self] in
                let result = await runner(endpoint)
                guard let self, !Task.isCancelled, networkProxyProbeGeneration == generation else {
                    return
                }
                networkProxyProbeTask = nil
                switch result {
                case let .reachable(latencyMs):
                    networkProxyProbeState = .reachable(latencyMilliseconds: latencyMs)
                case let .unreachable(failure):
                    networkProxyProbeState = .failed(failure.localizedDescription())
                }
            }
        case let .failure(error):
            networkProxyProbeState = .failed(error.localizedDescription())
        }
    }

    func clearNetworkProxyInput() {
        cancelNetworkProxyProbe()
        if savedNetworkProxyURL.isEmpty {
            settingsNetworkProxyDraft = nil
            networkProxyProbeState = .idle
        } else {
            _ = setNetworkProxyURL(nil)
        }
    }

    @discardableResult
    func setNetworkProxyURL(_ rawValue: String?) -> Result<String?, NetworkProxyValidationError> {
        cancelNetworkProxyProbe()
        switch NetworkProxyConfiguration.parse(rawValue) {
        case let .success(endpoint):
            let previous = quotaSettings.networkProxyURL
            let normalized = endpoint?.normalizedURLString
            settingsNetworkProxyDraft = nil
            networkProxyProbeState = .idle
            var next = quotaSettings
            next.setNetworkProxyURL(normalized)
            applyQuotaSettings(next)
            if normalized != previous {
                refresh(force: true)
            }
            return .success(normalized)
        case let .failure(error):
            networkProxyProbeState = .failed(error.localizedDescription())
            return .failure(error)
        }
    }
}
