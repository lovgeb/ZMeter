import AppKit
import Foundation
import ZMeterCore

/// Installation detection metadata for a single agent client ID.
struct AgentInstallSpec {
    let bundleIDs: [String]
    let appNames: [String]
    let cliBinaries: [String]
    let extensionPrefixes: [String]

    init(
        bundleIDs: [String] = [],
        appNames: [String] = [],
        cliBinaries: [String] = [],
        extensionPrefixes: [String] = []
    ) {
        self.bundleIDs = bundleIDs
        self.appNames = appNames
        self.cliBinaries = cliBinaries
        self.extensionPrefixes = extensionPrefixes
    }
}

/// Snapshot of agents actually installed on this Mac at scan time.
struct InstalledAgentInventory: Equatable {
    let installedKnownIDs: Set<String>
    let checkedDynamicIDs: [String: Bool]
    let installedAppNames: Set<String>
    let applicationsDirectoryMtimes: [String: Date]
    let scannedAt: Date

    static func == (lhs: InstalledAgentInventory, rhs: InstalledAgentInventory) -> Bool {
        lhs.installedKnownIDs == rhs.installedKnownIDs
            && lhs.checkedDynamicIDs == rhs.checkedDynamicIDs
            && lhs.installedAppNames == rhs.installedAppNames
            && lhs.applicationsDirectoryMtimes == rhs.applicationsDirectoryMtimes
    }

    func isInstalled(_ rawClientID: String) -> Bool {
        let id = rawClientID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !id.isEmpty else { return false }
        if InstalledAgentDetector.knownSpecs[id] != nil {
            return installedKnownIDs.contains(id)
        }
        if let dynamic = checkedDynamicIDs[id] {
            return dynamic
        }
        return InstalledAgentDetector.matchesAppName(id, in: installedAppNames)
    }

    func needsCheck(for clientIDs: some Sequence<String>) -> Bool {
        for raw in clientIDs {
            let id = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !id.isEmpty else { continue }
            if InstalledAgentDetector.knownSpecs[id] == nil, checkedDynamicIDs[id] == nil {
                return true
            }
        }
        return false
    }
}

/// Inspects macOS applications, CLI binaries on PATH, and IDE agent extensions
/// to determine which AI coding agents are genuinely installed locally.
final class InstalledAgentDetector {
    static let shared = InstalledAgentDetector()

