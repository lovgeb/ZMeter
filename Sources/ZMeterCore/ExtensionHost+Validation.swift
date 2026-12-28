#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#endif
import Foundation

extension LocalExtensionHost {
    static func deduplicateDiscoveredExtensions(_ discovered: [DiscoveredExtension]) -> [DiscoveredExtension] {
        var counts: [String: Int] = [:]
        for item in discovered {
            counts[item.id.lowercased(), default: 0] += 1
        }
        return discovered.map { item in
            guard (counts[item.id.lowercased()] ?? 0) > 1 else {
                return item
            }
            let message = ZMeterLogger.redact(
                ExtensionValidationError.duplicateIdentifier(item.id).localizedDescription
            )
            return DiscoveredExtension(
                id: item.id,
                directoryURL: item.directoryURL,
                manifest: nil,
                executablePath: nil,
                arguments: [],
                validationError: message,
                isEnabled: false
            )
        }
    }

    func validateSecrets(_ secrets: [ExtensionSecretDescriptor]) throws {
        var seenIDs = Set<String>()
        for secret in secrets {
            guard Self.isValidSecretID(secret.id) else {
                throw ExtensionValidationError.invalidSecretDescriptor(secret.id)
            }
            guard seenIDs.insert(secret.id).inserted else {
                throw ExtensionValidationError.duplicateSecretID(secret.id)
            }
            let envVar = secret.resolvedEnvVar
            guard Self.isValidExtensionEnvVar(envVar) else {
                throw ExtensionValidationError.invalidSecretEnvVar(envVar)
            }
        }
    }

    func canonicalExtensionDirectoryPath(for directoryURL: URL) -> String? {
        guard !Self.isSymbolicLink(at: directoryURL) else {
            return nil
        }
        let resolvedRoot = extensionsDirectoryURL.resolvingSymlinksInPath().standardizedFileURL
        let resolvedRootPath = Self.normalizedDirectoryPath(resolvedRoot.path(percentEncoded: false))
        let resolvedDir = directoryURL.resolvingSymlinksInPath().standardizedFileURL
        let dirPath = Self.normalizedDirectoryPath(resolvedDir.path(percentEncoded: false))
        guard dirPath.hasPrefix(resolvedRootPath + "/") else {
            return nil
        }
        return dirPath
    }

    func candidateExecutablePath(for command: [String], in directoryURL: URL) -> String? {
        let rawExecutable = command.first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !rawExecutable.isEmpty, !rawExecutable.hasPrefix("/"), !rawExecutable.hasPrefix("~"),
              let dirPath = canonicalExtensionDirectoryPath(for: directoryURL) else { return nil }
        let resolvedDir = URL(filePath: dirPath, directoryHint: .isDirectory)
        return resolvedDir.appending(path: rawExecutable).standardizedFileURL.path(percentEncoded: false)
    }

    func resolveExecutable(
        command: [String],
        in directoryURL: URL
    ) throws -> (executablePath: String, arguments: [String]) {
        let rawExecutable = command.first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !rawExecutable.isEmpty else {
            throw ExtensionValidationError.emptyCommand
        }
        if rawExecutable.hasPrefix("/") || rawExecutable.hasPrefix("~") {
            throw ExtensionValidationError.executableEscapesDirectory
        }
        guard let dirPath = canonicalExtensionDirectoryPath(for: directoryURL) else {
            throw ExtensionValidationError.executableEscapesDirectory
        }
        let resolvedDir = URL(filePath: dirPath, directoryHint: .isDirectory)
        let candidateURL = resolvedDir.appending(path: rawExecutable).resolvingSymlinksInPath().standardizedFileURL
        let execPath = candidateURL.path(percentEncoded: false)
        guard execPath.hasPrefix(dirPath + "/") else {
            throw ExtensionValidationError.executableEscapesDirectory
        }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: execPath, isDirectory: &isDirectory), !isDirectory.boolValue else {
            throw ExtensionValidationError.executableNotFound
        }
        guard isExecutableFile(execPath) else {
            throw ExtensionValidationError.executableNotRunnable
        }
        return (execPath, Array(command.dropFirst()))
    }

    static func isSymbolicLink(at url: URL) -> Bool {
        let values = try? url.resourceValues(forKeys: [.isSymbolicLinkKey])
        if values?.isSymbolicLink == true {
            return true
        }
        let path = normalizedDirectoryPath(url.path(percentEncoded: false))
        var fileStat = stat()
        guard lstat(path, &fileStat) == 0 else { return false }
        return (fileStat.st_mode & S_IFMT) == S_IFLNK
    }

    static func normalizedDirectoryPath(_ path: String) -> String {
        var normalized = path
        while normalized.count > 1, normalized.hasSuffix("/") {
            normalized.removeLast()
        }
        return normalized
    }

    static func isValidExtensionID(_ value: String) -> Bool {
        let bytes = value.utf8
        guard !bytes.isEmpty, bytes.count <= 64, let first = bytes.first,
              isLowerASCIIAlphaNum(first) else { return false }
        return bytes.dropFirst().allSatisfy {
            isLowerASCIIAlphaNum($0) || $0 == 0x2D || $0 == 0x5F
        }
    }

    static func isValidSecretID(_ value: String) -> Bool {
        let bytes = value.utf8
        guard !bytes.isEmpty, bytes.count <= 64, let first = bytes.first, isASCIIAlphaNum(first) else { return false }
        return bytes.dropFirst().allSatisfy {
            isASCIIAlphaNum($0) || $0 == 0x2D || $0 == 0x5F
        }
    }

    static func isValidExtensionEnvVar(_ value: String) -> Bool {
        guard value.hasPrefix("ZMETER_"), value.count > 7, value.count <= 80 else { return false }
        return value.utf8.allSatisfy { byte in
            (0x30 ... 0x39).contains(byte) || (0x41 ... 0x5A).contains(byte) || byte == 0x5F
        }
    }

    static func isLowerASCIIAlphaNum(_ byte: UInt8) -> Bool {
        (0x30 ... 0x39).contains(byte) || (0x61 ... 0x7A).contains(byte)
    }

    static func isASCIIAlphaNum(_ byte: UInt8) -> Bool {
        (0x30 ... 0x39).contains(byte) || (0x41 ... 0x5A).contains(byte) || (0x61 ... 0x7A).contains(byte)
    }

    static func makeQuotaDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { dateDecoder in
            let container = try dateDecoder.singleValueContainer()
            if let text = try? container.decode(String.self) {
                if let parsed = QuotaParser.parseDate(text) {
                    return parsed
                }
                throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid date string")
            }
            if let numeric = try? container.decode(Double.self), numeric.isFinite {
                return Date(timeIntervalSinceReferenceDate: numeric)
            }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unsupported date value")
        }
        return decoder
    }

    static func trimmingLeadingJSONNoise(_ data: Data) -> Data {
        let candidates = [
            data.firstIndex(of: UInt8(ascii: "{")),
            data.firstIndex(of: UInt8(ascii: "["))
        ].compactMap { $0 }
        guard let start = candidates.min() else { return data }
        return Data(data[start...])
    }
}
