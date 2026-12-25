import AppKit
import SwiftUI
import ZMeterCore

/// Stable display names and accent colors per tokscale client id.
enum AgentStyle {
    static func displayName(for id: String) -> String {
        AgentNaming.displayName(for: id)
    }

    /// Concise, unambiguous label used inside narrow treemap tiles before
    /// falling back to mid-word tail truncation (e.g., "Oh My Pi" → "OMP").
    static func shortName(for id: String) -> String {
        AgentNaming.shortName(for: id)
    }

    static func initials(for id: String) -> String {
        AgentNaming.initials(for: id)
    }

    private static let palette: [(Double, Double, Double)] = [
        (0.85, 0.47, 0.34), // clay
        (0.39, 0.40, 0.95), // indigo
        (0.08, 0.72, 0.65), // teal
        (0.13, 0.77, 0.37), // green
        (0.96, 0.62, 0.04), // amber
        (0.55, 0.36, 0.96), // violet
        (0.93, 0.28, 0.60), // pink
        (0.39, 0.45, 0.55) // slate
    ]

    /// Per-agent theme colors — one distinct hue per client so legend dots,
    /// stacked bars and avatar fallbacks all read at a glance. Brand hues
    /// win where they exist (claude, omp, deveco, kimi, zcode); collisions
    /// resolve toward the next brand-plausible hue, never a near-duplicate:
    /// the 30-day window regularly runs omp/claude/zcode/antigravity/hermes/
    /// dsh/codebuddy/antigravity-cli/kimi/cline/autoclaw/deveco side by side.
    private static let named: [String: (Double, Double, Double)] = [
        "claude": (0.85, 0.47, 0.34), // clay
        "zcode": (0.07, 0.07, 0.09), // black
        "hermes": (0.93, 0.28, 0.60), // rose
        "opencode": (0.13, 0.77, 0.37), // green
        "autoclaw": (0.13, 0.77, 0.37), // green
        "codex": (0.55, 0.58, 0.64), // slate
        "gemini": (0.26, 0.52, 0.96), // blue
        "opencodereview": (0.96, 0.62, 0.04), // amber
        "antigravity": (0.02, 0.62, 0.80), // cyan (logo's teal-blue side)
        "omp": (0.55, 0.36, 0.96), // violet
        "pi": (0.86, 0.22, 0.24), // vermilion crimson (distinct from Hermes rose)
        "mcode": (0.93, 0.28, 0.60), // pink
        "cline": (0.39, 0.45, 0.55), // slate
        "codebuddy": (0.39, 0.40, 0.95), // indigo
        "kimi": (0.98, 0.75, 0.14), // yellow
        "copilot": (0.12, 0.62, 0.85), // cyan
        "qwen": (0.49, 0.27, 0.93), // deep violet
        "kiro": (0.56, 0.27, 1.00), // light purple
        "droid": (0.13, 0.65, 0.30), // forest green
        "warp": (0.00, 0.64, 1.00), // sky
        "cursor": (0.40, 0.45, 0.52), // cool steel
        "trae": (0.90, 0.30, 0.30), // red
        "deveco": (0.04, 0.35, 0.96), // HarmonyOS blue
        "dsh": (0.20, 0.22, 0.26), // whale navy (icon ink)
        "antigravity-cli": (0.06, 0.48,
                            0.46), // deep teal (distinct from cyan desktop app & high-contrast with white ink)
        "t3": (0.30, 0.27, 0.58), // night purple (icon's indigo sky)
        "openchamber": (0.32, 0.32, 0.36), // graphite (monochrome cube icon)
        "glm": (0.13, 0.20, 0.42) // navy (GLM brand blue, darkened to hold its own)
    ]

    /// Very light theme colors need a hairline border to stay visible on
    /// light backgrounds (legend dots, chips); derived from luminance so
    /// palette edits can't leave a stale hand-list behind.
    static func isLight(_ id: String) -> Bool {
        luminance(of: id) > 0.82
    }

    /// Very dark theme colors (zcode, dsh, glm) need a subtle light border
    /// on Dark Mode backgrounds so legend dots and bars stay legible.
    static func isDark(_ id: String) -> Bool {
        luminance(of: id) < 0.24
    }

    static func swatchBorder(for id: String, colorScheme: ColorScheme) -> Color {
        if colorScheme == .light, isLight(id) {
            return Color.secondary.opacity(0.45)
        }
        if colorScheme == .dark, isDark(id) {
            return Color.white.opacity(0.35)
        }
        return .clear
    }

    private static func luminance(of id: String) -> Double {
        let rgb = named[id] ?? palette[stableHash(id) % palette.count]
        return 0.299 * rgb.0 + 0.587 * rgb.1 + 0.114 * rgb.2
    }

    static func color(for id: String) -> Color {
        let rgb = named[id] ?? palette[stableHash(id) % palette.count]
        return Color(red: rgb.0, green: rgb.1, blue: rgb.2)
    }

    private static func stableHash(_ s: String) -> Int {
        var hash = 5381
        for byte in s.utf8 {
            hash = ((hash << 5) &+ hash) &+ Int(byte)
        }
        return abs(hash)
    }
}

/// Brand metadata per client, ported from Syrtis's ClientRegistry and
/// AgentIconView: bundle-shipped SVG glyphs rendered via NSImage's native
/// SVG support ("the codexbar approach"). Mono glyphs are tinted white over
/// a brand-color disc; full icons carry their own design; clients without
/// an asset fall back to the installed-app icon or the initial-letter disc.
enum AgentBrand {
    static let colors: [String: String] = [
        "claude": "#d97706", "openclaw": "#dc2626", "gemini": "#60a5fa",
        "opencode": "#1f2937", "codex": "#9ca3af", "copilot": "#1f2937",
        "cursor": "#0ea5e9", "amp": "#10b981", "droid": "#22c55e",
        "hermes": "#a78bfa", "pi": "#f472b6", "kimi": "#fbbf24",
        "junie": "#6b7280", "opencodereview": "#6b7280", "qwen": "#7c3aed",
        "roocode": "#ef4444", "kilocode": "#f97316", "kilo": "#f59e0b",
        "mux": "#06b6d4", "crush": "#ec4899", "synthetic": "#64748b",
        "goose": "#14b8a6", "codebuff": "#8b5cf6", "antigravity": "#3b82f6",
        "zed": "#084fff", "kiro": "#9046ff", "trae": "#ef4444",
        "warp": "#01a4ff", "cline": "#5b8def", "antigravity-cli": "#0f7a75",
        "jcode": "#84cc16", "micode": "#fb923c", "gjc": "#e11d48",
        "grok": "#1f2937", "deveco": "#0a59f5", "omp": "#9b4dff",
        "t3": "#4d4794", "openchamber": "#525257",
        "dsh": "#343842",
        "zai": "#3859ff", "deepseek": "#4d6bfe", "hunyuan": "#0052d9",
        "nvidia": "#74b900", "sensenova": "#5b2eff", "stepfun": "#005aff",
        "minimax": "#f23f5d", "spark": "#0070f0", "ling": "#1677ff",
        "google": "#4285f4", "meta": "#0081fb", "mistral": "#fa520f",
        "doubao": "#3370ff", "wenxin": "#2932e1", "cohere": "#39594d",
        "perplexity": "#1fb8cd", "openrouter": "#6467f2", "liquid": "#27272a",
        "nova": "#ff9900", "longcat": "#f59e0b"
    ]

    /// Mono glyphs tinted white over the brand-color disc.
    static let mono: Set<String> = [
        "claude", "gemini", "opencode", "copilot", "qwen",
        "zai", "deepseek", "hunyuan", "nvidia", "sensenova",
        "stepfun", "minimax", "spark", "ling", "google",
        "meta", "mistral", "doubao", "wenxin", "cohere",
        "perplexity", "openrouter", "liquid", "nova", "longcat"
    ]

    /// Icons that carry their own design and fill the disc as-is.
    static let full: Set<String> = [
        "codex", "droid", "kilocode", "synthetic", "codebuff", "kiro",
        "cursor", "warp", "amp", "pi", "kimi", "cline", "jcode", "micode",
        "gjc", "grok", "hermes", "roocode", "mux", "crush", "goose", "zed",
        "trae", "openclaw", "omp", "deveco", "antigravity", "dsh",
        "t3", "openchamber"
    ]

    /// Full icons with no opaque background of their own — backed with a
    /// solid disc in the brand's presentation color. Everything else draws
    /// on white so dark ink stays legible.
    static let backgroundFills: [String: Color] = [
        "cline": .white, "hermes": .white, "mux": .black, "amp": .black,
        "omp": Color(hex: "#0f0a14"),
        "antigravity-cli": Color(hex: "#132026")
    ]

    static func color(for id: String) -> Color {
        if let hex = colors[id] { return Color(hex: hex) }
        return AgentStyle.color(for: id)
    }
}

extension Color {
    init(hex: String) {
        var value = hex.trimmingCharacters(in: .whitespaces)
        if value.hasPrefix("#") { value.removeFirst() }
        guard value.count == 6, let rgb = UInt64(value, radix: 16) else {
            self = .gray
            return
        }
        self = Color(
            red: CGFloat((rgb >> 16) & 0xFF) / 255,
            green: CGFloat((rgb >> 8) & 0xFF) / 255,
            blue: CGFloat(rgb & 0xFF) / 255
        )
    }
}

private final class InstalledAppsCache: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [(name: String, path: String)]?
    private var generation: UInt64 = 0

    func snapshot() -> (entries: [(name: String, path: String)]?, generation: UInt64) {
        lock.lock()
        defer { lock.unlock() }
        return (entries, generation)
    }

    func store(_ apps: [(name: String, path: String)], ifGenerationMatches expected: UInt64) {
        lock.lock()
        defer { lock.unlock() }
        guard generation == expected else { return }
        entries = apps
    }

    func invalidate() {
        lock.lock()
        defer { lock.unlock() }
        generation &+= 1
        entries = nil
    }
}

@MainActor
final class AgentIconStore: ObservableObject {
    nonisolated static let shared = AgentIconStore()

    @Published private(set) var revision: UInt64 = 0
    @Published private(set) var invalidationGeneration: UInt64 = 0

    private nonisolated init() {}

    fileprivate func notifyIconLoaded() {
        revision &+= 1
    }

    fileprivate func notifyInvalidated() {
        invalidationGeneration &+= 1
    }

    fileprivate func resetForTesting() {
        revision = 0
        invalidationGeneration = 0
    }
}

/// Loads brand assets from the bundle (Resources/icons) and installed-app
/// icons for clients without one (ZCode.app, CodeBuddy CN.app, VS Code, ...).
/// All disk I/O, LaunchServices IPC, and bitmap rasterization run off `@MainActor`.
@MainActor
enum AgentIcon {
    struct TrimmedAsset {
        let image: NSImage
        let fit: CGFloat
        let isFullBleed: Bool
    }

    private nonisolated static let queue = DispatchQueue(label: "zmeter.agentIcon", qos: .utility)
    private nonisolated static let installedAppsStore = InstalledAppsCache()

    private static var assetCache: [String: TrimmedAsset] = [:]
    private(set) static var assetMissing: Set<String> = []
    private(set) static var inFlightAssets: Set<String> = []
    private static var pendingAssetClients: [String: Set<String>] = [:]
    private static var assetCacheGeneration: UInt64 = 0

    private static var appCache: [String: NSImage] = [:]
    private(set) static var appMissing: Set<String> = []
    private(set) static var inFlightApps: Set<String> = []
    private(set) static var appCacheGeneration: UInt64 = 0

    static var assetLoader: (@Sendable (String) -> TrimmedAsset?)?
    static var appIconLoader: (@Sendable (String) -> NSImage?)?

    static func invalidateInstalledAppsCache() {
        appCacheGeneration &+= 1
        appMissing.removeAll()
        inFlightApps.removeAll()
        installedAppsStore.invalidate()
        AgentIconStore.shared.notifyInvalidated()
    }

    static func resetForTesting() {
        assetCacheGeneration &+= 1
        assetCache.removeAll()
        assetMissing.removeAll()
        inFlightAssets.removeAll()
        pendingAssetClients.removeAll()
        appCacheGeneration &+= 1
        appCache.removeAll()
        appMissing.removeAll()
        inFlightApps.removeAll()
        installedAppsStore.invalidate()
        assetLoader = nil
        appIconLoader = nil
        AgentIconStore.shared.resetForTesting()
    }

