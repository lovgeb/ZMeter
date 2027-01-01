import Foundation

/// Typed failure reason returned when fetching or decoding daily USD-base FX rates fails.
public enum ExchangeRateRefreshFailure: Error, Equatable, Hashable, Sendable {
    case offline
    case timedOut
    case httpStatus(Int)
    case invalidPayload
    case requestFailed

    public static func from(_ error: Error) -> ExchangeRateRefreshFailure {
        if let failure = error as? ExchangeRateRefreshFailure {
            return failure
        }
        if let fxError = error as? ExchangeRateError {
            switch fxError {
            case let .httpStatus(code):
                return .httpStatus(code)
            case .invalidPayload, .responseTooLarge:
                return .invalidPayload
            case .invalidURL, .disallowedRedirect:
                return .requestFailed
            }
        }
        if let urlError = error as? URLError {
            switch urlError.code {
            case .timedOut:
                return .timedOut
            case .notConnectedToInternet,
                 .networkConnectionLost,
                 .cannotFindHost,
                 .cannotConnectToHost,
                 .dnsLookupFailed,
                 .internationalRoamingOff,
                 .dataNotAllowed:
                return .offline
            default:
                return .requestFailed
            }
        }
        return .requestFailed
    }

    public func localizedReason(chinese: Bool = prefersChinese) -> String {
        switch self {
        case .offline, .requestFailed:
            L("Couldn't reach the rate service.", chinese: chinese)
        case .timedOut:
            L("Exchange rate request timed out.", chinese: chinese)
        case let .httpStatus(code):
            String(format: L("Rate service returned HTTP %d.", chinese: chinese), code)
        case .invalidPayload:
            L("Received an invalid rate response.", chinese: chinese)
        }
    }

    public func localizedMessage(
        usingFallback: Bool,
        chinese: Bool = prefersChinese
    ) -> String {
        let reason = localizedReason(chinese: chinese)
        let suffix = usingFallback
            ? L("Using offline fallback rates.", chinese: chinese)
            : L("Using saved rates.", chinese: chinese)
        return chinese ? "\(reason)\(suffix)" : "\(reason) \(suffix)"
    }
}

/// Outcome of an exchange-rate refresh attempt, always preserving an active rate table.
public struct ExchangeRateRefreshResult: Equatable, Hashable, Sendable {
    public let table: ExchangeRateTable
    public let failure: ExchangeRateRefreshFailure?

    public init(table: ExchangeRateTable, failure: ExchangeRateRefreshFailure? = nil) {
        self.table = table
        self.failure = failure
    }

    public var didFail: Bool {
        failure != nil
    }
}
