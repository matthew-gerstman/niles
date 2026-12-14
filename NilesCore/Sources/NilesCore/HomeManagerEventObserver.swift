import Foundation
import HomeKit

/// Accessory notifications supply characteristic changes and reachability.
/// Scene timestamps are observed separately by the phone's snapshot diff.
/// The Mac relies on these callbacks and does not poll the home.
///
/// Delegate callbacks arrive on HomeKit's queues, so the mutable attachment
/// state sits behind a lock; `@unchecked Sendable` names that promise.
final class HomeManagerEventObserver: NSObject, HMHomeManagerDelegate, HMAccessoryDelegate, @unchecked Sendable {

    private let store: HomeEventStore
    private let lock = NSLock()
    private var attachedAccessories: Set<UUID> = []
    private weak var manager: HMHomeManager?

    private let subscribe: Bool

    init(store: HomeEventStore, subscribe: Bool = false) {
        self.store = store
        self.subscribe = subscribe
    }

    // MARK: - Attachment

    /// Attaches to the manager and every accessory of every home. Called
    /// again whenever homes change — attachment is idempotent per accessory.
    func attach(to manager: HMHomeManager) {
        self.manager = manager
        manager.delegate = self
        for home in manager.homes {
            for accessory in home.accessories {
                accessory.delegate = self
                guard subscribe, lock.withLock({ attachedAccessories.insert(accessory.uniqueIdentifier).inserted }) else { continue }
                for ref in accessory.services.flatMap(\.characteristics)
                where ref.properties.contains(HMCharacteristicPropertySupportsEventNotification) && !ref.isNotificationEnabled {
                    ref.enableNotification(true) { _ in }
                }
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
