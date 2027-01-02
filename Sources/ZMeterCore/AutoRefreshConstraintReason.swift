import Foundation

/// Active power or thermal condition that slows `Auto` refresh to 30 minutes
/// and pauses background agent scans.
public enum AutoRefreshConstraintReason: Equatable, Sendable {
    case lowPowerMode
    case thermalPressure
    case lowPowerModeAndThermalPressure

    public static func resolve(
        refreshInterval: RefreshInterval,
        isLowPowerModeEnabled: Bool,
        isThermallyConstrained: Bool
    ) -> Self? {
        guard refreshInterval == .auto else { return nil }
        switch (isLowPowerModeEnabled, isThermallyConstrained) {
        case (true, true):
            return .lowPowerModeAndThermalPressure
        case (true, false):
            return .lowPowerMode
        case (false, true):
            return .thermalPressure
        case (false, false):
            return nil
        }
    }

    #if !os(Linux)
        public static func resolve(
            refreshInterval: RefreshInterval,
            isLowPowerModeEnabled: Bool,
            thermalState: ProcessInfo.ThermalState
        ) -> Self? {
            resolve(
                refreshInterval: refreshInterval,
                isLowPowerModeEnabled: isLowPowerModeEnabled,
                isThermallyConstrained: thermalState == .serious || thermalState == .critical
            )
        }
    #endif

    public var settingsSymbolName: String {
        switch self {
        case .lowPowerMode, .lowPowerModeAndThermalPressure:
            "bolt.fill"
        case .thermalPressure:
            "thermometer.high"
        }
    }

    public var bannerSymbolName: String {
        switch self {
        case .lowPowerMode, .lowPowerModeAndThermalPressure:
            "battery.25"
        case .thermalPressure:
            "thermometer.high"
        }
    }

    public func settingsNoticeText(chinese: Bool = prefersChinese) -> String {
        switch self {
        case .lowPowerMode:
            L("Low Power Mode active · Auto refresh slowed to 30 min, agent scans paused", chinese: chinese)
        case .thermalPressure:
            L("Thermal pressure active · Auto refresh slowed to 30 min, agent scans paused", chinese: chinese)
        case .lowPowerModeAndThermalPressure:
            L(
                "Low Power Mode & thermal pressure · Auto refresh slowed to 30 min, agent scans paused",
                chinese: chinese
            )
        }
    }

    public func dashboardBannerTitle(chinese: Bool = prefersChinese) -> String {
        L("Auto refresh slowed to 30 min", chinese: chinese)
    }

    public func dashboardBannerDetail(chinese: Bool = prefersChinese) -> String {
        switch self {
        case .lowPowerMode:
            L("Low Power Mode is active. Background agent scans are paused.", chinese: chinese)
        case .thermalPressure:
            L("High thermal pressure detected. Background agent scans are paused.", chinese: chinese)
        case .lowPowerModeAndThermalPressure:
            L("Low Power Mode and thermal pressure are active. Background agent scans are paused.", chinese: chinese)
        }
    }
}