    static let knownSpecs: [String: AgentInstallSpec] = [
        "antigravity": AgentInstallSpec(
            bundleIDs: ["com.google.antigravity"],
            appNames: ["antigravity"]
        ),
        "antigravity-cli": AgentInstallSpec(
            cliBinaries: ["agy", "antigravity-cli"]
        ),
        "autoclaw": AgentInstallSpec(
            bundleIDs: ["com.zhipuai.autoclaw", "com.zhipuai.autoclaw2"],
            appNames: ["autoclaw"],
            cliBinaries: ["autoclaw"]
        ),
        "claude": AgentInstallSpec(
            bundleIDs: ["com.anthropic.claudefordesktop"],
            appNames: ["claude", "claude code"],
            cliBinaries: ["claude"],
            extensionPrefixes: ["anthropic.claude-code"]
        ),
        "codex": AgentInstallSpec(
            bundleIDs: ["com.openai.codex"],
            appNames: ["codex"],
            cliBinaries: ["codex"],
            extensionPrefixes: ["openai.chatgpt"]
        ),
        "zcode": AgentInstallSpec(
            bundleIDs: ["dev.zcode.app"],
            appNames: ["zcode"],
            cliBinaries: ["zcode"]
        ),
        "hermes": AgentInstallSpec(
            bundleIDs: ["com.nousresearch.hermes"],
            appNames: ["hermes", "hermes agent"],
            cliBinaries: ["hermes"]
        ),
        "opencode": AgentInstallSpec(
            bundleIDs: ["ai.opencode.desktop", "dev.opencode.desktop"],
            appNames: ["opencode"],
            cliBinaries: ["opencode"]
        ),
        "opencodereview": AgentInstallSpec(
            appNames: ["opencodereview", "opencode review"],
            cliBinaries: ["opencodereview", "opencode-review"]
        ),
        "omp": AgentInstallSpec(
            appNames: ["oh my pi"],
            cliBinaries: ["omp"]
        ),
        "pi": AgentInstallSpec(
            cliBinaries: ["pi"]
        ),
        "mcode": AgentInstallSpec(
            appNames: ["mimo", "mimo code"],
            cliBinaries: ["mcode", "micode"]
        ),
        "micode": AgentInstallSpec(
            appNames: ["mimo", "mimo code"],
            cliBinaries: ["micode", "mcode"]
        ),
        "gemini": AgentInstallSpec(
            appNames: ["gemini cli"],
            cliBinaries: ["gemini"]
        ),
        "cursor": AgentInstallSpec(
            bundleIDs: ["com.todesktop.230313mzl4w4u92"],
            appNames: ["cursor"],
            cliBinaries: ["cursor", "cursor-agent"]
        ),
        "amp": AgentInstallSpec(
            appNames: ["amp"],
            cliBinaries: ["amp"],
            extensionPrefixes: ["sourcegraph.amp"]
        ),
        "droid": AgentInstallSpec(
            appNames: ["droid", "factory"],
            cliBinaries: ["droid"]
        ),
        "kiro": AgentInstallSpec(
            bundleIDs: ["dev.kiro.desktop", "com.amazon.kiro"],
            appNames: ["kiro"],
            cliBinaries: ["kiro", "kiro-cli"]
        ),
        "copilot": AgentInstallSpec(
            appNames: ["github copilot"],
            cliBinaries: ["copilot", "github-copilot-cli"],
            extensionPrefixes: ["github.copilot"]
        ),
        "goose": AgentInstallSpec(
            bundleIDs: ["com.electron.goose", "com.block.goose"],
            appNames: ["goose"],
            cliBinaries: ["goose"]
        ),
        "crush": AgentInstallSpec(
            appNames: ["crush"],
            cliBinaries: ["crush"]
        ),
        "qwen": AgentInstallSpec(
            appNames: ["qwen code"],
            cliBinaries: ["qwen"]
        ),
        "kimi": AgentInstallSpec(
            appNames: ["kimi", "kimi code"],
            cliBinaries: ["kimi", "kimi-cli"]
        ),
        "trae": AgentInstallSpec(
            bundleIDs: ["com.trae.app", "cn.trae.app"],
            appNames: ["trae"],
            cliBinaries: ["trae"]
        ),
        "augment": AgentInstallSpec(
            appNames: ["augment"],
            cliBinaries: ["auggie", "augment"],
            extensionPrefixes: ["augment.vscode-augment"]
        ),
        "warp": AgentInstallSpec(
            bundleIDs: ["dev.warp.Warp-Stable", "dev.warp.Warp-Preview"],
            appNames: ["warp"],
            cliBinaries: ["warp"]
        ),
        "zed": AgentInstallSpec(
            bundleIDs: ["dev.zed.Zed", "dev.zed.Zed-Preview"],
            appNames: ["zed"],
            cliBinaries: ["zed"]
        ),
        "cline": AgentInstallSpec(
            appNames: ["cline"],
            cliBinaries: ["cline"],
            extensionPrefixes: ["saoudrizwan.claude-dev"]
        ),
        "roocode": AgentInstallSpec(
            appNames: ["roo code"],
            cliBinaries: ["roocode"],
            extensionPrefixes: ["rooveterinaryinc.roo-cline"]
        ),
        "kilo": AgentInstallSpec(
            appNames: ["kilo"],
            cliBinaries: ["kilo", "kilocode"],
            extensionPrefixes: ["kilocode.kilo-code"]
        ),
        "kilocode": AgentInstallSpec(
            appNames: ["kilo code", "kilocode"],
            cliBinaries: ["kilocode", "kilo"],
            extensionPrefixes: ["kilocode.kilo-code"]
        ),
        "codebuddy": AgentInstallSpec(
            bundleIDs: ["com.tencent.codebuddy", "com.tencent.codebuddycn"],
            appNames: ["codebuddy"],
            cliBinaries: ["codebuddy", "buddycn"],
            extensionPrefixes: ["tencent.codebuddy", "tencent-cloud.coding-copilot"]
        ),
        "grok": AgentInstallSpec(
            appNames: ["grok"],
            cliBinaries: ["grok"]
        ),
        "jcode": AgentInstallSpec(
            appNames: ["jcode"],
            cliBinaries: ["jcode"]
        ),
        "deveco": AgentInstallSpec(
            bundleIDs: ["com.huawei.devecostudio.ds"],
            appNames: ["deveco"],
            cliBinaries: ["deveco"]
        ),
        "t3": AgentInstallSpec(
            bundleIDs: ["com.t3tools.t3code"],
            appNames: ["t3 code", "t3"],
            cliBinaries: ["t3", "t3code"]
        ),
        "openchamber": AgentInstallSpec(
            bundleIDs: ["dev.openchamber.desktop"],
            appNames: ["openchamber"],
            cliBinaries: ["openchamber"]
        ),
        "dsh": AgentInstallSpec(
            bundleIDs: ["com.deepseek.dsh"],
            appNames: ["deepseek harness", "dsh"],
            cliBinaries: ["dsh"]
        ),
        "glm": AgentInstallSpec(
            appNames: ["glm"],
            cliBinaries: ["glm"]
        ),
        "openclaw": AgentInstallSpec(
            appNames: ["openclaw"],
            cliBinaries: ["openclaw"]
        ),
        "qoder": AgentInstallSpec(
            appNames: ["qoder"],
            cliBinaries: ["qoder", "qodercli"]
        )
    ]

