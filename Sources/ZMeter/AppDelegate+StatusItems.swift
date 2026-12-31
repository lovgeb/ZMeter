import AppKit
import SwiftUI
import ZMeterCore
import ZMeterShared

@MainActor
final class ProviderStatusItemController {
    let accountKey: String
    let statusItem: NSStatusItem
    let state: StatusBarState
    let hosting: NSHostingView<AnyView>
    var lastFittedContent: StatusBarContent?
    var lastTooltipFingerprint: StatusTooltipFingerprint?

    init(
        accountKey: String,
        statusItem: NSStatusItem,
        state: StatusBarState,
        hosting: NSHostingView<AnyView>
    ) {
        self.accountKey = accountKey
        self.statusItem = statusItem
        self.state = state
        self.hosting = hosting
    }
}

extension AppDelegate {
    nonisolated static func providerStatusItemAutosaveName(for accountKey: String) -> String {
        "\(statusItemAutosaveName).\(accountKey)"
    }

    var usesSeparateStatusItems: Bool {
        let content = store.statusBarState.content
        return content.layoutMode == .separateItems
            && store.quotaSettings.statusBarSourceMode != .autoLimiting
            && !content.mode.items.isEmpty
    }

    /// Reconciles per-provider `NSStatusItem` instances and primary item visibility
    /// with the current `StatusBarState` and layout mode.
    func syncStatusItemsForCurrentContent() {
        guard statusItem != nil else { return }
        guard usesSeparateStatusItems else {
            removeProviderStatusItems()
            if statusItem?.isVisible == false {
                statusItem?.isVisible = true
            }
            return
        }

        let content = store.statusBarState.content
        let items = content.mode.items
        let desiredKeys = items.map(\.quota.accountKey)
        let desiredSet = Set(desiredKeys)
        let showMonogram = items.count > 1

        for existingKey in Array(providerStatusItems.keys) where !desiredSet.contains(existingKey) {
            if let removed = providerStatusItems.removeValue(forKey: existingKey) {
                NSStatusBar.system.removeStatusItem(removed.statusItem)
            }
        }

        for item in items {
            let key = item.quota.accountKey
            let sliced = content.sliced(for: item, showMonogram: showMonogram)
            if let controller = providerStatusItems[key] {
                controller.state.update(content: sliced)
            } else {
                let controller = makeProviderStatusItemController(accountKey: key, content: sliced)
                providerStatusItems[key] = controller
            }
        }
        providerStatusItemOrder = desiredKeys

        if statusItem?.isVisible != false {
            statusItem?.isVisible = false
        }
    }

    private func makeProviderStatusItemController(
        accountKey: String,
        content: StatusBarContent
    ) -> ProviderStatusItemController {
        let state = StatusBarState(content: content)
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.autosaveName = Self.providerStatusItemAutosaveName(for: accountKey)
        let hosting = NSHostingView(rootView: AnyView(StatusBarView(state: state)))
        if let button = item.button {
            button.title = ""
            button.addSubview(hosting)
            button.target = self
            button.action = #selector(statusClicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        return ProviderStatusItemController(
            accountKey: accountKey,
            statusItem: item,
            state: state,
            hosting: hosting
        )
    }

    func removeProviderStatusItems() {
        for key in providerStatusItemOrder {
            if let controller = providerStatusItems.removeValue(forKey: key) {
                NSStatusBar.system.removeStatusItem(controller.statusItem)
            }
        }
        for (_, controller) in providerStatusItems {
            NSStatusBar.system.removeStatusItem(controller.statusItem)
        }
        providerStatusItems.removeAll()
        providerStatusItemOrder.removeAll()
    }

    func removeAllStatusItems() {
        removeProviderStatusItems()
        if let item = statusItem {
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
        }
        statusHosting = nil
        lastPopoverAnchorButton = nil
        lastPrimaryTooltipFingerprint = nil
    }

    func fitHostedStatusItem(
        item: NSStatusItem,
        button: NSStatusBarButton,
        hosting: NSHostingView<AnyView>
    ) {
        hosting.layoutSubtreeIfNeeded()
        let contentWidth = ceil(hosting.fittingSize.width)
        if item.length < 0 || abs(item.length - contentWidth) > 0.5 {
            item.length = contentWidth
        }
        let targetFrame = NSRect(x: 0, y: 0, width: contentWidth, height: button.bounds.height)
        if abs(hosting.frame.origin.x - targetFrame.origin.x) > 0.5
            || abs(hosting.frame.width - targetFrame.width) > 0.5
            || abs(hosting.frame.height - targetFrame.height) > 0.5
        {
            hosting.frame = targetFrame
        }
        hosting.autoresizingMask = [.height]
    }

