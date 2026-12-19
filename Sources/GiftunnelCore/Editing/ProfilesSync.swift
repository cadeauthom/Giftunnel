import Foundation

/// The three versions of profiles.json (ARCHITECTURE §8.3): the reference (the config in
/// use), the pending changes (Settings and the command line) and the file on disk. Each
/// profile and network gets a status; Save All, Save / Reload of one profile or network
/// are computed here.
///
/// A pending profile is matched to the reference by its in-memory `id` (a rename keeps
/// it); a profile of the file by its name, or, when the reference one is gone from the
/// file, by being equal to it except the name (renamed by hand). Networks by name.
public struct ProfilesSync: Equatable, Sendable {
    public enum Status: String, Equatable, Sendable, CaseIterable {
        case editedHere = "edited"
        case newHere = "new"
        case deletedHere = "deleted"
        case changedOnDisk = "disk"
        case onlyOnDisk = "disk only"
        case deletedOnDisk = "disk deleted"
        case conflict

        /// A change made here (Settings, command line), not saved.
        public var isHere: Bool { [.editedHere, .newHere, .deletedHere].contains(self) }
        /// A change made in the file, not in use.
        public var isOnDisk: Bool { [.changedOnDisk, .onlyOnDisk, .deletedOnDisk].contains(self) }
    }

    /// One profile in any of the three versions.
    public struct ProfileEntry: Equatable, Sendable {
        /// Stable while the entry exists: the id of the reference or pending profile,
        /// else `disk:<name>`.
        public let key: String
        public let reference: Config.Profile?
        public let mine: Config.Profile?
        public let disk: Config.Profile?
        public let status: Status?

        /// The name shown: the pending one, else the file's, else the reference's.
        public var name: String { mine?.name ?? disk?.name ?? reference?.name ?? "" }
    }

    public struct NetworkEntry: Equatable, Sendable {
        public let name: String
        public let reference: Config.Network?
        public let mine: Config.Network?
        public let disk: Config.Network?
        public let status: Status?
    }

    public struct Refusal: Error, Equatable, Sendable {
        public let message: String
    }

    public let reference: Config
    public let mine: Config
    /// The file's content; nil when it is invalid (no disk status then).
    public let disk: Config?
    /// The pending profiles in their order, then those deleted here, then those only in
    /// the file. Entries without status are included for the pending profiles only.
    public let profiles: [ProfileEntry]
    /// Every network of the three versions with a status, or pending, sorted by name.
    public let networks: [NetworkEntry]