    private struct CachedAppScan {
        let mtimes: [String: Date]
        let bundleIDs: Set<String>
        let appNames: Set<String>
    }

    private let queue = DispatchQueue(label: "zmeter.installedAgents", qos: .utility)
    private let customAppDirs: [URL]?
    private let extraPathDirs: [String]?
    private let customExtensionDirs: [URL]?
    private let useLoginShellPATH: Bool
    private let useLaunchServices: Bool
    private let launchServicesResolver: ((String) -> URL?)?
    private let onPlistRead: ((URL) -> Void)?

    private let pathLock = NSLock()
    private var cachedLoginPATHDirs: [String]?

    private let appCacheLock = NSLock()
    private var cachedAppScan: CachedAppScan?

    init(
        appDirs: [URL]? = nil,
        extraPathDirs: [String]? = nil,
        extensionDirs: [URL]? = nil,
        useLoginShellPATH: Bool = true,
        useLaunchServices: Bool = true,
        launchServicesResolver: ((String) -> URL?)? = nil,
        onPlistRead: ((URL) -> Void)? = nil
    ) {
        customAppDirs = appDirs
        self.extraPathDirs = extraPathDirs
        customExtensionDirs = extensionDirs
        self.useLoginShellPATH = useLoginShellPATH
        self.useLaunchServices = useLaunchServices
        self.launchServicesResolver = launchServicesResolver
        self.onPlistRead = onPlistRead
    }

    private var appDirs: [URL] {
        if let customAppDirs { return customAppDirs }
        let home = FileManager.default.homeDirectoryForCurrentUser
        var dirs = [
            URL(filePath: "/Applications"),
            home.appending(component: "Applications")
        ]
        let setapp = URL(filePath: "/Applications/Setapp")
        if FileManager.default.fileExists(atPath: setapp.path(percentEncoded: false)) {
            dirs.append(setapp)
        }
        return dirs
    }

    private var extensionDirs: [URL] {
        if let customExtensionDirs { return customExtensionDirs }
        let home = FileManager.default.homeDirectoryForCurrentUser
        return [
            home.appending(path: ".vscode/extensions"),
            home.appending(path: ".vscode-insiders/extensions"),
            home.appending(path: ".cursor/extensions"),
            home.appending(path: ".windsurf/extensions"),
            home.appending(path: ".antigravity/extensions"),
            home.appending(path: ".trae/extensions"),
            home.appending(path: ".codebuddy/extensions")
        ]
    }

