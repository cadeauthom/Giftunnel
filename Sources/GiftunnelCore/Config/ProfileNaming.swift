import Foundation

// MARK: - Name prefill (Settings window, command line)

extension Config.Profile {
    /// The profile after an edit (Settings window, command line), with its name
    /// prefilled: when the host of the first candidate changes and the name is
    /// automatic, empty or still equal to the previous first host, the name follows it.
    /// A name changed by the edit was set by hand: it is no longer automatic (a `new-3`
    /// typed by hand never follows). Nothing else is changed (no trimming: invalid names
    /// are reported, never fixed).
    public func prefillingName(from previous: Config.Profile) -> Config.Profile {
        var profile = self
        guard name == previous.name else {
            profile.automaticName = false
            return profile
        }
        let oldHost = previous.candidates.first?.host ?? ""
        let newHost = candidates.first?.host ?? ""
        guard newHost != oldHost, previous.automaticName || name.isEmpty || name == oldHost else { return profile }
        profile.name = newHost
        return profile
    }
}

extension Config {
    /// Prefix of the automatic names of new profiles: `new-1`, `new-2`…
    static let newProfilePrefix = "new-"

    /// The first `new-N` (N ≥ 1) no profile uses.
    func newProfileName() -> String {
        let names = Set(profiles.map(\.name))
        var n = 1
        while names.contains("\(Self.newProfilePrefix)\(n)") { n += 1 }
        return "\(Self.newProfilePrefix)\(n)"
    }

    /// `base` if no profile uses it, else the first free `base-2`, `base-3`…
    public func freeProfileName(_ base: String) -> String {
        let names = Set(profiles.map(\.name))
        guard names.contains(base) else { return base }
        var n = 2
        while names.contains("\(base)-\(n)") { n += 1 }
        return "\(base)-\(n)"
    }

    /// Name of a duplicate of the profile named `name` (Settings › Duplicate):
    /// `<name>-copy`, then `<name>-copy-2`…; `copy` for an unnamed profile (a leading
    /// `-` would be invalid).
    func duplicateName(of name: String) -> String {
        freeProfileName(name.isEmpty ? "copy" : "\(name)-copy")
    }

    /// A new profile for the pending changes (Settings "+", `giftunnel new`): port 8080,
    /// `name` or else an automatic `new-N`.
    func newProfile(name: String? = nil, candidates: [Candidate] = []) -> Profile {
        var profile = Profile(name: name ?? newProfileName(), port: Profile.defaultPort, candidates: candidates)
        profile.automaticName = name == nil
        return profile
    }

    /// The profiles without their automatic-name marks (what is saved or loaded).
    func clearingAutomaticNames() -> Config {
        var config = self
        for i in config.profiles.indices { config.profiles[i].automaticName = false }
        return config
    }
}
