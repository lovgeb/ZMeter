import AppKit
import ZMeterCore

@MainActor
extension AppDelegate {
    struct ProviderStatusMenuActions {
        var target: AnyObject?
        var openStatusPage: Selector?
        var checkNow: Selector?
    }

    struct ProviderStatusMenuPollState: Equatable {
        var isChecking: Bool = false
        var lastChecked: Date?
        var failedCount: Int = 0
        var now: Date = .init()
    }

    static func makeProviderStatusMenuItem(
        items: [ProviderStatusSummaryItem],
        checksEnabled: Bool,
        pollState: ProviderStatusMenuPollState = ProviderStatusMenuPollState(),
        actions: ProviderStatusMenuActions = ProviderStatusMenuActions(),
        chinese: Bool = prefersChinese
    ) -> NSMenuItem {
        let title = L("Provider Status", chinese: chinese)
        let rootItem = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        rootItem.isEnabled = !items.isEmpty || checksEnabled

        let submenu = NSMenu(title: title)
        submenu.autoenablesItems = false
        var addedLiveItem = false
        var addedGroupSeparator = false
        for item in items {
            if item.supportsLivePolling {
                addedLiveItem = true
            } else if addedLiveItem, !addedGroupSeparator {
                submenu.addItem(.separator())
                addedGroupSeparator = true
            }
            submenu.addItem(
                makeProviderStatusRowItem(
                    item: item,
                    checksEnabled: checksEnabled,
                    actions: actions,
                    chinese: chinese
                )
            )
        }

        if checksEnabled {
            appendCheckNowSection(
                to: submenu,
                hasProviderItems: !items.isEmpty,
                pollState: pollState,
                actions: actions,
                chinese: chinese
            )
        }

        rootItem.submenu = submenu
        return rootItem
    }

    private static func appendCheckNowSection(
        to submenu: NSMenu,
        hasProviderItems: Bool,
        pollState: ProviderStatusMenuPollState,
        actions: ProviderStatusMenuActions,
        chinese: Bool
    ) {
        if hasProviderItems {
            submenu.addItem(.separator())
        }
        if let metadataTitle = ProviderStatusPresentation.menuMetadataTitle(
            lastChecked: pollState.lastChecked,
            failedCount: pollState.failedCount,
            now: pollState.now,
            chinese: chinese
        ) {
            let metadataItem = NSMenuItem(title: metadataTitle, action: nil, keyEquivalent: "")
            metadataItem.isEnabled = false
            submenu.addItem(metadataItem)
        }
        let checkNowTitle = pollState.isChecking
            ? L("Checking", chinese: chinese)
            : L("Check Now", chinese: chinese)
        let checkNowItem = NSMenuItem(
            title: checkNowTitle,
            action: actions.checkNow,
            keyEquivalent: ""
        )
        checkNowItem.target = actions.target
        checkNowItem.isEnabled = !pollState.isChecking
        checkNowItem.toolTip = pollState.isChecking
            ? L("Checking provider statuses…", chinese: chinese)
            : L("Check provider statuses now", chinese: chinese)
        checkNowItem.image = NSImage(
            systemSymbolName: "arrow.clockwise",
            accessibilityDescription: checkNowTitle
        )
        submenu.addItem(checkNowItem)
    }

    private static func makeProviderStatusRowItem(
        item: ProviderStatusSummaryItem,
        checksEnabled: Bool,
        actions: ProviderStatusMenuActions,
        chinese: Bool
    ) -> NSMenuItem {
        let menuItem = NSMenuItem(
            title: ProviderStatusPresentation.menuItemTitle(
                for: item,
                checksEnabled: checksEnabled,
                chinese: chinese
            ),
            action: actions.openStatusPage,
            keyEquivalent: ""
        )
        menuItem.target = actions.target
        menuItem.representedObject = item.providerKey
        menuItem.isEnabled = true
        menuItem.toolTip = ProviderStatusPresentation.menuItemTooltip(
            for: item,
            checksEnabled: checksEnabled,
            chinese: chinese
        )
        if item.supportsLivePolling {
            menuItem.image = makeStatusDotImage(
                severity: checksEnabled ? item.status?.severity : nil,
                checkFailed: checksEnabled && item.checkFailed
            )
        }
        return menuItem
    }

    func makeProviderStatusMenuItem() -> NSMenuItem {
        Self.makeProviderStatusMenuItem(
            items: store.providerStatusItems(),
            checksEnabled: store.quotaSettings.providerStatusChecksEnabled,
            pollState: ProviderStatusMenuPollState(
                isChecking: store.providerStatusInflight,
                lastChecked: store.lastProviderStatusFetch,
                failedCount: store.providerStatusLastFailedKeys.count,
                now: now()
            ),
            actions: ProviderStatusMenuActions(
                target: self,
                openStatusPage: #selector(openProviderStatusFromMenu(_:)),
                checkNow: #selector(checkProviderStatusesFromMenu)
            )
        )
    }

    @objc func openProviderStatusFromMenu(_ sender: NSMenuItem) {
        guard let providerKey = sender.representedObject as? String else { return }
        store.openProviderStatusPage(forProvider: providerKey)
    }

    @objc func checkProviderStatusesFromMenu() {
        store.maybeFetchProviderStatuses(force: true)
    }

    private static func makeStatusDotImage(
        severity: ProviderServiceSeverity?,
        checkFailed: Bool = false
    ) -> NSImage {
        let color: NSColor = switch severity {
        case .operational:
            .systemGreen
        case .maintenance:
            .systemBlue
        case .degraded:
            .systemOrange
        case .partialOutage:
            NSColor(srgbRed: 0.92, green: 0.38, blue: 0.12, alpha: 1.0)
        case .majorOutage:
            .systemRed
        case nil:
            checkFailed ? .systemOrange : .secondaryLabelColor
        }
        let image = NSImage(size: NSSize(width: 8, height: 8), flipped: false) { rect in
            color.setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 0.5, dy: 0.5)).fill()
            return true
        }
        image.isTemplate = false
        return image
    }
}
