import AppKit
import SwiftUI
import ZMeterCore

extension QuotaSettingsView {
    func statusColorsSection(settings: QuotaDisplaySettings) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 8) {
                Text(L("Status colors"))
                    .font(ZType.rowTitle)
                    .foregroundStyle(.primary)
                Spacer(minLength: 6)
                if !settings.statusColorOverrides.isEmpty {
                    Button {
                        withAnimation(ZMotion.micro(reduceMotion: reduceMotion)) {
                            store.resetStatusColorOverrides()
                        }
                    } label: {
                        Text(L("Reset to defaults"))
                            .font(ZType.microMedium)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }

            Toggle(
                isOn: Binding(
                    get: { store.quotaSettings.highContrastStatusColors },
                    set: { enabled in
                        withAnimation(ZMotion.micro(reduceMotion: reduceMotion)) {
                            store.setHighContrastStatusColors(enabled)
                        }
                    }
                )
            ) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(L("High contrast"))
                        .font(ZType.captionMedium)
                        .foregroundStyle(.primary)
                    Text(L("Uses 4.5:1 status colors; also enabled automatically with macOS Increase Contrast"))
                        .font(ZType.micro)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .toggleStyle(ZSwitchStyle())

            VStack(spacing: 6) {
                ForEach(StatusColorLevel.allCases, id: \.self) { level in
                    statusColorOverrideRow(level: level, settings: settings)
                }
            }

            statusColorSurfacePreviewStrip(settings: settings)
        }
    }

    private func statusColorSurfacePreviewStrip(settings: QuotaDisplaySettings) -> some View {
        let effectiveHighContrast = settings.highContrastStatusColors || colorSchemeContrast == .increased
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        let fillOpacity = colorScheme == .dark ? 0.06 : 0.04
        let borderOpacity = colorScheme == .dark ? 0.12 : 0.09
        return HStack(alignment: .center, spacing: 8) {
            Text(L("Menu Bar · Popover · Widgets"))
                .font(ZType.microMedium)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 6)
            HStack(spacing: 5) {
                ForEach(StatusColorLevel.allCases, id: \.self) { level in
                    Capsule()
                        .fill(
                            SharedQuotaColors.color(
                                for: level,
                                colorScheme: colorScheme,
                                highContrast: effectiveHighContrast,
                                overrides: settings.statusColorOverrides
                            )
                        )
                        .frame(width: 24, height: 6)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background { shape.fill(Color.primary.opacity(fillOpacity)) }
        .overlay { shape.strokeBorder(Color.primary.opacity(borderOpacity), lineWidth: 0.75) }
        .accessibilityElement(children: .combine)
    }

    private func statusColorOverrideRow(level: StatusColorLevel, settings: QuotaDisplaySettings) -> some View {
        let overrideHex = settings.statusColorOverrides.hex(for: level)
        let label = statusColorLabel(for: level)
        return HStack(alignment: .center, spacing: 8) {
            Text(label)
                .font(ZType.captionMedium)
                .foregroundStyle(.primary)
            Spacer(minLength: 6)
            if let overrideHex {
                Text(overrideHex)
                    .font(ZType.micro.monospaced())
                    .foregroundStyle(.secondary)
                Button {
                    withAnimation(ZMotion.micro(reduceMotion: reduceMotion)) {
                        store.clearStatusColorOverride(for: level)
                    }
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help(L("Clear"))
                .accessibilityLabel(L("Clear"))
            }
            ColorPicker(
                selection: statusColorBinding(for: level, settings: settings),
                supportsOpacity: false
            ) {
                EmptyView()
            }
            .labelsHidden()
            .accessibilityLabel(label)
        }
    }

    private func statusColorLabel(for level: StatusColorLevel) -> String {
        switch level {
        case .positive: L("Healthy")
        case .warning: L("Warning")
        case .critical: L("Critical")
        }
    }

    private func statusColorBinding(for level: StatusColorLevel, settings: QuotaDisplaySettings) -> Binding<Color> {
        let effectiveHighContrast = settings.highContrastStatusColors || colorSchemeContrast == .increased
        return Binding(
            get: {
                SharedQuotaColors.color(
                    for: level,
                    colorScheme: colorScheme,
                    highContrast: effectiveHighContrast,
                    overrides: settings.statusColorOverrides
                )
            },
            set: { newColor in
                if let hex = Self.hexString(from: newColor) {
                    store.setStatusColorOverride(hex, for: level)
                }
            }
        )
    }

    static func hexString(from color: Color) -> String? {
        guard let rgb = NSColor(color).usingColorSpace(.sRGB) else { return nil }
        let red = Int((min(max(rgb.redComponent, 0), 1) * 255.0).rounded())
        let green = Int((min(max(rgb.greenComponent, 0), 1) * 255.0).rounded())
        let blue = Int((min(max(rgb.blueComponent, 0), 1) * 255.0).rounded())
        return String(format: "#%02X%02X%02X", red, green, blue)
    }
}
