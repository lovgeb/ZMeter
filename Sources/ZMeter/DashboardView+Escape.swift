import Foundation

extension DashboardView {
    enum EscapeAction: Equatable {
        case ignore
        case closeSettings
        case clearSankeyFocus
        case dismissPopover
    }

    nonisolated static func resolveEscapeAction(
        isRecordingGlobalHotkey: Bool,
        isTextInputActive: Bool,
        isShowingSettings: Bool,
        hasPinnedSankeyFocus: Bool
    ) -> EscapeAction {
        if isRecordingGlobalHotkey || isTextInputActive {
            return .ignore
        }
        if isShowingSettings {
            return .closeSettings
        }
        if hasPinnedSankeyFocus {
            return .clearSankeyFocus
        }
        return .dismissPopover
    }
}
