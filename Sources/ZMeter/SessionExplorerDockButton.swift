import AppKit
import SwiftUI
import ZMeterCore

/// Idle left-side dock capsule pairing the Session Explorer trigger with the
/// resting moon badge so the button stays anchored in the same position
/// whether agents are active or idle.
struct BottomDockIdleTrayView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let idleTooltip: String
    let onOpenSessionExplorer: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 4.5) {
            SessionExplorerDockButton(
                isActive: false,
                isAnimating: false,
                reduceMotion: reduceMotion,
                tooltip: L("Open Session Explorer"),
                accessibilityHintText: nil,
                action: onOpenSessionExplorer
            )

            Rectangle()
                .fill(Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.09))
                .frame(width: 0.5, height: 11)

            Image(systemName: "moon.zzz.fill")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Color.secondary.opacity(0.68))
                .padding(.leading, 1)
                .padding(.trailing, 5)
                .help(idleTooltip)
                .accessibilityLabel(L("All agents idle"))
        }
        .padding(.leading, 3)
        .padding(.trailing, 3)
        .frame(height: 26)
        .background(
            Color.primary.opacity(colorScheme == .dark ? 0.055 : 0.038),
            in: Capsule()
        )
        .overlay {
            Capsule().strokeBorder(
                Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.06),
                lineWidth: 0.5
            )
        }
    }
}

/// Session Explorer trigger embedded in the left dock capsule.
/// Concentric (20×20pt circle) with the capsule endcap and live agent icons.
/// When agents are active, replaces the legacy green dot with an accent-tinted
/// badge, CoreAnimation ripple + diagonal sheen sweep, and SF Symbol pulse.
struct SessionExplorerDockButton: View {
    let isActive: Bool
    let isAnimating: Bool
    var reduceMotion: Bool = false
    let tooltip: String
    var accessibilityHintText: String?
    let action: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var hovering = false

    var body: some View {
        let shouldAnimate = isActive
            && isAnimating
            && !reduceMotion
            && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let shouldScale = hovering && !ZMotion.shouldReduce(reduceMotion)
        let activeFill = Color.accentColor.opacity(
            colorScheme == .dark
                ? (hovering ? 0.24 : 0.14)
                : (hovering ? 0.20 : 0.13)
        )
        let activeBorder = Color.accentColor.opacity(
            colorScheme == .dark
                ? (hovering ? 0.72 : 0.48)
                : (hovering ? 0.56 : 0.34)
        )
        let idleFill = hovering
            ? Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.08)
            : Color.clear

        Button(action: action) {
            ZStack {
                if isActive {
                    Circle()
                        .fill(activeFill)
                        .shadow(
                            color: Color.accentColor.opacity(colorScheme == .dark ? 0.36 : 0.22),
                            radius: 3.5,
                            y: 0
                        )
                    if shouldAnimate {
                        SessionActivityEffectView(isDark: colorScheme == .dark)
                            .allowsHitTesting(false)
                    }
                    Circle()
                        .strokeBorder(activeBorder, lineWidth: 0.75)
                } else {
                    Circle()
                        .fill(idleFill)
                }

                Image(systemName: "list.bullet.rectangle.portrait")
                    .font(.system(size: 10.5, weight: isActive ? .semibold : .medium))
                    .foregroundStyle(
                        isActive
                            ? Color.accentColor
                            : (hovering ? Color.primary : Color.secondary)
                    )
                    .brightness(isActive && colorScheme == .dark ? 0.18 : 0.0)
                    .modifier(SessionSymbolPulseModifier(isActive: shouldAnimate))
            }
            .frame(width: 20, height: 20)
            .scaleEffect(shouldScale ? 1.06 : 1.0)
        }
        .buttonStyle(SessionExplorerDockButtonStyle())
        .onHover { inside in
            withAnimation(ZMotion.micro(reduceMotion: reduceMotion)) {
                hovering = inside
            }
        }
        .help(tooltip)
        .accessibilityLabel(L("Session Explorer"))
        .accessibilityValue(accessibilityHintText ?? "")
    }
}

private struct SessionExplorerDockButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(ZChromeInteraction.effectiveOpacity(isEnabled: isEnabled, isPressed: configuration.isPressed))
            .frame(width: 20, height: 20)
            .chromeFocusBorder(in: Circle())
            .contentShape(Circle())
    }
}

private struct SessionSymbolPulseModifier: ViewModifier {
    let isActive: Bool

    func body(content: Content) -> some View {
        if #available(macOS 14.0, *) {
            content.symbolEffect(.pulse.byLayer, options: .repeating.speed(0.75), isActive: isActive)
        } else {
            content
        }
    }
}

private struct SessionActivityEffectView: NSViewRepresentable {
    let isDark: Bool

    func makeNSView(context _: Context) -> SessionActivityEffectNSView {
        SessionActivityEffectNSView(frame: NSRect(x: 0, y: 0, width: 20, height: 20), isDark: isDark)
    }