    func fitProviderStatusItems() {
        for key in providerStatusItemOrder {
            guard let controller = providerStatusItems[key],
                  let button = controller.statusItem.button else { continue }
            controller.lastFittedContent = controller.state.content
            fitHostedStatusItem(item: controller.statusItem, button: button, hosting: controller.hosting)
        }
    }

    func needsStatusItemFit() -> Bool {
        if statusItem?.isVisible != false, store.statusBarState.content != lastFittedStatusBarContent {
            return true
        }
        return providerStatusItemOrder.contains { key in
            guard let controller = providerStatusItems[key] else { return false }
            return controller.state.content != controller.lastFittedContent
        }
    }

    func activeStatusBarButton() -> NSStatusBarButton? {
        if let primary = statusItem, primary.isVisible, let button = primary.button {
            return button
        }
        if let lastAnchor = lastPopoverAnchorButton, isActiveStatusBarButton(lastAnchor) {
            return lastAnchor
        }
        for key in providerStatusItemOrder {
            if let button = providerStatusItems[key]?.statusItem.button {
                return button
            }
        }
        return statusItem?.button
    }

    func isActiveStatusBarButton(_ candidate: NSStatusBarButton) -> Bool {
        if let primary = statusItem, primary.isVisible, primary.button === candidate {
            return true
        }
        return providerStatusItems.values.contains { $0.statusItem.button === candidate }
    }

    func isStatusItemWindow(_ window: NSWindow?) -> Bool {
        guard let window else { return false }
        if let primary = statusItem, primary.isVisible, primary.button?.window === window {
            return true
        }
        return providerStatusItems.values.contains { $0.statusItem.button?.window === window }
    }

    func updateProviderStatusItemTooltips() {
        var sharedUsageHeader: [String]?
        updateProviderStatusItemTooltips(at: now(), sharedUsageHeader: &sharedUsageHeader)
    }

    func updateProviderStatusItemTooltips(at currentNow: Date, sharedUsageHeader: inout [String]?) {
        guard !providerStatusItemOrder.isEmpty else { return }
        let statuses = store.quotaSettings.providerStatusChecksEnabled ? store.providerStatuses : [:]
        for key in providerStatusItemOrder {
            guard let controller = providerStatusItems[key],
                  let button = controller.statusItem.button,
                  let item = controller.state.content.mode.items.first else { continue }
            let scopedStatuses: [String: ProviderServiceStatus] = if let status = statuses[item.quota.canonicalKey] {
                [item.quota.canonicalKey: status]
            } else {
                [:]
            }
            let limitingSelection = item.limitingWindow != nil ? store.limitingQuotaSelection : nil
            let fingerprint = makeStatusTooltipFingerprint(
                statusBarQuotas: [item.quota],
                activeQuotas: [item.quota],
                providerStatuses: scopedStatuses,
                limitingSelection: limitingSelection,
                now: currentNow
            )
            guard fingerprint != controller.lastTooltipFingerprint else { continue }
            let usageHeader = resolveSharedTooltipUsageHeader(cache: &sharedUsageHeader)
            statusTooltipBuildCount += 1
            let tooltip = Self.statusTooltip(
                snapshot: store.snapshot,
                installedInventory: store.installedAgentInventory,
                statusBarQuotas: [item.quota],
                activeQuotas: [item.quota],
                statusBarStyle: store.quotaSettings.statusBarStyle,
                ringStyle: store.quotaSettings.ringStyle,
                providerStyles: store.quotaSettings.providerStyles,
                quotaOrientation: store.quotaSettings.quotaOrientation,
                resetTimeDisplayStyle: store.quotaSettings.resetTimeDisplayStyle,
                paceSchedule: store.quotaSettings.paceSchedule,
                lastError: store.lastError,
                errorMessage: store.errorMessage,
                quotaHealth: store.quotaHealth,
                lastSuccessfulQuotaFetch: store.lastSuccessfulQuotaFetch,
                providerStatuses: scopedStatuses,
                limitingSelection: limitingSelection,
                usageHeaderLines: usageHeader,
                allQuotas: store.quotas,
                hidePersonalInfo: store.quotaSettings.hidePersonalInfo,
                now: currentNow
            )
            controller.lastTooltipFingerprint = fingerprint
            if button.toolTip != tooltip {
                button.toolTip = tooltip
            }
        }
    }
}
