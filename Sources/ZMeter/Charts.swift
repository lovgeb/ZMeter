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
    var onSelectDay: ((DayContribution) -> Void)?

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
                    .contentShape(Rectangle())
                    .onTapGesture {
                        onSelectDay?(day)
                    }
                    .transaction { $0.animation = nil }
                    .accessibilityElement()
                    .accessibilityAddTraits(onSelectDay != nil ? .isButton : [])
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