    static func flushQueueForTesting(completion: @escaping @MainActor () -> Void) {
        queue.async {
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    completion()
                }
            }
        }
    }

    nonisolated static func assetID(for id: String) -> String {
        switch id {
        case "antigravity-cli": "antigravity"
        case "mcode": "micode"
        default: id
        }
    }

    static func cachedAsset(_ id: String) -> TrimmedAsset? {
        assetCache[assetID(for: id)]
    }

    static func cachedAppIcon(for clientID: String) -> NSImage? {
        appCache[clientID]
    }

    static func asset(_ id: String) -> NSImage? {
        cachedAsset(id)?.image
    }

    /// Whether the asset already carries an opaque square/rounded-square tile
    /// that fills the inscribed circle and should render edge-to-edge without
    /// a white backdrop disc.
    static func isFullBleed(_ id: String) -> Bool {
        cachedAsset(id)?.isFullBleed ?? false
    }

    static func requestLoad(for clientID: String) {
        let resolvedID = assetID(for: clientID)
        if assetCache[resolvedID] != nil { return }

        let hasBundledBrand = AgentBrand.mono.contains(resolvedID) || AgentBrand.full.contains(resolvedID)
        if hasBundledBrand, !assetMissing.contains(resolvedID) {
            pendingAssetClients[resolvedID, default: []].insert(clientID)
            guard inFlightAssets.insert(resolvedID).inserted else { return }
            let assetGeneration = assetCacheGeneration
            let customAssetLoader = assetLoader
            queue.async {
                let trimmed: TrimmedAsset? = if let customAssetLoader {
                    customAssetLoader(resolvedID)
                } else {
                    Self.loadAssetFromDisk(resolvedID)
                }
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard assetGeneration == Self.assetCacheGeneration else { return }
                        Self.inFlightAssets.remove(resolvedID)
                        let waiters = Self.pendingAssetClients.removeValue(forKey: resolvedID) ?? []
                        if let trimmed {
                            Self.assetCache[resolvedID] = trimmed
                            AgentIconStore.shared.notifyIconLoaded()
                        } else {
                            Self.assetMissing.insert(resolvedID)
                            for waiterID in waiters {
                                Self.requestAppIconLoad(for: waiterID)
                            }
                        }
                    }
                }
            }
            return
        }

        requestAppIconLoad(for: clientID)
    }

    private static func requestAppIconLoad(for clientID: String) {
        if appCache[clientID] != nil || appMissing.contains(clientID) { return }
        guard inFlightApps.insert(clientID).inserted else { return }
        let generation = appCacheGeneration
        let customAppLoader = appIconLoader
        queue.async {
            let image: NSImage? = if let customAppLoader {
                customAppLoader(clientID)
            } else {
                Self.resolveApp(clientID).map { Self.clampedToSRGB($0) }
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard generation == Self.appCacheGeneration else { return }
                    Self.inFlightApps.remove(clientID)
                    if let image {
                        Self.appCache[clientID] = image
                        AgentIconStore.shared.notifyIconLoaded()
                    } else {
                        Self.appMissing.insert(clientID)
                    }
                }
            }
        }
    }

    static func prewarm(clientIDs: [String]) {
        var seen: Set<String> = []
        for clientID in clientIDs where seen.insert(clientID).inserted {
            requestLoad(for: clientID)
        }
    }

    /// Asynchronously populates caches for the given client IDs before
    /// single-pass `ImageRenderer` PNG exports without blocking `@MainActor`.
    static func prewarmAsync(clientIDs: [String]) async {
        let uniqueClientIDs = deduplicatedClientIDs(clientIDs)
        guard !uniqueClientIDs.isEmpty else { return }

        var didAddImage = false
        let assetsToLoad = uncachedAssetIDs(for: uniqueClientIDs)
        if !assetsToLoad.isEmpty {
            let assetGeneration = assetCacheGeneration
            let customAssetLoader = assetLoader
            let loadedAssets = await loadAssetsOnQueue(assetsToLoad, customLoader: customAssetLoader)
            guard assetGeneration == assetCacheGeneration else { return }
            if applyLoadedAssets(loadedAssets) {
                didAddImage = true
            }
        }

        let appsToLoad = uncachedAppClientIDs(for: uniqueClientIDs)
        if !appsToLoad.isEmpty {
            let generation = appCacheGeneration
            let customAppLoader = appIconLoader
            let loadedApps = await loadAppsOnQueue(appsToLoad, customLoader: customAppLoader)
            if generation == appCacheGeneration, applyLoadedApps(loadedApps) {
                didAddImage = true
            }
        }

        if didAddImage {
            AgentIconStore.shared.notifyIconLoaded()
        }
    }

    /// Synchronously populates caches for the given client IDs before
    /// single-pass `ImageRenderer` PNG exports, which do not wait for `.task`.
    static func prewarmSync(clientIDs: [String]) {
        let uniqueClientIDs = deduplicatedClientIDs(clientIDs)
        guard !uniqueClientIDs.isEmpty else { return }

        var didAddImage = false
        let assetsToLoad = uncachedAssetIDs(for: uniqueClientIDs)
        if !assetsToLoad.isEmpty {
            let customAssetLoader = assetLoader
            let loadedAssets: [(String, TrimmedAsset?)] = queue.sync {
                Self.loadAssetsBatch(assetsToLoad, customLoader: customAssetLoader)
            }
            if applyLoadedAssets(loadedAssets) {
                didAddImage = true
            }
        }

        let appsToLoad = uncachedAppClientIDs(for: uniqueClientIDs)
        if !appsToLoad.isEmpty {
            let generation = appCacheGeneration
            let customAppLoader = appIconLoader
            let loadedApps: [(String, NSImage?)] = queue.sync {
                Self.loadAppsBatch(appsToLoad, customLoader: customAppLoader)
            }
            if generation == appCacheGeneration, applyLoadedApps(loadedApps) {
                didAddImage = true
            }
        }

        if didAddImage {
            AgentIconStore.shared.notifyIconLoaded()
        }
    }

    private static func deduplicatedClientIDs(_ clientIDs: [String]) -> [String] {
        var uniqueClientIDs: [String] = []
        var seenClients: Set<String> = []
        for clientID in clientIDs where seenClients.insert(clientID).inserted {
            uniqueClientIDs.append(clientID)
        }
        return uniqueClientIDs
    }

    private static func uncachedAssetIDs(for clientIDs: [String]) -> [String] {
        var assetsToLoad: [String] = []
        var seenAssets: Set<String> = []
        for clientID in clientIDs {
            let resolvedID = assetID(for: clientID)
            let isBundled = AgentBrand.mono.contains(resolvedID) || AgentBrand.full.contains(resolvedID)
            guard isBundled,
                  seenAssets.insert(resolvedID).inserted,
                  assetCache[resolvedID] == nil,
                  !assetMissing.contains(resolvedID) else { continue }
            assetsToLoad.append(resolvedID)
        }
        return assetsToLoad
    }

    private static func uncachedAppClientIDs(for clientIDs: [String]) -> [String] {
        clientIDs.filter { clientID in
            let resolvedID = assetID(for: clientID)
            return assetCache[resolvedID] == nil
                && appCache[clientID] == nil
                && !appMissing.contains(clientID)
        }
    }

    private static func applyLoadedAssets(_ loadedAssets: [(String, TrimmedAsset?)]) -> Bool {
        var didAddImage = false
        for (resolvedID, trimmed) in loadedAssets {
            inFlightAssets.remove(resolvedID)
            pendingAssetClients.removeValue(forKey: resolvedID)
            if let trimmed {
                assetCache[resolvedID] = trimmed
                didAddImage = true
            } else {
                assetMissing.insert(resolvedID)
            }
        }
        return didAddImage
    }

    private static func applyLoadedApps(_ loadedApps: [(String, NSImage?)]) -> Bool {
        var didAddImage = false
        for (clientID, image) in loadedApps {
            inFlightApps.remove(clientID)
            if let image {
                appCache[clientID] = image
                didAddImage = true
            } else {
                appMissing.insert(clientID)
            }
        }
        return didAddImage
    }

    private nonisolated static func loadAssetsOnQueue(
        _ assetIDs: [String],
        customLoader: (@Sendable (String) -> TrimmedAsset?)?
    ) async -> [(String, TrimmedAsset?)] {
        await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: Self.loadAssetsBatch(assetIDs, customLoader: customLoader))
            }
        }
    }

    private nonisolated static func loadAppsOnQueue(
        _ clientIDs: [String],
        customLoader: (@Sendable (String) -> NSImage?)?
    ) async -> [(String, NSImage?)] {
        await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: Self.loadAppsBatch(clientIDs, customLoader: customLoader))
            }
        }
    }

    private nonisolated static func loadAssetsBatch(
        _ assetIDs: [String],
        customLoader: (@Sendable (String) -> TrimmedAsset?)?
    ) -> [(String, TrimmedAsset?)] {
        assetIDs.map { resolvedID in
            let trimmed: TrimmedAsset? = if let customLoader {
                customLoader(resolvedID)
            } else {
                Self.loadAssetFromDisk(resolvedID)
            }
            return (resolvedID, trimmed)
        }
    }

    private nonisolated static func loadAppsBatch(
        _ clientIDs: [String],
        customLoader: (@Sendable (String) -> NSImage?)?
    ) -> [(String, NSImage?)] {
        clientIDs.map { clientID in
            let image: NSImage? = if let customLoader {
                customLoader(clientID)
            } else {
                Self.resolveApp(clientID).map { Self.clampedToSRGB($0) }
            }
            return (clientID, image)
        }
    }

    private nonisolated static func loadAssetFromDisk(_ resolvedID: String) -> TrimmedAsset? {
        for ext in ["svg", "png"] {
            guard let url = Bundle.main.resourceURL?.appending(path: "icons/\(resolvedID).\(ext)") else {
                continue
            }
            if let raw = NSImage(contentsOf: url), let trimmed = alphaTrimmed(raw) {
                return trimmed
            }
        }
        return nil
    }

    /// Rasterizes to a true square canvas cropped to the artwork's alpha
    /// bounding box (centered, never stretched), so every brand mark fills
    /// its canvas and all discs carry marks of the same relative size
    /// regardless of source padding. Also detects full-bleed tiles and
    /// computes the circle-safe scale for cut-out marks.
    nonisolated static func alphaTrimmed(_ image: NSImage) -> TrimmedAsset? {
        let canvas = 128
        guard let sRGB = CGColorSpace(name: CGColorSpace.sRGB),
              let base = CGContext(
                  data: nil, width: canvas, height: canvas,
                  bitsPerComponent: 8, bytesPerRow: canvas * 4, space: sRGB,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else { return nil }
        base.interpolationQuality = .high
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: base, flipped: false)
        image.draw(
            in: NSRect(x: 0, y: 0, width: canvas, height: canvas),
            from: .zero,
            operation: .sourceOver,
            fraction: 1
        )
        NSGraphicsContext.restoreGraphicsState()

        guard let data = base.data else { return nil }
        let bytes = data.bindMemory(to: UInt8.self, capacity: canvas * canvas * 4)
        // scan in one known 8-bit RGBA layout — NSBitmapImageRep's byte
        // order varies (16bpc reps put alpha elsewhere) and broke cropping
        var minX = canvas, minY = canvas, maxX = -1, maxY = -1
        for y in 0 ..< canvas {
            let row = y * canvas * 4
            for x in 0 ..< canvas where bytes[row + x * 4 + 3] > 8 {
                if x < minX { minX = x }
                if x > maxX { maxX = x }
                if y < minY { minY = y }
                if y > maxY { maxY = y }
            }
        }
        guard let flat = base.makeImage() else { return nil }
        guard maxX >= minX, maxY >= minY else {
            return TrimmedAsset(
                image: NSImage(cgImage: flat, size: NSSize(width: canvas, height: canvas)),
                fit: 0.9,
                isFullBleed: false
            )
        }

        let rawW = maxX - minX + 1
        let rawH = maxY - minY + 1
        let rawSide = max(rawW, rawH)
        let rawCX = Double(minX + maxX) / 2.0
        let rawCY = Double(minY + maxY) / 2.0
        let probeRadius2 = pow(0.94 * (Double(rawSide) / 2.0), 2)
        var circleTotal = 0
        var circleOpaque = 0
        for y in minY ... maxY {
            let row = y * canvas * 4
            let dy = Double(y) - rawCY
            for x in minX ... maxX {
                let dx = Double(x) - rawCX
                if dx * dx + dy * dy <= probeRadius2 {
                    circleTotal += 1
                    if bytes[row + x * 4 + 3] > 128 {
                        circleOpaque += 1
                    }
                }
            }
        }
        let aspectRatio = Double(min(rawW, rawH)) / Double(max(rawSide, 1))
        let isFullBleed = aspectRatio >= 0.90
            && circleTotal > 0
            && (Double(circleOpaque) / Double(circleTotal)) >= 0.95

        // a hair of padding keeps anti-aliased edges on cut-out marks;
        // full-bleed tiles crop flush so no transparent border bleeds in
        let inset = isFullBleed ? 0 : 1
        let cropX = max(0, minX - inset)
        let cropY = max(0, minY - inset)
        let cropW = min(canvas - cropX, maxX - minX + 1 + inset * 2)
        let cropH = min(canvas - cropY, maxY - minY + 1 + inset * 2)
        guard let cropped = flat.cropping(to: CGRect(x: cropX, y: cropY, width: cropW, height: cropH)) else { return nil }
        let side = max(cropW, cropH)
        guard let square = CGContext(
            data: nil, width: side, height: side,
            bitsPerComponent: 8, bytesPerRow: side * 4, space: sRGB,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        square.interpolationQuality = .high
        let ox = (side - cropW) / 2
        let oy = (side - cropH) / 2
        square.draw(cropped, in: CGRect(
            x: CGFloat(ox), y: CGFloat(oy),
            width: CGFloat(cropW), height: CGFloat(cropH)
        ))
        // circle-safe scale computed directly from the already-scanned alpha buffer
        let half = CGFloat(side) / 2
        let cx = CGFloat(cropX) + CGFloat(cropW) / 2
        let cy = CGFloat(cropY) + CGFloat(cropH) / 2
        var maxR2 = 0.0
        for y in minY ... maxY {
            let row = y * canvas * 4
            let dy = CGFloat(y) + 0.5 - cy
            for x in minX ... maxX where bytes[row + x * 4 + 3] > 8 {
                let dx = CGFloat(x) + 0.5 - cx
                let r2 = Double(dx * dx + dy * dy)
                if r2 > maxR2 { maxR2 = r2 }
            }
        }
        let computedFit = maxR2 > 0 ? CGFloat(min(1.0, Double(half) / maxR2.squareRoot())) : 0.9
        guard let squareImage = square.makeImage() else { return nil }
        return TrimmedAsset(
            image: NSImage(cgImage: squareImage, size: NSSize(width: side, height: side)),
            fit: isFullBleed ? 1.0 : computedFit,
            isFullBleed: isFullBleed
        )
    }

    static func appIcon(for clientID: String) -> NSImage? {
        cachedAppIcon(for: clientID)
    }

    /// macOS 26 Liquid Glass app icons carry extended-range color (HDR
    /// specular highlights). SwiftUI promotes any layer holding one to EDR,
    /// which makes ImageRenderer emit 16-bit BT.2100 PQ PNGs that every SDR
    /// viewer tone-maps to washed-out gray. Rasterizing into a plain 8-bit
    /// sRGB bitmap clamps the out-of-gamut pixels (invisible at icon sizes)
    /// and keeps exports in sRGB.
    private nonisolated static func clampedToSRGB(_ image: NSImage) -> NSImage {
        let canvas = 128
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: canvas,
            pixelsHigh: canvas,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else { return image }
        rep.size = image.size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(origin: .zero, size: image.size),
                   from: .zero, operation: .sourceOver, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        let result = NSImage(size: image.size)
        result.addRepresentation(rep)
        return result
    }

    private nonisolated static let appDirs: [URL] = [
        URL(filePath: "/Applications"),
        FileManager.default.homeDirectoryForCurrentUser.appending(component: "Applications")
    ]

    private nonisolated static let bundleIDs: [String: [String]] = [
        "claude": ["com.anthropic.claudefordesktop"],
        "cursor": ["com.todesktop.230313mzl4w4u92"],
        "zed": ["dev.zed.Zed"],
        "warp": ["dev.warp.Warp-Stable"],
        "cline": ["com.microsoft.VSCode"],
        "roocode": ["com.microsoft.VSCode"],
        "kilocode": ["com.microsoft.VSCode"],
        "kilo": ["com.microsoft.VSCode"],
        "gemini": ["com.google.Gemini"],
        "antigravity": ["com.google.antigravity"],
        "antigravity-cli": ["com.google.antigravity"],
        "t3": ["com.t3tools.t3code"],
        "openchamber": ["dev.openchamber.desktop"],
        "dsh": ["com.deepseek.dsh"]
    ]

    private nonisolated static let appNames: [String: [String]] = [
        "zcode": ["zcode", "z.ai"],
        "autoclaw": ["autoclaw"],
        "antigravity": ["antigravity"],
        "antigravity-cli": ["antigravity"],
        "claude": ["claude", "claude code"],
        "codex": ["codex", "chatgpt"],
        "opencode": ["opencode"],
        "hermes": ["hermes", "hermes agent"],
        "omp": ["oh my pi"],
        "micode": ["mimo", "mimo code", "xiaomi mimo ai"],
        "mcode": ["mimo", "mimo code"],
        "codebuddy": ["codebuddy"],
        "opencodereview": ["opencodereview", "opencode review"],
        "t3": ["t3 code", "t3"]
    ]

    private nonisolated static func installedApps() -> [(name: String, path: String)] {
        let snapshot = installedAppsStore.snapshot()
        if let cached = snapshot.entries { return cached }
        var apps: [(name: String, path: String)] = []
        for dir in appDirs {
            guard let items = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else {
                continue
            }
            for item in items where item.pathExtension == "app" {
                apps.append((
                    item.deletingPathExtension().lastPathComponent.lowercased(),
                    item.path(percentEncoded: false)
                ))
            }
        }
        installedAppsStore.store(apps, ifGenerationMatches: snapshot.generation)
        return apps
    }

    private nonisolated static func resolveApp(_ clientID: String) -> NSImage? {
        for bundleID in bundleIDs[clientID] ?? [] {
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
                return NSWorkspace.shared.icon(forFile: url.path(percentEncoded: false))
            }
        }
        let wanted = Set((appNames[clientID] ?? []) + [clientID.lowercased()])
        let apps = installedApps()
        // Loosen the match progressively: "CodeBuddy.app" → "CodeBuddy CN.app".
        for mode in [MatchMode.exact, .prefix, .contains] {
            for app in apps {
                let hit: Bool = switch mode {
                case .exact: wanted.contains(app.name)
                case .prefix: wanted.contains { app.name.hasPrefix($0) }
                case .contains: wanted.contains { app.name.contains($0) }
                }
                if hit {
                    return NSWorkspace.shared.icon(forFile: app.path)
                }
            }
        }
        return nil
    }

    private enum MatchMode {
        case exact, prefix, contains
    }
}

