import AppKit
import ZMeterCore

@MainActor
extension AppDelegate {
    struct ProviderStatusMenuActions {
        var target: AnyObject?
        var openStatusPage: Selector?
        var checkNow: Selector?
    }

    static func makeProviderStatusMenuItem(
        items: [ProviderStatusSummaryItem],
        checksEnabled: Bool,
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
            if !items.isEmpty {
                submenu.addItem(.separator())
            }
            let checkNowTitle = L("Check Now", chinese: chinese)
            let checkNowItem = NSMenuItem(
                title: checkNowTitle,
                action: actions.checkNow,
                keyEquivalent: ""
            )
            checkNowItem.target = actions.target
            checkNowItem.isEnabled = true
            checkNowItem.toolTip = L("Check provider statuses now", chinese: chinese)
            checkNowItem.image = NSImage(
                systemSymbolName: "arrow.clockwise",
                accessibilityDescription: checkNowTitle
            )
            submenu.addItem(checkNowItem)
        }

        rootItem.submenu = submenu
        return rootItem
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
                severity: checksEnabled ? item.status?.severity : nil
            )
        }
        return menuItem
    }

    func makeProviderStatusMenuItem() -> NSMenuItem {
        Self.makeProviderStatusMenuItem(
            items: store.providerStatusItems(),
            checksEnabled: store.quotaSettings.providerStatusChecksEnabled,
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

    private static func makeStatusDotImage(severity: ProviderServiceSeverity?) -> NSImage {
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
            .secondaryLabelColor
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
