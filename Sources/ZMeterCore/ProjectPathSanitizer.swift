import CryptoKit
import Foundation

/// Pure lexical path sanitizer that reduces any working directory to its leaf
/// folder name plus an opaque, non-reversible SHA-256 disambiguator.
public enum ProjectPathSanitizer {
    /// Sanitizes a raw working directory path into a zero-PII `ProjectIdentity`.
    /// Returns `nil` for empty, whitespace-only, or root-only paths.
    public static func sanitize(_ rawPath: String?) -> ProjectIdentity? {
        guard let rawPath else { return nil }
        let normalized = lexicallyNormalize(rawPath)
        guard !normalized.isEmpty, normalized != "/" else { return nil }

        let components = normalized.split(separator: "/").map(String.init)
        guard let rawLeaf = components.last, !rawLeaf.isEmpty, rawLeaf != ".", rawLeaf != ".." else {
            return nil
        }

        let leaf = rawLeaf.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !leaf.isEmpty else { return nil }

        let fullDigest = sha256Hex(normalized)
        let keyHash = String(fullDigest.prefix(8))
        let shortHash = String(fullDigest.prefix(4))
        return ProjectIdentity(
            projectKey: "\(leaf)#\(keyHash)",
            leafName: leaf,
            shortHash: shortHash
        )
    }

    /// Computes a deterministic opaque cache key for a local session file URL
    /// so disk caches never persist raw absolute paths or usernames.
    public static func fileCacheKey(for url: URL) -> String {
        sha256Hex(lexicallyNormalize(url.path(percentEncoded: false)))
    }

    /// Pure lexical sanitizer for Git branch names.
    /// Strips control characters and rejects raw filesystem paths or traversal segments.
    public static func sanitizeBranch(_ rawBranch: String?) -> String? {
        guard let rawBranch else { return nil }
        let scalars = rawBranch.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }
        let cleaned = String(String.UnicodeScalarView(scalars))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }
        if cleaned.hasPrefix("/")
            || cleaned.hasPrefix("~")
            || cleaned.hasPrefix("\\")
            || cleaned.contains("\\")
            || cleaned.contains("://")
            || cleaned.contains("..")
        {
            return nil
        }
        if cleaned.count >= 2 {
            let first = cleaned[cleaned.startIndex]
            let second = cleaned[cleaned.index(after: cleaned.startIndex)]
            if first.isLetter, second == ":" {
                return nil
            }
        }
        return cleaned.count > 120 ? String(cleaned.prefix(120)) : cleaned
    }

    /// Resolves human-readable display names for a set of project identities.
    /// Unique leaf names render as-is; colliding leaf names from different parent
    /// directories receive a short non-PII hex disambiguator (e.g. `api-gateway (4a2f)`).
    public static func displayNames(for identities: [ProjectIdentity]) -> [String: String] {
        var byLeaf: [String: [ProjectIdentity]] = [:]
        var seenKeys = Set<String>()
        for identity in identities where seenKeys.insert(identity.projectKey).inserted {
            byLeaf[identity.leafName, default: []].append(identity)
        }

        var result: [String: String] = [:]
        for (leaf, group) in byLeaf {
            if group.count <= 1 {
                if let only = group.first {
                    result[only.projectKey] = leaf
                }
                continue
            }
            let suffixLength = resolveDisambiguatorLength(for: group)
            for identity in group {
                let hashPart = extractKeyHash(from: identity)
                let suffix = String(hashPart.prefix(suffixLength))
                result[identity.projectKey] = "\(leaf) (\(suffix))"
            }
        }
        return result
    }

    /// Pure lexical path normalization (no filesystem stat or symlink resolution).
    static func lexicallyNormalize(_ raw: String) -> String {
        let trimmed = raw
            .replacingOccurrences(of: "\\", with: "/")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        let isAbsolute = trimmed.hasPrefix("/")
        var stack: [String] = []
        for segment in trimmed.split(separator: "/", omittingEmptySubsequences: true) {
            let part = String(segment)
            if part == "." {
                continue
            }
            if part == ".." {
                if !stack.isEmpty, stack.last != ".." {
                    stack.removeLast()
                } else if !isAbsolute {
                    stack.append("..")
                }
                continue
            }
            stack.append(part)
        }

        if isAbsolute {
            return stack.isEmpty ? "/" : "/" + stack.joined(separator: "/")
        }
        return stack.joined(separator: "/")
    }

    private static let hexASCII: [UInt8] = Array("0123456789abcdef".utf8)

    static func sha256Hex(_ input: String) -> String {
        let digest = SHA256.hash(data: Data(input.utf8))
        return String(unsafeUninitializedCapacity: 64) { buffer in
            var index = 0
            for byte in digest {
                buffer[index] = hexASCII[Int(byte >> 4)]
                buffer[index + 1] = hexASCII[Int(byte & 0x0F)]
                index += 2
            }
            return index
        }
    }

    private static func resolveDisambiguatorLength(for group: [ProjectIdentity]) -> Int {
        for length in [4, 6, 8] {
            let prefixes = Set(group.map { String(extractKeyHash(from: $0).prefix(length)) })
            if prefixes.count == group.count {
                return length
            }
        }
        return 8
    }

    private static func extractKeyHash(from identity: ProjectIdentity) -> String {
        if let hashIndex = identity.projectKey.lastIndex(of: "#") {
            let suffix = identity.projectKey[identity.projectKey.index(after: hashIndex)...]
            if !suffix.isEmpty {
                return String(suffix)
            }
        }
        return identity.shortHash
    }
}
