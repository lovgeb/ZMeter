import Foundation

/// Collapses provider-specific model-id variants onto one canonical name
/// for display and aggregation, keeping only distinctions that are real
/// model categories: family, version, size, modality, speed tier
/// (glm-5.3 vs glm-5.3-flash vs glm-5.3-flashx, deepseek-v4 vs
/// deepseek-v4.1, k3.1-pro vs k3.1-pro-highspeed).
///
/// What folds away: vendor/org prefixes (`z-ai/`, `moonshotai/`,
/// `stepfun-ai/`, `cline-free/`), free-route suffixes (`:free`, `-free`),
/// Antigravity's quota-tier, trial, and thinking-effort suffixes (`-tiered`,
/// `-trial`, `-low`, `-medium`, `-high`, `-xhigh`, gemini `-n`), dated
/// snapshot pins (`-0731`, `-1017`), and the `antigravity/` route prefix
/// (same model, routed through Antigravity's plan). The `openrouter/`
/// router placeholder stays intact.
public enum ModelName {
    /// route prefixes that are themselves the category, not a vendor
    private static let keptPrefixes = ["openrouter/"]
    private static let hermesDefaultRegex = try? NSRegularExpression(pattern: #""default"\s*:\s*"([^"]+)""#)

    public static func canonical(_ raw: String) -> String {
        var id = raw.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty else { return raw }

        // hermes occasionally leaks a JSON config blob as the model id;
        // its "default" field holds the real model
        if id.hasPrefix("{"),
           let regex = hermesDefaultRegex,
           let match = regex.firstMatch(in: id, range: NSRange(id.startIndex..., in: id)),
           match.numberOfRanges > 1,
           let range = Range(match.range(at: 1), in: id)
        {
            return canonical(String(id[range]))
        }

        if id.hasPrefix("~") { id.removeFirst() }

        if keptPrefixes.contains(where: { id.hasPrefix($0) }) { return id }

        while let slash = id.firstIndex(of: "/") {
            let rest = id[id.index(after: slash)...]
            if rest.isEmpty { break }
            id = String(rest)
        }

        // serving-tier, effort-tier, trial, and free-route suffixes never name another model
        while true {
            if id.hasSuffix(":free") { id = String(id.dropLast(":free".count))
                continue
            }
            if id.hasSuffix("-free") { id = String(id.dropLast("-free".count))
                continue
            }
            if id.hasSuffix("-tiered") { id = String(id.dropLast("-tiered".count))
                continue
            }
            if id.hasSuffix("-trial") { id = String(id.dropLast("-trial".count))
                continue
            }
            if id.hasSuffix("-xhigh") { id = String(id.dropLast("-xhigh".count))
                continue
            }
            if id.hasSuffix("-high") { id = String(id.dropLast("-high".count))
                continue
            }
            if id.hasSuffix("-medium") { id = String(id.dropLast("-medium".count))
                continue
            }
            if id.hasSuffix("-low") { id = String(id.dropLast("-low".count))
                continue
            }
            // antigravity's nano/quota tier rides on the base gemini id
            if id.hasPrefix("gemini"), id.hasSuffix("-n") { id = String(id.dropLast(2))
                continue
            }
            break
        }

        // dated snapshot pins fold into the base model
        if let dashIndex = datedSuffixStartIndex(in: id) {
            id = String(id[..<dashIndex])
        }

        return id.isEmpty ? raw.lowercased() : id
    }

    private static func datedSuffixStartIndex(in id: String) -> String.Index? {
        let utf8 = id.utf8
        var cursor = utf8.endIndex
        var digitCount = 0
        while cursor > utf8.startIndex {
            let prev = utf8.index(before: cursor)
            let byte = utf8[prev]
            if byte >= UInt8(ascii: "0"), byte <= UInt8(ascii: "9") {
                digitCount += 1
                cursor = prev
                if digitCount > 8 {
                    return nil
                }
            } else {
                break
            }
        }
        guard digitCount == 4 || digitCount == 8, cursor > utf8.startIndex else {
            return nil
        }
        let dashIndex = utf8.index(before: cursor)
        guard utf8[dashIndex] == UInt8(ascii: "-") else {
            return nil
        }
        return dashIndex
    }
}
