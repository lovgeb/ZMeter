import CryptoKit
import Foundation

enum ProfileQuotaBackend: Equatable, Hashable, Sendable {
    case tokscale
    case omp
}

final class ProfileBackendCache: @unchecked Sendable {
    static let defaultTTL: TimeInterval = 30 * 60

    private struct Entry {
        let credentialFingerprint: String
        let backend: ProfileQuotaBackend
        let updatedAt: Date
    }

    private let lock = NSLock()
    private let ttl: TimeInterval
    private var entries: [String: Entry] = [:]

    init(ttl: TimeInterval = ProfileBackendCache.defaultTTL) {
        self.ttl = ttl
    }

    static func credentialFingerprint(for profile: AccountProfile) -> String {
        let descriptor = switch profile.credentialSource {
        case .defaultEnvironment:
            "default"
        case let .configDirectoryPath(rawPath):
            "dir:\(rawPath.trimmingCharacters(in: .whitespacesAndNewlines))"
        case let .keychainSlot(rawSlot):
            "slot:\(rawSlot.trimmingCharacters(in: .whitespacesAndNewlines))"
        }
        let payload = "\(profile.providerKey)|\(descriptor)"
        return SHA256.hash(data: Data(payload.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
    }

    func backend(for profile: AccountProfile, now: Date) -> ProfileQuotaBackend? {
        let fingerprint = Self.credentialFingerprint(for: profile)
        lock.lock()
        defer { lock.unlock() }

        guard let entry = entries[profile.id] else { return nil }
        guard entry.credentialFingerprint == fingerprint else {
            entries.removeValue(forKey: profile.id)
            return nil
        }
        let elapsed = now.timeIntervalSince(entry.updatedAt)
        guard elapsed >= 0, elapsed < ttl else {
            entries.removeValue(forKey: profile.id)
            return nil
        }
        return entry.backend
    }

    func store(_ backend: ProfileQuotaBackend, for profile: AccountProfile, now: Date) {
        let fingerprint = Self.credentialFingerprint(for: profile)
        lock.lock()
        defer { lock.unlock() }

        if let existing = entries[profile.id],
           existing.credentialFingerprint == fingerprint,
           existing.backend == backend
        {
            let elapsed = now.timeIntervalSince(existing.updatedAt)
            if elapsed >= 0, elapsed < ttl {
                return
            }
        }
        entries[profile.id] = Entry(
            credentialFingerprint: fingerprint,
            backend: backend,
            updatedAt: now
        )
    }

    func invalidate(profileID: String) {
        lock.lock()
        entries.removeValue(forKey: profileID)
        lock.unlock()
    }

    func clear() {
        lock.lock()
        entries.removeAll()
        lock.unlock()
    }
}

extension TokscaleService {
    private struct ProfilePollWorkGroup {
        let extraEnv: [String: String]
        var members: [(slotIndex: Int, profile: AccountProfile)]
    }

    private final class ProfilePollBatchState: @unchecked Sendable {
        private let lock = NSLock()
        private let groupCount: Int
        private var nextIndex = 0
        private var remainingWorkers: Int
        private var slots: [(tokscale: [ProviderQuota], omp: [ProviderQuota])]

        init(profileCount: Int, groupCount: Int, workerCount: Int) {
            self.groupCount = groupCount
            remainingWorkers = workerCount
            slots = Array(repeating: (tokscale: [], omp: []), count: profileCount)
        }

        func nextGroupIndex() -> Int? {
            lock.lock()
            defer { lock.unlock() }
            guard nextIndex < groupCount else { return nil }
            let index = nextIndex
            nextIndex += 1
            return index
        }

        func store(
            tokscale: [ProviderQuota],
            omp: [ProviderQuota],
            at slotIndex: Int
        ) {
            lock.lock()
            slots[slotIndex] = (tokscale: tokscale, omp: omp)
            lock.unlock()
        }

        func completeWorker() -> (tokscale: [ProviderQuota], omp: [ProviderQuota])? {
            lock.lock()
            defer { lock.unlock() }
            remainingWorkers -= 1
            guard remainingWorkers == 0 else { return nil }
            var tokQuotas: [ProviderQuota] = []
            var ompQuotas: [ProviderQuota] = []
            for slot in slots {
                tokQuotas.append(contentsOf: slot.tokscale)
                ompQuotas.append(contentsOf: slot.omp)
            }
            return (tokQuotas, ompQuotas)
        }
    }

    private final class ExtensionPollBatchState: @unchecked Sendable {
        private let lock = NSLock()
        private let extensionCount: Int
        private var nextIndex = 0
        private var remainingWorkers: Int
        private var slots: [(id: String, result: Result<[ProviderQuota], Error>)?]

        init(extensionCount: Int, workerCount: Int) {
            self.extensionCount = extensionCount
            remainingWorkers = workerCount
            slots = Array(repeating: nil, count: extensionCount)
        }

        func nextExtensionIndex() -> Int? {
            lock.lock()
            defer { lock.unlock() }
            guard nextIndex < extensionCount else { return nil }
            let index = nextIndex
            nextIndex += 1
            return index
        }

        func store(
            _ value: (id: String, result: Result<[ProviderQuota], Error>),
            at index: Int
        ) {
            lock.lock()
            slots[index] = value
            lock.unlock()
        }

        func completeWorker() -> [(id: String, result: Result<[ProviderQuota], Error>)]? {
            lock.lock()
            defer { lock.unlock() }
            remainingWorkers -= 1
            guard remainingWorkers == 0 else { return nil }
            return slots.compactMap { $0 }
        }
    }

    func enqueueEnabledExtensions(
        into group: DispatchGroup,
        on queue: DispatchQueue,
        completion: @escaping ([(id: String, result: Result<[ProviderQuota], Error>)]) -> Void
    ) {
        let enabledExtensions = extensionHost.discoverExtensions().filter { $0.isValid && $0.isEnabled }
        guard !enabledExtensions.isEmpty else {
            completion([])
            return
        }

        let workerCount = min(Self.maxProfileQuotaConcurrency, enabledExtensions.count)
        let batchState = ExtensionPollBatchState(
            extensionCount: enabledExtensions.count,
            workerCount: workerCount
        )

        for _ in 0 ..< workerCount {
            group.enter()
            queue.async { [self] in
                defer { group.leave() }
                while let index = batchState.nextExtensionIndex() {
                    let ext = enabledExtensions[index]
                    let outcome = executeExtension(ext)
                    batchState.store((id: ext.id, result: outcome), at: index)
                }
                if let results = batchState.completeWorker() {
                    completion(results)
                }
            }
        }
    }

    func enqueueActiveProfiles(
        _ profiles: [AccountProfile],
        into group: DispatchGroup,
        on queue: DispatchQueue,
        completion: @escaping ([ProviderQuota], [ProviderQuota]) -> Void
    ) {
        let activeProfiles = profiles.filter { !$0.isPaused && !$0.credentialSource.isDefaultEnvironment }
        let workGroups = buildDeduplicatedProfileWorkGroups(from: activeProfiles)
        guard !workGroups.isEmpty else {
            completion([], [])
            return
        }

        let workerCount = min(Self.maxProfileQuotaConcurrency, workGroups.count)
        let batchState = ProfilePollBatchState(
            profileCount: activeProfiles.count,
            groupCount: workGroups.count,
            workerCount: workerCount
        )

        for _ in 0 ..< workerCount {
            group.enter()
            queue.async { [self] in
                defer { group.leave() }
                while let groupIndex = batchState.nextGroupIndex() {
                    let workGroup = workGroups[groupIndex]
                    executeProfileWorkGroup(workGroup, into: batchState)
                }
                if let completed = batchState.completeWorker() {
                    completion(completed.tokscale, completed.omp)
                }
            }
        }
    }

    private struct ProfileWorkGroupKey: Hashable {
        let providerKey: String
        let extraEnv: [String: String]
    }

    private func buildDeduplicatedProfileWorkGroups(
        from activeProfiles: [AccountProfile]
    ) -> [ProfilePollWorkGroup] {
        var groups: [ProfilePollWorkGroup] = []
        var groupIndexByKey: [ProfileWorkGroupKey: Int] = [:]

        for (slotIndex, profile) in activeProfiles.enumerated() {
            guard let profileEnv = extraEnvironment(
                for: profile,
                interactionMode: .backgroundNonInteractive
            ) else { continue }
            let key = ProfileWorkGroupKey(providerKey: profile.providerKey, extraEnv: profileEnv)
            if let existingIndex = groupIndexByKey[key] {
                groups[existingIndex].members.append((slotIndex: slotIndex, profile: profile))
            } else {
                groupIndexByKey[key] = groups.count
                groups.append(ProfilePollWorkGroup(
                    extraEnv: profileEnv,
                    members: [(slotIndex: slotIndex, profile: profile)]
                ))
            }
        }
        return groups
    }

    private func executeProfileWorkGroup(
        _ workGroup: ProfilePollWorkGroup,
        into batchState: ProfilePollBatchState
    ) {
        guard let firstMember = workGroup.members.first else { return }
        let currentTime = now()
        let primary = workGroup.members.first {
            profileBackendCache.backend(for: $0.profile, now: currentTime) != nil
        }?.profile ?? firstMember.profile

        let (tok, omp) = pollSingleProfile(primary, extraEnv: workGroup.extraEnv)
        let winningBackend: ProfileQuotaBackend? = if tok.contains(where: \.hasWindowQuota) {
            .tokscale
        } else if omp.contains(where: \.hasWindowQuota) {
            .omp
        } else {
            nil
        }

        for member in workGroup.members {
            if member.profile.id == primary.id {
                batchState.store(tokscale: tok, omp: omp, at: member.slotIndex)
            } else {
                let memberTok = tok
                    .filter { $0.canonicalKey == member.profile.providerKey }
                    .map { $0.withAccount(profile: member.profile) }
                let memberOmp = omp
                    .filter { $0.canonicalKey == member.profile.providerKey }
                    .map { $0.withAccount(profile: member.profile) }
                if let winningBackend {
                    profileBackendCache.store(winningBackend, for: member.profile, now: currentTime)
                }
                batchState.store(tokscale: memberTok, omp: memberOmp, at: member.slotIndex)
            }
        }
    }
}