    func scan(
        additionalClientIDs: Set<String> = [],
        completion: @escaping (InstalledAgentInventory) -> Void
    ) {
        queue.async {
            completion(self.scanSync(additionalClientIDs: additionalClientIDs))
        }
    }

    func scanSync(
        additionalClientIDs: Set<String> = [],
        now: Date = Date()
    ) -> InstalledAgentInventory {
        let resolvedAppDirs = appDirs
        let mtimes = currentDirectoryMtimes(for: resolvedAppDirs)
        let (bundleIDs, appNames) = scanApplications(in: resolvedAppDirs, mtimes: mtimes)
        let searchPathDirs = resolvedSearchPathDirs()
        let extensionNames = scanExtensionNames()

        var dynamicIDs = Set<String>()
        for raw in additionalClientIDs {
            let id = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !id.isEmpty, Self.knownSpecs[id] == nil else { continue }
            dynamicIDs.insert(id)
        }

        let targetBinaries = collectTargetBinaries(dynamicIDs: dynamicIDs)
        let installedBinaries = indexExecutables(named: targetBinaries, in: searchPathDirs)

        var installedKnownIDs = Set<String>()
        for (id, spec) in Self.knownSpecs {
            if isSpecInstalled(
                spec,
                bundleIDs: bundleIDs,
                appNames: appNames,
                installedBinaries: installedBinaries,
                extensionNames: extensionNames
            ) {
                installedKnownIDs.insert(id)
            }
        }

        var checkedDynamicIDs: [String: Bool] = [:]
        for id in dynamicIDs {
            let spec = AgentInstallSpec(
                appNames: [id],
                cliBinaries: [id],
                extensionPrefixes: [id]
            )
            checkedDynamicIDs[id] = isSpecInstalled(
                spec,
                bundleIDs: bundleIDs,
                appNames: appNames,
                installedBinaries: installedBinaries,
                extensionNames: extensionNames
            )
        }

        return InstalledAgentInventory(
            installedKnownIDs: installedKnownIDs,
            checkedDynamicIDs: checkedDynamicIDs,
            installedAppNames: appNames,
            applicationsDirectoryMtimes: mtimes,
            scannedAt: now
        )
    }

    func applicationsDirectoryChanged(since inventory: InstalledAgentInventory) -> Bool {
        currentDirectoryMtimes(for: appDirs) != inventory.applicationsDirectoryMtimes
    }

    static func matchesAppName(_ candidate: String, in appNames: Set<String>) -> Bool {
        let cand = candidate.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !cand.isEmpty else { return false }
        for app in appNames {
            if app == cand
                || app.hasPrefix(cand + " ")
                || app.hasPrefix(cand + "-")
                || app.hasPrefix(cand + "_")
            {
                return true
            }
            if cand.count >= 4, app.hasPrefix(cand) {
                let nextIndex = app.index(app.startIndex, offsetBy: cand.count)
                if nextIndex < app.endIndex {
                    let next = app[nextIndex]
                    if next.isASCII, next.isNumber {
                        return true
                    }
                }
            }
        }
        return false
    }

    // MARK: - Private helpers

    private func isSpecInstalled(
        _ spec: AgentInstallSpec,
        bundleIDs: Set<String>,
        appNames: Set<String>,
        installedBinaries: Set<String>,
        extensionNames: [String]
    ) -> Bool {
        for rawBundleID in spec.bundleIDs {
            let target = rawBundleID.lowercased()
            if bundleIDs.contains(target) {
                return true
            }
            if let resolvedURL = resolveViaLaunchServices(rawBundleID),
               isValidAppLocation(resolvedURL)
            {
                return true
            }
        }

        for appName in spec.appNames {
            if Self.matchesAppName(appName, in: appNames) {
                return true
            }
        }

        for binary in spec.cliBinaries where installedBinaries.contains(binary) {
            return true
        }

        for extPrefix in spec.extensionPrefixes {
            let prefix = extPrefix.lowercased()
            if extensionNames.contains(where: { name in
                name == prefix || name.hasPrefix(prefix + "-") || name.hasPrefix(prefix + ".")
            }) {
                return true
            }
        }

        return false
    }

