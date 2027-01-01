import Foundation
import ZMeterCore

extension Store {
    @discardableResult
    func setNetworkProxyURL(_ rawValue: String?) -> Result<String?, NetworkProxyValidationError> {
        switch NetworkProxyConfiguration.parse(rawValue) {
        case let .success(endpoint):
            let normalized = endpoint?.normalizedURLString
            var next = quotaSettings
            next.setNetworkProxyURL(normalized)
            applyQuotaSettings(next)
            return .success(normalized)
        case let .failure(error):
            return .failure(error)
        }
    }
}
