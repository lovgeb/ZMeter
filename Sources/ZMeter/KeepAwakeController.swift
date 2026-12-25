import Foundation
import IOKit.pwr_mgt
import ZMeterCore

/// Sleep prevention scope requested from IOKit power management.
enum KeepAwakeAssertionKind: Equatable, Sendable {
    case systemSleep
    case displaySleep

    var assertionType: String {
        switch self {
        case .systemSleep:
            kIOPMAssertionTypePreventUserIdleSystemSleep as String
        case .displaySleep:
            kIOPMAssertionTypePreventUserIdleDisplaySleep as String
        }
    }
}

/// Effective runtime state of `KeepAwakeController`.
enum KeepAwakeStatus: Equatable, Sendable {
    case inactive
    case activeManual(KeepAwakeAssertionKind)
    case activeAutomatic(KeepAwakeAssertionKind)
    case cooldownAutomatic(KeepAwakeAssertionKind, remainingSeconds: TimeInterval)
    case assertionFailed(KeepAwakeAssertionKind)

    var isHoldingAssertion: Bool {
        switch self {
        case .inactive, .assertionFailed:
            false
        case .activeManual, .activeAutomatic, .cooldownAutomatic:
            true
        }
    }

    var isAutomatic: Bool {
        switch self {
        case .activeAutomatic, .cooldownAutomatic:
            true
        case .inactive, .activeManual, .assertionFailed:
            false
        }
    }

    var isManual: Bool {
        if case .activeManual = self {
            return true
        }
        return false
    }

    var isAssertionFailed: Bool {
        if case .assertionFailed = self {
            return true
        }
        return false
    }

    var assertionKind: KeepAwakeAssertionKind? {
        switch self {
        case .inactive, .assertionFailed:
            nil
        case let .activeManual(kind), let .activeAutomatic(kind), let .cooldownAutomatic(kind, _):
            kind
        }
    }
}

/// Snapshot of user settings and agent activity evaluated by `KeepAwakeController`.
struct KeepAwakeInputs: Equatable, Sendable {
    var mode: KeepAwakeMode
    var cooldownMinutes: Int
    var preventDisplaySleep: Bool
    var hasLiveAgents: Bool
    var lastActiveSeen: Date?

    static let idleDefault = KeepAwakeInputs(
        mode: .off,
        cooldownMinutes: QuotaDisplaySettings.defaultKeepAwakeCooldownMinutes,
        preventDisplaySleep: false,
        hasLiveAgents: false,
        lastActiveSeen: nil
    )
}

/// Thin abstraction over `IOPMAssertionCreateWithName` / `IOPMAssertionRelease`
/// for deterministic unit testing.
protocol PowerAssertionManaging {
    func createAssertion(kind: KeepAwakeAssertionKind, reason: String) -> IOPMAssertionID?
    func releaseAssertion(_ assertionID: IOPMAssertionID)
}

struct SystemPowerAssertionManager: PowerAssertionManaging {
    func createAssertion(kind: KeepAwakeAssertionKind, reason: String) -> IOPMAssertionID? {
        var assertionID: IOPMAssertionID = 0
        let result = IOPMAssertionCreateWithName(
            kind.assertionType as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            reason as CFString,
            &assertionID
        )
        guard result == kIOReturnSuccess else {
            ZMeterLogger.shared.warning(
                "Failed to acquire power assertion",
                category: "keep-awake",
                stage: "acquire",
                code: result
            )
            return nil
        }
        return assertionID
    }

    func releaseAssertion(_ assertionID: IOPMAssertionID) {
        let result = IOPMAssertionRelease(assertionID)
        if result != kIOReturnSuccess {
            ZMeterLogger.shared.warning(
                "Failed to release power assertion",
                category: "keep-awake",
                stage: "release",
                code: result
            )
        }
    }
}

private struct HeldPowerAssertion {
    let id: IOPMAssertionID
    let kind: KeepAwakeAssertionKind
}

/// Manages at most one macOS `IOPMAssertionID` across Off, Automatic (with cooldown),
/// and Manual modes without leaking assertions on mode switches, assertion-type upgrades,
/// wake events, or app termination.
@MainActor
final class KeepAwakeController {
    typealias CooldownTimerScheduler = (TimeInterval, @escaping @MainActor () -> Void) -> () -> Void

    private let manager: PowerAssertionManaging
    private let now: () -> Date
    private let scheduleCooldownTimer: CooldownTimerScheduler

    private var inputs = KeepAwakeInputs.idleDefault
    private var heldAssertion: HeldPowerAssertion?
    private var cancelCooldownTimer: (() -> Void)?