    private func resolveViaLaunchServices(_ bundleID: String) -> URL? {
        if let launchServicesResolver {
            return launchServicesResolver(bundleID)
        }
        guard useLaunchServices else { return nil }
        return NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
    }

    private func isValidAppLocation(_ url: URL) -> Bool {
        let path = url.path(percentEncoded: false)
        guard FileManager.default.fileExists(atPath: path) else { return false }
        let excludedFragments = ["/.Trash/", "/Volumes/", "/DerivedData/", "/.build/"]
        return !excludedFragments.contains { path.contains($0) }
    }

    private func currentDirectoryMtimes(for dirs: [URL]) -> [String: Date] {
        var result: [String: Date] = [:]
        for dir in dirs {
            let rawPath = dir.path(percentEncoded: false)
            let path = rawPath.count > 1 && rawPath.hasSuffix("/") ? String(rawPath.dropLast()) : rawPath
            guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
                  let mtime = attrs[.modificationDate] as? Date else { continue }
            result[path] = mtime
        }
        return result
    }

    private func scanApplications(
        in dirs: [URL],
        mtimes: [String: Date]
    ) -> (bundleIDs: Set<String>, appNames: Set<String>) {
        appCacheLock.lock()
        if let cached = cachedAppScan, cached.mtimes == mtimes {
            appCacheLock.unlock()
            return (cached.bundleIDs, cached.appNames)
        }
        appCacheLock.unlock()

        let scanned = performApplicationScan(in: dirs)

        appCacheLock.lock()
        cachedAppScan = CachedAppScan(
            mtimes: mtimes,
            bundleIDs: scanned.bundleIDs,
            appNames: scanned.appNames
        )
        appCacheLock.unlock()
        return scanned
    }

