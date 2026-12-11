import Foundation

/// Pure graph-diff -> home events: given the previous snapshot and the
/// current one, what did the house do in between? This is the capture logic
/// the 1-second poll runs (`LiveNilesStore.refresh`): Niles reads a fresh
/// graph every poll already, so the diff costs one walk of two value types.
///
/// Three observations come out, mirroring the delegate events HomeKit can
/// also deliver (`HomeManagerEventObserver`):
/// - characteristic value changes,
/// - reachability flips,
/// - scene executions (HomeKit stamps `lastExecutionDate` when a scene runs
///   — the one scene-execution signal it exposes, and one the delegates do
///   not cover).
///
/// Pure over two graphs and a timestamp; no side effects, fully unit-tested.
public enum HomeEventDiff {
    public static func events(
        between previous: HomeGraph?, and current: HomeGraph, at: Date
    ) -> [HomeEvent] {
        var events: [HomeEvent] = []
        for home in current.homes {
            let previousHome = previous?.homes.first { $0.id == home.id }
            diffAccessories(previousHome, home: home, at: at, into: &events)
            diffScenes(previousHome, home: home, at: at, into: &events)
        }
        return events
    }

    private static func diffAccessories(
        _ previousHome: HomeGraph.Home?, home: HomeGraph.Home, at: Date, into events: inout [HomeEvent]
    ) {
        for room in home.rooms {
            for accessory in room.accessories {
                let previousAccessory = previousHome?.rooms.flatMap(\.accessories).first { $0.id == accessory.id }
                // Reachability: a flip in either direction is an event.
                if let previousAccessory, previousAccessory.reachable != accessory.reachable {
                    events.append(HomeEvent(
                        at: at,
                        kind: .reachability,
                        homeId: home.id,
                        accessoryId: accessory.id,
                        accessoryName: accessory.name,
                        detail: accessory.reachable ? "reachable" : "unreachable"
                    ))
                }
                // Characteristic values: same id, different rendered value.
                let previousValues = Dictionary(
                    previousAccessory?.services.flatMap(\.characteristics).map { ($0.id, $0) } ?? [],
                    uniquingKeysWith: { first, _ in first }
                )
                for service in accessory.services {
                    for characteristic in service.characteristics {
                        guard let previousCharacteristic = previousValues[characteristic.id] else { continue }
                        guard previousCharacteristic.valueDescription != characteristic.valueDescription else { continue }
                        events.append(HomeEvent(
                            at: at,
                            kind: .characteristicChange,
                            homeId: home.id,
                            accessoryId: accessory.id,
                            accessoryName: accessory.name,
                            serviceName: service.name,
                            characteristic: characteristic.name ?? characteristic.type,
                            valueDescription: characteristic.valueDescription
                        ))
                    }
                }
            }
        }
    }

    private static func diffScenes(
        _ previousHome: HomeGraph.Home?, home: HomeGraph.Home, at: Date, into events: inout [HomeEvent]
    ) {
        for scene in home.scenes {
            guard let executed = scene.lastExecutionDate else { continue }
            let previousScene = previousHome?.scenes.first { $0.id == scene.id }
            if previousScene?.lastExecutionDate != executed {
                events.append(HomeEvent(
                    at: executed,
                    kind: .sceneExecution,
                    homeId: home.id,
                    detail: scene.name
                ))
            }
        }
    }
}
