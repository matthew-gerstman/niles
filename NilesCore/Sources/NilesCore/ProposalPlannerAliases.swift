import Foundation

/// Planning for the staged alias writes (spec art_nM0AhJg8, W5): setting,
/// re-pointing, and removing user-defined device aliases. Pure over the
/// graph, whose Niles-local alias layer carries the table — the same one
/// snapshot rule every planner reads.
extension ProposalPlanner {

    static func setAlias(
        accessoryId: String, serviceId: String?, alias: String, graph: HomeGraph
    ) throws -> Plan {
        let (_, accessory) = try Self.accessory(id: accessoryId, in: graph)
        // A service id must resolve on the target accessory — the same rule
        // scene actions follow, so the proposal never names a target the
        // execution cannot keep.
        if let serviceId {
            guard accessory.services.contains(where: { $0.id == serviceId }) else {
                throw PlannerError.unknownServiceOnAccessory(accessory: accessory.name, service: serviceId)
            }
        }
        let aliasName = try Self.requiredName(alias, kind: "alias")
        // Setting the same text on the same target is a no-op, not a card.
        let existing = graph.aliases.first {
            $0.accessoryId == accessoryId && $0.serviceId == serviceId
        }
        if let existing, existing.alias == aliasName {
            throw PlannerError.noChange("“\(aliasName)” already aliases \(accessory.name).")
        }

        var card: [ProposalCardLine] = [
            ProposalCardLine(.add, "Alias “\(aliasName)” → \(accessory.name)\(serviceId.map { " (service \($0))" } ?? "")"),
        ]
        if let existing {
            card.append(ProposalCardLine(.note, "Replaces the current alias “\(existing.alias)” on the same target — undo restores it."))
        } else {
            card.append(ProposalCardLine(.note, "Aliases are Niles-side names for agents — they change nothing in the Home app."))
        }
        return Plan(
            tool: "set_alias",
            title: "Alias \(accessory.name) as “\(aliasName)”",
            summary: "Alias \(accessory.name)\(serviceId.map { " (service \($0))" } ?? "") as “\(aliasName)”",
            isDestructive: false,
            operations: [.setAlias(accessoryId: accessoryId, serviceId: serviceId, alias: aliasName)],
            entries: [
                ProposalDiffEntry(
                    object: ProposalObjectRef(kind: .accessory, id: accessoryId, name: accessory.name),
                    op: existing == nil ? .create : .update,
                    before: existing?.alias,
                    after: aliasName
                ),
            ],
            card: card
        )
    }

    static func updateAlias(aliasId: String, alias: String, graph: HomeGraph) throws -> Plan {
        guard let entry = graph.aliases.first(where: { $0.id == aliasId }) else {
            throw PlannerError.unknownAlias(aliasId)
        }
        let aliasName = try Self.requiredName(alias, kind: "alias")
        if entry.alias == aliasName {
            throw PlannerError.noChange("Alias \(aliasId) is already “\(aliasName)”.")
        }
        return Plan(
            tool: "update_alias",
            title: "Rename alias “\(entry.alias)” to “\(aliasName)”",
            summary: "Rename alias “\(entry.alias)” to “\(aliasName)”",
            isDestructive: false,
            operations: [.setAlias(
                accessoryId: entry.accessoryId, serviceId: entry.serviceId, alias: aliasName
            )],
            entries: [
                ProposalDiffEntry(
                    object: ProposalObjectRef(kind: .accessory, id: entry.accessoryId, name: entry.alias),
                    op: .rename,
                    before: entry.alias,
                    after: aliasName
                ),
            ],
            card: [
                ProposalCardLine(.remove, "Alias “\(entry.alias)”"),
                ProposalCardLine(.add, "Alias “\(aliasName)”"),
                ProposalCardLine(.note, "The alias keeps its id — undo restores the prior text."),
            ]
        )
    }

    static func removeAlias(aliasId: String, graph: HomeGraph) throws -> Plan {
        guard let entry = graph.aliases.first(where: { $0.id == aliasId }) else {
            throw PlannerError.unknownAlias(aliasId)
        }
        let targetName = graph.homes.flatMap(\.rooms).flatMap(\.accessories)
            .first { $0.id == entry.accessoryId }?.name ?? entry.accessoryId
        return Plan(
            tool: "remove_alias",
            title: "Remove alias “\(entry.alias)”",
            summary: "Remove alias “\(entry.alias)” from \(targetName)",
            isDestructive: false,
            operations: [.removeAlias(aliasId: aliasId)],
            entries: [
                ProposalDiffEntry(
                    object: ProposalObjectRef(kind: .accessory, id: entry.accessoryId, name: targetName),
                    op: .delete,
                    before: entry.alias,
                    after: nil
                ),
            ],
            card: [
                ProposalCardLine(.remove, "Alias “\(entry.alias)” → \(targetName)"),
                ProposalCardLine(.note, "Agents will no longer resolve this name; undo re-sets it."),
            ]
        )
    }
}
