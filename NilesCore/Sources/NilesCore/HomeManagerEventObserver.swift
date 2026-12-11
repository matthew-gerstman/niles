import Foundation
import HomeKit

/// HomeKit's own push channel for home events: delegate conformances on the
/// home manager and every accessory, feeding the event store. Before W4 the
/// repo observed nothing — the poll diff (`HomeEventDiff`, driven by the
/// 1-second poll) was the only capture. Delegates give the same three
/// observations at HomeKit's own latency; the event store deduplicates the
/// overlap (both paths can report one observation seconds apart).
///
/// Untestable by construction — HomeKit is absent from the macOS SDK and
/// the test fixtures never touch `HMHomeManager` — so this class stays
/// thin: every interesting decision (dedupe, capping, gap honesty) lives in
/// the store and diff this feeds.
///
/// Delegate callbacks arrive on HomeKit's queues, so the mutable attachment
/// state sits behind a lock; `@unchecked Sendable` names that promise.
final class HomeManagerEventObserver: NSObject, HMHomeManagerDelegate, HMAccessoryDelegate, @unchecked Sendable {

    private let store: HomeEventStore
    private let lock = NSLock()
    private var attachedAccessories: Set<UUID> = []
    private weak var manager: HMHomeManager?

    init(store: HomeEventStore) {
        self.store = store
    }

    // MARK: - Attachment

    /// Attaches to the manager and every accessory of every home. Called
    /// again whenever homes change — attachment is idempotent per accessory.
    func attach(to manager: HMHomeManager) {
        self.manager = manager
        manager.delegate = self
        for home in manager.homes {
            for accessory in home.accessories where !lock.withLock({ attachedAccessories.contains(accessory.uniqueIdentifier) }) {
                accessory.delegate = self
                lock.withLock { attachedAccessories.insert(accessory.uniqueIdentifier) }
            }
        }
    }

    // MARK: - HMHomeManagerDelegate

    func homeManagerDidUpdateHomes(_ manager: HMHomeManager) {
        attach(to: manager)
    }

    // MARK: - HMAccessoryDelegate

    func accessory(_ accessory: HMAccessory, service: HMService, didUpdateValueFor characteristic: HMCharacteristic) {
        let event = HomeEvent(
            at: Date(),
            kind: .characteristicChange,
            homeId: homeId(of: accessory),
            accessoryId: accessory.uniqueIdentifier.uuidString,
            accessoryName: accessory.name,
            serviceName: service.name,
            characteristic: characteristic.characteristicType,
            valueDescription: characteristic.value.map { String(describing: $0) }
        )
        Task { await store.record(event) }
    }

    func accessoryDidUpdateReachability(_ accessory: HMAccessory) {
        let event = HomeEvent(
            at: Date(),
            kind: .reachability,
            homeId: homeId(of: accessory),
            accessoryId: accessory.uniqueIdentifier.uuidString,
            accessoryName: accessory.name,
            detail: accessory.isReachable ? "reachable" : "unreachable"
        )
        Task { await store.record(event) }
    }

    /// HomeKit gives delegates no reverse accessory -> home edge; match by
    /// containment.
    private func homeId(of accessory: HMAccessory) -> String? {
        manager?.homes.first { home in
            home.accessories.contains { $0.uniqueIdentifier == accessory.uniqueIdentifier }
        }?.uniqueIdentifier.uuidString
    }
}
