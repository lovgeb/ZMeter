import Foundation

/// Read-only status metadata describing the latest local IDE quota probe for Settings UI.
public struct LocalIDEQuotaMetadata: Equatable, Sendable {
    public enum State: Equatable, Sendable {
        case healthy
        case missing
        case encrypted
        case unreadable(String)
    }

    public let providerKey: String
    public let sourcePath: String?
    public let detectedIDE: String?
    public let lastReadAt: Date
    public let summary: String?
    public let state: State

    public init(
        providerKey: String,
        sourcePath: String?,
        detectedIDE: String? = nil,
        lastReadAt: Date = Date(),
        summary: String? = nil,
        state: State
    ) {
        self.providerKey = providerKey
        self.sourcePath = sourcePath
        self.detectedIDE = detectedIDE
        self.lastReadAt = lastReadAt
        self.summary = summary
        self.state = state
    }

    /// Returns `sourcePath` with the current user's home directory abbreviated to `~`.
    public var displaySourcePath: String? {
        guard let sourcePath, !sourcePath.isEmpty else { return nil }
        return Self.abbreviatingHomeDirectory(sourcePath)
    }

    public static func abbreviatingHomeDirectory(_ rawPath: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path(percentEncoded: false)
        let normalizedHome = home.hasSuffix("/") ? String(home.dropLast()) : home
        if rawPath == normalizedHome {
            return "~"
        }
        if rawPath.hasPrefix(normalizedHome + "/") {
            return "~" + rawPath.dropFirst(normalizedHome.count)
        }
        return rawPath
    }
}

/// Typed error emitted when an explicit local IDE read or `Test Read` fails.
public enum LocalIDEQuotaError: Error, Equatable, Sendable, LocalizedError {
    case missing(providerKey: String)
    case encrypted(providerKey: String)
    case unreadable(providerKey: String, detail: String)

    public var errorDescription: String? {
        localizedUserMessage(chinese: prefersChinese)
    }

    public func localizedUserMessage(chinese: Bool = prefersChinese) -> String {
        switch self {
        case .missing:
            L(
                "No local quota file detected yet. Open the IDE and sign in to populate local state.",
                chinese: chinese
            )
        case .encrypted:
            L(
                "Local Windsurf quota state is encrypted and cannot be read without Keychain access.",
                chinese: chinese
            )
        case let .unreadable(_, detail):
            detail.isEmpty
                ? L("Unreadable or disallowed file", chinese: chinese)
                : detail
        }
    }
}
