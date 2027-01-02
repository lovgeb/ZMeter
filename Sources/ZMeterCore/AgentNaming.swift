import Foundation

/// Pure-Foundation display names, short labels, and initials per client id.
public enum AgentNaming {
    private static let displayNames: [String: String] = [
        "claude": "Claude Code",
        "codex": "Codex",
        "zcode": "ZCode",
        "hermes": "Hermes",
        "opencode": "OpenCode",
        "opencodereview": "OpenCode Review",
        "omp": "Oh My Pi",
        "mcode": "MiMo Code",
        "micode": "MiMo Code",
        "gemini": "Gemini CLI",
        "cursor": "Cursor",
        "windsurf": "Windsurf",
        "jetbrains-ai": "JetBrains AI",
        "amp": "Amp",
        "droid": "Droid",
        "kiro": "Kiro",
        "copilot": "Copilot",
        "goose": "Goose",
        "crush": "Crush",
        "qwen": "Qwen Code",
        "kimi": "Kimi",
        "trae": "Trae",
        "augment": "Augment",
        "warp": "Warp",
        "zed": "Zed",
        "cline": "Cline",
        "roocode": "Roo Code",
        "kilo": "Kilo",
        "kilocode": "Kilo Code",
        "codebuddy": "CodeBuddy",
        "grok": "Grok",
        "jcode": "Jcode",
        "autoclaw": "AutoClaw",
        "deveco": "DevEco",
        "t3": "T3 Code",
        "openchamber": "OpenChamber",
        "dsh": "DeepSeek Harness",
        "glm": "GLM",
        "antigravity": "Antigravity",
        "antigravity-cli": "Antigravity CLI",
        "ollama": "Ollama",
        "lmstudio": "LM Studio",
        "omlx": "oMLX"
    ]

    private static let shortNames: [String: String] = [
        "claude": "Claude",
        "omp": "OMP",
        "antigravity": "AG",
        "antigravity-cli": "AG CLI",
        "opencodereview": "OC Rev",
        "dsh": "DSH",
        "gemini": "Gemini",
        "mcode": "MiMo",
        "micode": "MiMo",
        "qwen": "Qwen",
        "roocode": "Roo",
        "kilocode": "Kilo",
        "codebuddy": "Buddy",
        "openchamber": "Chamber",
        "t3": "T3",
        "ollama": "Ollama",
        "lmstudio": "LM Studio",
        "omlx": "oMLX",
        "jetbrains-ai": "JetBrains"
    ]

    public static func displayName(for id: String) -> String {
        if let mapped = displayNames[id] {
            return mapped
        }
        return id.prefix(1).uppercased() + id.dropFirst()
    }

    public static func shortName(for id: String) -> String {
        shortNames[id] ?? displayName(for: id)
    }

    public static func initials(for id: String) -> String {
        let words = id.split { !$0.isLetter && !$0.isNumber }
        let letters = words.compactMap(\.first).prefix(2)
        let result = String(letters).uppercased()
        return result.isEmpty ? "?" : String(result.prefix(2))
    }
}
