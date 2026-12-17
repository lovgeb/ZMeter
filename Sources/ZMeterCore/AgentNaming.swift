import Foundation

/// Pure-Foundation display names, short labels, and initials per client id.
public enum AgentNaming {
    public static func displayName(for id: String) -> String {
        switch id {
        case "claude": return "Claude Code"
        case "codex": return "Codex"
        case "zcode": return "ZCode"
        case "hermes": return "Hermes"
        case "opencode": return "OpenCode"
        case "opencodereview": return "OpenCode Review"
        case "omp": return "Oh My Pi"
        case "mcode": return "MiMo Code"
        case "micode": return "MiMo Code"
        case "gemini": return "Gemini CLI"
        case "cursor": return "Cursor"
        case "amp": return "Amp"
        case "droid": return "Droid"
        case "kiro": return "Kiro"
        case "copilot": return "Copilot"
        case "goose": return "Goose"
        case "crush": return "Crush"
        case "qwen": return "Qwen Code"
        case "kimi": return "Kimi"
        case "trae": return "Trae"
        case "augment": return "Augment"
        case "warp": return "Warp"
        case "zed": return "Zed"
        case "cline": return "Cline"
        case "roocode": return "Roo Code"
        case "kilo": return "Kilo"
        case "kilocode": return "Kilo Code"
        case "codebuddy": return "CodeBuddy"
        case "grok": return "Grok"
        case "jcode": return "Jcode"
        case "autoclaw": return "AutoClaw"
        case "deveco": return "DevEco"
        case "t3": return "T3 Code"
        case "openchamber": return "OpenChamber"
        case "dsh": return "DeepSeek Harness"
        case "glm": return "GLM"
        case "antigravity": return "Antigravity"
        case "antigravity-cli": return "Antigravity CLI"
        default:
            return id.prefix(1).uppercased() + id.dropFirst()
        }
    }

    public static func shortName(for id: String) -> String {
        switch id {
        case "claude": return "Claude"
        case "omp": return "OMP"
        case "antigravity": return "AG"
        case "antigravity-cli": return "AG CLI"
        case "opencodereview": return "OC Rev"
        case "dsh": return "DSH"
        case "gemini": return "Gemini"
        case "mcode", "micode": return "MiMo"
        case "qwen": return "Qwen"
        case "roocode": return "Roo"
        case "kilocode": return "Kilo"
        case "codebuddy": return "Buddy"
        case "openchamber": return "Chamber"
        case "t3": return "T3"
        default:
            return displayName(for: id)
        }
    }

    public static func initials(for id: String) -> String {
        let words = id.split { !$0.isLetter && !$0.isNumber }
        let letters = words.compactMap(\.first).prefix(2)
        let result = String(letters).uppercased()
        return result.isEmpty ? "?" : String(result.prefix(2))
    }
}
