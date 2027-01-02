import Combine
import Foundation
import SwiftUI

struct AgentIconSubscriptionState: Equatable {
    var revision: UInt64 = 0
    var invalidationGeneration: UInt64 = 0
}

@MainActor
final class AgentIconNotificationCenter {
    @MainActor
    private final class ChannelEntry {
        let subject = PassthroughSubject<Void, Never>()
        var subscriberCount = 0
    }

    private var channels: [String: ChannelEntry] = [:]
    private let invalidationSubject = PassthroughSubject<UInt64, Never>()

    nonisolated init() {}

    var activeChannelCount: Int {
        channels.count
    }

    var invalidationPublisher: AnyPublisher<UInt64, Never> {
        invalidationSubject.eraseToAnyPublisher()
    }

    func publisher(forKey key: String) -> AnyPublisher<Void, Never> {
        Deferred { [weak self] () -> AnyPublisher<Void, Never> in
            guard let self else {
                return Empty<Void, Never>().eraseToAnyPublisher()
            }
            let entry = MainActor.assumeIsolated {
                self.retainChannel(forKey: key)
            }
            return entry.subject
                .handleEvents(receiveCancel: { [weak self] in
                    if Thread.isMainThread {
                        MainActor.assumeIsolated {
                            self?.releaseChannel(entry, forKey: key)
                        }
                    } else {
                        Task { @MainActor [weak self] in
                            self?.releaseChannel(entry, forKey: key)
                        }
                    }
                })
                .eraseToAnyPublisher()
        }
        .eraseToAnyPublisher()
    }

    func publisher(for clientID: String) -> AnyPublisher<Void, Never> {
        let resolvedID = AgentIcon.assetID(for: clientID)
        if resolvedID == clientID {
            return publisher(forKey: resolvedID)
        }
        return Publishers.Merge(
            publisher(forKey: resolvedID),
            publisher(forKey: clientID)
        )
        .eraseToAnyPublisher()
    }

    func sendIconLoaded(forKey key: String) {
        channels[key]?.subject.send(())
    }

    func sendIconsLoaded(forKeys keys: [String]) {
        var notified: Set<String> = []
        for key in keys where notified.insert(key).inserted {
            channels[key]?.subject.send(())
        }
    }

    func sendInvalidated(generation: UInt64) {
        invalidationSubject.send(generation)
    }

    func resetForTesting() {
        channels.removeAll()
    }

    private func retainChannel(forKey key: String) -> ChannelEntry {
        let entry = channels[key] ?? ChannelEntry()
        entry.subscriberCount += 1
        channels[key] = entry
        return entry
    }

    private func releaseChannel(_ entry: ChannelEntry, forKey key: String) {
        entry.subscriberCount -= 1
        if entry.subscriberCount <= 0, channels[key] === entry {
            channels.removeValue(forKey: key)
        }
    }
}

extension AgentIconStore {
    var activeChannelCount: Int {
        notifications.activeChannelCount
    }

    var invalidationPublisher: AnyPublisher<UInt64, Never> {
        notifications.invalidationPublisher
    }

    func publisher(forKey key: String) -> AnyPublisher<Void, Never> {
        notifications.publisher(forKey: key)
    }

    func publisher(for clientID: String) -> AnyPublisher<Void, Never> {
        notifications.publisher(for: clientID)
    }

    func notifyIconLoaded(forKey key: String) {
        bumpRevision()
        notifications.sendIconLoaded(forKey: key)
    }

    func notifyIconsLoaded(forKeys keys: [String]) {
        guard !keys.isEmpty else { return }
        bumpRevision()
        notifications.sendIconsLoaded(forKeys: keys)
    }

    func notifyInvalidated() {
        bumpInvalidationGeneration()
        notifications.sendInvalidated(generation: invalidationGeneration)
    }

    func resetForTesting() {
        resetCountersForTesting()
        notifications.resetForTesting()
    }
}

private struct AgentIconSubscriptionModifier: ViewModifier {
    let clientID: String
    @Binding var state: AgentIconSubscriptionState

    func body(content: Content) -> some View {
        let loadTaskID = "\(clientID)#\(state.invalidationGeneration)"
        content
            .onReceive(AgentIconStore.shared.publisher(for: clientID)) { _ in
                state.revision &+= 1
            }
            .onReceive(AgentIconStore.shared.invalidationPublisher) { _ in
                state.invalidationGeneration &+= 1
            }
            .task(id: loadTaskID) {
                AgentIcon.requestLoad(for: clientID)
            }
    }
}

extension View {
    func agentIconNotifications(
        for clientID: String,
        state: Binding<AgentIconSubscriptionState>
    ) -> some View {
        modifier(AgentIconSubscriptionModifier(clientID: clientID, state: state))
    }
}
