import AppKit
import SwiftUI

/// Stable display names and accent colors per tokscale client id.
enum AgentStyle {
    static func displayName(for id: String) -> String {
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
        default:
            return id.prefix(1).uppercased() + id.dropFirst()
        }
    }

    static func initials(for id: String) -> String {
        let words = id.split { !$0.isLetter && !$0.isNumber }
        let letters = words.compactMap { $0.first }.prefix(2)
        let result = String(letters).uppercased()
        return result.isEmpty ? "?" : String(result.prefix(2))
    }

    private static let palette: [(Double, Double, Double)] = [
        (0.85, 0.47, 0.34), // clay
        (0.39, 0.40, 0.95), // indigo
        (0.08, 0.72, 0.65), // teal
        (0.13, 0.77, 0.37), // green
        (0.96, 0.62, 0.04), // amber
        (0.55, 0.36, 0.96), // violet
        (0.93, 0.28, 0.60), // pink
        (0.39, 0.45, 0.55), // slate
    ]

    /// Per-agent theme colors — one distinct hue per client so legend dots,
    /// stacked bars and avatar fallbacks all read at a glance. Brand hues
    /// win where they exist (claude, omp, deveco, kimi, zcode); collisions
    /// resolve toward the next brand-plausible hue, never a near-duplicate:
    /// the 30-day window regularly runs omp/claude/zcode/antigravity/hermes/
    /// dsh/codebuddy/antigravity-cli/kimi/cline/autoclaw/deveco side by side.
    private static let named: [String: (Double, Double, Double)] = [
        "claude": (0.85, 0.47, 0.34),        // clay
        "zcode": (0.07, 0.07, 0.09),         // black
        "hermes": (0.93, 0.28, 0.60),        // rose
        "opencode": (0.13, 0.77, 0.37),      // green
        "autoclaw": (0.13, 0.77, 0.37),      // green
        "codex": (0.55, 0.58, 0.64),         // slate
        "gemini": (0.26, 0.52, 0.96),        // blue
        "opencodereview": (0.96, 0.62, 0.04),// amber
        "antigravity": (0.02, 0.62, 0.80),   // cyan (logo's teal-blue side)
        "omp": (0.55, 0.36, 0.96),           // violet
        "mcode": (0.93, 0.28, 0.60),         // pink
        "cline": (0.39, 0.45, 0.55),         // slate
        "codebuddy": (0.39, 0.40, 0.95),     // indigo
        "kimi": (0.98, 0.75, 0.14),          // yellow
        "copilot": (0.12, 0.62, 0.85),       // cyan
        "qwen": (0.49, 0.27, 0.93),          // deep violet
        "kiro": (0.56, 0.27, 1.00),          // light purple
        "droid": (0.13, 0.65, 0.30),         // forest green
        "warp": (0.00, 0.64, 1.00),          // sky
        "cursor": (0.60, 0.60, 0.60),        // silver
        "trae": (0.90, 0.30, 0.30),          // red
        "deveco": (0.04, 0.35, 0.96),        // HarmonyOS blue
        "dsh": (0.96, 0.62, 0.04),           // amber
        "antigravity-cli": (0.60, 0.60, 0.60), // silver (indigo would crowd omp/codebuddy)
    ]

    /// Very light theme colors need a hairline border to stay visible on
    /// light backgrounds (legend dots, chips); derived from luminance so
    /// palette edits can't leave a stale hand-list behind.
    static func isLight(_ id: String) -> Bool {
        let rgb = named[id] ?? palette[stableHash(id) % palette.count]
        return 0.299 * rgb.0 + 0.587 * rgb.1 + 0.114 * rgb.2 > 0.82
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
        "warp": "#01a4ff", "cline": "#5b8def", "antigravity-cli": "#6366f1",
        "jcode": "#84cc16", "micode": "#fb923c", "gjc": "#e11d48",
        "grok": "#1f2937", "deveco": "#0a59f5", "omp": "#9b4dff",
    ]

    /// Mono glyphs tinted white over the brand-color disc.
    static let mono: Set<String> = ["claude", "gemini", "opencode", "copilot", "qwen"]

    /// Icons that carry their own design and fill the disc as-is.
    static let full: Set<String> = [
        "codex", "droid", "kilocode", "synthetic", "codebuff", "kiro",
        "cursor", "warp", "amp", "pi", "kimi", "cline", "jcode", "micode",
        "gjc", "grok", "hermes", "roocode", "mux", "crush", "goose", "zed",
        "trae", "openclaw", "omp", "deveco", "antigravity",
    ]

    /// Full icons with no opaque background of their own — backed with a
    /// solid disc in the brand's presentation color. Everything else draws
    /// on white so dark ink stays legible.
    static let backgroundFills: [String: Color] = [
        "cline": .white, "hermes": .white, "mux": .black, "amp": .black,
        "omp": Color(hex: "#0f0a14"),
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

/// Loads brand assets from the bundle (Resources/icons) and installed-app
/// icons for clients without one (ZCode.app, CodeBuddy CN.app, VS Code, ...).
@MainActor
enum AgentIcon {
    private static var assetCache: [String: NSImage] = [:]
    private static var fitCache: [String: CGFloat] = [:]
    private static var appCache: [String: NSImage] = [:]
    private static var appMissing: Set<String> = []

    static func asset(_ id: String) -> NSImage? {
        if let image = assetCache[id] { return image }
        // the CLI-flavoured id shares the IDE's shipped artwork
        let assetID = id == "antigravity-cli" ? "antigravity" : id
        guard AgentBrand.mono.contains(assetID) || AgentBrand.full.contains(assetID) else { return nil }
        for ext in ["svg", "png"] {
            guard let url = Bundle.main.resourceURL?.appendingPathComponent("icons/\(assetID).\(ext)") else {
                continue
            }
            if let raw = NSImage(contentsOf: url), let (image, fit) = alphaTrimmed(raw) {
                assetCache[id] = image
                fitCache[id] = fit
                return image
            }
        }
        return nil
    }

    /// Largest fraction of the badge diameter at which the trimmed mark
    /// still sits fully inside a circle. Marks whose widest row sits near
    /// the canvas top or bottom (omp's π bar) would otherwise poke out of
    /// the disc at the old fixed 0.9 scale.
    static func markFit(_ id: String) -> CGFloat {
        fitCache[id] ?? 0.9
    }

    /// Rasterizes to a true square canvas cropped to the artwork's alpha
    /// bounding box (centered, never stretched), so every brand mark fills
    /// its canvas and all discs carry marks of the same relative size
    /// regardless of source padding. Also returns the circle-safe scale.
    private static func alphaTrimmed(_ image: NSImage) -> (NSImage, CGFloat)? {
        let canvas = 256
        guard let sRGB = CGColorSpace(name: CGColorSpace.sRGB),
              let base = CGContext(
                  data: nil, width: canvas, height: canvas,
                  bitsPerComponent: 8, bytesPerRow: canvas * 4, space: sRGB,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else { return nil }
        base.interpolationQuality = .high
        let rasterized = NSImage(size: NSSize(width: canvas, height: canvas))
        rasterized.lockFocus()
        image.draw(
            in: NSRect(x: 0, y: 0, width: canvas, height: canvas),
            from: .zero,
            operation: .sourceOver,
            fraction: 1
        )
        rasterized.unlockFocus()
        guard let cg = rasterized.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        base.draw(cg, in: CGRect(x: 0, y: 0, width: canvas, height: canvas))
        guard let data = base.data else { return nil }
        let bytes = data.bindMemory(to: UInt8.self, capacity: canvas * canvas * 4)
        // scan in one known 8-bit RGBA layout — NSBitmapImageRep's byte
        // order varies (16bpc reps put alpha elsewhere) and broke cropping
        var minX = canvas, minY = canvas, maxX = -1, maxY = -1
        for y in 0..<canvas {
            let row = y * canvas * 4
            for x in 0..<canvas where bytes[row + x * 4 + 3] > 8 {
                if x < minX { minX = x }
                if x > maxX { maxX = x }
                if y < minY { minY = y }
                if y > maxY { maxY = y }
            }
        }
        guard let flat = base.makeImage() else { return nil }
        guard maxX >= minX, maxY >= minY else {
            return (NSImage(cgImage: flat, size: NSSize(width: canvas, height: canvas)), 0.9)
        }
        // a hair of padding keeps anti-aliased edges after the crop
        let inset = 1
        let cropX = max(0, minX - inset)
        let cropY = max(0, minY - inset)
        let cropW = min(canvas, maxX - minX + 1 + inset * 2)
        let cropH = min(canvas, maxY - minY + 1 + inset * 2)
        guard let cropped = flat.cropping(to: CGRect(x: cropX, y: cropY, width: cropW, height: cropH)) else { return nil }
        let side = max(cropW, cropH)
        guard let square = CGContext(
            data: nil, width: side, height: side,
            bitsPerComponent: 8, bytesPerRow: side * 4, space: sRGB,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        square.interpolationQuality = .high
        square.draw(cropped, in: CGRect(
            x: CGFloat((side - cropW) / 2), y: CGFloat((side - cropH) / 2),
            width: CGFloat(cropW), height: CGFloat(cropH)
        ))
        // circle-safe scale: the farthest opaque pixel from center must
        // land on the badge's radius
        var maxR2 = 0.0
        if let squareData = square.data {
            let squareBytes = squareData.bindMemory(to: UInt8.self, capacity: side * side * 4)
            let half = CGFloat(side) / 2
            for y in 0..<side {
                let row = y * side * 4
                for x in 0..<side where squareBytes[row + x * 4 + 3] > 8 {
                    let dx = CGFloat(x) + 0.5 - half
                    let dy = CGFloat(y) + 0.5 - half
                    let r2 = Double(dx * dx + dy * dy)
                    if r2 > maxR2 { maxR2 = r2 }
                }
            }
        }
        let fit = maxR2 > 0 ? CGFloat(min(1.0, Double(side) / 2 / maxR2.squareRoot())) : 0.9
        guard let squareImage = square.makeImage() else { return nil }
        return (NSImage(cgImage: squareImage, size: NSSize(width: side, height: side)), fit)
    }

    static func appIcon(for clientID: String) -> NSImage? {
        if let image = appCache[clientID] { return image }
        if appMissing.contains(clientID) { return nil }
        guard let raw = resolveApp(clientID) else {
            appMissing.insert(clientID)
            return nil
        }
        let image = clampedToSRGB(raw)
        appCache[clientID] = image
        return image
    }

    /// macOS 26 Liquid Glass app icons carry extended-range color (HDR
    /// specular highlights). SwiftUI promotes any layer holding one to EDR,
    /// which makes ImageRenderer emit 16-bit BT.2100 PQ PNGs that every SDR
    /// viewer tone-maps to washed-out gray. Rasterizing into a plain 8-bit
    /// sRGB bitmap clamps the out-of-gamut pixels (invisible at icon sizes)
    /// and keeps exports in sRGB.
    private static func clampedToSRGB(_ image: NSImage) -> NSImage {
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

    private static let appDirs: [URL] = [
        URL(fileURLWithPath: "/Applications"),
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications"),
    ]

    private static let bundleIDs: [String: [String]] = [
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
    ]

    private static let appNames: [String: [String]] = [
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
    ]

    private static func resolveApp(_ clientID: String) -> NSImage? {
        for bundleID in bundleIDs[clientID] ?? [] {
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
                return NSWorkspace.shared.icon(forFile: url.path)
            }
        }
        let wanted = Set((appNames[clientID] ?? []) + [clientID.lowercased()])
        for dir in appDirs {
            guard let items = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else {
                continue
            }
            let apps = items.filter { $0.pathExtension == "app" }
            // Loosen the match progressively: "CodeBuddy.app" → "CodeBuddy CN.app".
            for mode in [MatchMode.exact, .prefix, .contains] {
                for item in apps {
                    let file = item.deletingPathExtension().lastPathComponent.lowercased()
                    let hit: Bool
                    switch mode {
                    case .exact: hit = wanted.contains(file)
                    case .prefix: hit = wanted.contains { file.hasPrefix($0) }
                    case .contains: hit = wanted.contains { file.contains($0) }
                    }
                    if hit {
                        return NSWorkspace.shared.icon(forFile: item.path)
                    }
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

    /// Every variant renders inside the same size×size circle so mixed
    /// sources (brand SVG, app icon, initials) keep one shape and weight.
    var body: some View {
        let brand = AgentBrand.color(for: clientID)
        return ZStack {
            if let image = AgentIcon.asset(clientID) {
                if AgentBrand.mono.contains(clientID) {
                    Circle().fill(brand)
                    Image(nsImage: image)
                        .renderingMode(.template)
                        .resizable()
                        .scaledToFit()
                        .frame(width: size * 0.64, height: size * 0.64)
                        .foregroundStyle(.white)
                } else {
                    Circle().fill(AgentBrand.backgroundFills[clientID] ?? .white)
                    Image(nsImage: image)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFit()
                        .frame(width: size * AgentIcon.markFit(clientID),
                               height: size * AgentIcon.markFit(clientID))
                }
            } else if let appIcon = AgentIcon.appIcon(for: clientID) {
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
        }
        .frame(width: size, height: size)
    }
}

/// Deterministic per-model colors so the stacked chart and legend agree.
enum ModelColor {
    /// Semantic colors for the token-kind cost bars (input / output / cache).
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
        Color(red: 0.23, green: 0.51, blue: 0.96),  // blue
        Color(red: 0.96, green: 0.62, blue: 0.04),  // amber
        Color(red: 0.06, green: 0.73, blue: 0.51),  // emerald
        Color(red: 0.93, green: 0.28, blue: 0.60),  // pink
        Color(red: 0.55, green: 0.36, blue: 0.96),  // violet
        Color(red: 0.52, green: 0.80, blue: 0.09),  // lime
        Color(red: 0.02, green: 0.71, blue: 0.83),  // cyan
        Color(red: 0.94, green: 0.27, blue: 0.27),  // red
        Color(red: 0.39, green: 0.45, blue: 0.55),  // slate
        Color(red: 0.76, green: 0.47, blue: 0.24),  // copper
        Color(red: 0.85, green: 0.27, blue: 0.94),  // fuchsia
        Color(red: 0.39, green: 0.40, blue: 0.95),  // indigo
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
}

/// Daily bars stacked by model, largest model at the bottom of each bar.
struct StackedBars: View {
    let days: [DayContribution]
    var displayName: (String) -> String = { $0 }
    /// Agent stacking uses per-agent theme colors; light ones get a hairline
    /// border so white/yellow segments stay visible on light backgrounds.
    var usesThemeColors: Bool = false
    /// Rank-assigned model colors from ModelColor.assign; nil stacks by agent
    /// theme colors instead.
    var modelColors: [String: Color]? = nil

    var body: some View {
        GeometryReader { geo in
            let maxTotal = max(days.map(\.totalTokens).max() ?? 0, 1)
            HStack(alignment: .bottom, spacing: 2) {
                ForEach(days) { day in
                    VStack(spacing: 1) {
                        // segments are ordered largest-first; reversed puts the
                        // biggest slice at the bottom of the stack
                        ForEach(day.segments.reversed()) { segment in
                            RoundedRectangle(cornerRadius: 1.5)
                                .fill(segmentColor(segment.model))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 1.5)
                                        .strokeBorder(
                                            usesThemeColors && AgentStyle.isLight(segment.model)
                                                ? Color.secondary.opacity(0.45)
                                                : Color.clear,
                                            lineWidth: 0.5
                                        )
                                )
                                .frame(height: max(1.5, CGFloat(segment.tokens) / CGFloat(maxTotal) * geo.size.height))
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .bottom)
                    .frame(minHeight: 2, alignment: .bottom)
                    .help(Self.tooltip(day, displayName: displayName))
                }
            }
            .frame(maxHeight: .infinity, alignment: .bottom)
        }
    }

    private func segmentColor(_ id: String) -> Color {
        if let modelColors {
            return modelColors[id] ?? ModelColor.color(for: id)
        }
        return AgentStyle.color(for: id)
    }

    static func tooltip(_ day: DayContribution, displayName: (String) -> String) -> String {
        var lines = ["\(day.date) · \(Fmt.tokens(day.totalTokens)) \(L("tok")) · \(Fmt.cost(day.totalCost))"]
        for segment in day.segments.prefix(4) {
            lines.append("\(displayName(segment.model)): \(Fmt.tokens(segment.tokens))")
        }
        if day.segments.count > 4 {
            lines.append(prefersChinese ? "另有 \(day.segments.count - 4) 项" : "+\(day.segments.count - 4) more")
        }
        return lines.joined(separator: "\n")
    }
}

/// Tiny horizontal stacked bar showing a model's in / out / cache split.
/// Numbers live in the tooltip so the row stays compact.
struct MiniBreakdown: View {
    let input: Int
    let output: Int
    let cache: Int
    let color: Color

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let height = geo.size.height
            let total = input + output + cache
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.secondary.opacity(0.15))
                if total > 0 {
                    HStack(spacing: 0) {
                        if input > 0 {
                            Rectangle()
                                .fill(color.opacity(0.85))
                                .frame(width: max(2, width * CGFloat(input) / CGFloat(total)))
                        }
                        if output > 0 {
                            Rectangle()
                                .fill(Color.orange.opacity(0.75))
                                .frame(width: max(2, width * CGFloat(output) / CGFloat(total)))
                        }
                        if cache > 0 {
                            Rectangle()
                                .fill(Color.secondary.opacity(0.45))
                                .frame(width: width * CGFloat(cache) / CGFloat(total))
                        }
                    }
                    .frame(height: height)
                    .clipShape(Capsule())
                }
            }
        }
        .help("in \(Fmt.tokens(input)) · out \(Fmt.tokens(output)) · cache \(Fmt.tokens(cache))")
    }
}