struct AgentIconView: View {
    let clientID: String
    var size: CGFloat = 24
    /// Optional hairline ring for pale icons on light/dark cards.
    /// Automatically skipped for `antigravity-cli`, which carries its own
    /// teal rim and terminal badge.
    var ringColor: Color?

    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject private var iconStore = AgentIconStore.shared

    /// Every variant renders inside the same size×size circle so mixed
    /// sources (brand SVG, app icon, initials) keep one shape and weight.
    var body: some View {
        let brand = AgentBrand.color(for: clientID)
        let resolvedID = AgentIcon.assetID(for: clientID)
        let isAntigravityCLI = clientID == "antigravity-cli"
        let showCLIBadge = isAntigravityCLI && size >= 18
        let loadTaskID = "\(clientID)#\(iconStore.invalidationGeneration)"
        return ZStack {
            if let asset = AgentIcon.cachedAsset(clientID) {
                if AgentBrand.mono.contains(resolvedID) {
                    Circle().fill(brand)
                    Image(nsImage: asset.image)
                        .renderingMode(.template)
                        .resizable()
                        .scaledToFit()
                        .frame(width: size * 0.64, height: size * 0.64)
                        .foregroundStyle(.white)
                } else {
                    let fullBleed = !isAntigravityCLI && asset.isFullBleed
                    if fullBleed {
                        Image(nsImage: asset.image)
                            .resizable()
                            .interpolation(.high)
                            .scaledToFill()
                            .frame(width: size * 1.03, height: size * 1.03)
                            .frame(width: size, height: size)
                            .clipShape(Circle())
                    } else {
                        let defaultDiscFill: Color = colorScheme == .dark ? Color(white: 0.96) : .white
                        Circle()
                            .fill(AgentBrand.backgroundFills[clientID] ?? AgentBrand
                                .backgroundFills[resolvedID] ?? defaultDiscFill)
                        let markScale = asset.fit * (isAntigravityCLI ? 0.84 : 0.90)
                        Image(nsImage: asset.image)
                            .resizable()
                            .interpolation(.high)
                            .scaledToFit()
                            .frame(width: size * markScale, height: size * markScale)
                            .offset(
                                x: showCLIBadge ? -size * 0.035 : 0,
                                y: showCLIBadge ? -size * 0.035 : 0
                            )
                        if isAntigravityCLI {
                            Circle()
                                .strokeBorder(
                                    Color(red: 0.10, green: 0.72, blue: 0.68).opacity(0.80),
                                    lineWidth: size >= 18 ? 1.0 : 0.85
                                )
                            if showCLIBadge {
                                let badgeSize = max(7.0, size * 0.37)
                                ZStack {
                                    Circle()
                                        .fill(Color(red: 0.06, green: 0.50, blue: 0.47))
                                    Circle()
                                        .strokeBorder(Color(hex: "#132026"), lineWidth: size >= 20 ? 0.9 : 0.8)
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: badgeSize * 0.52, weight: .bold))
                                        .foregroundStyle(.white)
                                }
                                .frame(width: badgeSize, height: badgeSize)
                                .frame(width: size, height: size, alignment: .bottomTrailing)
                            }
                        }
                    }
                }
            } else if let appIcon = AgentIcon.cachedAppIcon(for: clientID) {
                // macOS app icons carry transparent padding around their
                // rounded-square artwork; scale past it so the artwork fills
                // the same circle as every other variant.
                Image(nsImage: appIcon)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(width: size * 1.35, height: size * 1.35)
                    .frame(width: size, height: size)
                    .clipShape(Circle())
            } else {
                Circle().fill(brand)
                Text(AgentStyle.initials(for: clientID))
                    .font(.system(size: size * 0.38, weight: .heavy, design: .rounded))
                    .foregroundStyle(.white)
            }
            if !isAntigravityCLI, let ringColor {
                Circle().strokeBorder(ringColor, lineWidth: size >= 16 ? 0.5 : 0.4)
            }
        }
        .frame(width: size, height: size)
        .task(id: loadTaskID) {
            AgentIcon.requestLoad(for: clientID)
        }
    }
}

/// Deterministic per-model colors so the stacked chart and legend agree.
enum ModelColor {
    /// Semantic colors for the token-kind bars (cache / input / reasoning / output / cache write).
    static let input = Color(red: 0.26, green: 0.52, blue: 0.96)
    static let output = Color(red: 0.13, green: 0.77, blue: 0.37)
    static let cacheRead = Color(red: 0.96, green: 0.62, blue: 0.04)
    static let cacheWrite = Color(red: 0.55, green: 0.36, blue: 0.96)
    static let reasoning = Color(red: 0.93, green: 0.28, blue: 0.60)

    /// Ordered swatch ramp for the 30-day card: the k-th largest model takes
    /// palette[k], so neighboring legend rows and adjacent stacked segments
    /// always contrast. Hue families alternate warm/cool; the first eight are
    /// pairwise distinct at a glance, later entries reuse hue families only
    /// once they sit far apart in rank. Mid-tone shades read on both the
    /// light and dark card backgrounds.
    static let palette: [Color] = [
        Color(red: 0.19, green: 0.45, blue: 0.88), // refined sapphire blue (WCAG AA on white)
        Color(red: 0.94, green: 0.54, blue: 0.14), // luminous warm amber (no mud brown)
        Color(red: 0.11, green: 0.64, blue: 0.48), // mineral jade emerald
        Color(red: 0.84, green: 0.30, blue: 0.52), // berry rose
        Color(red: 0.48, green: 0.38, blue: 0.88), // iris violet
        Color(red: 0.09, green: 0.59, blue: 0.70), // ocean teal
        Color(red: 0.85, green: 0.36, blue: 0.28), // terracotta coral
        Color(red: 0.36, green: 0.62, blue: 0.28), // botanical sage
        Color(red: 0.42, green: 0.50, blue: 0.62), // titanium slate
        Color(red: 0.76, green: 0.54, blue: 0.18), // antique ochre
        Color(red: 0.68, green: 0.34, blue: 0.76), // orchid plum
        Color(red: 0.32, green: 0.40, blue: 0.84) // periwinkle indigo
    ]

    /// One color per model, assigned by usage rank over a largest-first
    /// list. Past the palette the color repeats dimmed — minor models read
    /// as receding slivers instead of faking hues the eye can't hold apart.
    static func assign(_ rankedModels: [String]) -> [String: Color] {
        var map: [String: Color] = [:]
        for (rank, model) in rankedModels.enumerated() where map[model] == nil {
            let base = palette[rank % palette.count]
            map[model] = rank < palette.count ? base : base.opacity(0.5)
        }
        return map
    }

    /// Fallback when no ranking is available (stable hash scatter).
    static func color(for model: String) -> Color {
        var hash = 5381
        for byte in model.utf8 {
            hash = ((hash << 5) &+ hash) &+ Int(byte)
        }
        return palette[abs(hash) % palette.count]
    }

    /// Maps canonical or vendor-prefixed model names to a matching `AgentIconView` client ID.
    static func iconClientID(for model: String) -> String? {
        ModelVendor.resolve(for: model)?.iconID
    }
}

/// Maps model identifiers (canonical or vendor/gateway-prefixed) to their owning
/// company, organization, or vendor brand icon.
enum ModelVendor: CaseIterable, Equatable {
    case googleGemini
    case google
    case anthropic
    case openai
    case zhipu
    case deepseek
    case alibaba
    case moonshot
    case tencent
    case nvidia
    case sensetime
    case stepfun
    case minimax
    case iflytek
    case antgroup
    case xiaomi
    case xai
    case meta
    case mistral
    case bytedance
    case baidu
    case cohere
    case perplexity
    case openrouter
    case liquid
    case amazon
    case meituan

    var iconID: String {
        switch self {
        case .googleGemini: "gemini"
        case .google: "google"
        case .anthropic: "claude"
        case .openai: "codex"
        case .zhipu: "zai"
        case .deepseek: "deepseek"
        case .alibaba: "qwen"
        case .moonshot: "kimi"
        case .tencent: "hunyuan"
        case .nvidia: "nvidia"
        case .sensetime: "sensenova"
        case .stepfun: "stepfun"
        case .minimax: "minimax"
        case .iflytek: "spark"
        case .antgroup: "ling"
        case .xiaomi: "micode"
        case .xai: "grok"
        case .meta: "meta"
        case .mistral: "mistral"
        case .bytedance: "doubao"
        case .baidu: "wenxin"
        case .cohere: "cohere"
        case .perplexity: "perplexity"
        case .openrouter: "openrouter"
        case .liquid: "liquid"
        case .amazon: "nova"
        case .meituan: "longcat"
        }
    }

    static func resolve(for model: String) -> ModelVendor? {
        let normalized = model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalized.isEmpty else { return nil }

        let parts = normalized.split(separator: "/", omittingEmptySubsequences: true)
        let namespace = parts.count >= 2 ? String(parts[0]) : nil
        let tail = parts.last.map(String.init) ?? normalized

        var cleanTail = tail
        if cleanTail.hasPrefix("sn-"), cleanTail.count > 3 {
            cleanTail = String(cleanTail.dropFirst(3))
        }
        if cleanTail.hasPrefix("zai_") {
            let rest = String(cleanTail.dropFirst(4))
            if rest.hasPrefix("glm") {
                cleanTail = rest
            }
        }

        if let hit = resolveByModelToken(cleanTail) {
            return hit
        }
        if let namespace, let nsHit = resolveByNamespace(namespace) {
            return nsHit
        }
        return resolveByNamespace(cleanTail)
    }

    private static func matchesCodePrefix(_ s: String, _ code: String) -> Bool {
        s == code || s.hasPrefix("\(code)-") || s.hasPrefix("\(code).")
    }

    private static func resolveByModelToken(_ token: String) -> ModelVendor? {
        if token.hasPrefix("gemini") { return .googleGemini }
        if token.hasPrefix("gemma") || token.hasPrefix("palm") { return .google }
        if token.hasPrefix("claude") { return .anthropic }
        if token.hasPrefix("gpt")
            || token.hasPrefix("codex")
            || token.hasPrefix("chatgpt")
            || matchesCodePrefix(token, "o1")
            || matchesCodePrefix(token, "o3")
            || matchesCodePrefix(token, "o4")
        {
            return .openai
        }
        if token.hasPrefix("glm")
            || token.hasPrefix("chatglm")
            || token.hasPrefix("codegeex")
            || token.hasPrefix("zhipu")
            || token == "zai"
            || token.hasPrefix("zai_")
            || token.hasPrefix("zai-")
        {
            return .zhipu
        }
        if token.hasPrefix("deepseek")
            || token.hasPrefix("dsv")
            || token.hasPrefix("ds-")
        {
            return .deepseek
        }
        if token.hasPrefix("qwen")
            || token.hasPrefix("qwq")
            || token.hasPrefix("qvq")
        {
            return .alibaba
        }
        if token.hasPrefix("kimi")
            || token.hasPrefix("moonshot")
            || matchesCodePrefix(token, "k2")
            || matchesCodePrefix(token, "k3")
        {
            return .moonshot
        }
        if token.hasPrefix("hunyuan")
            || token.hasPrefix("hy3")
            || token.hasPrefix("hy4")
        {
            return .tencent
        }
        if token.hasPrefix("nemotron") || token.contains("-nemotron") {
            return .nvidia
        }
        if token.hasPrefix("sensenova") { return .sensetime }
        if token.hasPrefix("step-") || token.hasPrefix("stepfun") { return .stepfun }
        if token.hasPrefix("minimax") || token.hasPrefix("abab") { return .minimax }
        if token.hasPrefix("astron") || token.hasPrefix("spark") { return .iflytek }
        if token.hasPrefix("ling-")
            || token.hasPrefix("ring-")
            || token.hasPrefix("bailing")
        {
            return .antgroup
        }
        if token.hasPrefix("mimo") { return .xiaomi }
        if token.hasPrefix("grok") { return .xai }
        if token.hasPrefix("llama") || token.hasPrefix("meta-llama") { return .meta }
        if token.hasPrefix("mistral")
            || token.hasPrefix("mixtral")
            || token.hasPrefix("codestral")
            || token.hasPrefix("devstral")
            || token.hasPrefix("pixtral")
            || token.hasPrefix("magistral")
            || token.hasPrefix("ministral")
            || token.hasPrefix("voxtral")
        {
            return .mistral
        }
        if token.hasPrefix("doubao")
            || token.hasPrefix("seed-")
            || token.hasPrefix("skylark")
        {
            return .bytedance
        }
        if token.hasPrefix("ernie") || token.hasPrefix("wenxin") { return .baidu }
        if token.hasPrefix("command") || token.hasPrefix("aya-") { return .cohere }
        if token.hasPrefix("sonar")
            || token.hasPrefix("perplexity")
            || token == "r1-1776"
        {
            return .perplexity
        }
        if token.hasPrefix("lfm") { return .liquid }
        if token.hasPrefix("nova-") || token.hasPrefix("titan-") { return .amazon }
        if token.hasPrefix("longcat") { return .meituan }
        return nil
    }

    private static func resolveByNamespace(_ ns: String) -> ModelVendor? {
        switch ns {
        case "google": .google
        case "anthropic": .anthropic
        case "openai": .openai
        case "z-ai", "zhipu", "bigmodel", "zai": .zhipu
        case "deepseek": .deepseek
        case "alibaba", "qwen", "dashscope": .alibaba
        case "moonshot", "moonshotai": .moonshot
        case "tencent", "hunyuan": .tencent
        case "nvidia": .nvidia
        case "sensetime", "sensenova": .sensetime
        case "stepfun": .stepfun
        case "minimax": .minimax
        case "iflytek", "xfyun": .iflytek
        case "inclusionai", "antgroup": .antgroup
        case "xiaomi": .xiaomi
        case "x-ai", "xai": .xai
        case "meta", "meta-llama": .meta
        case "mistral", "mistralai": .mistral
        case "bytedance", "volcengine", "doubao": .bytedance
        case "baidu": .baidu
        case "cohere": .cohere
        case "perplexity": .perplexity
        case "openrouter": .openrouter
        case "liquid": .liquid
        case "amazon", "aws": .amazon
        case "meituan": .meituan
        default: nil
        }
    }
}

/// Daily bars stacked by model or agent, strictly fitting the bar height budget
/// with largest slices at the bottom and ultra-thin tail slices folded into a
/// top cap so multi-model days never overflow upward.
struct StackedBars: View {
    struct RenderedSlice: Identifiable, Equatable {
        let id: String
        let model: String
        let tokens: Int
        let height: CGFloat
        let isTail: Bool
    }

    static let tailID = "__tail__"

