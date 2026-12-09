extension DesignEdit {
    /// Puts two pins on the same net, creating or merging nets as needed.
    /// When two nets merge, the one with a user-given name wins, and tracks
    /// and vias follow it.
    public static func connect(_ a: PinReference, _ b: PinReference) -> DesignEdit {
        DesignEdit(name: "Connect Pins") { design in
            for pin in [a, b] {
                guard let part = design.part(pin.part) else { throw DesignEditError.partNotFound(pin.part) }
                guard design.footprint(of: part)?.pads.contains(where: { $0.number == pin.pad }) == true else {
                    throw DesignEditError.invalidValue("\(part.reference) has no pad \(pin.pad).")
                }
            }
            let netsByPin = design.netsByPin
            switch (netsByPin[a], netsByPin[b]) {
            case (nil, nil):
                design.nets.append(Net(name: design.nextNetName(), pins: [a, b]))
            case (let net?, nil):
                design.nets[index(of: net, in: design)].pins.append(b)
            case (nil, let net?):
                design.nets[index(of: net, in: design)].pins.append(a)
            case (let first?, let second?) where first != second:
                merge(second, into: first, in: &design)
            default:
                break
            }
        }
    }

    /// Takes a pin off its net. Nets left with no pins and no copper are removed.
    public static func disconnect(_ pin: PinReference) -> DesignEdit {
        DesignEdit(name: "Disconnect Pin") { design in
            guard let netID = design.netsByPin[pin] else { return }
            let index = index(of: netID, in: design)
            design.nets[index].pins.removeAll { $0 == pin }
            removeIfEmpty(netID, in: &design)
        }
    }

    public static func renameNet(_ id: ID<Net>, to name: String) -> DesignEdit {
        DesignEdit(name: "Rename Net") { design in
            let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { throw DesignEditError.invalidValue("A net name can't be empty.") }
            guard !design.nets.contains(where: { $0.id != id && $0.name == name }) else {
                throw DesignEditError.invalidValue("Another net is already called \(name).")
            }
            guard let index = design.nets.firstIndex(where: { $0.id == id }) else {
                throw DesignEditError.invalidValue("That net no longer exists.")
            }
            design.nets[index].name = name
        }
    }

    public static func setNetClass(_ id: ID<Net>, _ netClass: NetClass) -> DesignEdit {
        DesignEdit(name: "Change Net Class") { design in
            guard let index = design.nets.firstIndex(where: { $0.id == id }) else {
                throw DesignEditError.invalidValue("That net no longer exists.")
            }
            design.nets[index].netClass = netClass
        }
    }

    /// Adds routed copper as one undoable step.
    public static func addCopper(tracks: [Track], vias: [Via] = [], name: String = "Route") -> DesignEdit {
        DesignEdit(name: name) { design in
            for track in tracks {
                guard track.width >= .nm(1), track.start != track.end else {
                    throw DesignEditError.invalidValue("A track needs a width and two different ends.")
                }
                guard track.layer.index < design.board.stackup.copperLayerCount else {
                    throw DesignEditError.invalidValue("The board has no copper layer \(track.layer.index + 1).")
                }
            }
            for via in vias {
                guard via.drill > .zero, via.diameter > via.drill else {
                    throw DesignEditError.invalidValue("A via must be wider than its drill.")
                }
            }
            design.tracks += tracks
            design.vias += vias
        }
    }

    public static func removeCopper(tracks: Set<ID<Track>>, vias: Set<ID<Via>> = []) -> DesignEdit {
        DesignEdit(name: "Delete Copper") { design in
            let locked = design.tracks.contains { tracks.contains($0.id) && $0.locked }
                || design.vias.contains { vias.contains($0.id) && $0.locked }
            guard !locked else { throw DesignEditError.invalidValue("Locked copper can't be deleted. Unlock it first.") }
            design.tracks.removeAll { tracks.contains($0.id) }
            design.vias.removeAll { vias.contains($0.id) }
        }
    }

    private static func index(of net: ID<Net>, in design: Design) -> Int {
        design.nets.firstIndex { $0.id == net }!
    }

    private static func isDefaultName(_ name: String) -> Bool {
        name.first == "N" && Int(name.dropFirst()) != nil
    }

    private static func merge(_ absorbed: ID<Net>, into kept: ID<Net>, in design: inout Design) {
        let keptIndex = index(of: kept, in: design)
        let absorbedNet = design.nets[index(of: absorbed, in: design)]
        if isDefaultName(design.nets[keptIndex].name) && !isDefaultName(absorbedNet.name) {
            design.nets[keptIndex].name = absorbedNet.name
        }
        design.nets[keptIndex].pins += absorbedNet.pins.filter { !design.nets[keptIndex].pins.contains($0) }
        // What either net was known to carry holds for the joined net.
        if design.nets[keptIndex].netClass == .signal { design.nets[keptIndex].netClass = absorbedNet.netClass }
        if let current = absorbedNet.current { design.nets[keptIndex].current = max(design.nets[keptIndex].current ?? 0, current) }
        if let voltage = absorbedNet.voltage { design.nets[keptIndex].voltage = max(design.nets[keptIndex].voltage ?? 0, voltage) }
        design.nets.removeAll { $0.id == absorbed }
        for i in design.tracks.indices where design.tracks[i].net == absorbed { design.tracks[i].net = kept }
        for i in design.vias.indices where design.vias[i].net == absorbed { design.vias[i].net = kept }
        for i in design.zones.indices where design.zones[i].net == absorbed { design.zones[i].net = kept }
    }

    private static func removeIfEmpty(_ net: ID<Net>, in design: inout Design) {
        let index = index(of: net, in: design)
        let hasCopper = design.tracks.contains { $0.net == net } || design.vias.contains { $0.net == net } || design.zones.contains { $0.net == net }
        if design.nets[index].pins.isEmpty && !hasCopper {
            design.nets.remove(at: index)
        }
    }
}

extension DesignEdit {
    /// Changes several tracks at once, e.g. their width or layer.
    public static func updateTracks(_ ids: Set<ID<Track>>, name: String = "Edit Tracks", _ change: @escaping @Sendable (inout Track) -> Void) -> DesignEdit {
        DesignEdit(name: name) { design in
            for index in design.tracks.indices where ids.contains(design.tracks[index].id) {
                change(&design.tracks[index])
                guard design.tracks[index].width > .zero else {
                    throw DesignEditError.invalidValue("A track's width must be greater than 0.")
                }
                guard design.tracks[index].layer.index < design.board.stackup.copperLayerCount else {
                    throw DesignEditError.invalidValue("The board has no copper layer \(design.tracks[index].layer.index + 1).")
                }
            }
        }
    }

    public static func updateVias(_ ids: Set<ID<Via>>, name: String = "Edit Vias", _ change: @escaping @Sendable (inout Via) -> Void) -> DesignEdit {
        DesignEdit(name: name) { design in
            for index in design.vias.indices where ids.contains(design.vias[index].id) {
                change(&design.vias[index])
                guard design.vias[index].drill > .zero, design.vias[index].diameter > design.vias[index].drill else {
                    throw DesignEditError.invalidValue("A via must be wider than its drill.")
                }
            }
        }
    }
}