    private func performApplicationScan(in dirs: [URL]) -> (bundleIDs: Set<String>, appNames: Set<String>) {
        var bundleIDs = Set<String>()
        var appNames = Set<String>()
        let fm = FileManager.default

        for dir in dirs {
            guard let items = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            ) else {
                continue
            }
            for item in items where item.pathExtension.lowercased() == "app" {
                let baseName = item.deletingPathExtension().lastPathComponent.lowercased()
                if !baseName.isEmpty {
                    appNames.insert(baseName)
                }
                if let bundleID = readBundleIdentifier(at: item) {
                    bundleIDs.insert(bundleID.lowercased())
                }
            }
        }
        return (bundleIDs, appNames)
    }

    /// Reads Info.plist directly via PropertyListSerialization so uninstalled
    /// and reinstalled bundles never suffer from Foundation `Bundle` caching.
    private func readBundleIdentifier(at appURL: URL) -> String? {
        let plistURL = appURL.appending(path: "Contents/Info.plist")
        onPlistRead?(plistURL)
        guard let data = BoundedFileReader.readData(at: plistURL, maxBytes: BoundedFileReader.maxInfoPlistBytes),
              let plist = try? PropertyListSerialization.propertyList(
                  from: data,
                  options: [],
                  format: nil
              ) as? [String: Any],
              let bundleID = plist["CFBundleIdentifier"] as? String,
              !bundleID.isEmpty else
        {
            return nil
        }
        return bundleID
    }

    private func scanExtensionNames() -> [String] {
        var names: [String] = []
        let fm = FileManager.default
        for dir in extensionDirs {
            guard let items = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            ) else {
                continue
            }
            for item in items {
                let name = item.lastPathComponent.lowercased()
                if !name.isEmpty {
                    names.append(name)
                }
            }
        }
        return names
    }

    private func collectTargetBinaries(dynamicIDs: Set<String>) -> Set<String> {
        var targets = dynamicIDs
        for spec in Self.knownSpecs.values {
            for binary in spec.cliBinaries {
                targets.insert(binary)
            }
        }
        return targets
    }

    private func indexExecutables(named targetBinaries: Set<String>, in dirs: [String]) -> Set<String> {
        guard !targetBinaries.isEmpty else { return [] }
        let fm = FileManager.default
        var remaining = targetBinaries
        var found = Set<String>()

        for dir in dirs {
            guard !remaining.isEmpty else { break }
            var dirIsDirectory: ObjCBool = false
            guard fm.fileExists(atPath: dir, isDirectory: &dirIsDirectory),
                  dirIsDirectory.boolValue else
            {
                continue
            }

            if let entries = try? fm.contentsOfDirectory(atPath: dir) {
                for entry in entries where remaining.contains(entry) {
                    let fullPath = joinPath(dir, entry)
                    if isExecutableBinary(atPath: fullPath, fileManager: fm) {
                        found.insert(entry)
                        remaining.remove(entry)
                    }
                }
            } else {
                // Execute-only directories cannot be listed; fall back to direct path probing.
                for binary in Array(remaining) {
                    let fullPath = joinPath(dir, binary)
                    if isExecutableBinary(atPath: fullPath, fileManager: fm) {
                        found.insert(binary)
                        remaining.remove(binary)
                    }
                }
            }
        }
        return found
    }

    private func isExecutableBinary(atPath path: String, fileManager: FileManager) -> Bool {
        var isDir: ObjCBool = false
        guard fileManager.fileExists(atPath: path, isDirectory: &isDir),
              !isDir.boolValue,
              fileManager.isExecutableFile(atPath: path) else
        {
            return false
        }
        return true
    }

    private func joinPath(_ dir: String, _ name: String) -> String {
        if dir == "/" {
            return "/\(name)"
        }
        if dir.hasSuffix("/") {
            return dir + name
        }
        return "\(dir)/\(name)"
    }

    private func resolvedSearchPathDirs() -> [String] {
        var seen = Set<String>()
        var dirs: [String] = []

        func appendDir(_ raw: String) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, seen.insert(trimmed).inserted else { return }
            dirs.append(trimmed)
        }

        if let extraPathDirs {
            for dir in extraPathDirs { appendDir(dir) }
            if useLoginShellPATH {
                for dir in loginShellPATHDirs() { appendDir(dir) }
            }
            return dirs
        }

        if let envPath = ProcessInfo.processInfo.environment["PATH"] {
            for dir in envPath.split(separator: ":").map(String.init) {
                appendDir(dir)
            }
        }
        if useLoginShellPATH {
            for dir in loginShellPATHDirs() { appendDir(dir) }
        }

        let rawHome = FileManager.default.homeDirectoryForCurrentUser.path(percentEncoded: false)
        let home = rawHome.count > 1 && rawHome.hasSuffix("/") ? String(rawHome.dropLast()) : rawHome
        let fallbackDirs = [
            "/opt/homebrew/bin",
            "/opt/homebrew/sbin",
            "/usr/local/bin",
            "/usr/bin",
            home + "/.local/bin",
            home + "/bin",
            home + "/.bun/bin",
            home + "/.cargo/bin",
            home + "/.volta/bin",
            home + "/.npm-global/bin",
            home + "/Library/pnpm",
            home + "/Library/pnpm/bin",
            home + "/.codebuddy/bin",
            home + "/.hermes/node/bin",
            home + "/.grok/bin",
            home + "/.gemini/antigravity-cli/bin",
            home + "/.opencode/bin",
            home + "/.amp/bin",
            home + "/.droid/bin",
            home + "/.kiro/bin",
            home + "/.qoder/entry",
            home + "/.qoder-cn/entry",
            home + "/.zcode/bin"
        ]
        for dir in fallbackDirs { appendDir(dir) }

        return dirs
    }

    private func loginShellPATHDirs() -> [String] {
        pathLock.lock()
        if let cached = cachedLoginPATHDirs {
            pathLock.unlock()
            return cached
        }
        pathLock.unlock()

        guard let data = LoginShellRunner.run(#"printf "%s" "$PATH""#, timeout: 4) else {
            return []
        }
        let raw = String(decoding: data, as: UTF8.self)
        let dirs = raw.split(separator: ":").map(String.init).filter { !$0.isEmpty }
        pathLock.lock()
        cachedLoginPATHDirs = dirs
        pathLock.unlock()
        return dirs
    }
}
