import Foundation

extension ProposalPlanner {
    // MARK: - Services (W2)

    /// Rename one service of an accessory (`HMService.updateName`) — the
    /// W2 tool. The target is addressed by the selector convention
    /// (`service` id/name/type or 1-based `serviceIndex`); with a selector
    /// the rule resolves to exactly that service or refuses listing every
    /// candidate — a rename aimed at "whatever matched first" is the
    /// collapsed-gang failure W2 exists to prevent. The plan pins the
    /// resolved service's id into the operation, so execution re-resolves
    /// by id and the revert swaps the names back on the same target.
    ///
    /// No duplicate-name rejection, deliberately: gangs on one accessory
    /// legitimately share a name (the Syracuse dimmer's twelve identical
    /// services), so a service-name collision is not an error the way a
    /// room or scene collision is. HomeKit refusing the write surfaces at
    /// execution with its own message.
    static func renameService(
        accessoryId: String, service: String?, serviceIndex: Int?, name: String, graph: HomeGraph
    ) throws -> Plan {
        let (home, accessory) = try self.accessory(id: accessoryId, in: graph)
        let candidates = ServiceSelectorRule.candidates(from: accessory)

        let resolved: ServiceCandidate
        if let serviceIndex {
            let matches = candidates.filter { $0.serviceIndex == serviceIndex }
            switch matches.count {
            case 1:
                resolved = matches[0]
            case 0:
                throw PlannerError.unknownServiceOnAccessory(
                    accessory: accessory.name,
                    service: "service_index \(serviceIndex)"
                )
            default:
                throw PlannerError.invalidInput(
                    "service_index \(serviceIndex) matches \(matches.count) services on “\(accessory.name)” — "
                        + "the accessory's own labeling is ambiguous. Candidates: "
                        + matches.map(\.label).joined(separator: ", ") + "."
                )
            }
        } else if let service {
            let matching = candidates.filter { $0.matches(service) }
            switch matching.count {
            case 1:
                resolved = matching[0]
            case 0:
                throw PlannerError.unknownServiceOnAccessory(
                    accessory: accessory.name, service: service
                )
            default:
                throw PlannerError.invalidInput(
                    "Service “\(service)” matches \(matching.count) services on “\(accessory.name)” — "
                        + "pass service_index instead. Candidates: "
                        + matching.map(\.label).joined(separator: ", ") + "."
                )
            }
        } else {
            // Unreachable through the tool parse (it refuses a selectorless
            // rename); guarded here so the planner stays total.
            throw PlannerError.invalidInput(
                "rename_service takes exactly one service selector — “service” or “serviceIndex”."
            )
        }

        let trimmed = try requiredHomeKitName(name, kind: "service", subject: "Service \(resolved.label)")
        if resolved.name.map({ $0.caseInsensitiveCompare(trimmed) == .orderedSame }) == true {
            throw PlannerError.noChange("service \(resolved.label) is already named “\(trimmed)”.")
        }

        let oldName = resolved.name ?? resolved.serviceType
        return Plan(
            tool: "rename_service",
            title: "Rename service \(resolved.label)",
            summary: "Rename service \(resolved.label) on “\(accessory.name)” to “\(trimmed)”",
            isDestructive: false,
            operations: [.renameService(
                homeId: home.id,
                target: ServiceRefSpec(
                    accessoryId: accessory.id, service: resolved.id, serviceIndex: nil
                ),
                to: trimmed
            )],
            entries: [ProposalDiffEntry(
                object: ProposalObjectRef(kind: .accessory, id: accessory.id, name: accessory.name),
                op: .rename,
                before: oldName,
                after: trimmed
            )],
            card: [
                ProposalCardLine(.plain, "Service \(resolved.label) → “\(trimmed)”"),
                ProposalCardLine(
                    .plain,
                    "On accessory “\(accessory.name)” — the service's name only; the device is unaffected."
                ),
            ]
        )
    }
}