    public init(reference: Config, mine: Config, disk: Config?) {
        self.reference = reference
        self.mine = mine
        self.disk = disk
        let compared = disk ?? reference

        // The file's profiles matched to the reference: by name, then renamed by hand.
        var unmatched = compared.profiles
        func take(_ match: (Config.Profile) -> Bool) -> Config.Profile? {
            guard let i = unmatched.firstIndex(where: match) else { return nil }
            return unmatched.remove(at: i)
        }
        var diskOf: [UUID: Config.Profile] = [:]
        for r in reference.profiles {
            if let d = take({ $0.name == r.name }) { diskOf[r.id] = d }
        }
        let referenceNames = Set(reference.profiles.map(\.name))
        for r in reference.profiles where diskOf[r.id] == nil {
            if let d = take({ !referenceNames.contains($0.name) && Self.same($0, renamed: r.name, as: r) }) {
                diskOf[r.id] = d
            }
        }
        let referenceByID = Dictionary(reference.profiles.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for m in mine.profiles where referenceByID[m.id] == nil {
            if let d = take({ $0.name == m.name }) { diskOf[m.id] = d }
        }

        var entries: [ProfileEntry] = []
        let mineIDs = Set(mine.profiles.map(\.id))
        for m in mine.profiles {
            let r = referenceByID[m.id]
            let d = diskOf[m.id]
            entries.append(ProfileEntry(key: m.id.uuidString, reference: r, mine: m, disk: d,
                                        status: Self.status(r, m, d)))
        }
        for r in reference.profiles where !mineIDs.contains(r.id) {
            let d = diskOf[r.id]
            guard let status = Self.status(r, nil, d) else { continue }
            entries.append(ProfileEntry(key: r.id.uuidString, reference: r, mine: nil, disk: d, status: status))
        }
        for d in unmatched {
            entries.append(ProfileEntry(key: "disk:" + d.name, reference: nil, mine: nil, disk: d, status: .onlyOnDisk))
        }
        profiles = entries

        let names = Set(reference.networks.keys).union(mine.networks.keys).union(compared.networks.keys)
        networks = names.sorted().compactMap { name in
            let r = reference.networks[name], m = mine.networks[name], d = compared.networks[name]
            let status = Self.status(r, m, d)
            guard status != nil || m != nil else { return nil }
            return NetworkEntry(name: name, reference: r, mine: m, disk: d, status: status)
        }
    }

    // MARK: Status

    /// Equal but for `id` and the automatic name (pending only).
    static func same(_ a: Config.Profile?, _ b: Config.Profile?) -> Bool {
        guard let a, let b else { return a == nil && b == nil }
        var x = a, y = b
        x.automaticName = false
        y.automaticName = false
        return x == y
    }

    /// `d` renamed `name` equals `r`.
    private static func same(_ d: Config.Profile, renamed name: String, as r: Config.Profile) -> Bool {
        var renamed = d
        renamed.name = name
        return same(renamed, r)
    }

    static func status(_ r: Config.Profile?, _ m: Config.Profile?, _ d: Config.Profile?) -> Status? {
        status(r, m, d, same: same)
    }

    static func status(_ r: Config.Network?, _ m: Config.Network?, _ d: Config.Network?) -> Status? {
        status(r, m, d, same: ==)
    }

    /// Here only → edited / new / deleted; disk only → disk / disk only / disk deleted;
    /// both, to the same → as here (saving changes nothing in the file); both, apart →
    /// conflict.
    private static func status<T>(_ r: T?, _ m: T?, _ d: T?, same: (T?, T?) -> Bool) -> Status? {
        let here = !same(m, r), onDisk = !same(d, r)
        if !onDisk || (here && same(m, d)) {
            guard here else { return nil }
            if m == nil { return d == nil && r != nil && onDisk ? nil : .deletedHere }
            return r == nil ? .newHere : .editedHere
        }
        if !here { return r == nil ? .onlyOnDisk : (d == nil ? .deletedOnDisk : .changedOnDisk) }
        return .conflict
    }

    // MARK: Questions

    public var hasConflict: Bool {
        profiles.contains { $0.status == .conflict } || networks.contains { $0.status == .conflict }
    }

    /// Something to save or to take from the file.
    public var hasStatus: Bool {
        profiles.contains { $0.status != nil } || networks.contains { $0.status != nil } || orderChanged
    }

    /// Only the order of the pending profiles differs from the reference (saved by Save All).
    public var orderChanged: Bool {
        let referenceIDs = reference.profiles.map(\.id)
        let kept = Set(referenceIDs)
        let mineOrder = mine.profiles.map(\.id).filter(kept.contains)
        return mineOrder != referenceIDs.filter(Set(mineOrder).contains)
    }

    public func entry(key: String) -> ProfileEntry? { profiles.first { $0.key == key } }

    /// The entry shown with this name (pending, deleted here, or only in the file).
    public func entry(named name: String) -> ProfileEntry? { profiles.first { $0.name == name } }

    public func network(named name: String) -> NetworkEntry? { networks.first { $0.name == name } }

    /// Names of the profiles and networks in conflict.
    public var conflicts: [String] {
        profiles.filter { $0.status == .conflict }.map(\.name)
            + networks.filter { $0.status == .conflict }.map { "network " + $0.name }
    }

    // MARK: Save All

    /// Save All: the pending version of what changed here, the file's version of what
    /// changed there. Refused while a conflict is left. Returns the profiles part to
    /// write (and to use).
    public func savingAll() throws -> Config {
        guard !hasConflict else {
            throw Refusal(message: "conflict on " + conflicts.joined(separator: ", ")
                          + ": save or reload each first")
        }
        var result = mine
        var profiles: [Config.Profile] = []
        for entry in self.profiles {
            guard let m = entry.mine else { continue }
            switch entry.status {
            case .changedOnDisk:
                var d = entry.disk!
                d.id = m.id
                profiles.append(d)
            case .deletedOnDisk: continue
            default: profiles.append(m)
            }
        }
        result.profiles = profiles
        for entry in self.profiles where entry.status == .onlyOnDisk {
            result.profiles.insert(entry.disk!, at: insertionIndex(ofDisk: entry.disk!.name, in: result.profiles))
        }
        for entry in networks {
            switch entry.status {
            case .changedOnDisk, .onlyOnDisk, .deletedOnDisk: result.networks[entry.name] = entry.disk
            default: break
            }
        }
        return result
    }

    // MARK: One profile or network

    /// Save Profile: the file gets the pending version of this one profile (or loses it),
    /// with the networks it uses; the rest of the file is kept. Returns the file to write
    /// and the config in use after (the reference with that profile only).
    public func savingProfile(key: String) throws -> (file: Config, inUse: Config) {
        guard var file = disk else { throw Refusal(message: "profiles.json is invalid on disk: Reload All or Save All") }
        guard let entry = entry(key: key) else { throw Refusal(message: "unknown profile") }
        var inUse = reference
        if let m = entry.mine {
            var saved = m
            saved.automaticName = false
            if let d = entry.disk, let i = file.profiles.firstIndex(where: { $0.name == d.name }) {
                file.profiles[i] = saved
            } else {
                file.profiles.insert(saved, at: insertionIndex(ofMine: m.id, in: file.profiles, by: { $0.disk?.name }))
            }
            if let i = inUse.profiles.firstIndex(where: { $0.id == m.id }) {
                inUse.profiles[i] = saved
            } else {
                inUse.profiles.insert(saved, at: insertionIndex(ofMine: m.id, in: inUse.profiles, by: { $0.reference?.name }))
            }
            for name in Set(m.candidates.compactMap(\.whenNetwork)) where mine.networks[name] != nil {
                file.networks[name] = mine.networks[name]
                inUse.networks[name] = mine.networks[name]
            }
        } else {
            if let d = entry.disk { file.profiles.removeAll { $0.name == d.name } }
            if let r = entry.reference { inUse.profiles.removeAll { $0.id == r.id } }
        }
        return (file, inUse)
    }

    /// Reload Profile: the file's version of this one profile (or its absence) replaces
    /// the pending one and the one in use, with the networks it uses.
    public func reloadingProfile(key: String) throws -> (mine: Config, inUse: Config) {
        guard let disk else { throw Refusal(message: "profiles.json is invalid on disk: Reload All") }
        guard let entry = entry(key: key) else { throw Refusal(message: "unknown profile") }
        var mine = self.mine, inUse = reference
        if var d = entry.disk {
            d.id = entry.reference?.id ?? entry.mine?.id ?? d.id
            if let i = mine.profiles.firstIndex(where: { $0.id == d.id }) {
                mine.profiles[i] = d
            } else {
                mine.profiles.insert(d, at: insertionIndex(ofDisk: d.name, in: mine.profiles))
            }
            if let i = inUse.profiles.firstIndex(where: { $0.id == d.id }) {
                inUse.profiles[i] = d
            } else {
                inUse.profiles.insert(d, at: insertionIndex(ofDisk: d.name, in: inUse.profiles))
            }
            for name in Set(d.candidates.compactMap(\.whenNetwork)) where disk.networks[name] != nil {
                mine.networks[name] = disk.networks[name]
                inUse.networks[name] = disk.networks[name]
            }
        } else {
            if let id = entry.mine?.id ?? entry.reference?.id {
                mine.profiles.removeAll { $0.id == id }
                inUse.profiles.removeAll { $0.id == id }
            }
        }
        return (mine, inUse)
    }

    /// Save of one network: the pending version (or its absence) in the file and in use.
    public func savingNetwork(_ name: String) throws -> (file: Config, inUse: Config) {
        guard var file = disk else { throw Refusal(message: "profiles.json is invalid on disk: Reload All or Save All") }
        var inUse = reference
        file.networks[name] = mine.networks[name]
        inUse.networks[name] = mine.networks[name]
        return (file, inUse)
    }

    /// Reload of one network: the file's version (or its absence) pending and in use.
    public func reloadingNetwork(_ name: String) throws -> (mine: Config, inUse: Config) {
        guard let disk else { throw Refusal(message: "profiles.json is invalid on disk: Reload All") }
        var mine = self.mine, inUse = reference
        mine.networks[name] = disk.networks[name]
        inUse.networks[name] = disk.networks[name]
        return (mine, inUse)
    }

    // MARK: Positions

    /// Where a profile of the file goes in `list`: after the nearest profile before it
    /// in the file that `list` holds (matched through the entries), else first.
    private func insertionIndex(ofDisk name: String, in list: [Config.Profile]) -> Int {
        guard let diskProfiles = disk?.profiles, let at = diskProfiles.firstIndex(where: { $0.name == name }) else {
            return list.count
        }
        for previous in diskProfiles[..<at].reversed() {
            let ids = profiles.filter { $0.disk?.name == previous.name }
                .compactMap { $0.mine?.id ?? $0.reference?.id }
            if let i = list.firstIndex(where: { ids.contains($0.id) || $0.name == previous.name }) { return i + 1 }
        }
        return 0
    }

    /// Where the pending profile `id` goes in `list` (the file, or the config in use):
    /// after the nearest pending profile before it that `list` holds (its name there
    /// given by `nameIn`), else first.
    private func insertionIndex(ofMine id: UUID, in list: [Config.Profile],
                                by nameIn: (ProfileEntry) -> String?) -> Int {
        guard let at = mine.profiles.firstIndex(where: { $0.id == id }) else { return list.count }
        for previous in mine.profiles[..<at].reversed() {
            guard let entry = profiles.first(where: { $0.mine?.id == previous.id }), let name = nameIn(entry) else { continue }
            if let i = list.firstIndex(where: { $0.name == name }) { return i + 1 }
        }
        return 0
    }
}
