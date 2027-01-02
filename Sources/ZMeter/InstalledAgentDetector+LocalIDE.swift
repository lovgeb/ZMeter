import Foundation

extension InstalledAgentDetector {
    static let knownSpecs: [String: AgentInstallSpec] = baseKnownSpecs.merging(
        localIDEKnownSpecs
    ) { _, new in new }

    static let localIDEKnownSpecs: [String: AgentInstallSpec] = [
        "windsurf": AgentInstallSpec(
            bundleIDs: [
                "com.exafunction.windsurf",
                "com.codeium.windsurf",
                "com.exafunction.windsurf-next"
            ],
            appNames: ["windsurf", "windsurf next", "devin desktop"],
            cliBinaries: ["windsurf", "windsurf-next"]
        ),
        "jetbrains-ai": AgentInstallSpec(
            bundleIDs: [
                "com.jetbrains.intellij",
                "com.jetbrains.intellij.ce",
                "com.jetbrains.intellij-EAP",
                "com.jetbrains.pycharm",
                "com.jetbrains.pycharm.ce",
                "com.jetbrains.pycharm-EAP",
                "com.jetbrains.WebStorm",
                "com.jetbrains.WebStorm-EAP",
                "com.jetbrains.rider",
                "com.jetbrains.rider-EAP",
                "com.jetbrains.goland",
                "com.jetbrains.goland-EAP",
                "com.jetbrains.CLion",
                "com.jetbrains.CLion-EAP",
                "com.jetbrains.PhpStorm",
                "com.jetbrains.datagrip",
                "com.jetbrains.rubymine",
                "com.jetbrains.RustRover",
                "com.google.android.studio",
                "com.google.android.studio-EAP"
            ],
            appNames: [
                "intellij idea",
                "pycharm",
                "webstorm",
                "rider",
                "goland",
                "clion",
                "phpstorm",
                "datagrip",
                "rubymine",
                "rustrover",
                "android studio"
            ],
            cliBinaries: [
                "idea",
                "pycharm",
                "webstorm",
                "rider",
                "goland",
                "clion",
                "phpstorm",
                "studio"
            ]
        )
    ]

    static func detectLocalIDEConfigIDs(customHome: URL?, hasCustomAppDirs: Bool) -> Set<String> {
        let configHome = customHome ?? (hasCustomAppDirs ? nil : FileManager.default.homeDirectoryForCurrentUser)
        return detectInstalledLocalIDEConfigIDs(homeDirectory: configHome)
    }

    /// Detects Windsurf and JetBrains / Android Studio installations from their local
    /// Application Support configuration directories without touching browser cookies or Keychain.
    static func detectInstalledLocalIDEConfigIDs(homeDirectory: URL?) -> Set<String> {
        guard let homeDirectory else { return [] }
        let fileManager = FileManager.default
        var detected = Set<String>()

        let windsurfStateDB = homeDirectory
            .appending(path: "Library/Application Support/Windsurf/User/globalStorage/state.vscdb")
        let windsurfRoot = homeDirectory
            .appending(path: "Library/Application Support/Windsurf")
        if fileManager.fileExists(atPath: windsurfStateDB.path(percentEncoded: false))
            || fileManager.fileExists(atPath: windsurfRoot.path(percentEncoded: false))
        {
            detected.insert("windsurf")
        }

        if hasJetBrainsConfigDirectory(homeDirectory: homeDirectory, fileManager: fileManager) {
            detected.insert("jetbrains-ai")
        }

        return detected
    }

    private static func hasJetBrainsConfigDirectory(
        homeDirectory: URL,
        fileManager: FileManager
    ) -> Bool {
        let jetBrainsRoot = homeDirectory.appending(path: "Library/Application Support/JetBrains")
        if let entries = try? fileManager.contentsOfDirectory(
            at: jetBrainsRoot,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) {
            for entry in entries where (try? entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                return true
            }
        }

        let googleRoot = homeDirectory.appending(path: "Library/Application Support/Google")
        if let entries = try? fileManager.contentsOfDirectory(
            at: googleRoot,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) {
            for entry in entries where entry.lastPathComponent.hasPrefix("AndroidStudio") {
                if (try? entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                    return true
                }
            }
        }

        return false
    }
}
