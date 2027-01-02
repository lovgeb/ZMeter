import SwiftUI
import UniformTypeIdentifiers
import ZMeterCore
import ZMeterShared

/// Interactive composable menu bar readout editor with preset pills, draggable token chips,
/// and a compact add-token & separator palette.
struct StatusBarReadoutComposer: View {
    let layout: StatusBarReadoutLayout
    let reduceMotion: Bool
    let onSelectPreset: (StatusBarReadoutMode) -> Void
    let onUpdateLayout: (StatusBarReadoutLayout) -> Void

    @Environment(\.colorScheme) var colorScheme
    @State var pendingSeparator: StatusBarSeparator?
    @State var draggingIndex: Int?

    var activePreset: StatusBarReadoutMode? {
        layout.matchingReadoutMode
    }

    var nonSeparatorCount: Int {
        layout.tokens.filter { !$0.isSeparator }.count
    }

    var availableAddTokens: [StatusBarToken] {
        StatusBarToken.allMetricTokens.filter { !layout.tokens.contains($0) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L("Readout"))
                .font(ZType.rowTitle)
                .foregroundStyle(.primary)

            presetPillRow
            activeTokensTray
            tokenAndSeparatorPalette
        }
    }

    private var presetPillRow: some View {
        TokenFlowLayout(horizontalSpacing: 5, verticalSpacing: 5) {
            ForEach(StatusBarReadoutMode.allCases) { mode in
                presetPill(title: mode.shortTitle, isSelected: activePreset == mode) {
                    pendingSeparator = nil
                    withAnimation(ZMotion.micro(reduceMotion: reduceMotion)) {
                        onSelectPreset(mode)
                    }
                }
            }
            presetPill(title: L("Custom"), isSelected: activePreset == nil) {
                if activePreset != nil {
                    withAnimation(ZMotion.micro(reduceMotion: reduceMotion)) {
                        onUpdateLayout(.compactDualPercentPreset)
                    }
                }
            }
        }
    }

    private func presetPill(title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(isSelected ? ZType.microSemibold : ZType.microMedium)
                .foregroundStyle(isSelected ? Color.white : Color.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 3.5)
                .background(
                    isSelected
                        ? Color.accentColor
                        : Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.055),
                    in: Capsule()
                )
                .overlay {
                    Capsule().strokeBorder(
                        isSelected
                            ? Color.accentColor.opacity(0.6)
                            : Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.08),
                        lineWidth: 0.5
                    )
                }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : [.isButton])
    }

    private var activeTokensTray: some View {
        let trayShape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 6) {
                Text(L("Active tokens"))
                    .font(ZType.microMedium)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 4)
                Text(L("Drag to reorder"))
                    .font(ZType.micro)
                    .foregroundStyle(Color.secondary.opacity(0.8))
            }

            TokenFlowLayout(horizontalSpacing: 5, verticalSpacing: 5) {
                ForEach(Array(layout.tokens.enumerated()), id: \.offset) { index, token in
                    tokenChip(token: token, index: index)
                }
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(colorScheme == .dark ? 0.045 : 0.03), in: trayShape)
        .overlay {
            trayShape.strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.09 : 0.07), lineWidth: 0.5)
        }
    }
}

