import AppKit
import ZMeterCore

@MainActor
extension AppDelegate {
    static func makeHidePersonalInfoMenuItem(
        isHidden: Bool,
        target: AnyObject? = nil,
        action: Selector? = nil,
        chinese: Bool = prefersChinese
    ) -> NSMenuItem {
        let item = NSMenuItem(
            title: L("Hide personal info", chinese: chinese),
            action: action,
            keyEquivalent: ""
        )
        item.target = target
        item.state = isHidden ? .on : .off
        item.isEnabled = true
        return item
    }

    func makeHidePersonalInfoMenuItem() -> NSMenuItem {
        Self.makeHidePersonalInfoMenuItem(
            isHidden: store.quotaSettings.hidePersonalInfo,
            target: self,
            action: #selector(toggleHidePersonalInfo)
        )
    }

    @objc func toggleHidePersonalInfo() {
        store.toggleHidePersonalInfo()
    }
}
