import HomeKit

extension ProposalPlanner {
    static func displayName(_ type: String?) -> String {
        switch type {
        case HMServiceTypeLightbulb: return "Light"
        case HMServiceTypeFan: return "Fan"
        default: return type ?? "Default"
        }
    }

    static func setDisplayType(accessoryId: String, serviceId: String, displayAs: String, graph: HomeGraph) throws -> Plan {
        let (home, accessory) = try accessory(id: accessoryId, in: graph)
        guard let service = accessory.services.first(where: { $0.id == serviceId }),
              let kind = service.serviceType, [HMServiceTypeSwitch, HMServiceTypeOutlet].contains(kind) else {
            throw PlannerError.invalidInput("Choose a switch or outlet service on this device.")
        }
        let type: String?
        switch displayAs {
        case "light": type = HMServiceTypeLightbulb
        case "fan": type = HMServiceTypeFan
        case "default": type = nil
        default: throw PlannerError.invalidInput("Choose light, fan, or default.")
        }
        guard type != service.associatedServiceType else { throw PlannerError.noChange("Display type is unchanged.") }
        let before = displayName(service.associatedServiceType)
        let after = displayName(type)
        let title = "Display \(accessory.name) as \(after)"
        return Plan(tool: "set_display_as", title: title, summary: title, isDestructive: false,
            operations: [.setDisplayType(homeId: home.id, accessoryId: accessoryId, serviceId: serviceId, type: type)],
            entries: [.init(object: .init(kind: .accessory, id: accessoryId, name: accessory.name),
                            op: .update, before: before, after: after)],
            card: [.init(.plain, "\(service.name) · \(before) → \(after)")])
    }
}
