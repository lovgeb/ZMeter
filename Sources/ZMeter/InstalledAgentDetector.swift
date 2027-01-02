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

    static let knownSpecs: [String: AgentInstallSpec] = baseKnownSpecs.merging(
        localIDEKnownSpecs
    ) { _, new in new }

    private static let baseKnownSpecs: [String: AgentInstallSpec] = [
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
        ),
        "ollama": AgentInstallSpec(
            bundleIDs: ["com.electron.ollama", "ai.ollama.Ollama"],
            appNames: ["ollama"],
            cliBinaries: ["ollama"]
        ),
        "lmstudio": AgentInstallSpec(
            bundleIDs: ["ai.elementlabs.lmstudio"],
            appNames: ["lm studio", "lmstudio"],
            cliBinaries: ["lms"]
        ),
        "omlx": AgentInstallSpec(
            bundleIDs: ["com.omlx.app", "ai.omlx.app"],
            appNames: ["omlx"],
            cliBinaries: ["omlx", "omlx-server"]
        )
    ]

    static let defaultLaunchServicesTTL: TimeInterval = 30 * 60
    static let defaultLoginShellFailureCooldown: TimeInterval = 30 * 60
    static let launchServicesMaxConcurrency = 6

    private struct CachedAppScan {
        let mtimes: [String: Date]
        let bundleIDs: Set<String>
        let appNames: Set<String>
    }

    private struct CachedExtensionDirectory {
        let mtime: Date
        let names: [String]
    }

    private struct CachedPathDirectory {
        let mtime: Date
        let entries: Set<String>
    }

    private struct CachedLaunchServicesOutcome {
        let url: URL?
        let cachedAt: Date
    }

    private struct LaunchServicesCache {
        var appDirMtimes: [String: Date] = [:]
        var entries: [String: CachedLaunchServicesOutcome] = [:]
    }

    private struct ScanContext {
        let bundleIDs: Set<String>
        let appNames: Set<String>
        let installedBinaries: Set<String>
        let extensionNames: [String]
        let appDirMtimes: [String: Date]
        let now: Date
    }

    let queue = DispatchQueue(label: "zmeter.installedAgents", qos: .utility)
    var onDirectoryStat: (@Sendable (String) -> Void)?
    private let customAppDirs: [URL]?
    private let extraPathDirs: [String]?
    private let customExtensionDirs: [URL]?
    private let customLocalIDEConfigHome: URL?
    private let useLoginShellPATH: Bool
    private let useLaunchServices: Bool
    private let launchServicesResolver: ((String) -> URL?)?
    private let onPlistRead: ((URL) -> Void)?
    private let onExtensionDirectoryRead: ((URL) -> Void)?
    private let onPathDirectoryRead: ((String) -> Void)?
    private let loginShellRunner: ((String, TimeInterval) -> Data?)?
    private let clock: () -> Date
    private let launchServicesTTL: TimeInterval
    private let loginShellFailureCooldown: TimeInterval

    private let pathLock = NSLock()
    private var cachedLoginPATHDirs: [String]?
    private var lastLoginShellFailureAt: Date?

    private let appCacheLock = NSLock()
    private var cachedAppScan: CachedAppScan?

    private let extensionCacheLock = NSLock()
    private var cachedExtensionDirs: [String: CachedExtensionDirectory] = [:]

    private let pathDirCacheLock = NSLock()
    private var cachedPathDirs: [String: CachedPathDirectory] = [:]

    private let launchServicesCacheLock = NSLock()
    private var launchServicesCache = LaunchServicesCache()

    init(
        appDirs: [URL]? = nil,
        extraPathDirs: [String]? = nil,
        extensionDirs: [URL]? = nil,
        localIDEConfigHome: URL? = nil,
        useLoginShellPATH: Bool = true,
        useLaunchServices: Bool = true,
        launchServicesResolver: ((String) -> URL?)? = nil,
        onPlistRead: ((URL) -> Void)? = nil,
        onExtensionDirectoryRead: ((URL) -> Void)? = nil,
        onPathDirectoryRead: ((String) -> Void)? = nil,
        loginShellRunner: ((String, TimeInterval) -> Data?)? = nil,
        now: (() -> Date)? = nil,
        launchServicesTTL: TimeInterval = defaultLaunchServicesTTL,
        loginShellFailureCooldown: TimeInterval = defaultLoginShellFailureCooldown
    ) {
        customAppDirs = appDirs
        self.extraPathDirs = extraPathDirs
        customExtensionDirs = extensionDirs
        customLocalIDEConfigHome = localIDEConfigHome
        self.useLoginShellPATH = useLoginShellPATH
        self.useLaunchServices = useLaunchServices
        self.launchServicesResolver = launchServicesResolver
        self.onPlistRead = onPlistRead
        self.onExtensionDirectoryRead = onExtensionDirectoryRead
        self.onPathDirectoryRead = onPathDirectoryRead
        self.loginShellRunner = loginShellRunner
        clock = now ?? Date.init
        self.launchServicesTTL = max(0, launchServicesTTL)
        self.loginShellFailureCooldown = max(0, loginShellFailureCooldown)
    }

    var cachedExtensionDirectoryKeys: Set<String> {
        extensionCacheLock.withLock { Set(cachedExtensionDirs.keys) }
    }

    var cachedPathDirectoryKeys: Set<String> {
        pathDirCacheLock.withLock { Set(cachedPathDirs.keys) }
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
        now: Date? = nil
    ) -> InstalledAgentInventory {
        let scanTime = now ?? clock()
        let resolvedAppDirs = appDirs
        let mtimes = currentDirectoryMtimes(for: resolvedAppDirs)
        syncLaunchServicesCacheMtimes(mtimes)
        let (bundleIDs, appNames) = scanApplications(in: resolvedAppDirs, mtimes: mtimes)
        let searchPathDirs = resolvedSearchPathDirs(now: scanTime)
        let extensionNames = scanExtensionNames()

        var dynamicIDs = Set<String>()
        for raw in additionalClientIDs {
            let id = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !id.isEmpty, Self.knownSpecs[id] == nil else { continue }
            dynamicIDs.insert(id)
        }

        let targetBinaries = collectTargetBinaries(dynamicIDs: dynamicIDs)
        let installedBinaries = indexExecutables(named: targetBinaries, in: searchPathDirs)
        let context = ScanContext(
            bundleIDs: bundleIDs,
            appNames: appNames,
            installedBinaries: installedBinaries,
            extensionNames: extensionNames,
            appDirMtimes: mtimes,
            now: scanTime
        )

        let installedKnownIDs = resolveKnownSpecIDs(context: context)

        var checkedDynamicIDs: [String: Bool] = [:]
        for id in dynamicIDs {
            let spec = AgentInstallSpec(appNames: [id], cliBinaries: [id], extensionPrefixes: [id])
            checkedDynamicIDs[id] = isSpecInstalledLocally(spec, context: context)
        }

        return InstalledAgentInventory(
            installedKnownIDs: installedKnownIDs,
            checkedDynamicIDs: checkedDynamicIDs,
            installedAppNames: appNames,
            applicationsDirectoryMtimes: mtimes,
            scannedAt: scanTime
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

    private func resolveKnownSpecIDs(context: ScanContext) -> Set<String> {
        var installedKnownIDs = Set<String>()
        var unresolvedSpecs: [(id: String, spec: AgentInstallSpec)] = []
        for (id, spec) in Self.knownSpecs {
            if isSpecInstalledLocally(spec, context: context) {
                installedKnownIDs.insert(id)
            } else if !spec.bundleIDs.isEmpty {
                unresolvedSpecs.append((id: id, spec: spec))
            }
        }
        installedKnownIDs.formUnion(resolveSpecsViaLaunchServices(unresolvedSpecs, context: context))
        let configHome = customLocalIDEConfigHome
            ?? (customAppDirs == nil ? FileManager.default.homeDirectoryForCurrentUser : nil)
        installedKnownIDs.formUnion(Self.detectInstalledLocalIDEConfigIDs(homeDirectory: configHome))
        return installedKnownIDs
    }

    private func isSpecInstalledLocally(_ spec: AgentInstallSpec, context: ScanContext) -> Bool {
        if spec.bundleIDs.contains(where: { context.bundleIDs.contains($0.lowercased()) }) { return true }
        if spec.appNames.contains(where: { Self.matchesAppName($0, in: context.appNames) }) { return true }
        if spec.cliBinaries.contains(where: { context.installedBinaries.contains($0) }) { return true }
        return spec.extensionPrefixes.contains { extPrefix in
            let prefix = extPrefix.lowercased()
            return context.extensionNames.contains {
                $0 == prefix || $0.hasPrefix(prefix + "-") || $0.hasPrefix(prefix + ".")
            }
        }
    }

    private func isSpecInstalledViaLaunchServices(_ spec: AgentInstallSpec, context: ScanContext) -> Bool {
        spec.bundleIDs.contains {
            resolveViaLaunchServices($0, appDirMtimes: context.appDirMtimes, now: context.now) != nil
        }
    }

    private func resolveSpecsViaLaunchServices(
        _ unresolvedSpecs: [(id: String, spec: AgentInstallSpec)],
        context: ScanContext
    ) -> Set<String> {
        guard !unresolvedSpecs.isEmpty, launchServicesResolver != nil || useLaunchServices else { return [] }
        if unresolvedSpecs.count == 1 {
            let item = unresolvedSpecs[0]
            return isSpecInstalledViaLaunchServices(item.spec, context: context) ? [item.id] : []
        }
        let workerCount = min(Self.launchServicesMaxConcurrency, unresolvedSpecs.count)
        let stateLock = NSLock()
        var nextIndex = 0
        var matchedIDs = Set<String>()
        DispatchQueue.concurrentPerform(iterations: workerCount) { _ in
            while true {
                let index: Int = stateLock.withLock {
                    guard nextIndex < unresolvedSpecs.count else { return -1 }
                    defer { nextIndex += 1 }
                    return nextIndex
                }
                guard index >= 0 else { return }
                let item = unresolvedSpecs[index]
                if isSpecInstalledViaLaunchServices(item.spec, context: context) {
                    stateLock.withLock { _ = matchedIDs.insert(item.id) }
                }
            }
        }
        return matchedIDs
    }

    private func invalidateNegativeLaunchServicesEntriesLocked(for appDirMtimes: [String: Date]) {
        guard launchServicesCache.appDirMtimes != appDirMtimes else { return }
        launchServicesCache.appDirMtimes = appDirMtimes
        launchServicesCache.entries = launchServicesCache.entries.filter { $0.value.url != nil }
    }

    private func syncLaunchServicesCacheMtimes(_ mtimes: [String: Date]) {
        launchServicesCacheLock.withLock { invalidateNegativeLaunchServicesEntriesLocked(for: mtimes) }
    }

    private func resolveViaLaunchServices(_ bundleID: String, appDirMtimes: [String: Date], now: Date) -> URL? {
        guard launchServicesResolver != nil || useLaunchServices else { return nil }
        let key = bundleID.lowercased()

        let cachedOutcome: CachedLaunchServicesOutcome? = launchServicesCacheLock.withLock {
            invalidateNegativeLaunchServicesEntriesLocked(for: appDirMtimes)
            guard let entry = launchServicesCache.entries[key] else { return nil }
            let age = now.timeIntervalSince(entry.cachedAt)
            guard age >= 0, age < launchServicesTTL else { return nil }
            return entry
        }

        if let cachedOutcome {
            if let cachedURL = cachedOutcome.url {
                if isValidAppLocation(cachedURL) { return cachedURL }
            } else {
                return nil
            }
        }

        let validURL = queryLaunchServices(bundleID).flatMap { isValidAppLocation($0) ? $0 : nil }
        launchServicesCacheLock.withLock {
            if launchServicesCache.appDirMtimes == appDirMtimes {
                launchServicesCache.entries[key] = CachedLaunchServicesOutcome(url: validURL, cachedAt: now)
            }
        }
        return validURL
    }

    private func queryLaunchServices(_ bundleID: String) -> URL? {
        if let launchServicesResolver { return launchServicesResolver(bundleID) }
        return useLaunchServices ? NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) : nil
    }

    private func isValidAppLocation(_ url: URL) -> Bool {
        let path = url.path(percentEncoded: false)
        guard FileManager.default.fileExists(atPath: path) else { return false }
        let excludedFragments = ["/.Trash/", "/Volumes/", "/DerivedData/", "/.build/"]
        return !excludedFragments.contains { path.contains($0) }
    }

    private func normalizedDirectoryPath(_ rawPath: String) -> String {
        rawPath.count > 1 && rawPath.hasSuffix("/") ? String(rawPath.dropLast()) : rawPath
    }

    private func directoryMtime(atPath path: String, fileManager: FileManager = .default) -> Date? {
        onDirectoryStat?(path)
        guard let attrs = try? fileManager.attributesOfItem(atPath: path),
              let mtime = attrs[.modificationDate] as? Date else { return nil }
        return mtime
    }

    private func currentDirectoryMtimes(for dirs: [URL]) -> [String: Date] {
        var result: [String: Date] = [:]
        for dir in dirs {
            let path = normalizedDirectoryPath(dir.path(percentEncoded: false))
            guard let mtime = directoryMtime(atPath: path) else { continue }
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
        let resolvedDirs = extensionDirs
        let activeKeys = Set(resolvedDirs.map { normalizedDirectoryPath($0.path(percentEncoded: false)) })
        extensionCacheLock.withLock {
            cachedExtensionDirs = cachedExtensionDirs.filter { activeKeys.contains($0.key) }
        }

        var names: [String] = []
        let fileManager = FileManager.default
        for dir in resolvedDirs {
            let key = normalizedDirectoryPath(dir.path(percentEncoded: false))
            guard let mtime = directoryMtime(atPath: key, fileManager: fileManager) else {
                extensionCacheLock.withLock { _ = cachedExtensionDirs.removeValue(forKey: key) }
                continue
            }
            if let cachedNames = cachedExtensionNames(for: key, mtime: mtime) {
                names.append(contentsOf: cachedNames)
                continue
            }

            onExtensionDirectoryRead?(dir)
            guard let items = try? fileManager.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            ) else {
                extensionCacheLock.withLock { _ = cachedExtensionDirs.removeValue(forKey: key) }
                continue
            }
            let dirNames = items.compactMap { item -> String? in
                let name = item.lastPathComponent.lowercased()
                return name.isEmpty ? nil : name
            }
            extensionCacheLock.withLock {
                cachedExtensionDirs[key] = CachedExtensionDirectory(mtime: mtime, names: dirNames)
            }
            names.append(contentsOf: dirNames)
        }
        return names
    }

    private func cachedExtensionNames(for key: String, mtime: Date) -> [String]? {
        extensionCacheLock.withLock {
            guard let cached = cachedExtensionDirs[key], cached.mtime == mtime else { return nil }
            return cached.names
        }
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
        let activeKeys = Set(dirs.map { normalizedDirectoryPath($0) })
        pathDirCacheLock.withLock {
            cachedPathDirs = cachedPathDirs.filter { activeKeys.contains($0.key) }
        }
        guard !targetBinaries.isEmpty else { return [] }

        let fileManager = FileManager.default
        var remaining = targetBinaries
        var found = Set<String>()

        for dir in dirs {
            guard !remaining.isEmpty else { break }
            let key = normalizedDirectoryPath(dir)
            var dirIsDirectory: ObjCBool = false
            let existsAsDir = fileManager.fileExists(atPath: dir, isDirectory: &dirIsDirectory)
                && dirIsDirectory.boolValue
            if !existsAsDir {
                pathDirCacheLock.withLock { _ = cachedPathDirs.removeValue(forKey: key) }
                continue
            }

            if let entries = directoryEntries(for: dir, cacheKey: key, fileManager: fileManager) {
                matchExecutables(
                    in: dir,
                    entries: entries,
                    remaining: &remaining,
                    found: &found,
                    fileManager: fileManager
                )
            } else {
                // Execute-only directories cannot be listed; fall back to direct path probing.
                probeExecutablesDirectly(
                    in: dir,
                    remaining: &remaining,
                    found: &found,
                    fileManager: fileManager
                )
            }
        }
        return found
    }

    private func directoryEntries(
        for dir: String,
        cacheKey: String,
        fileManager: FileManager
    ) -> Set<String>? {
        let mtime = directoryMtime(atPath: dir, fileManager: fileManager)
        if let mtime {
            let cached: Set<String>? = pathDirCacheLock.withLock {
                guard let entry = cachedPathDirs[cacheKey], entry.mtime == mtime else { return nil }
                return entry.entries
            }
            if let cached {
                return cached
            }
        }

        onPathDirectoryRead?(dir)
        guard let listed = try? fileManager.contentsOfDirectory(atPath: dir) else {
            pathDirCacheLock.withLock { _ = cachedPathDirs.removeValue(forKey: cacheKey) }
            return nil
        }

        let entrySet = Set(listed)
        if let mtime {
            pathDirCacheLock.withLock {
                cachedPathDirs[cacheKey] = CachedPathDirectory(mtime: mtime, entries: entrySet)
            }
        }
        return entrySet
    }

    private func matchExecutables(
        in dir: String,
        entries: Set<String>,
        remaining: inout Set<String>,
        found: inout Set<String>,
        fileManager: FileManager
    ) {
        let candidates = entries.count < remaining.count
            ? entries.filter { remaining.contains($0) }
            : remaining.filter { entries.contains($0) }
        for candidate in candidates {
            let fullPath = joinPath(dir, candidate)
            if isExecutableBinary(atPath: fullPath, fileManager: fileManager) {
                found.insert(candidate)
                remaining.remove(candidate)
            }
        }
    }

    private func probeExecutablesDirectly(
        in dir: String,
        remaining: inout Set<String>,
        found: inout Set<String>,
        fileManager: FileManager
    ) {
        for binary in Array(remaining) {
            let fullPath = joinPath(dir, binary)
            if isExecutableBinary(atPath: fullPath, fileManager: fileManager) {
                found.insert(binary)
                remaining.remove(binary)
            }
        }
    }

    private func isExecutableBinary(atPath path: String, fileManager: FileManager) -> Bool {
        var isDir: ObjCBool = false
        guard fileManager.fileExists(atPath: path, isDirectory: &isDir),
              !isDir.boolValue,
              fileManager.isExecutableFile(atPath: path) else { return false }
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

    private func resolvedSearchPathDirs(now: Date) -> [String] {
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
                for dir in loginShellPATHDirs(now: now) { appendDir(dir) }
            }
            return dirs
        }

        if let envPath = ProcessInfo.processInfo.environment["PATH"] {
            for dir in envPath.split(separator: ":").map(String.init) {
                appendDir(dir)
            }
        }
        if useLoginShellPATH {
            for dir in loginShellPATHDirs(now: now) { appendDir(dir) }
        }

        for dir in fallbackSearchPathDirs() { appendDir(dir) }

        return dirs
    }

    private func fallbackSearchPathDirs() -> [String] {
        let rawHome = FileManager.default.homeDirectoryForCurrentUser.path(percentEncoded: false)
        let home = normalizedDirectoryPath(rawHome)
        return [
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
    }

    private func loginShellPATHDirs(now: Date) -> [String] {
        enum CacheCheck {
            case hit([String])
            case cooldownActive
            case fetch
        }

        let check: CacheCheck = pathLock.withLock {
            if let cached = cachedLoginPATHDirs {
                return .hit(cached)
            }
            if let failedAt = lastLoginShellFailureAt {
                let elapsed = now.timeIntervalSince(failedAt)
                if elapsed >= 0, elapsed < loginShellFailureCooldown {
                    return .cooldownActive
                }
            }
            return .fetch
        }

        switch check {
        case let .hit(cached):
            return cached
        case .cooldownActive:
            return []
        case .fetch:
            break
        }

        let command = #"printf "%s" "$PATH""#
        let data: Data? = if let loginShellRunner {
            loginShellRunner(command, 4)
        } else {
            LoginShellRunner.run(command, timeout: 4)
        }
        guard let data, let raw = String(bytes: data, encoding: .utf8) else {
            pathLock.withLock {
                if cachedLoginPATHDirs == nil {
                    lastLoginShellFailureAt = now
                }
            }
            return []
        }

        let dirs = raw.split(separator: ":").map(String.init).filter { !$0.isEmpty }
        pathLock.withLock {
            cachedLoginPATHDirs = dirs
            lastLoginShellFailureAt = nil
        }
        return dirs
    }
}