    private(set) var status: KeepAwakeStatus = .inactive
    var onStatusChange: ((KeepAwakeStatus) -> Void)?

    init(
        manager: PowerAssertionManaging = SystemPowerAssertionManager(),
        now: @escaping () -> Date = Date.init,
        scheduleCooldownTimer: CooldownTimerScheduler? = nil
    ) {
        self.manager = manager
        self.now = now
        self.scheduleCooldownTimer = scheduleCooldownTimer ?? Self.defaultTimerScheduler
    }

    deinit {
        cancelCooldownTimer?()
        if let held = heldAssertion {
            manager.releaseAssertion(held.id)
        }
    }

    func update(_ nextInputs: KeepAwakeInputs) {
        inputs = nextInputs
        reconcile()
    }

    func reconcile() {
        cancelScheduledCooldown()
        let desiredKind: KeepAwakeAssertionKind = inputs.preventDisplaySleep ? .displaySleep : .systemSleep

        switch inputs.mode {
        case .off:
            releaseHeldAssertion()
            publishStatus(.inactive)
        case .manual:
            if ensureAssertion(kind: desiredKind, reason: "ZMeter Keep Awake (Manual)") {
                publishStatus(.activeManual(desiredKind))
            } else {
                publishStatus(.assertionFailed(desiredKind))
            }
        case .automatic:
            reconcileAutomatic(desiredKind: desiredKind)
        }
    }

    func releaseAll() {
        cancelScheduledCooldown()
        releaseHeldAssertion()
        publishStatus(.inactive)
    }

    static func nextCooldownTickDelay(for remaining: TimeInterval) -> TimeInterval {
        guard remaining > 0 else { return 0 }
        let currentMinutes = max(1, Int(ceil(remaining / 60)))
        let nextBoundary = TimeInterval((currentMinutes - 1) * 60)
        return max(0, remaining - nextBoundary)
    }

    private func reconcileAutomatic(desiredKind: KeepAwakeAssertionKind) {
        if inputs.hasLiveAgents {
            if ensureAssertion(kind: desiredKind, reason: "ZMeter Keep Awake (Active Agent)") {
                publishStatus(.activeAutomatic(desiredKind))
            } else {
                publishStatus(.assertionFailed(desiredKind))
            }
            return
        }

        guard let lastActiveSeen = inputs.lastActiveSeen else {
            releaseHeldAssertion()
            publishStatus(.inactive)
            return
        }

        let cooldownSeconds = TimeInterval(
            QuotaDisplaySettings.sanitizeKeepAwakeCooldown(inputs.cooldownMinutes) * 60
        )
        let elapsed = max(0, now().timeIntervalSince(lastActiveSeen))
        let remaining = cooldownSeconds - elapsed
        guard remaining > 0 else {
            releaseHeldAssertion()
            publishStatus(.inactive)
            return
        }

        if ensureAssertion(kind: desiredKind, reason: "ZMeter Keep Awake (Cooldown)") {
            publishStatus(.cooldownAutomatic(desiredKind, remainingSeconds: remaining))
            let nextDelay = Self.nextCooldownTickDelay(for: remaining)
            cancelCooldownTimer = scheduleCooldownTimer(nextDelay) { [weak self] in
                self?.reconcile()
            }
        } else {
            publishStatus(.assertionFailed(desiredKind))
        }
    }

    private func ensureAssertion(kind: KeepAwakeAssertionKind, reason: String) -> Bool {
        if let held = heldAssertion {
            if held.kind == kind {
                return true
            }
            manager.releaseAssertion(held.id)
            heldAssertion = nil
        }
        guard let assertionID = manager.createAssertion(kind: kind, reason: reason) else {
            return false
        }
        heldAssertion = HeldPowerAssertion(id: assertionID, kind: kind)
        return true
    }

    private func releaseHeldAssertion() {
        guard let held = heldAssertion else { return }
        manager.releaseAssertion(held.id)
        heldAssertion = nil
    }

    private func cancelScheduledCooldown() {
        cancelCooldownTimer?()
        cancelCooldownTimer = nil
    }

    private func publishStatus(_ next: KeepAwakeStatus) {
        guard next != status else { return }
        status = next
        onStatusChange?(next)
    }

    private static func defaultTimerScheduler(
        delay: TimeInterval,
        handler: @escaping @MainActor () -> Void
    ) -> () -> Void {
        let timer = Timer.scheduledTimer(withTimeInterval: max(0.05, delay), repeats: false) { _ in
            Task { @MainActor in
                handler()
            }
        }
        timer.tolerance = min(5, max(0.1, delay * 0.05))
        return {
            timer.invalidate()
        }
    }
}