    let days: [DayContribution]
    var displayName: (String) -> String = { $0 }
    /// Agent stacking uses per-agent theme colors; light/dark extremes get
    /// a subtle hairline border matching the active appearance.
    var usesThemeColors: Bool = false
    /// Rank-assigned model colors from ModelColor.assign; nil stacks by agent
    /// theme colors instead.
    var modelColors: [String: Color]?
    var hoveredDayDate: String?
    var highlightedSeries: String?
    var dateLabel: ((String) -> String)?
    var onHoverDay: ((DayContribution?) -> Void)?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geo in
            let maxTotal = max(days.map(\.totalTokens).max() ?? 0, 1)
            HStack(alignment: .bottom, spacing: 2) {
                ForEach(days) { day in
                    let barHeight = day.totalTokens > 0
                        ? min(geo.size.height, max(2, CGFloat(day.totalTokens) / CGFloat(maxTotal) * geo.size.height))
                        : 0
                    let slices = Self.layoutSegments(day.segments, totalBarHeight: barHeight)
                    let isHovered = hoveredDayDate == day.date

                    ZStack(alignment: .bottom) {
                        if isHovered {
                            RoundedRectangle(cornerRadius: 3)
                                .strokeBorder(
                                    Color.primary.opacity(colorScheme == .dark ? 0.85 : 0.70),
                                    lineWidth: 1.25
                                )
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                        VStack(spacing: 1) {
                            // slices are ordered largest/primary-first; reversed puts
                            // the biggest slice at the bottom and any tail cap at top
                            ForEach(slices.reversed()) { slice in
                                let sliceOpacity: Double = {
                                    guard let highlightedSeries else { return 1.0 }
                                    return (!slice.isTail && slice.model == highlightedSeries) ? 1.0 : 0.22
                                }()
                                RoundedRectangle(cornerRadius: 1.5)
                                    .fill(sliceColor(slice))
                                    .overlay {
                                        RoundedRectangle(cornerRadius: 1.5)
                                            .strokeBorder(sliceBorder(slice), lineWidth: 0.5)
                                    }
                                    .frame(height: slice.height)
                                    .opacity(sliceOpacity)
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .transaction { $0.animation = nil }
                    .accessibilityElement()
                    .accessibilityLabel(
                        "\(dateLabel?(day.date) ?? day.date), \(Fmt.tokens(day.totalTokens)) \(L("tok"))"
                    )
                    .help(Self.tooltip(day, displayName: displayName, dateLabel: dateLabel))
                }
            }
            .frame(maxHeight: .infinity, alignment: .bottom)
            .contentShape(Rectangle())
            .onContinuousHover(coordinateSpace: .local) { phase in
                guard let onHoverDay else { return }
                switch phase {
                case let .active(location):
                    guard !days.isEmpty, geo.size.width > 0 else { return }
                    let idx = min(max(Int(location.x / geo.size.width * CGFloat(days.count)), 0), days.count - 1)
                    let target = days[idx]
                    if target.date != hoveredDayDate {
                        onHoverDay(target)
                    }
                case .ended:
                    if hoveredDayDate != nil {
                        onHoverDay(nil)
                    }
                }
            }
        }
    }

    private func sliceColor(_ slice: RenderedSlice) -> Color {
        if slice.isTail {
            return Color.secondary.opacity(colorScheme == .dark ? 0.36 : 0.28)
        }
        if let modelColors {
            return modelColors[slice.model] ?? ModelColor.color(for: slice.model)
        }
        return AgentStyle.color(for: slice.model)
    }

    private func sliceBorder(_ slice: RenderedSlice) -> Color {
        guard usesThemeColors, !slice.isTail else { return .clear }
        return AgentStyle.swatchBorder(for: slice.model, colorScheme: colorScheme)
    }

    /// Allocates proportional heights inside `totalBarHeight`, collapsing
    /// sub-threshold tail slices into a single cap so `sum(heights) + gaps <= totalBarHeight`.
    static func layoutSegments(
        _ segments: [ModelSegment],
        totalBarHeight: CGFloat,
        minSliceHeight: CGFloat = 1.5,
        gap: CGFloat = 1.0,
        maxNamedSlices: Int = 8
    ) -> [RenderedSlice] {
        let positive = segments.filter { $0.tokens > 0 }
        let totalTokens = SafeNumerics.sumSaturating(positive.map(\.tokens))
        guard totalTokens > 0, totalBarHeight > 0 else { return [] }

        if totalBarHeight < minSliceHeight * 2 + gap {
            let lead = positive.max(by: { $0.tokens < $1.tokens }) ?? positive[0]
            return [RenderedSlice(
                id: lead.model,
                model: lead.model,
                tokens: lead.tokens,
                height: totalBarHeight,
                isTail: false
            )]
        }

        let rankedIndices = positive.indices
            .sorted { positive[$0].tokens > positive[$1].tokens }
        var keptIndices = Set<Int>()
        for idx in rankedIndices where keptIndices.count < maxNamedSlices {
            let share = totalBarHeight * CGFloat(positive[idx].tokens) / CGFloat(totalTokens)
            if share >= minSliceHeight {
                keptIndices.insert(idx)
            }
        }
        if keptIndices.isEmpty, let topIdx = rankedIndices.first {
            keptIndices.insert(topIdx)
        }

        struct BucketEntry {
            let id: String
            let model: String
            var tokens: Int
            let isTail: Bool
        }

        var entries: [BucketEntry] = []
        var tailTokens = 0
        for (idx, seg) in positive.enumerated() {
            if keptIndices.contains(idx) {
                entries.append(BucketEntry(id: seg.model, model: seg.model, tokens: seg.tokens, isTail: false))
            } else {
                tailTokens = tailTokens.addingSaturating(seg.tokens)
            }
        }
        if tailTokens > 0 {
            entries.append(BucketEntry(id: tailID, model: tailID, tokens: tailTokens, isTail: true))
        }

        while entries.count > 1 {
            let needed = CGFloat(entries.count) * minSliceHeight + CGFloat(entries.count - 1) * gap
            if totalBarHeight >= needed { break }
            let nonTailIndices = entries.indices.filter { !entries[$0].isTail }
            if nonTailIndices.count <= 1, let tailIdx = entries.firstIndex(where: \.isTail) {
                let extra = entries.remove(at: tailIdx).tokens
                if let first = entries.indices.first {
                    entries[first].tokens = entries[first].tokens.addingSaturating(extra)
                }
                break
            }
            if let dropIdx = nonTailIndices.min(by: { entries[$0].tokens < entries[$1].tokens }) {
                let dropped = entries.remove(at: dropIdx)
                if let tailIdx = entries.firstIndex(where: \.isTail) {
                    entries[tailIdx].tokens = entries[tailIdx].tokens.addingSaturating(dropped.tokens)
                } else {
                    entries.append(BucketEntry(id: tailID, model: tailID, tokens: dropped.tokens, isTail: true))
                }
            } else {
                break
            }
        }

        guard entries.count > 1 else {
            let single = entries[0]
            return [RenderedSlice(
                id: single.id,
                model: single.model,
                tokens: single.tokens,
                height: totalBarHeight,
                isTail: single.isTail
            )]
        }

        let usable = max(0, totalBarHeight - CGFloat(entries.count - 1) * gap)
        let extra = max(0, usable - CGFloat(entries.count) * minSliceHeight)
        let rawShares = entries.map { usable * CGFloat($0.tokens) / CGFloat(totalTokens) }
        let surpluses = rawShares.map { max(0, $0 - minSliceHeight) }
        let surplusSum = surpluses.reduce(0, +)

        return entries.enumerated().map { index, entry in
            let height: CGFloat = if surplusSum > 0 {
                minSliceHeight + extra * (surpluses[index] / surplusSum)
            } else {
                usable / CGFloat(entries.count)
            }
            return RenderedSlice(
                id: entry.id,
                model: entry.model,
                tokens: entry.tokens,
                height: height,
                isTail: entry.isTail
            )
        }
    }

    static func tooltip(_ day: DayContribution, displayName: (String) -> String,
                        dateLabel: ((String) -> String)? = nil) -> String
    {
        let stamp = dateLabel?(day.date) ?? day.date
        var lines = ["\(stamp) · \(Fmt.tokens(day.totalTokens)) \(L("tok"))"]
        for segment in day.segments.prefix(4) {
            lines.append("\(displayName(segment.model)): \(Fmt.tokens(segment.tokens))")
        }
        if day.segments.count > 4 {
            lines.append(prefersChinese ? "另有 \(day.segments.count - 4) 项" : "+\(day.segments.count - 4) more")
        }
        return lines.joined(separator: "\n")
    }
}

/// Token composition breakdown carried by a treemap item (used on hover).
struct TreemapTokenBreakdown: Equatable {
    let input: Int
    let output: Int
    let cacheRead: Int
    let cacheWrite: Int
    let reasoning: Int

    static let zero = TreemapTokenBreakdown(input: 0, output: 0, cacheRead: 0, cacheWrite: 0, reasoning: 0)

    init(input: Int, output: Int, cacheRead: Int, cacheWrite: Int = 0, reasoning: Int = 0) {
        self.input = input
        self.output = output
        self.cacheRead = cacheRead
        self.cacheWrite = cacheWrite
        self.reasoning = reasoning
    }

    init(segment: ModelSegment) {
        input = segment.input
        output = segment.output
        cacheRead = segment.cacheRead
        cacheWrite = segment.cacheWrite
        reasoning = segment.reasoning
    }

    static func sum(_ items: [TreemapTokenBreakdown]) -> TreemapTokenBreakdown {
        items.reduce(.zero) { acc, next in
            TreemapTokenBreakdown(
                input: acc.input + next.input,
                output: acc.output + next.output,
                cacheRead: acc.cacheRead + next.cacheRead,
                cacheWrite: acc.cacheWrite + next.cacheWrite,
                reasoning: acc.reasoning + next.reasoning
            )
        }
    }
}

/// Input item for `TreemapGrid`.
struct TreemapItem: Identifiable, Equatable {
    let id: String
    let label: String
    var shortLabel: String?
    let tokens: Int
    let color: Color
    var isTail: Bool = false
    var iconClientID: String?
    var detail: String?
    var tooltip: String?
    var breakdown: TreemapTokenBreakdown?
}

/// Proportional horizontal token-kind strip (cache / input / reasoning / output / other).
struct TokenCompositionBar: View {
    struct Segment: Identifiable, Equatable {
        let id: String
        let tokens: Int
        let ratio: Double
        let color: Color
    }

    let input: Int
    let output: Int
    let cacheRead: Int
    var reasoning: Int = 0
    var other: Int = 0
    var height: CGFloat = 5

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static func effectiveOther(total: Int, input: Int, output: Int, cacheRead: Int, reasoning: Int = 0) -> Int {
        let inSafe = max(0, input)
        let outSafe = max(0, output)
        let cacheSafe = max(0, cacheRead)
        let reasonSafe = max(0, reasoning)
        let primarySum = cacheSafe + inSafe + reasonSafe + outSafe
        let other = max(0, total - primarySum)
        guard other > 0 else { return 0 }
        if primarySum == 0 { return other }
        return Double(other) / Double(max(total, 1)) >= 0.01 ? other : 0
    }

    static func segments(
        input: Int,
        output: Int,
        cacheRead: Int,
        reasoning: Int = 0,
        other: Int = 0,
        otherColor: Color = ModelColor.cacheWrite
    ) -> [Segment] {
        let raw: [(String, Int, Color)] = [
            ("cacheRead", max(0, cacheRead), ModelColor.cacheRead),
            ("input", max(0, input), ModelColor.input),
            ("reasoning", max(0, reasoning), ModelColor.reasoning),
            ("output", max(0, output), ModelColor.output),
            ("other", max(0, other), otherColor)
        ].filter { $0.1 > 0 }

        let total = raw.reduce(0) { $0 + $1.1 }
        guard total > 0 else { return [] }
        return raw.map { id, tokens, color in
            Segment(id: id, tokens: tokens, ratio: Double(tokens) / Double(total), color: color)
        }
    }

    static func widths(for segments: [Segment], totalWidth: CGFloat, gap: CGFloat = 1.5,
                       minSegmentWidth: CGFloat = 3) -> [CGFloat]
    {
        guard !segments.isEmpty, totalWidth > 0 else { return [] }
        if segments.count == 1 { return [totalWidth] }
        let totalGap = CGFloat(segments.count - 1) * gap
        let usable = max(0, totalWidth - totalGap)
        guard usable > 0 else { return Array(repeating: 0, count: segments.count) }
        let minAllowed = min(minSegmentWidth, usable / CGFloat(segments.count))
        let raw = segments.map { usable * CGFloat($0.ratio) }
        let surpluses = raw.map { max(0, $0 - minAllowed) }
        let surplusSum = surpluses.reduce(0, +)
        let extra = max(0, usable - CGFloat(segments.count) * minAllowed)
        if surplusSum > 0 {
            return surpluses.map { minAllowed + extra * ($0 / surplusSum) }
        }
        return Array(repeating: usable / CGFloat(segments.count), count: segments.count)
    }

    var body: some View {
        let otherColor = Color.secondary.opacity(colorScheme == .dark ? 0.36 : 0.25)
        let segs = Self.segments(
            input: input,
            output: output,
            cacheRead: cacheRead,
            reasoning: reasoning,
            other: other,
            otherColor: otherColor
        )
        GeometryReader { geo in
            if segs.isEmpty {
                Capsule()
                    .fill(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.08))
            } else {
                let gap: CGFloat = 1.5
                let segWidths = Self.widths(for: segs, totalWidth: geo.size.width, gap: gap)
                HStack(spacing: gap) {
                    ForEach(Array(segs.enumerated()), id: \.element.id) { idx, seg in
                        Capsule()
                            .fill(seg.color)
                            .frame(width: segWidths[idx])
                    }
                }
            }
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }
}

/// Laid-out rectangular tile produced by `TreemapGrid.layout`.
struct TreemapTile: Identifiable, Equatable {
    var id: String { item.id }
    let item: TreemapItem
    let rect: CGRect
    let share: Double

    static func == (lhs: TreemapTile, rhs: TreemapTile) -> Bool {
        lhs.item.id == rhs.item.id
            && lhs.rect == rhs.rect
            && lhs.item.tokens == rhs.item.tokens
            && lhs.item.breakdown == rhs.item.breakdown
    }
}

/// Manages transient pointer hover preview alongside persistent click/keyboard pin selection.
struct TreemapSelectionState<Item: Identifiable & Equatable>: Equatable where Item.ID == String {
    var hovered: Item?
    var pinned: Item?

    var active: Item? { hovered ?? pinned }

    func isPinned(_ id: String) -> Bool {
        pinned?.id == id
    }

    func isShowingPinned(_ displayed: Item?) -> Bool {
        guard let displayed, let pinned else { return false }
        return displayed.id == pinned.id
    }

    mutating func hover(_ item: Item?) {
        hovered = item
    }

    mutating func togglePin(_ item: Item) {
        if pinned?.id == item.id {
            pinned = nil
        } else {
            pinned = item
        }
    }

    mutating func unpin() {
        pinned = nil
    }

    mutating func clear() {
        hovered = nil
        pinned = nil
    }
}

/// Complete VoiceOver accessibility payload for a treemap tile across all label tiers.
struct TreemapTileAccessibility: Equatable {
    let label: String
    let value: String
    let hint: String
    let isSelected: Bool
}

/// Responsive text layout tier inside a single treemap tile.
enum TreemapLabelLayout: Equatable {
    /// Wide + tall tile: label (with optional icon) over inline "tokens · pct".
    case full
    /// Tall medium-narrow tile: label over stacked tokens + pct (prevents "2.50B · 2...").
    case stacked
    /// Compact tile: label over pct only.
    case compact
    /// Wide shallow strip: inline label + trailing pct.
    case inlineStrip
    /// Small tile: pct only.
    case percentOnly
    /// Too small for legible typography.
    case none
}

/// Appearance-adaptive Satin Tinted Glass material and typography resolver for `TreemapGrid`.
struct TreemapTileAppearance {
    let topFill: Color
    let bottomFill: Color
    let sheenColor: Color
    let rimTop: Color
    let rimMid: Color
    let rimBottom: Color
    let innerTopGlint: Color
    let primaryText: Color
    let secondaryText: Color
    let tertiaryText: Color
    let textShadow: Color
    let effectiveSurfaceLuminance: Double
    let primaryTextLuminance: Double

    private struct RGB {
        let r: Double
        let g: Double
        let b: Double
        let a: Double

        init(r: Double, g: Double, b: Double, a: Double = 1.0) {
            self.r = r
            self.g = g
            self.b = b
            self.a = a
        }

        var relativeLuminance: Double {
            func linear(_ c: Double) -> Double {
                c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
        }

        func composited(over bg: RGB) -> RGB {
            let alpha = min(max(a, 0), 1)
            return RGB(
                r: r * alpha + bg.r * (1 - alpha),
                g: g * alpha + bg.g * (1 - alpha),
                b: b * alpha + bg.b * (1 - alpha),
                a: 1.0
            )
        }

        var color: Color {
            Color(red: r, green: g, blue: b, opacity: a)
        }
    }

    static func wcagContrast(_ l1: Double, _ l2: Double) -> Double {
        let hi = max(l1, l2)
        let lo = min(l1, l2)
        return (hi + 0.05) / (lo + 0.05)
    }

    private static func clamp(_ x: Double, _ lo: Double, _ hi: Double) -> Double {
        min(max(x, lo), hi)
    }

    private static func hsbRGB(h: Double, s: Double, v: Double, a: Double = 1.0) -> RGB {
        let ns = NSColor(hue: h, saturation: s, brightness: v, alpha: a).usingColorSpace(.sRGB)
        guard let ns else { return RGB(r: v, g: v, b: v, a: a) }
        return RGB(r: Double(ns.redComponent), g: Double(ns.greenComponent), b: Double(ns.blueComponent), a: a)
    }

    static func resolve(
        color: Color,
        isTail: Bool,
        colorScheme: ColorScheme,
        isHovered: Bool = false,
        increasedContrast: Bool = false
    ) -> TreemapTileAppearance {
        let darkBackdrop = RGB(r: 0.125, g: 0.125, b: 0.140)
        let lightBackdrop = RGB(r: 0.915, g: 0.915, b: 0.925)

        if isTail {
            if colorScheme == .dark {
                let topRGB = RGB(r: 1, g: 1, b: 1, a: isHovered ? 0.16 : 0.12)
                let botRGB = RGB(r: 1, g: 1, b: 1, a: isHovered ? 0.105 : 0.070)
                let worstSurface = topRGB.composited(over: darkBackdrop)
                let textAlpha = 0.84
                let textRGB = RGB(r: 1, g: 1, b: 1, a: textAlpha).composited(over: worstSurface)
                return TreemapTileAppearance(
                    topFill: topRGB.color,
                    bottomFill: botRGB.color,
                    sheenColor: Color.white.opacity(isHovered ? 0.09 : 0.045),
                    rimTop: Color.white.opacity(isHovered ? 0.44 : (increasedContrast ? 0.34 : 0.19)),
                    rimMid: Color.white.opacity(isHovered ? 0.24 : 0.10),
                    rimBottom: Color.white.opacity(0.05),
                    innerTopGlint: Color.white.opacity(0.08),
                    primaryText: Color.white.opacity(textAlpha),
                    secondaryText: Color.white.opacity(0.64),
                    tertiaryText: Color.white.opacity(0.52),
                    textShadow: .clear,
                    effectiveSurfaceLuminance: worstSurface.relativeLuminance,
                    primaryTextLuminance: textRGB.relativeLuminance
                )
            } else {
                let topRGB = RGB(r: 1, g: 1, b: 1, a: isHovered ? 0.86 : 0.72)
                let botRGB = RGB(r: 0, g: 0, b: 0, a: isHovered ? 0.055 : 0.038)
                let worstSurface = botRGB.composited(over: lightBackdrop)
                let textAlpha = 0.64
                let textRGB = RGB(r: 0, g: 0, b: 0, a: textAlpha).composited(over: worstSurface)
                return TreemapTileAppearance(
                    topFill: topRGB.color,
                    bottomFill: botRGB.color,
                    sheenColor: Color.white.opacity(0.35),
                    rimTop: Color.black.opacity(isHovered ? 0.28 : (increasedContrast ? 0.24 : 0.11)),
                    rimMid: Color.black.opacity(isHovered ? 0.20 : 0.085),
                    rimBottom: Color.black.opacity(isHovered ? 0.24 : 0.10),
                    innerTopGlint: Color.white.opacity(0.55),
                    primaryText: Color.black.opacity(textAlpha),
                    secondaryText: Color.black.opacity(0.48),
                    tertiaryText: Color.black.opacity(0.40),
                    textShadow: .clear,
                    effectiveSurfaceLuminance: worstSurface.relativeLuminance,
                    primaryTextLuminance: textRGB.relativeLuminance
                )
            }
        }

        let nsColor = NSColor(color).usingColorSpace(.sRGB) ?? NSColor(red: 0.36, green: 0.43, blue: 0.53, alpha: 1)
        let r = Double(nsColor.redComponent)
        let g = Double(nsColor.greenComponent)
        let b = Double(nsColor.blueComponent)
        var h: CGFloat = 0
        var sCG: CGFloat = 0
        var vCG: CGFloat = 0
        var aCG: CGFloat = 1
        nsColor.getHue(&h, saturation: &sCG, brightness: &vCG, alpha: &aCG)
        let hue = Double(h)
        let sat = Double(sCG)
        let val = Double(vCG)

        let sourceLuma = 0.299 * r + 0.587 * g + 0.114 * b
        let toneBias = clamp((sourceLuma - 0.44) * 0.35, -0.09, 0.08)
        let isNeutral = (sat < 0.16) || (val < 0.18 && sat < 0.35)
        let pureHueLuma = hsbRGB(h: hue, s: 1.0, v: 1.0).relativeLuminance

        if colorScheme == .dark {
            let sTop: Double
            var topV: Double
            let sBot: Double
            var botV: Double
            let topAlpha: Double
            let botAlpha: Double

            if isNeutral {
                sTop = min(sat, 0.16)
                topV = clamp(0.28 + toneBias * 1.1, 0.17, 0.36) + (isHovered ? 0.03 : 0)
                sBot = min(0.20, sTop + 0.03)
                botV = topV * 0.70
                topAlpha = isHovered ? 0.94 : 0.88
                botAlpha = isHovered ? 0.97 : 0.93
            } else {
                let isWarmAmber = hue >= 0.04 && hue <= 0.16
                sTop = clamp(sat * 0.84, 0.44, 0.74)
                let baseTopV = isWarmAmber
                    ? clamp(0.69 - 0.18 * pureHueLuma + toneBias, 0.44, 0.70)
                    : clamp(0.66 - 0.20 * pureHueLuma + toneBias, 0.40, 0.67)
                topV = baseTopV + (isHovered ? 0.045 : 0)
                sBot = min(0.82, sTop + 0.08)
                botV = topV * 0.78
                topAlpha = isHovered ? 0.89 : 0.79
                botAlpha = isHovered ? 0.95 : 0.87
            }

            let whiteTextAlpha = 0.96
            var topRGB = hsbRGB(h: hue, s: sTop, v: topV, a: topAlpha)
            var worstSurface = topRGB.composited(over: darkBackdrop)
            var textRGB = RGB(r: 1, g: 1, b: 1, a: whiteTextAlpha).composited(over: worstSurface)
            var guardSteps = 0
            while wcagContrast(worstSurface.relativeLuminance, textRGB.relativeLuminance) < 5.0, topV > 0.16,
                  guardSteps < 18
            {
                topV = max(0.16, topV - 0.025)
                botV = topV * 0.72
                topRGB = hsbRGB(h: hue, s: sTop, v: topV, a: topAlpha)
                worstSurface = topRGB.composited(over: darkBackdrop)
                textRGB = RGB(r: 1, g: 1, b: 1, a: whiteTextAlpha).composited(over: worstSurface)
                guardSteps += 1
            }
            let botRGB = hsbRGB(h: hue, s: sBot, v: botV, a: botAlpha)

            let rimSat = isNeutral ? 0.08 : min(sTop * 0.50, 0.40)
            let sheenSat = isNeutral ? 0.06 : min(sTop * 0.42, 0.30)
            let rimBase = Color(hue: hue, saturation: rimSat, brightness: 1.0)

            return TreemapTileAppearance(
                topFill: topRGB.color,
                bottomFill: botRGB.color,
                sheenColor: Color(hue: hue, saturation: sheenSat, brightness: 1.0).opacity(isHovered ? 0.24 : 0.14),
                rimTop: rimBase.opacity(isHovered ? 0.80 : (increasedContrast ? 0.62 : 0.42)),
                rimMid: rimBase.opacity(isHovered ? 0.38 : 0.16),
                rimBottom: Color.black.opacity(0.30),
                innerTopGlint: Color.white.opacity(isHovered ? 0.26 : 0.14),
                primaryText: Color.white.opacity(whiteTextAlpha),
                secondaryText: Color.white.opacity(0.78),
                tertiaryText: Color.white.opacity(0.66),
                textShadow: Color.black.opacity(0.28),
                effectiveSurfaceLuminance: worstSurface.relativeLuminance,
                primaryTextLuminance: textRGB.relativeLuminance
            )
        } else {
            let sTop: Double
            let topV: Double
            let sBot: Double
            let botV: Double

            if isNeutral {
                sTop = min(sat, 0.12)
                topV = clamp(0.86 + toneBias * 0.4, 0.80, 0.90)
                sBot = min(0.16, sTop + 0.03)
                botV = topV - 0.07
            } else {
                sTop = clamp(sat * 0.36, 0.18, 0.33) + (isHovered ? 0.05 : 0)
                topV = clamp(0.96 + toneBias * 0.75, 0.87, 0.98) + (isHovered ? 0.01 : 0)
                sBot = clamp(sat * 0.48, 0.26, 0.45) + (isHovered ? 0.06 : 0)
                botV = clamp(0.89 + toneBias * 0.85, 0.78, 0.93)
            }

            let topRGB = hsbRGB(h: hue, s: sTop, v: topV, a: isHovered ? 0.95 : 0.90)
            let botRGB = hsbRGB(h: hue, s: sBot, v: botV, a: isHovered ? 0.98 : 0.94)
            let worstSurface = botRGB.composited(over: lightBackdrop)

            let sInk = isNeutral ? min(sat, 0.18) : clamp(sat * 0.88, 0.48, 0.85)
            var vInk = isNeutral ? 0.16 : clamp(0.40 - 0.14 * pureHueLuma, 0.22, 0.42)
            var inkRGB = hsbRGB(h: hue, s: sInk, v: vInk)
            var guardSteps = 0
            while wcagContrast(worstSurface.relativeLuminance, inkRGB.relativeLuminance) < 5.5, vInk > 0.10,
                  guardSteps < 15
            {
                vInk = max(0.10, vInk - 0.03)
                inkRGB = hsbRGB(h: hue, s: sInk, v: vInk)
                guardSteps += 1
            }

            let rimColor = Color(
                hue: hue,
                saturation: isNeutral ? 0.12 : min(sat * 0.72, 0.62),
                brightness: isNeutral ? 0.42 : 0.60
            )
            let primaryInk = inkRGB.color

            return TreemapTileAppearance(
                topFill: topRGB.color,
                bottomFill: botRGB.color,
                sheenColor: Color.white.opacity(isHovered ? 0.68 : 0.48),
                rimTop: rimColor.opacity(isHovered ? 0.68 : (increasedContrast ? 0.55 : 0.30)),
                rimMid: rimColor.opacity(isHovered ? 0.50 : (increasedContrast ? 0.40 : 0.21)),
                rimBottom: rimColor.opacity(isHovered ? 0.62 : (increasedContrast ? 0.48 : 0.26)),
                innerTopGlint: Color.white.opacity(isHovered ? 0.75 : 0.60),
                primaryText: primaryInk,
                secondaryText: primaryInk.opacity(0.78),
                tertiaryText: primaryInk.opacity(0.66),
                textShadow: .clear,
                effectiveSurfaceLuminance: worstSurface.relativeLuminance,
                primaryTextLuminance: inkRGB.relativeLuminance
            )
        }
    }
}

/// Opaque revision token identifying a memoized `[TreemapItem]` snapshot so
/// `TreemapCacheKey` can short-circuit equality in O(1) without element-wise string comparisons.
struct TreemapItemsRevision: Equatable {
    let cacheID: UUID
    let generation: Int
}

/// Cache key for hover-invariant `TreemapGrid` layout, text measurement, and appearance.
/// Deliberately excludes `highlightedID` so hover transitions reuse cached tiles.
struct TreemapCacheKey: Equatable {
    let items: [TreemapItem]
    let itemsRevision: TreemapItemsRevision?
    let size: CGSize
    let colorScheme: ColorScheme
    let contrast: ColorSchemeContrast
    let maxNamedTiles: Int
    let minShare: Double
    let gap: CGFloat

    init(
        items: [TreemapItem],
        itemsRevision: TreemapItemsRevision? = nil,
        size: CGSize,
        colorScheme: ColorScheme,
        contrast: ColorSchemeContrast,
        maxNamedTiles: Int,
        minShare: Double,
        gap: CGFloat
    ) {
        self.items = items
        self.itemsRevision = itemsRevision
        self.size = size
        self.colorScheme = colorScheme
        self.contrast = contrast
        self.maxNamedTiles = maxNamedTiles
        self.minShare = minShare
        self.gap = gap
    }

    static func == (lhs: TreemapCacheKey, rhs: TreemapCacheKey) -> Bool {
        guard lhs.size == rhs.size,
              lhs.colorScheme == rhs.colorScheme,
              lhs.contrast == rhs.contrast,
              lhs.maxNamedTiles == rhs.maxNamedTiles,
              lhs.minShare == rhs.minShare,
              lhs.gap == rhs.gap else { return false }
        if let lhsRevision = lhs.itemsRevision, let rhsRevision = rhs.itemsRevision {
            return lhsRevision == rhsRevision
        }
        if lhs.itemsRevision != nil || rhs.itemsRevision != nil {
            return false
        }
        return lhs.items == rhs.items
    }
}

/// Precomputed hover-invariant render state for a single laid-out treemap tile.
struct ResolvedTreemapTile: Identifiable {
    var id: String { tile.id }
    let tile: TreemapTile
    let pctText: String
    let appearance: TreemapTileAppearance
    let layoutTier: TreemapLabelLayout
    let displayLabel: String
    let radius: CGFloat
    let padX: CGFloat
    let padY: CGFloat
}

/// Reference-type cache owned by `TreemapGrid` via `@StateObject`.
/// Holds no `@Published` properties so reading/updating during `body` never
/// triggers recursive SwiftUI state-mutation warnings.
final class TreemapLayoutCache: ObservableObject {
    private(set) var cachedKey: TreemapCacheKey?
    private(set) var cachedTiles: [ResolvedTreemapTile] = []
    private(set) var recomputationCount: Int = 0

    func resolvedTiles(for key: TreemapCacheKey) -> [ResolvedTreemapTile] {
        guard key.size.width > 0, key.size.height > 0 else {
            return []
        }
        if cachedKey == key {
            return cachedTiles
        }
        recomputationCount += 1
        let tailColor = Color.primary.opacity(key.colorScheme == .dark ? 0.16 : 0.11)
        let tiles = TreemapGrid.layoutReadable(
            key.items,
            in: CGRect(origin: .zero, size: key.size),
            maxNamed: key.maxNamedTiles,
            minShare: key.minShare,
            gap: key.gap,
            otherColor: tailColor
        )
        let increasedContrast = key.contrast == .increased
        let resolved = tiles.map { tile -> ResolvedTreemapTile in
            let pct = tile.share * 100
            let pctText = pct >= 1 ? "\(Int(pct.rounded()))%" : "<1%"
            let appearance = TreemapTileAppearance.resolve(
                color: tile.item.color,
                isTail: tile.item.isTail,
                colorScheme: key.colorScheme,
                isHovered: false,
                increasedContrast: increasedContrast
            )
            let w = tile.rect.width
            let h = tile.rect.height
            let padX: CGFloat = w >= 60 ? 7 : (w >= 36 ? 4 : 3)
            let padY: CGFloat = h >= 42 ? 5.5 : 2.5
            let radius: CGFloat = min(7.0, min(w, h) * 0.25)
            let layoutTier = TreemapGrid.effectiveLabelLayout(for: tile.item, size: tile.rect.size)
            let displayLabel = TreemapGrid.resolvedLabel(for: tile.item, size: tile.rect.size, tier: layoutTier)
            return ResolvedTreemapTile(
                tile: tile,
                pctText: pctText,
                appearance: appearance,
                layoutTier: layoutTier,
                displayLabel: displayLabel,
                radius: radius,
                padX: padX,
                padY: padY
            )
        }
        cachedKey = key
        cachedTiles = resolved
        return resolved
    }
}

/// Size-sorted Squarified Treemap grid: largest item starts at top-left and
/// tiles flow toward bottom-right with area proportional to token share.
struct TreemapGrid: View {
    static let tailID = "__tail__"

    private struct TileVisualState: Equatable {
        let isHovered: Bool
        let isPinned: Bool
        let isFocused: Bool
    }

    let items: [TreemapItem]
    var itemsRevision: TreemapItemsRevision?
    var highlightedID: String?
    var pinnedID: String?
    var maxNamedTiles: Int = 10
    var minShare: Double = 0.015
    var gap: CGFloat = 2.5
    var tapHint: String?
    var pinnedHint: String?
    var allowsTailTap: Bool = false
    var onHoverTile: ((TreemapTile?) -> Void)?
    var onTapTile: ((TreemapTile) -> Void)?

    @FocusState private var focusedTileID: String?
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var cache: TreemapLayoutCache

    init(
        items: [TreemapItem],
        itemsRevision: TreemapItemsRevision? = nil,
        highlightedID: String? = nil,
        pinnedID: String? = nil,
        maxNamedTiles: Int = 10,
        minShare: Double = 0.015,
        gap: CGFloat = 2.5,
        tapHint: String? = nil,
        pinnedHint: String? = nil,
        allowsTailTap: Bool = false,
        onHoverTile: ((TreemapTile?) -> Void)? = nil,
        onTapTile: ((TreemapTile) -> Void)? = nil,
        cache: TreemapLayoutCache? = nil
    ) {
        self.items = items
        self.itemsRevision = itemsRevision
        self.highlightedID = highlightedID
        self.pinnedID = pinnedID
        self.maxNamedTiles = maxNamedTiles
        self.minShare = minShare
        self.gap = gap
        self.tapHint = tapHint
        self.pinnedHint = pinnedHint
        self.allowsTailTap = allowsTailTap
        self.onHoverTile = onHoverTile
        self.onTapTile = onTapTile
        _cache = StateObject(wrappedValue: cache ?? TreemapLayoutCache())
    }

    static func sharePercentText(for share: Double) -> String {
        let pct = share * 100
        return pct >= 1 ? "\(Int(pct.rounded()))%" : "<1%"
    }

    static func accessibilityInfo(
        for tile: TreemapTile,
        isPinned: Bool,
        tappable: Bool,
        tapHint: String? = nil,
        pinnedHint: String? = nil,
        chinese: Bool = prefersChinese
    ) -> TreemapTileAccessibility {
        let pctText = sharePercentText(for: tile.share)
        var valueParts = ["\(Fmt.tokens(tile.item.tokens)) \(L("tok", chinese: chinese))", pctText]
        if isPinned {
            valueParts.append(L("Pinned", chinese: chinese))
        }
        let hint: String = if tappable {
            if isPinned {
                pinnedHint ?? tapHint ?? ""
            } else {
                tapHint ?? ""
            }
        } else {
            ""
        }
        return TreemapTileAccessibility(
            label: tile.item.label,
            value: valueParts.joined(separator: ", "),
            hint: hint,
            isSelected: isPinned
        )
    }

    static func labelLayout(for size: CGSize) -> TreemapLabelLayout {
        let w = size.width
        let h = size.height
        if w >= 102, h >= 44 {
            return .full
        }
        if w >= 50, h >= 58 {
            return .stacked
        }
        if w >= 36, h >= 32 {
            return .compact
        }
        if w >= 54, h >= 18 {
            return .inlineStrip
        }
        if w >= 20, h >= 15 {
            return .percentOnly
        }
        return .none
    }

    /// Promotes narrow-but-tall non-tail tiles (e.g., 30×59pt `AG CLI` 5%)
    /// from `.percentOnly` to `.compact` only when the resolved short label
    /// fits cleanly on 1–2 lines without breaking mid-word.
    static func effectiveLabelLayout(for item: TreemapItem, size: CGSize) -> TreemapLabelLayout {
        let base = labelLayout(for: size)
        guard base == .percentOnly, !item.isTail, size.width >= 28, size.height >= 44 else {
            return base
        }
        let candidate = (item.shortLabel?.isEmpty == false) ? item.shortLabel! : item.label
        let padX: CGFloat = 3
        let availW = max(12, size.width - padX * 2)
        let font = NSFont.systemFont(ofSize: 9.0, weight: .semibold)
        let attrs: [NSAttributedString.Key: Any] = [.font: font]
        let minScale: CGFloat = 0.80
        let words = candidate.split(whereSeparator: \.isWhitespace)
        let fullW = (candidate as NSString).size(withAttributes: attrs).width
        let widestWord = words
            .map { (String($0) as NSString).size(withAttributes: attrs).width }
            .max() ?? fullW
        let fitsTwoLines = words.count <= 2 && widestWord * minScale <= availW && fullW * minScale <= availW * 1.9
        return fitsTwoLines ? .compact : base
    }

    var body: some View {
        let trayShape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        GeometryReader { geo in
            let cacheKey = TreemapCacheKey(
                items: items,
                itemsRevision: itemsRevision,
                size: geo.size,
                colorScheme: colorScheme,
                contrast: contrast,
                maxNamedTiles: maxNamedTiles,
                minShare: minShare,
                gap: gap
            )
            let resolvedTiles = cache.resolvedTiles(for: cacheKey)
            let resolvedHighlight = highlightedID.flatMap { id in
                resolvedTiles
                    .contains { $0.id == id } ? id :
                    (resolvedTiles.contains { $0.tile.item.isTail } ? Self.tailID : nil)
            }
            let resolvedPinned = pinnedID.flatMap { id in
                resolvedTiles
                    .contains { $0.id == id } ? id :
                    (resolvedTiles.contains { $0.tile.item.isTail } ? Self.tailID : nil)
            }
            ZStack(alignment: .topLeading) {
                ForEach(resolvedTiles) { resolvedTile in
                    tileView(resolvedTile, activeHighlight: resolvedHighlight, activePinned: resolvedPinned)
                        .position(x: resolvedTile.tile.rect.midX, y: resolvedTile.tile.rect.midY)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
        }
        .padding(2)
        .background(
            colorScheme == .dark ? Color.black.opacity(0.24) : Color.black.opacity(0.034),
            in: trayShape
        )
        .overlay {
            trayShape.strokeBorder(
                colorScheme == .dark ? Color.white.opacity(0.065) : Color.black.opacity(0.06),
                lineWidth: 0.5
            )
        }
    }

    static func resolvedLabel(for item: TreemapItem, size: CGSize, tier: TreemapLabelLayout) -> String {
        guard let short = item.shortLabel, !short.isEmpty, short != item.label else {
            return item.label
        }
        let w = size.width
        let h = size.height
        let padX: CGFloat = w >= 60 ? 7 : (w >= 36 ? 4 : 3)
        let availW: CGFloat
        let maxLines: Int
        let fontSize: CGFloat

        switch tier {
        case .full:
            availW = max(12, w - padX * 2)
            maxLines = h >= 68 ? 2 : 1
            fontSize = 10.5
        case .stacked:
            availW = max(12, w - padX * 2)
            maxLines = h >= 82 ? 2 : 1
            fontSize = 10.0
        case .compact:
            availW = max(12, w - padX * 2)
            maxLines = h >= 42 ? 2 : 1
            fontSize = 9.5
        case .inlineStrip:
            availW = max(12, w - padX * 2 - 26)
            maxLines = 1
            fontSize = 9.5
        case .percentOnly, .none:
            return short
        }

        let font = NSFont.systemFont(ofSize: fontSize, weight: .semibold)
        let attrs: [NSAttributedString.Key: Any] = [.font: font]
        let fullWidth = (item.label as NSString).size(withAttributes: attrs).width
        let minScale: CGFloat = tier == .compact ? 0.80 : 0.84

        if maxLines == 1 {
            return fullWidth * minScale <= availW ? item.label : short
        }
        let words = item.label.split(whereSeparator: \.isWhitespace)
        let widestWord = words
            .map { (String($0) as NSString).size(withAttributes: attrs).width }
            .max() ?? fullWidth
        if widestWord * minScale <= availW, fullWidth * minScale <= availW * 1.85 {
            return item.label
        }
        return short
    }

    static func fitsTailPercent(_ pctText: String, size: CGSize) -> Bool {
        guard size.width >= 12, size.height >= 14 else { return false }
        let font = NSFont.monospacedDigitSystemFont(ofSize: 7.5, weight: .semibold)
        let width = (pctText as NSString).size(withAttributes: [.font: font]).width
        return width * 0.80 <= size.width - 2
    }

    @ViewBuilder
    private func tailNoneLabel(
        pctText: String,
        size: CGSize,
        appearance: TreemapTileAppearance
    ) -> some View {
        if Self.fitsTailPercent(pctText, size: size) {
            Text(pctText)
                .font(.system(size: 7.5, weight: .semibold).monospacedDigit())
                .foregroundStyle(appearance.secondaryText)
                .lineLimit(1)
                .minimumScaleFactor(0.80)
                .padding(.horizontal, 1)
        } else {
            Text("…")
                .font(.system(size: 8.5, weight: .bold))
                .foregroundStyle(appearance.tertiaryText)
                .lineLimit(1)
        }
    }

    @ViewBuilder
    private func tileView(_ resolved: ResolvedTreemapTile, activeHighlight: String?,
                          activePinned: String?) -> some View
    {
        let tile = resolved.tile
        let isDirectlyHovered = activeHighlight != nil && activeHighlight == tile.id
        let isPinned = activePinned != nil && activePinned == tile.id
        let isFocused = focusedTileID == tile.id
        let pctText = resolved.pctText
        let appearance = resolved.appearance
        let tappable = onTapTile != nil && (allowsTailTap || !tile.item.isTail)
        let a11y = Self.accessibilityInfo(
            for: tile,
            isPinned: isPinned,
            tappable: tappable,
            tapHint: tapHint,
            pinnedHint: pinnedHint,
            chinese: prefersChinese
        )
        let traits: AccessibilityTraits = a11y.isSelected ? [.isButton, .isSelected] : .isButton
        let w = tile.rect.width
        let h = tile.rect.height
        let padX = resolved.padX
        let padY = resolved.padY
        let shape = RoundedRectangle(cornerRadius: resolved.radius, style: .continuous)
        let layoutTier = resolved.layoutTier
        let displayLabel = resolved.displayLabel

        Button {
            if tappable {
                onTapTile?(tile)
            }
        } label: {
            ZStack(alignment: (layoutTier == .percentOnly || layoutTier == .none) ? .center : .topLeading) {
                tileSurface(
                    appearance: appearance,
                    shape: shape,
                    size: tile.rect.size,
                    isDirectlyHovered: isDirectlyHovered,
                    isPinned: isPinned,
                    isFocused: isFocused
                )

                switch layoutTier {
                case .full:
                    VStack(alignment: .leading, spacing: 2.5) {
                        Text(displayLabel)
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(appearance.primaryText)
                            .shadow(color: appearance.textShadow, radius: 0.8, y: 0.5)
                            .lineLimit(h >= 68 ? 2 : 1)
                            .minimumScaleFactor(0.84)
                            .allowsTightening(true)
                            .lineSpacing(-1)
                            .truncationMode(.tail)
                        Text("\(Fmt.tokens(tile.item.tokens)) · \(pctText)")
                            .font(.system(size: 9.5, weight: .medium).monospacedDigit())
                            .foregroundStyle(appearance.secondaryText)
                            .lineLimit(1)
                            .minimumScaleFactor(0.82)
                    }
                    .padding(.horizontal, padX)
                    .padding(.vertical, padY)

                case .stacked:
                    VStack(alignment: .leading, spacing: 2) {
                        Text(displayLabel)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(appearance.primaryText)
                            .shadow(color: appearance.textShadow, radius: 0.8, y: 0.5)
                            .lineLimit(h >= 82 ? 2 : 1)
                            .minimumScaleFactor(0.80)
                            .allowsTightening(true)
                            .lineSpacing(-1)
                            .truncationMode(.tail)
                        Text(Fmt.tokens(tile.item.tokens))
                            .font(.system(size: 9.5, weight: .medium).monospacedDigit())
                            .foregroundStyle(appearance.secondaryText)
                            .lineLimit(1)
                            .minimumScaleFactor(0.80)
                        Text(pctText)
                            .font(.system(size: 9, weight: .semibold).monospacedDigit())
                            .foregroundStyle(appearance.tertiaryText)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, padX)
                    .padding(.vertical, padY)

                case .compact:
                    VStack(alignment: .leading, spacing: 1) {
                        Text(displayLabel)
                            .font(.system(size: w >= 38 ? 9.5 : 8.0, weight: .semibold))
                            .foregroundStyle(appearance.primaryText)
                            .shadow(color: appearance.textShadow, radius: 0.8, y: 0.5)
                            .lineLimit(h >= 42 ? 2 : 1)
                            .minimumScaleFactor(0.70)
                            .allowsTightening(true)
                            .lineSpacing(-1.5)
                            .truncationMode(.tail)
                        Text(pctText)
                            .font(.system(size: w >= 38 ? 9.0 : 8.0, weight: .semibold).monospacedDigit())
                            .foregroundStyle(appearance.secondaryText)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, w >= 46 ? 5 : (w >= 36 ? 3.5 : 2.5))
                    .padding(.vertical, padY)

                case .inlineStrip:
                    HStack(alignment: .center, spacing: 3) {
                        Text(displayLabel)
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(appearance.primaryText)
                            .shadow(color: appearance.textShadow, radius: 0.8, y: 0.5)
                            .lineLimit(1)
                            .minimumScaleFactor(0.80)
                            .allowsTightening(true)
                            .truncationMode(.tail)
                        Spacer(minLength: 2)
                        Text(pctText)
                            .font(.system(size: 9, weight: .semibold).monospacedDigit())
                            .foregroundStyle(appearance.secondaryText)
                            .lineLimit(1)
                            .fixedSize()
                    }
                    .padding(.horizontal, padX)
                    .padding(.vertical, 2)

                case .percentOnly:
                    Text(pctText)
                        .font(.system(size: 8.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(appearance.primaryText)
                        .shadow(color: appearance.textShadow, radius: 0.6, y: 0.4)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .padding(.horizontal, 2)

                case .none:
                    if tile.item.isTail, w >= 10, h >= 10 {
                        tailNoneLabel(pctText: pctText, size: tile.rect.size, appearance: appearance)
                    }
                }
            }
            .frame(width: w, height: h)
            .clipShape(shape)
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .focused($focusedTileID, equals: tile.id)
        .frame(width: w, height: h)
        .zIndex(isFocused ? 3 : ((isPinned || isDirectlyHovered) ? 2 : 0))
        .animation(
            ZMotion.micro(reduceMotion: reduceMotion),
            value: TileVisualState(isHovered: isDirectlyHovered, isPinned: isPinned, isFocused: isFocused)
        )
        .onHover { inside in
            if inside {
                onHoverTile?(tile)
            } else if highlightedID == tile.id {
                onHoverTile?(nil)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(a11y.label)
        .accessibilityValue(a11y.value)
        .accessibilityHint(a11y.hint)
        .accessibilityAddTraits(traits)
        .help(tileTooltip(tile, pctText: pctText, tappable: tappable))
    }

    @ViewBuilder
    private func tileSurface(
        appearance: TreemapTileAppearance,
        shape: RoundedRectangle,
        size: CGSize,
        isDirectlyHovered: Bool,
        isPinned: Bool,
        isFocused: Bool
    ) -> some View {
        let isEmphasized = isFocused || isPinned
        let increased = contrast == .increased
        let ringColor: Color = {
            if isEmphasized {
                return colorScheme == .dark
                    ? Color.white.opacity(increased ? 1.0 : 0.95)
                    : Color.primary.opacity(increased ? 1.0 : 0.90)
            }
            return Color.primary.opacity(
                colorScheme == .dark
                    ? (increased ? 0.95 : 0.82)
                    : (increased ? 0.90 : 0.72)
            )
        }()
        let ringWidth: CGFloat = isEmphasized
            ? (increased ? 2.5 : 2.0)
            : (increased ? 2.0 : 1.5)
        let innerHaloColor: Color = colorScheme == .dark
            ? Color.black.opacity(increased ? 0.65 : 0.45)
            : Color.white.opacity(increased ? 0.90 : 0.75)

        shape
            .fill(
                LinearGradient(
                    colors: [appearance.topFill, appearance.bottomFill],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .overlay {
                shape.fill(
                    RadialGradient(
                        colors: [appearance.sheenColor, .clear],
                        center: UnitPoint(x: 0.18, y: 0.0),
                        startRadius: 0,
                        endRadius: max(size.width, size.height) * 0.85
                    )
                )
            }
            .overlay {
                if min(size.width, size.height) >= 14 {
                    shape
                        .inset(by: 0.65)
                        .stroke(
                            LinearGradient(
                                colors: [appearance.innerTopGlint, .clear, .clear],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                            lineWidth: 0.6
                        )
                }
            }
            .overlay {
                shape.strokeBorder(
                    LinearGradient(
                        colors: [appearance.rimTop, appearance.rimMid, appearance.rimBottom],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 0.7
                )
            }
            .overlay {
                if isEmphasized, min(size.width, size.height) >= 14 {
                    shape
                        .inset(by: ringWidth)
                        .stroke(innerHaloColor, lineWidth: 0.75)
                }
            }
            .overlay {
                shape.strokeBorder(ringColor, lineWidth: ringWidth)
                    .opacity((isEmphasized || isDirectlyHovered) ? 1 : 0)
            }
    }

    private func tileTooltip(_ tile: TreemapTile, pctText: String, tappable: Bool) -> String {
        let base = tile.item.tooltip ?? "\(tile.item.label) · \(Fmt.tokens(tile.item.tokens)) (\(pctText))"
        guard tappable, let tapHint, !tapHint.isEmpty else { return base }
        return "\(base)\n\(tapHint)"
    }

    private static func makeTailItem(
        _ tailItems: [TreemapItem],
        otherLabel: String,
        otherColor: Color
    ) -> TreemapItem? {
        let tailTokens = tailItems.reduce(0) { $0 + $1.tokens }
        guard tailTokens > 0 else { return nil }
        let tailBreakdowns = tailItems.compactMap(\.breakdown)
        let tailBreakdown: TreemapTokenBreakdown? =
            (!tailItems.isEmpty && tailBreakdowns.count == tailItems.count)
                ? TreemapTokenBreakdown.sum(tailBreakdowns)
                : nil
        var lines = ["\(otherLabel) (\(tailItems.count)) · \(Fmt.tokens(tailTokens))"]
        for entry in tailItems.prefix(6) {
            lines.append("\(entry.label): \(Fmt.tokens(entry.tokens))")
        }
        if tailItems.count > 6 {
            lines.append(prefersChinese ? "另有 \(tailItems.count - 6) 项" : "+\(tailItems.count - 6) more")
        }
        return TreemapItem(
            id: tailID,
            label: otherLabel,
            tokens: tailTokens,
            color: otherColor,
            isTail: true,
            detail: prefersChinese ? "\(tailItems.count) 项" : "\(tailItems.count) items",
            tooltip: lines.joined(separator: "\n"),
            breakdown: tailBreakdown
        )
    }

    private struct PartitionedItems {
        var head: [TreemapItem]
        var tailItems: [TreemapItem]
        let total: Int
    }

    private static func partitionItems(
        _ rawItems: [TreemapItem],
        maxNamed: Int,
        minShare: Double
    ) -> PartitionedItems? {
        let sorted = rawItems
            .filter { $0.tokens > 0 }
            .sorted {
                if $0.tokens != $1.tokens { return $0.tokens > $1.tokens }
                return $0.label < $1.label
            }
        let total = sorted.reduce(0) { $0 + $1.tokens }
        guard total > 0 else { return nil }

        var head: [TreemapItem] = []
        var tailItems: [TreemapItem] = []
        for (index, item) in sorted.enumerated() {
            let share = Double(item.tokens) / Double(total)
            if index < maxNamed, index == 0 || share >= minShare {
                head.append(item)
            } else {
                tailItems.append(item)
            }
        }
        return PartitionedItems(head: head, tailItems: tailItems, total: total)
    }

    /// Sorts positive-token items descending and collapses long-tail slices
    /// beyond `maxNamed` or below `minShare` into a single `Other` tile.
    static func prepareItems(
        _ rawItems: [TreemapItem],
        maxNamed: Int = 10,
        minShare: Double = 0.015,
        otherLabel: String = L("Other"),
        otherColor: Color = Color.secondary.opacity(0.32)
    ) -> [TreemapItem] {
        guard var partitioned = partitionItems(rawItems, maxNamed: maxNamed, minShare: minShare) else {
            return []
        }
        if let tail = makeTailItem(partitioned.tailItems, otherLabel: otherLabel, otherColor: otherColor) {
            partitioned.head.append(tail)
        }
        return partitioned.head
    }

    private static func shouldFoldForReadability(
        tiles: [TreemapTile],
        head: [TreemapItem],
        tailItems: [TreemapItem],
        total: Int
    ) -> Bool {
        let hasUnreadableNamed = tiles.contains { tile in
            !tile.item.isTail && effectiveLabelLayout(for: tile.item, size: tile.rect.size) == .none
        }
        if hasUnreadableNamed {
            return true
        }
        let hasSub10ptTail = tiles.contains { tile in
            tile.item.isTail && (tile.rect.width < 10 || tile.rect.height < 10)
        }
        guard hasSub10ptTail, head.count > 1, let candidate = head.last else { return false }
        let candidateShare = Double(candidate.tokens) / Double(total)
        let tailTokens = tailItems.reduce(0) { $0 + $1.tokens }
        let mergedTailShare = Double(tailTokens + candidate.tokens) / Double(total)
        // Keep major named tiles intact: never swallow a >15% tile or push "Other" past 25%
        // solely to widen a narrow tail bar.
        return candidateShare <= 0.15 && mergedTailShare <= 0.25
    }

    /// Runs `prepareItems` + `layout` and iteratively folds any non-tail tile
    /// whose rendered geometry is too small to display a label (`.none`) into
    /// the `Other` tail tile so no blank unlabeled colored slivers appear.
    static func layoutReadable(
        _ rawItems: [TreemapItem],
        in bounds: CGRect,
        maxNamed: Int = 10,
        minShare: Double = 0.015,
        gap: CGFloat = 2.5,
        otherLabel: String = L("Other"),
        otherColor: Color = Color.secondary.opacity(0.32)
    ) -> [TreemapTile] {
        guard bounds.width > 0, bounds.height > 0, let partitioned = partitionItems(
            rawItems,
            maxNamed: maxNamed,
            minShare: minShare
        ) else {
            return []
        }

        var head = partitioned.head
        var tailItems = partitioned.tailItems
        let total = partitioned.total

        func buildTiles() -> [TreemapTile] {
            var list = head
            if let tail = makeTailItem(tailItems, otherLabel: otherLabel, otherColor: otherColor) {
                list.append(tail)
            }
            return layout(list, in: bounds, gap: gap)
        }

        var tiles = buildTiles()
        while head.count > 1,
              shouldFoldForReadability(tiles: tiles, head: head, tailItems: tailItems, total: total)
        {
            let folded = head.removeLast()
            tailItems.insert(folded, at: 0)
            tiles = buildTiles()
        }
        return tiles
    }

    /// Bruls Squarified Treemap layout partitioning `bounds` strictly without
    /// overlap or out-of-bounds geometry.
    static func layout(
        _ items: [TreemapItem],
        in bounds: CGRect,
        gap: CGFloat = 2
    ) -> [TreemapTile] {
        guard !items.isEmpty, bounds.width > 0, bounds.height > 0 else { return [] }
        let totalTokens = items.reduce(0) { $0 + max(0, $1.tokens) }
        guard totalTokens > 0 else { return [] }

        struct ScaledItem {
            let item: TreemapItem
            let area: Double
            let share: Double
        }

        let totalArea = Double(bounds.width * bounds.height)
        let scaled = items.compactMap { item -> ScaledItem? in
            guard item.tokens > 0 else { return nil }
            let share = Double(item.tokens) / Double(totalTokens)
            return ScaledItem(item: item, area: share * totalArea, share: share)
        }
        guard !scaled.isEmpty else { return [] }

        func worstAspectRatio(_ row: [ScaledItem], side: Double) -> Double {
            guard !row.isEmpty, side > 0 else { return .infinity }
            let sum = row.reduce(0.0) { $0 + $1.area }
            guard sum > 0 else { return .infinity }
            let side2 = side * side
            let sum2 = sum * sum
            var worst = 0.0
            for entry in row {
                let a = max(entry.area, 1e-9)
                let ratio = max((side2 * a) / sum2, sum2 / (side2 * a))
                if ratio > worst { worst = ratio }
            }
            return worst
        }

        var remaining = bounds
        var index = 0
        var rawTiles: [(item: TreemapItem, rawRect: CGRect, share: Double)] = []
        rawTiles.reserveCapacity(scaled.count)

        while index < scaled.count, remaining.width > 0, remaining.height > 0 {
            let shortSide = Double(min(remaining.width, remaining.height))
            var row = [scaled[index]]
            index += 1
            while index < scaled.count {
                let candidate = row + [scaled[index]]
                if worstAspectRatio(candidate, side: shortSide) <= worstAspectRatio(row, side: shortSide) {
                    row = candidate
                    index += 1
                } else {
                    break
                }
            }

            let rowArea = row.reduce(0.0) { $0 + $1.area }
            let isLastStrip = (index == scaled.count)

            if remaining.width >= remaining.height {
                let stripW: CGFloat = isLastStrip
                    ? remaining.width
                    : min(remaining.width, CGFloat(rowArea / Double(remaining.height)))
                var y = remaining.minY
                for (rIdx, entry) in row.enumerated() {
                    let tileH: CGFloat = (rIdx == row.count - 1)
                        ? max(0, remaining.maxY - y)
                        : (rowArea > 0 ? remaining.height * CGFloat(entry.area / rowArea) : 0)
                    rawTiles.append((
                        entry.item,
                        CGRect(x: remaining.minX, y: y, width: stripW, height: tileH),
                        entry.share
                    ))
                    y += tileH
                }
                remaining = CGRect(
                    x: remaining.minX + stripW,
                    y: remaining.minY,
                    width: max(0, remaining.width - stripW),
                    height: remaining.height
                )
            } else {
                let stripH: CGFloat = isLastStrip
                    ? remaining.height
                    : min(remaining.height, CGFloat(rowArea / Double(remaining.width)))
                var x = remaining.minX
                for (rIdx, entry) in row.enumerated() {
                    let tileW: CGFloat = (rIdx == row.count - 1)
                        ? max(0, remaining.maxX - x)
                        : (rowArea > 0 ? remaining.width * CGFloat(entry.area / rowArea) : 0)
                    rawTiles.append((
                        entry.item,
                        CGRect(x: x, y: remaining.minY, width: tileW, height: stripH),
                        entry.share
                    ))
                    x += tileW
                }
                remaining = CGRect(
                    x: remaining.minX,
                    y: remaining.minY + stripH,
                    width: remaining.width,
                    height: max(0, remaining.height - stripH)
                )
            }
        }

        if rawTiles.count <= 1 || gap <= 0 {
            return rawTiles.map { TreemapTile(item: $0.item, rect: $0.rawRect, share: $0.share) }
        }

        return rawTiles.map { entry in
            let r = entry.rawRect
            let dx = min(gap / 2, max(0, (r.width - 1) / 2))
            let dy = min(gap / 2, max(0, (r.height - 1) / 2))
            return TreemapTile(item: entry.item, rect: r.insetBy(dx: dx, dy: dy), share: entry.share)
        }
    }
}

/// Pure normalized coordinate geometry for the inline quota burndown sparkline,
/// matching the window duration math in `QuotaPaceCalculator`.
struct QuotaBurndownGeometry: Equatable, Sendable {
    struct NormalizedPoint: Equatable, Sendable {
        let normalizedX: Double
        let normalizedY: Double
        let sample: QuotaHistorySample
    }

    struct EvenUseGuidePoint: Equatable, Sendable {
        let normalizedX: Double
        let normalizedY: Double
    }

    static let plotInsetX: CGFloat = 4
    static let plotInsetY: CGFloat = 3

    let windowStart: Date?
    let windowEnd: Date?
    let hasEvenUseGuide: Bool
    let evenUseGuidePoints: [EvenUseGuidePoint]
    let points: [NormalizedPoint]

    static func make(
        samples: [QuotaHistorySample],
        resetsAt: Date?,
        windowDuration: TimeInterval?,
        orientation: StatusBarQuotaOrientation = .remaining,
        paceSchedule: QuotaPaceSchedule? = nil
    ) -> QuotaBurndownGeometry {
        if let resetsAt, let duration = QuotaWindowDuration.sanitized(windowDuration) {
            let start = resetsAt.addingTimeInterval(-duration)
            let guide = buildEvenUseGuidePoints(
                windowStart: start,
                windowEnd: resetsAt,
                orientation: orientation,
                schedule: paceSchedule,
                calendar: .current
            )
            return QuotaBurndownGeometry(
                windowStart: start,
                windowEnd: resetsAt,
                hasEvenUseGuide: true,
                evenUseGuidePoints: guide,
                points: mapSamples(samples, start: start, span: duration, orientation: orientation)
            )
        }
        if samples.count >= 2, let first = samples.first, let last = samples.last {
            let span = max(1, last.capturedAt.timeIntervalSince(first.capturedAt))
            return QuotaBurndownGeometry(
                windowStart: first.capturedAt,
                windowEnd: last.capturedAt,
                hasEvenUseGuide: false,
                evenUseGuidePoints: [],
                points: mapSamples(samples, start: first.capturedAt, span: span, orientation: orientation)
            )
        }
        if let only = samples.first {
            let clampedY = QuotaOrientationFormatter.barFillFraction(
                fromRemaining: only.remainingPercent,
                orientation: orientation
            ) ?? 0
            return QuotaBurndownGeometry(
                windowStart: only.capturedAt,
                windowEnd: only.capturedAt,
                hasEvenUseGuide: false,
                evenUseGuidePoints: [],
                points: [NormalizedPoint(normalizedX: 0.5, normalizedY: clampedY, sample: only)]
            )
        }
        return QuotaBurndownGeometry(
            windowStart: nil,
            windowEnd: nil,
            hasEvenUseGuide: false,
            evenUseGuidePoints: [],
            points: []
        )
    }

    static func buildEvenUseGuidePoints(
        windowStart: Date,
        windowEnd: Date,
        orientation: StatusBarQuotaOrientation,
        schedule: QuotaPaceSchedule?,
        calendar: Calendar = .current
    ) -> [EvenUseGuidePoint] {
        let span = windowEnd.timeIntervalSince(windowStart)
        guard span > 0 else { return [] }
        let linearPoints = [
            EvenUseGuidePoint(normalizedX: 0, normalizedY: orientation == .used ? 0 : 1),
            EvenUseGuidePoint(normalizedX: 1, normalizedY: orientation == .used ? 1 : 0)
        ]
        guard let schedule, schedule.applies(toWindowDuration: span) else {
            return linearPoints
        }
        let intervals = QuotaPaceScheduleMath.workingIntervals(
            from: windowStart,
            to: windowEnd,
            schedule: schedule,
            calendar: calendar
        )
        let totalWork = intervals.reduce(0) { $0 + $1.duration }
        guard totalWork > 0 else { return linearPoints }

        var raw: [EvenUseGuidePoint] = []
        let appendPoint: (Double, Double) -> Void = { xVal, elapsedFrac in
            let clampedX = min(max(xVal, 0), 1)
            let clampedFrac = min(max(elapsedFrac, 0), 1)
            let yVal = orientation == .used ? clampedFrac : (1.0 - clampedFrac)
            if let last = raw.last {
                let sameX = abs(last.normalizedX - clampedX) < 1e-9
                let sameY = abs(last.normalizedY - yVal) < 1e-9
                if sameX, sameY { return }
            }
            raw.append(EvenUseGuidePoint(normalizedX: clampedX, normalizedY: yVal))
        }

        appendPoint(0, 0)
        var cumulativeWork: TimeInterval = 0
        for interval in intervals {
            let startX = interval.start.timeIntervalSince(windowStart) / span
            let endX = interval.end.timeIntervalSince(windowStart) / span
            appendPoint(startX, cumulativeWork / totalWork)
            cumulativeWork += interval.duration
            appendPoint(endX, cumulativeWork / totalWork)
        }
        appendPoint(1, 1)
        return raw.count >= 2 ? raw : linearPoints
    }

    private static func mapSamples(
        _ samples: [QuotaHistorySample],
        start: Date,
        span: TimeInterval,
        orientation: StatusBarQuotaOrientation
    ) -> [NormalizedPoint] {
        samples.map { sample in
            let rawX = sample.capturedAt.timeIntervalSince(start) / span
            let normalizedY = QuotaOrientationFormatter.barFillFraction(
                fromRemaining: sample.remainingPercent,
                orientation: orientation
            ) ?? 0
            return NormalizedPoint(
                normalizedX: min(max(rawX, 0), 1),
                normalizedY: normalizedY,
                sample: sample
            )
        }
    }

    static func effectiveInsetX(forWidth width: CGFloat, insetX: CGFloat = plotInsetX) -> CGFloat {
        min(max(0, insetX), max(0, (width - 1) / 2))
    }

    static func screenX(
        forNormalizedX normalizedX: Double,
        width: CGFloat,
        insetX: CGFloat = plotInsetX
    ) -> CGFloat {
        let clampedInset = effectiveInsetX(forWidth: width, insetX: insetX)
        let plotWidth = max(1, width - clampedInset * 2)
        return clampedInset + CGFloat(min(max(normalizedX, 0), 1)) * plotWidth
    }

    static func normalizedX(
        forLocationX locationX: CGFloat,
        width: CGFloat,
        insetX: CGFloat = plotInsetX
    ) -> Double {
        let clampedInset = effectiveInsetX(forWidth: width, insetX: insetX)
        let plotWidth = max(1, width - clampedInset * 2)
        let raw = Double((locationX - clampedInset) / plotWidth)
        return min(max(raw, 0), 1)
    }

    static func nearestSampleIndex(
        atLocationX locationX: CGFloat,
        width: CGFloat,
        insetX: CGFloat = plotInsetX,
        points: [NormalizedPoint]
    ) -> Int? {
        guard width.isFinite, width > 0, locationX.isFinite else { return nil }
        let targetX = normalizedX(forLocationX: locationX, width: width, insetX: insetX)
        return nearestSampleIndex(atNormalizedX: targetX, points: points)
    }

    static func nearestSampleIndex(atNormalizedX targetX: Double, points: [NormalizedPoint]) -> Int? {
        guard !points.isEmpty, targetX.isFinite else { return nil }
        let clampedX = min(max(targetX, 0), 1)
        var bestIndex = 0
        var bestDistance = abs(points[0].normalizedX - clampedX)
        for index in points.indices.dropFirst() {
            let distance = abs(points[index].normalizedX - clampedX)
            if distance <= bestDistance {
                bestDistance = distance
                bestIndex = index
            }
        }
        return bestIndex
    }
}

/// Compact inline burndown sparkline plotting recorded quota over the active
/// window against a dashed diagonal even-pace reference line, projected to the
/// active remaining or used orientation.
struct QuotaBurndownSparkline: View {
    let series: QuotaWindowSeries?
    let resetsAt: Date?
    let windowDuration: TimeInterval?
    let accentColor: Color
    var orientation: StatusBarQuotaOrientation = .remaining
    var paceSchedule: QuotaPaceSchedule = .default
    var now: Date = .init()

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hoveredIndex: Int?

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    private static let dayTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "M/d HH:mm"
        return formatter
    }()

    static func formatTimestamp(
        _ date: Date,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> String {
        if calendar.isDate(date, inSameDayAs: now) {
            return timeFormatter.string(from: date)
        }
        return dayTimeFormatter.string(from: date)
    }

    var body: some View {
        let activeSamples = series?.activeSamples ?? []
        let effectiveResetsAt = resetsAt ?? series?.activeCycle?.resetsAt
        let effectiveDuration = windowDuration ?? series?.activeCycle?.windowDuration
        let geometry = QuotaBurndownGeometry.make(
            samples: activeSamples,
            resetsAt: effectiveResetsAt,
            windowDuration: effectiveDuration,
            orientation: orientation,
            paceSchedule: paceSchedule
        )
        let activeHoveredPoint: QuotaBurndownGeometry.NormalizedPoint? = hoveredIndex.flatMap { idx in
            geometry.points.indices.contains(idx) ? geometry.points[idx] : nil
        }

        VStack(alignment: .leading, spacing: 4) {
            headerRow(
                geometry: geometry,
                hoveredPoint: activeHoveredPoint,
                lastCapturedAt: series?.lastCapturedAt
            )
            if !geometry.points.isEmpty {
                plotArea(geometry: geometry, hoveredPoint: activeHoveredPoint)
            }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 5)
        .background(
            Color.primary.opacity(colorScheme == .dark ? 0.055 : 0.038),
            in: RoundedRectangle(cornerRadius: 6, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.08), lineWidth: 0.5)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilitySummary(geometry: geometry, lastCapturedAt: series?.lastCapturedAt))
    }

    private func headerRow(
        geometry: QuotaBurndownGeometry,
        hoveredPoint: QuotaBurndownGeometry.NormalizedPoint?,
        lastCapturedAt: Date?
    ) -> some View {
        HStack(alignment: .center, spacing: 6) {
            if let hoveredPoint {
                let stamp = Self.formatTimestamp(hoveredPoint.sample.capturedAt, now: now)
                let pctText = formattedPercent(fromRemaining: hoveredPoint.sample.remainingPercent)
                Text("\(stamp) · \(pctText)")
                    .font(ZType.microSemibold.monospacedDigit())
                    .foregroundStyle(accentColor)
                    .lineLimit(1)
            } else if !geometry.points.isEmpty, let lastCapturedAt {
                let stamp = Self.formatTimestamp(lastCapturedAt, now: now)
                Text("\(L("Captured")) \(stamp)")
                    .font(ZType.micro.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            } else {
                Text(L("Waiting for samples"))
                    .font(ZType.micro)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            if geometry.points.count >= 2, geometry.hasEvenUseGuide {
                HStack(alignment: .center, spacing: 3) {
                    Path { path in
                        let startY: CGFloat = orientation == .used ? 3.5 : 0.5
                        let endY: CGFloat = orientation == .used ? 0.5 : 3.5
                        path.move(to: CGPoint(x: 0, y: startY))
                        path.addLine(to: CGPoint(x: 10, y: endY))
                    }
                    .stroke(
                        Color.secondary.opacity(colorScheme == .dark ? 0.65 : 0.55),
                        style: StrokeStyle(lineWidth: 1, dash: [2.5, 2])
                    )
                    .frame(width: 10, height: 4)
                    Text(L("Even pace"))
                        .font(ZType.micro)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            } else if geometry.points.count == 1 {
                Text(L("Collecting samples…"))
                    .font(ZType.micro)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }

    private func plotArea(
        geometry: QuotaBurndownGeometry,
        hoveredPoint: QuotaBurndownGeometry.NormalizedPoint?
    ) -> some View {
        GeometryReader { geo in
            let width = max(1, geo.size.width)
            let height = max(1, geo.size.height)
            let insetX = QuotaBurndownGeometry.effectiveInsetX(forWidth: width)
            let plotWidth = max(1, width - insetX * 2)
            let insetY = QuotaBurndownGeometry.plotInsetY
            let plotHeight = max(1, height - insetY * 2)
            let screenPoints = geometry.points.map { point in
                CGPoint(
                    x: QuotaBurndownGeometry.screenX(
                        forNormalizedX: point.normalizedX,
                        width: width,
                        insetX: insetX
                    ),
                    y: insetY + CGFloat(1.0 - point.normalizedY) * plotHeight
                )
            }

            ZStack {
                referenceGuidesLayer(
                    insetX: insetX,
                    plotWidth: plotWidth,
                    insetY: insetY,
                    plotHeight: plotHeight,
                    guidePoints: geometry.hasEvenUseGuide ? geometry.evenUseGuidePoints : []
                )
                burndownCurveLayer(screenPoints: screenPoints, insetY: insetY, plotHeight: plotHeight)
                sampleMarkersLayer(
                    screenPoints: screenPoints,
                    hoveredPoint: hoveredPoint,
                    insetY: insetY,
                    plotHeight: plotHeight
                )
            }
            .contentShape(Rectangle())
            .onContinuousHover(coordinateSpace: .local) { phase in
                handleHover(phase: phase, width: width, insetX: insetX, points: geometry.points)
            }
        }
        .frame(height: 36)
    }
}

private extension QuotaBurndownSparkline {
    func formattedPercent(fromRemaining remainingPercent: Double) -> String {
        QuotaOrientationFormatter.labeledPercent(
            fromRemaining: remainingPercent,
            orientation: orientation
        ) ?? QuotaOrientationFormatter.labeledPercent(
            fromRemaining: 0,
            orientation: orientation
        ) ?? ""
    }

    func referenceGuidesLayer(
        insetX: CGFloat,
        plotWidth: CGFloat,
        insetY: CGFloat,
        plotHeight: CGFloat,
        guidePoints: [QuotaBurndownGeometry.EvenUseGuidePoint]
    ) -> some View {
        let guideColor = Color.secondary.opacity(colorScheme == .dark ? 0.42 : 0.36)
        let gridColor = Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.06)
        let maxX = insetX + plotWidth
        return ZStack {
            Path { path in
                let midY = insetY + plotHeight * 0.5
                path.move(to: CGPoint(x: insetX, y: midY))
                path.addLine(to: CGPoint(x: maxX, y: midY))
            }
            .stroke(gridColor, lineWidth: 0.5)

            if guidePoints.count >= 2 {
                Path { path in
                    for (index, point) in guidePoints.enumerated() {
                        let screenPoint = CGPoint(
                            x: insetX + CGFloat(point.normalizedX) * plotWidth,
                            y: insetY + CGFloat(1.0 - point.normalizedY) * plotHeight
                        )
                        if index == 0 {
                            path.move(to: screenPoint)
                        } else {
                            path.addLine(to: screenPoint)
                        }
                    }
                }
                .stroke(guideColor, style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
            }
        }
    }

    @ViewBuilder
    func burndownCurveLayer(
        screenPoints: [CGPoint],
        insetY: CGFloat,
        plotHeight: CGFloat
    ) -> some View {
        if screenPoints.count >= 2, let firstPt = screenPoints.first, let lastPt = screenPoints.last {
            let fillTopOpacity = colorScheme == .dark ? 0.24 : 0.18
            Path { path in
                path.move(to: CGPoint(x: firstPt.x, y: insetY + plotHeight))
                for point in screenPoints {
                    path.addLine(to: point)
                }
                path.addLine(to: CGPoint(x: lastPt.x, y: insetY + plotHeight))
                path.closeSubpath()
            }
            .fill(
                LinearGradient(
                    colors: [accentColor.opacity(fillTopOpacity), accentColor.opacity(0.01)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )

            Path { path in
                path.move(to: firstPt)
                for point in screenPoints.dropFirst() {
                    path.addLine(to: point)
                }
            }
            .stroke(
                accentColor,
                style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round)
            )
        }
    }

    @ViewBuilder
    func sampleMarkersLayer(
        screenPoints: [CGPoint],
        hoveredPoint: QuotaBurndownGeometry.NormalizedPoint?,
        insetY: CGFloat,
        plotHeight: CGFloat
    ) -> some View {
        if let lastPt = screenPoints.last, hoveredPoint == nil {
            Circle()
                .fill(accentColor)
                .frame(width: 4.5, height: 4.5)
                .position(lastPt)
        }

        if let hoveredIndex, screenPoints.indices.contains(hoveredIndex) {
            let point = screenPoints[hoveredIndex]
            let hoverLineColor = Color.primary.opacity(colorScheme == .dark ? 0.32 : 0.24)
            Path { path in
                path.move(to: CGPoint(x: point.x, y: insetY))
                path.addLine(to: CGPoint(x: point.x, y: insetY + plotHeight))
            }
            .stroke(hoverLineColor, lineWidth: 0.75)

            Circle()
                .fill(accentColor)
                .frame(width: 6, height: 6)
                .overlay {
                    Circle()
                        .strokeBorder(
                            colorScheme == .dark ? Color.black.opacity(0.65) : Color.white,
                            lineWidth: 1
                        )
                }
                .position(point)
        }
    }

    func handleHover(
        phase: HoverPhase,
        width: CGFloat,
        insetX: CGFloat,
        points: [QuotaBurndownGeometry.NormalizedPoint]
    ) {
        guard !points.isEmpty else { return }
        let anim = ZMotion.micro(reduceMotion: reduceMotion)
        switch phase {
        case let .active(location):
            let nearest = QuotaBurndownGeometry.nearestSampleIndex(
                atLocationX: location.x,
                width: width,
                insetX: insetX,
                points: points
            )
            if nearest != hoveredIndex {
                withAnimation(anim) {
                    hoveredIndex = nearest
                }
            }
        case .ended:
            if hoveredIndex != nil {
                withAnimation(anim) {
                    hoveredIndex = nil
                }
            }
        }
    }

    func accessibilitySummary(
        geometry: QuotaBurndownGeometry,
        lastCapturedAt: Date?
    ) -> String {
        guard let last = geometry.points.last else {
            return L("Waiting for samples")
        }
        let pctText = formattedPercent(fromRemaining: last.sample.remainingPercent)
        let stamp = Self.formatTimestamp(lastCapturedAt ?? last.sample.capturedAt, now: now)
        if geometry.points.count < 2 {
            return "\(pctText), \(L("Captured")) \(stamp), \(L("Collecting samples…"))"
        }
        return "\(pctText), \(L("Captured")) \(stamp), \(geometry.points.count) samples"
    }
}
