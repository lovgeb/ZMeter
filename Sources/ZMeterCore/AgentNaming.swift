import Foundation

/// Pure-Foundation display names, short labels, and initials per client id.
public enum AgentNaming {
    public static func displayName(for id: String) -> String {
        switch id {
        case "claude": "Claude Code"
        case "codex": "Codex"
        case "zcode": "ZCode"
        case "hermes": "Hermes"
        case "opencode": "OpenCode"
        case "opencodereview": "OpenCode Review"
        case "omp": "Oh My Pi"
        case "mcode": "MiMo Code"
        case "micode": "MiMo Code"
        case "gemini": "Gemini CLI"
        case "cursor": "Cursor"
        case "amp": "Amp"
        case "droid": "Droid"
        case "kiro": "Kiro"
        case "copilot": "Copilot"
        case "goose": "Goose"
        case "crush": "Crush"
        case "qwen": "Qwen Code"
        case "kimi": "Kimi"
        case "trae": "Trae"
        case "augment": "Augment"
        case "warp": "Warp"
        case "zed": "Zed"
        case "cline": "Cline"
        case "roocode": "Roo Code"
        case "kilo": "Kilo"
        case "kilocode": "Kilo Code"
        case "codebuddy": "CodeBuddy"
        case "grok": "Grok"
        case "jcode": "Jcode"
        case "autoclaw": "AutoClaw"
        case "deveco": "DevEco"
        case "t3": "T3 Code"
        case "openchamber": "OpenChamber"
        case "dsh": "DeepSeek Harness"
        case "glm": "GLM"
        case "antigravity": "Antigravity"
        case "antigravity-cli": "Antigravity CLI"
        case "ollama": "Ollama"
        case "lmstudio": "LM Studio"
        case "omlx": "oMLX"
        default:
            id.prefix(1).uppercased() + id.dropFirst()
        }
    }

    public static func shortName(for id: String) -> String {
        switch id {
        case "claude": "Claude"
        case "omp": "OMP"
        case "antigravity": "AG"
        case "antigravity-cli": "AG CLI"
        case "opencodereview": "OC Rev"
        case "dsh": "DSH"
        case "gemini": "Gemini"
        case "mcode", "micode": "MiMo"
        case "qwen": "Qwen"
        case "roocode": "Roo"
        case "kilocode": "Kilo"
        case "codebuddy": "Buddy"
        case "openchamber": "Chamber"
        case "t3": "T3"
        case "ollama": "Ollama"
        case "lmstudio": "LM Studio"
        case "omlx": "oMLX"
        default:
            displayName(for: id)
        }
    }

    public static func initials(for id: String) -> String {
        let words = id.split { !$0.isLetter && !$0.isNumber }
        let letters = words.compactMap(\.first).prefix(2)
        let result = String(letters).uppercased()
        return result.isEmpty ? "?" : String(result.prefix(2))
    }
}