private extension StatusBarReadoutComposer {
    func tokenChip(token: StatusBarToken, index: Int) -> some View {
        let canRemove = token.isSeparator || nonSeparatorCount > 1
        let label = token.chipLabel()
        let fillOpacity = colorScheme == .dark
            ? (token.isSeparator ? 0.08 : 0.13)
            : (token.isSeparator ? 0.05 : 0.08)
        return HStack(alignment: .center, spacing: 4) {
            Image(systemName: "line.3.horizontal")
                .font(.system(size: 7.5, weight: .semibold))
                .foregroundStyle(Color.secondary.opacity(0.75))
            Text(label)
                .font(token.isSeparator ? ZType.microMedium.monospaced() : ZType.microMedium)
                .foregroundStyle(token.isSeparator ? .secondary : .primary)
                .lineLimit(1)
            if canRemove {
                removeChipButton(label: label, index: index)
            }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3.5)
        .background(Color.primary.opacity(fillOpacity), in: Capsule())
        .overlay {
            Capsule().strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.15 : 0.10), lineWidth: 0.5)
        }
        .opacity(draggingIndex == index ? 0.55 : 1.0)
        .onDrag {
            draggingIndex = index
            return NSItemProvider(object: String(index) as NSString)
        }
        .onDrop(
            of: [UTType.text],
            delegate: TokenChipDropDelegate(targetIndex: index, draggingIndex: $draggingIndex, onMove: moveToken)
        )
    }

    func removeChipButton(label: String, index: Int) -> some View {
        Button {
            removeToken(at: index)
        } label: {
            Image(systemName: "xmark")
                .font(.system(size: 7.5, weight: .bold))
                .foregroundStyle(Color.secondary.opacity(0.85))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(String(format: L("Remove %@"), label))
    }

    var tokenAndSeparatorPalette: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !availableAddTokens.isEmpty {
                addTokenPaletteRow
            }
            separatorPaletteRow
        }
    }

    var addTokenPaletteRow: some View {
        HStack(alignment: .top, spacing: 6) {
            Text(L("Add token"))
                .font(ZType.micro)
                .foregroundStyle(.secondary)
                .padding(.top, 3)
            TokenFlowLayout(horizontalSpacing: 4, verticalSpacing: 4) {
                ForEach(availableAddTokens, id: \.self) { token in
                    Button {
                        appendToken(token)
                    } label: {
                        Text("+ \(token.chipLabel())")
                            .font(ZType.microMedium)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2.5)
                            .background(Color.primary.opacity(colorScheme == .dark ? 0.07 : 0.045), in: Capsule())
                            .overlay {
                                Capsule().strokeBorder(
                                    Color.primary.opacity(colorScheme == .dark ? 0.11 : 0.08),
                                    lineWidth: 0.5
                                )
                            }
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    var separatorPaletteRow: some View {
        HStack(alignment: .center, spacing: 6) {
            Text(L("Separators"))
                .font(ZType.micro)
                .foregroundStyle(.secondary)
            HStack(alignment: .center, spacing: 4) {
                ForEach(StatusBarSeparator.allCases) { separator in
                    separatorPaletteButton(separator)
                }
            }
        }
    }

    func separatorPaletteButton(_ separator: StatusBarSeparator) -> some View {
        let isPending = pendingSeparator == separator
        return Button {
            handleSeparatorTap(separator)
        } label: {
            Text(separator.chipLabel())
                .font(separator == .space ? ZType.microMedium : ZType.microMedium.monospaced())
                .foregroundStyle(isPending ? Color.white : Color.secondary)
                .padding(.horizontal, separator == .space ? 7 : 6)
                .padding(.vertical, 2.5)
                .background(
                    isPending
                        ? Color.accentColor
                        : Color.primary.opacity(colorScheme == .dark ? 0.07 : 0.045),
                    in: Capsule()
                )
                .overlay {
                    Capsule().strokeBorder(
                        isPending
                            ? Color.accentColor.opacity(0.6)
                            : Color.primary.opacity(colorScheme == .dark ? 0.11 : 0.08),
                        lineWidth: 0.5
                    )
                }
        }
        .buttonStyle(.plain)
    }

    func appendToken(_ token: StatusBarToken) {
        var next = layout.tokens
        if let pending = pendingSeparator, token != .gauge,
           let last = next.last, last != .gauge, !last.isSeparator
        {
            next.append(.separator(pending))
        }
        next.append(token)
        pendingSeparator = nil
        withAnimation(ZMotion.micro(reduceMotion: reduceMotion)) {
            onUpdateLayout(StatusBarReadoutLayout(tokens: next))
        }
    }

    func handleSeparatorTap(_ separator: StatusBarSeparator) {
        let tokens = layout.tokens
        if tokens.count >= 2 {
            let lastIndex = tokens.count - 1
            let last = tokens[lastIndex]
            let prev = tokens[lastIndex - 1]
            if !last.isSeparator, !prev.isSeparator, last != .gauge, prev != .gauge {
                var next = tokens
                next.insert(.separator(separator), at: lastIndex)
                pendingSeparator = nil
                withAnimation(ZMotion.micro(reduceMotion: reduceMotion)) {
                    onUpdateLayout(StatusBarReadoutLayout(tokens: next))
                }
                return
            }
        }
        pendingSeparator = pendingSeparator == separator ? nil : separator
    }

    func removeToken(at index: Int) {
        guard layout.tokens.indices.contains(index) else { return }
        var next = layout.tokens
        next.remove(at: index)
        withAnimation(ZMotion.micro(reduceMotion: reduceMotion)) {
            onUpdateLayout(StatusBarReadoutLayout(tokens: next))
        }
    }

    func moveToken(from source: Int, to destination: Int) {
        let validIndices = layout.tokens.indices.contains(source) && layout.tokens.indices.contains(destination)
        guard validIndices, source != destination else { return }
        var next = layout.tokens
        let moved = next.remove(at: source)
        next.insert(moved, at: destination)
        withAnimation(ZMotion.micro(reduceMotion: reduceMotion)) {
            onUpdateLayout(StatusBarReadoutLayout(tokens: next))
        }
    }
}

private struct TokenChipDropDelegate: DropDelegate {
    let targetIndex: Int
    @Binding var draggingIndex: Int?
    let onMove: (Int, Int) -> Void

    func dropEntered(info _: DropInfo) {
        guard let source = draggingIndex, source != targetIndex else { return }
        onMove(source, targetIndex)
        draggingIndex = targetIndex
    }

    func performDrop(info _: DropInfo) -> Bool {
        draggingIndex = nil
        return true
    }

    func dropUpdated(info _: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }
}
