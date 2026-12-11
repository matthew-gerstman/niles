import Foundation

extension ProposalPlanner {
    // MARK: - Direct writes (device-immediate)

    /// Spec (direct control, device-immediate): one characteristic write
    /// that applies to the device the moment approval lands. Staging checks
    /// the value against the characteristic's declared metadata with the
    /// same shared check resolution runs — a rejection names the
    /// characteristic, its current reading, and why the target can never
    /// fit, and a proposal that stages always executes.
    ///
    /// The W2 selector rule applies: `serviceIndex` resolves to exactly one
    /// index-addressable service or staging refuses with the candidates;
    /// with no selector on an ambiguous accessory, the first carrier is
    /// targeted and the card warns naming every candidate.
    static func writeCharacteristic(
        accessoryId: String, service: String?, serviceIndex: Int?, characteristic: String,
        value: HomeKitValue, graph: HomeGraph
    ) throws -> Plan {
        let (home, accessory) = try self.accessory(id: accessoryId, in: graph)
        var card: [ProposalCardLine] = []
        // Selector enforcement runs before the capability check so a wrong
        // gang is a refusal, never a write that lands on whichever service
        // matched first.
        let candidates = ServiceSelectorRule.candidates(from: accessory)
        if let wanted = serviceIndex {
            let matches = candidates.filter { $0.serviceIndex == wanted }
            switch matches.count {
            case 1:
                guard matches[0].carries(characteristic) else {
                    throw PlannerError.unsupportedCharacteristic(
                        accessory: accessory.name, characteristic: characteristic
                    )
                }
            case 0:
                throw PlannerError.unknownServiceOnAccessory(
                    accessory: accessory.name, service: "service_index \(wanted)"
                )
            default:
                throw PlannerError.invalidInput(
                    "service_index \(wanted) matches \(matches.count) services on “\(accessory.name)” — "
                        + "the accessory's own labeling is ambiguous. Candidates: "
                        + matches.map(\.label).joined(separator: ", ") + "."
                )
            }
        } else if let wanted = service {
            let matching = candidates.filter { $0.matches(wanted) }
            let carrying = matching.filter { $0.carries(characteristic) }
            if carrying.count > 1 {
                throw PlannerError.invalidInput(
                    "Service “\(wanted)” matches \(carrying.count) services on “\(accessory.name)” "
                        + "carrying \(characteristic) — pass serviceIndex instead. Candidates: "
                        + carrying.map(\.label).joined(separator: ", ") + "."
                )
            }
        } else {
            let carrying = candidates.filter { $0.carries(characteristic) }
            if carrying.count > 1 {
                card.append(ProposalCardLine(
                    .note,
                    "⚠ \(characteristic) on “\(accessory.name)” matches \(carrying.count) services — the first is targeted. "
                        + "Pass serviceIndex to pick a gang. Candidates: "
                        + carrying.map(\.label).joined(separator: ", ") + "."
                ))
            }
        }
        switch capability(characteristic: characteristic, service: service, in: accessory) {
        case .supported:
            break
        case .unverifiable:
            card.append(ProposalCardLine(
                .note,
                "⚠ Could not verify \(characteristic) support — “\(accessory.name)”'s "
                    + "capability data is unavailable; approval may still fail at execution."
            ))
        case .unsupported(let error):
            throw error
        }
        let ref = accessory.characteristic(characteristic, service: service)
        let kind = DeviceHomeView.ValueKind(format: ref?.metadata?.format)
        if let why = DeviceWriteResolver.valueViolation(value, kind: kind, metadata: ref?.metadata) {
            let current = ref?.valueDescription.map { "currently reads \($0)" } ?? "has no current reading"
            throw PlannerError.invalidInput(
                "Characteristic \(characteristic) on “\(accessory.name)” \(current) — "
                    + "target \(value.rendered) rejected: \(why)."
            )
        }
        if ref?.valueDescription == value.rendered {
            throw PlannerError.noChange(
                "“\(accessory.name)” \(characteristic) already reads \(value.rendered)."
            )
        }
        let label = ref?.name ?? characteristic
        let current = ref?.valueDescription ?? "unknown"
        card.insert(ProposalCardLine(
            .plain,
            "\(accessory.name): \(label) \(current) → \(value.rendered)"
        ), at: 0)
        card.append(ProposalCardLine(
            .note,
            "⚠ Device-immediate — the value applies to the device the moment this is approved."
        ))
        let spec = SceneActionSpec(
            accessoryId: accessory.id, service: service, serviceIndex: serviceIndex,
            characteristic: characteristic, value: value
        )
        return Plan(
            tool: "write_characteristic",
            title: "Set “\(accessory.name)” \(label) to \(value.rendered)",
            summary: "Set “\(accessory.name)” \(label) to \(value.rendered) now",
            isDestructive: false,
            operations: [.writeCharacteristic(homeId: home.id, action: spec)],
            entries: [ProposalDiffEntry(
                object: ProposalObjectRef(kind: .accessory, id: accessory.id, name: accessory.name),
                op: .update,
                before: ref?.valueDescription,
                after: value.rendered
            )],
            card: card
        )
    }
}