    func updateNSView(_ nsView: SessionActivityEffectNSView, context _: Context) {
        nsView.updateAppearance(isDark: isDark)
        nsView.startAnimatingIfNeeded()
    }

    static func dismantleNSView(_ nsView: SessionActivityEffectNSView, coordinator _: ()) {
        nsView.stopAnimating()
    }
}

private final class SessionActivityEffectNSView: NSView {
    private let ringLayer = CAShapeLayer()
    private let sheenContainerLayer = CALayer()
    private let sheenMaskLayer = CAShapeLayer()
    private let sheenGradientLayer = CAGradientLayer()
    private var isDark: Bool

    init(frame frameRect: NSRect, isDark: Bool) {
        self.isDark = isDark
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = false

        let scale = NSScreen.main?.backingScaleFactor ?? 2
        let rect = CGRect(origin: .zero, size: frameRect.size)
        let circlePath = CGPath(ellipseIn: rect, transform: nil)

        ringLayer.bounds = rect
        ringLayer.position = CGPoint(x: frameRect.midX, y: frameRect.midY)
        ringLayer.path = circlePath
        ringLayer.fillColor = nil
        ringLayer.lineWidth = 1.0
        ringLayer.contentsScale = scale
        layer?.addSublayer(ringLayer)

        sheenContainerLayer.frame = rect
        sheenContainerLayer.masksToBounds = true
        sheenMaskLayer.frame = rect
        // swiftlint:disable:next deprecated_url_path_api
        sheenMaskLayer.path = circlePath
        sheenContainerLayer.mask = sheenMaskLayer

        sheenGradientLayer.frame = CGRect(
            x: -frameRect.width,
            y: -frameRect.height * 0.25,
            width: frameRect.width * 1.15,
            height: frameRect.height * 1.5
        )
        sheenGradientLayer.startPoint = CGPoint(x: 0.0, y: 0.15)
        sheenGradientLayer.endPoint = CGPoint(x: 1.0, y: 0.85)
        sheenGradientLayer.locations = [0.0, 0.5, 1.0]
        sheenGradientLayer.contentsScale = scale
        sheenContainerLayer.addSublayer(sheenGradientLayer)
        layer?.addSublayer(sheenContainerLayer)

        applyColors()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()
        let rect = CGRect(origin: .zero, size: bounds.size)
        let circlePath = CGPath(ellipseIn: rect, transform: nil)
        ringLayer.bounds = rect
        ringLayer.position = CGPoint(x: bounds.midX, y: bounds.midY)
        ringLayer.path = circlePath

        sheenContainerLayer.frame = rect
        sheenMaskLayer.frame = rect
        // swiftlint:disable:next deprecated_url_path_api
        sheenMaskLayer.path = circlePath
        sheenGradientLayer.frame = CGRect(
            x: -bounds.width,
            y: -bounds.height * 0.25,
            width: bounds.width * 1.15,
            height: bounds.height * 1.5
        )
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
    }

    func updateAppearance(isDark: Bool) {
        guard self.isDark != isDark else { return }
        self.isDark = isDark
        applyColors()
    }

    private func applyColors() {
        ringLayer.strokeColor = NSColor.controlAccentColor.cgColor
        let peakAlpha: CGFloat = isDark ? 0.34 : 0.48
        let peak = NSColor.white.withAlphaComponent(peakAlpha).cgColor
        let clear = NSColor.white.withAlphaComponent(0.0).cgColor
        sheenGradientLayer.colors = [clear, peak, clear]
    }

    func startAnimatingIfNeeded() {
        if ringLayer.animation(forKey: "ripple") == nil {
            let scale = CABasicAnimation(keyPath: "transform.scale")
            scale.fromValue = 0.96
            scale.toValue = 1.28

            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0.58
            fade.toValue = 0.0

            let group = CAAnimationGroup()
            group.animations = [scale, fade]
            group.duration = 1.8
            group.repeatCount = .infinity
            group.timingFunction = CAMediaTimingFunction(name: .easeOut)
            group.isRemovedOnCompletion = false
            ringLayer.add(group, forKey: "ripple")
        }

        if sheenGradientLayer.animation(forKey: "sheen") == nil {
            let width = max(bounds.width, 20)
            let sweep = CAKeyframeAnimation(keyPath: "transform.translation.x")
            sweep.values = [0.0, width * 2.15, width * 2.15]
            sweep.keyTimes = [0.0, 0.36, 1.0]
            sweep.duration = 2.8
            sweep.repeatCount = .infinity
            sweep.timingFunctions = [
                CAMediaTimingFunction(name: .easeInEaseOut),
                CAMediaTimingFunction(name: .linear)
            ]
            sweep.isRemovedOnCompletion = false
            sheenGradientLayer.add(sweep, forKey: "sheen")
        }
    }

    func stopAnimating() {
        ringLayer.removeAllAnimations()
        sheenGradientLayer.removeAllAnimations()
    }
}
