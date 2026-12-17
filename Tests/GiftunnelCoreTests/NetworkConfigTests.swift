import Foundation
import Testing
@testable import GiftunnelCore

private let officeMac = "00:00:5e:00:53:02"

/// home and office: routers; campus: a Wi-Fi, any router. frontdoor: gw at home, wifi-gw
/// on campus, then the public host; lab: lab-gw at home, office-gw at the office.
private let config = Config(profiles: [
    Config.Profile(name: "frontdoor", port: 8080, candidates: [
        .init(host: "gw", whenNetwork: "home"),
        .init(host: "wifi-gw", whenNetwork: "campus"),
        .init(host: "frontdoor"),
    ]),
    Config.Profile(name: "lab", port: 8081, candidates: [
        .init(host: "lab-gw", whenNetwork: "home"),
        .init(host: "office-gw", whenNetwork: "office"),
    ]),
], networks: ["home": .router(homeMac), "office": .router(officeMac), "campus": .wifi("example-wifi")])

/// Named networks (ARCHITECTURE §7, §8.3): uses, rename, forget, proposed names, merge.
@Suite struct ConfigNetworkTests {
    @Test func usesAndMatching() {
        #expect(config.networkNames == ["campus", "home", "office"])
        #expect(config.uses(of: "home") == [
            NetworkUse(profile: "frontdoor", host: "gw"), NetworkUse(profile: "lab", host: "lab-gw"),
        ])
        #expect(config.matchingNetworks(CurrentReading(wifi: "example-wifi", gatewayMac: homeMac)) == ["campus", "home"])
        #expect(config.matchingNetworks(CurrentReading(wifi: nil, gatewayMac: "00:00:5E:00:53:02")) == ["office"])
        #expect(config.matchingNetworks(CurrentReading()) == [])
        #expect(config.networkName(of: .router(homeMac)) == "home")
        #expect(config.networkName(of: .wifi("example-wifi")) == "campus")
    }

    @Test func renameFollowsEveryHost() {
        var c = config
        c.renameNetwork("home", to: "house")
        #expect(c.networkNames == ["campus", "house", "office"])
        #expect(c.uses(of: "house").count == 2)
        #expect(c.uses(of: "home").isEmpty)
        #expect(ConfigValidation.validate(c).isEmpty)
    }

    @Test func forgetKeepsTheHostsInvalidUntilFixed() {
        var c = config
        let used = c.forgetNetwork("home")
        #expect(used.map(\.host) == ["gw", "lab-gw"])
        #expect(c.networks["home"] == nil)
        #expect(c.profiles.map(\.candidates) == config.profiles.map(\.candidates))
        let issues = ConfigValidation.validate(c)
        #expect(issues.map(\.kind) == [.unknownNetwork("home"), .unknownNetwork("home")])
        #expect(issues.ofProfile(at: 0).count == 1 && issues.ofProfile(at: 1).count == 1)
        c.profiles[0].candidates[0].whenNetwork = nil
        c.profiles[1].candidates[0].whenNetwork = "office"
        #expect(ConfigValidation.validate(c).isEmpty)
    }

    @Test func nameAndTestProblems() {
        #expect(config.networkNameProblem("cafe") == nil)
        #expect(config.networkNameProblem("home") == "a network named \"home\" already exists")
        #expect(config.networkNameProblem("home", renaming: "home") == nil)
        // The Wi-Fi name rule: any character, 1 to 32 bytes.
        #expect(config.networkNameProblem("My Café (5G)") == nil)
        #expect(config.networkNameProblem("-x") == nil)
        #expect(config.networkNameProblem("") != nil)
        #expect(config.networkNameProblem(String(repeating: "é", count: 17)) != nil)
        #expect(config.networkTestProblem(.router(homeMac)) == "the router \(homeMac) is already named \"home\"")
        #expect(config.networkTestProblem(.wifi("example-wifi"))
                == "the Wi-Fi \"example-wifi\" (any router) is already named \"campus\"")
        #expect(config.networkTestProblem(.wifi("other-wifi")) == nil)
    }

    /// The Wi-Fi name as it is, then -2, -3… while taken, within 32 bytes.
    @Test func proposedNames() {
        #expect(config.proposedNetworkName(fromWiFi: nil) == nil)
        #expect(config.proposedNetworkName(fromWiFi: "") == nil)
        #expect(config.proposedNetworkName(fromWiFi: "cafe") == "cafe")
        #expect(config.proposedNetworkName(fromWiFi: "My Café (5G)") == "My Café (5G)")
        let long = String(repeating: "w", count: 32)
        var d = config
        d.networks[long] = .wifi(long)
        #expect(d.proposedNetworkName(fromWiFi: long) == String(repeating: "w", count: 30) + "-2")
        #expect(config.proposedNetworkName(fromWiFi: "home") == "home-2")
        #expect(config.proposedNetworkName(fromWiFi: "home", except: "home") == "home")
        var c = config
        c.networks["home-2"] = .router("00:00:5e:00:53:05")
        #expect(c.proposedNetworkName(fromWiFi: "home") == "home-3")
    }

    @Test func savedInProfilesJSON() throws {
        let text = String(decoding: try config.encoded(as: .profiles), as: UTF8.self)
        #expect(text.contains(#""whenNetwork" : "campus""#))
        #expect(text.contains(#""gatewayMac" : "*""#))
        #expect(text.contains(#""ssid" : "example-wifi""#))
        #expect(try Config.parse(config.encoded(as: .profiles), as: .profiles) == config)
        // Not written when empty; not in config.json.
        #expect(!String(decoding: try Config().encoded(as: .profiles), as: UTF8.self).contains("networks"))
        #expect(!String(decoding: try config.encoded(as: .general), as: UTF8.self).contains("networks"))
        #expect(throws: ConfigError.self) {
            try Config.parse(Data(#"{"version":1,"networks":{}}"#.utf8), as: .general)
        }
    }

    @Test func macReadInAnyCase() throws {
        let json = #"{"version":1,"networks":{"home":{"gatewayMac":"00:00:5E:00:53:01"}},"profiles":[]}"#
        #expect(try Config.parse(Data(json.utf8), as: .profiles).networks["home"] == .router(homeMac))
    }

    @Test func unknownKeyInANetwork() {
        let json = #"{"version":1,"networks":{"home":{"gatewayMac":"00:00:5e:00:53:01","x":1}},"profiles":[]}"#
        #expect(throws: ConfigError(issues: [ConfigIssue(path: "networks › home › x", kind: .unknownKey)])) {
            try Config.parse(Data(json.utf8), as: .profiles)
        }
    }

    /// Merge (§8.3): the file's networks join; the same test becomes ours, a taken name
    /// gets -disk, and the added profiles follow.
    @Test func mergeAddsTheFilesNetworks() {
        let mine = Config(profiles: [config.profiles[0]], networks: ["home": .router(homeMac), "campus": .wifi("example-wifi")])
        let disk = Config(profiles: [
            Config.Profile(name: "a", port: 9000, candidates: [.init(host: "x", whenNetwork: "house")]),
            Config.Profile(name: "b", port: 9001, candidates: [.init(host: "y", whenNetwork: "campus")]),
            Config.Profile(name: "c", port: 9002, candidates: [.init(host: "z", whenNetwork: "cafe")]),
        ], networks: [
            "house": .router(homeMac),                  // same router as my "home"
            "campus": .router(officeMac),               // name taken by another test
            "cafe": .wifi("cafe-wifi"),                 // new
        ])
        let merged = mine.mergingProfilesPart(of: disk)
        #expect(merged.networks == [
            "home": .router(homeMac), "campus": .wifi("example-wifi"),
            "campus-disk": .router(officeMac), "cafe": .wifi("cafe-wifi"),
        ])
        #expect(merged.profiles.map(\.name) == ["frontdoor", "a", "b", "c"])
        #expect(merged.profiles[1].candidates[0].whenNetwork == "home")
        #expect(merged.profiles[2].candidates[0].whenNetwork == "campus-disk")
        #expect(merged.profiles[3].candidates[0].whenNetwork == "cafe")
        #expect(ConfigValidation.validate(merged).isEmpty)
    }

    @Test func networkRules() {
        let kinds = { (networks: [String: Config.Network]) in
            ConfigValidation.validate(Config(networks: networks)).map(\.kind)
        }
        #expect(kinds(["a": .wifi(String(repeating: "x", count: 32))]).isEmpty)
        #expect(kinds(["a": .wifi(String(repeating: "é", count: 17))]) == [.invalidSsid(String(repeating: "é", count: 17))])
        #expect(kinds(["a": Config.Network(gatewayMac: "*")]) == [.anyRouterWithoutSsid])
        #expect(kinds(["a": Config.Network(gatewayMac: homeMac, ssid: "x")]) == [.ssidWithRouter])
        #expect(kinds(["a": .router("nope")]) == [.invalidMAC("nope")])
        #expect(kinds(["a": .router(homeMac), "b": .router(homeMac)]) == [.sameNetwork("a")])
        #expect(kinds(["a": .wifi("w"), "b": .wifi("w")]) == [.sameNetwork("a")])
        #expect(kinds(["": .wifi("w")]) == [.emptyName])
    }
}

/// `giftunnel networks add-current|add|rename|use-current|forget` (§12).
@Suite struct NetworkEditTests {
    @discardableResult
    private func run(_ edit: NetworkEdit, _ c: inout Config, _ current: CurrentNetwork = CurrentNetwork()) throws -> String {
        try ProfileEdit.network(edit).apply(to: &c, current: current)
    }

    private let cafe = CurrentNetwork(wifiName: { "Cafe Wi-Fi" }, gatewayMac: { "00:00:5E:00:53:04" },
                                      routerWiFiName: { "Cafe Wi-Fi" })
    private let cable = CurrentNetwork(wifiName: { nil }, gatewayMac: { "00:00:5e:00:53:04" })

    @Test func nameTheCurrentRouter() throws {
        var c = config
        #expect(try run(.addCurrent(name: nil, anyRouter: false), &c, cafe) == "networks: Cafe Wi-Fi = router 00:00:5e:00:53:04")
        #expect(c.networks["Cafe Wi-Fi"] == .router("00:00:5e:00:53:04"))
        #expect(throws: ProfileEditError("the router 00:00:5e:00:53:04 is already named \"Cafe Wi-Fi\"")) {
            try run(.addCurrent(name: "x", anyRouter: false), &c, cafe)
        }
        c = config
        #expect(throws: ProfileEditError("no name to propose (not on a Wi-Fi): giftunnel networks add-current <network>")) {
            try run(.addCurrent(name: nil, anyRouter: false), &c, cable)
        }
        _ = try run(.addCurrent(name: "cafe", anyRouter: false), &c, cable)
        #expect(c.networks["cafe"] == .router("00:00:5e:00:53:04"))
        #expect(throws: ProfileEditError("a network named \"cafe\" already exists")) {
            var d = config
            d.networks["cafe"] = .wifi("x")
            try run(.addCurrent(name: "cafe", anyRouter: false), &d, cable)
        }
        do {
            var d = config
            _ = try run(.addCurrent(name: "x", anyRouter: false), &d, CurrentNetwork())
            Issue.record("expected an error")
        } catch let error as ProfileEditError {
            #expect(error.exitCode == ControlExit.failed)
        }
    }

    @Test func nameTheCurrentWiFiAnyRouter() throws {
        var c = config
        #expect(try run(.addCurrent(name: nil, anyRouter: true), &c, cafe)
                == "networks: Cafe Wi-Fi = Wi-Fi \"Cafe Wi-Fi\", any router")
        #expect(c.networks["Cafe Wi-Fi"] == .wifi("Cafe Wi-Fi"))
        #expect(throws: ProfileEditError.self) { try run(.addCurrent(name: nil, anyRouter: true), &c, cable) }
    }

    @Test func addAWiFiByName() throws {
        var c = config
        _ = try run(.add(name: "eduroam", ssid: "eduroam"), &c)
        #expect(c.networks["eduroam"] == .wifi("eduroam"))
        #expect(throws: ProfileEditError.self) { try run(.add(name: "x", ssid: "eduroam"), &c) }   // same test
        #expect(throws: ProfileEditError.self) { try run(.add(name: "y", ssid: ""), &c) }
        _ = try run(.add(name: "Campus Wi-Fi (old)", ssid: "z"), &c)                     // any character
        #expect(throws: ProfileEditError.self) { try run(.add(name: String(repeating: "x", count: 33), ssid: "y"), &c) }
    }

    @Test func renameWithOrWithoutTheNewName() throws {
        var c = config
        _ = try run(.rename("office", to: "work"), &c)
        #expect(c.uses(of: "work").map(\.host) == ["office-gw"])
        #expect(throws: ProfileEditError.self) { try run(.rename("work", to: "home"), &c) }
        #expect(throws: ProfileEditError.self) { try run(.rename("nope", to: "x"), &c) }
        // Without the new name: the Wi-Fi name, for the current router seen over Wi-Fi.
        let atHomeOverWiFi = CurrentNetwork(wifiName: { "example-home" }, gatewayMac: { homeMac },
                                            routerWiFiName: { "example-home" })
        #expect(try run(.rename("home", to: nil), &c, atHomeOverWiFi) == "networks: home renamed example-home")
        #expect(c.uses(of: "example-home").count == 2)
        #expect(throws: ProfileEditError.self) { try run(.rename("work", to: nil), &c, atHomeOverWiFi) }
        let atHomeByCable = CurrentNetwork(wifiName: { "example-home" }, gatewayMac: { homeMac })
        #expect(throws: ProfileEditError.self) { try run(.rename("example-home", to: nil), &c, atHomeByCable) }
    }

    @Test func useTheCurrentRouter() throws {
        var c = config
        _ = try run(.useCurrent("home", anyRouter: false), &c, cable)
        #expect(c.networks["home"] == .router("00:00:5e:00:53:04"))
        #expect(throws: ProfileEditError("the router 00:00:5e:00:53:04 is already named \"home\"")) {
            try run(.useCurrent("campus", anyRouter: false), &c, cable)
        }
        let atOffice = CurrentNetwork(gatewayMac: { officeMac })
        #expect(throws: ProfileEditError("the router \(officeMac) is already named \"office\"")) {
            try run(.useCurrent("home", anyRouter: false), &c, atOffice)
        }
    }

    @Test func aWiFiBecomesARouterAndBack() throws {
        var c = config
        let atCafe = CurrentNetwork(wifiName: { "Cafe Wi-Fi" }, gatewayMac: { "00:00:5e:00:53:09" })
        #expect(try run(.useCurrent("campus", anyRouter: false), &c, atCafe) == "networks: campus = router 00:00:5e:00:53:09")
        #expect(c.networks["campus"] == .router("00:00:5e:00:53:09"))
        #expect(c.uses(of: "campus").count == 1)
        #expect(try run(.useCurrent("campus", anyRouter: true), &c, atCafe) == "networks: campus = Wi-Fi \"Cafe Wi-Fi\", any router")
        #expect(try run(.useCurrent("campus", anyRouter: true), &c, atCafe)
                == "networks: campus is already the current Wi-Fi \"Cafe Wi-Fi\": nothing changed")
        #expect(throws: ProfileEditError("the Wi-Fi \"Cafe Wi-Fi\" (any router) is already named \"campus\"")) {
            try run(.useCurrent("home", anyRouter: true), &c, atCafe)
        }
        #expect(throws: ProfileEditError.self) { try run(.useCurrent("home", anyRouter: true), &c, cable) }
    }

    @Test func forgetAsksForYes() throws {
        var c = config
        #expect(try run(.forget("office", confirmed: false), &c)
                == "networks: forget office: these hosts then need another network before save: lab › office-gw"
                + " (giftunnel networks forget office --yes)")
        #expect(c == config)
        #expect(try run(.forget("office", confirmed: true), &c)
                == "networks: office forgotten; to fix before save (giftunnel update <profile> host <host>"
                + " --when-network <network> | --any-network): lab › office-gw")
        #expect(c.networks["office"] == nil)
        #expect(c.profiles[1].candidates[1].whenNetwork == "office")
        c.networks["spare"] = .router("00:00:5e:00:53:09")
        #expect(try run(.forget("spare", confirmed: false), &c)
                == "networks: forget spare: no host uses it (giftunnel networks forget spare --yes)")
    }

    @Test func parsed() {
        func parse(_ line: String) -> ControlInvocation { ControlArguments.parse(line.split(separator: " ").map(String.init)) }
        #expect(parse("networks") == .remote(.networks(json: false), launch: true))
        #expect(parse("networks --json") == .remote(.networks(json: true), launch: true))
        #expect(parse("networks add-current") == .remote(.edit(.network(.addCurrent(name: nil, anyRouter: false))), launch: true))
        #expect(parse("networks add-current cafe --any-router")
                == .remote(.edit(.network(.addCurrent(name: "cafe", anyRouter: true))), launch: true))
        #expect(parse("networks add eduroam --ssid eduroam")
                == .remote(.edit(.network(.add(name: "eduroam", ssid: "eduroam"))), launch: true))
        #expect(parse("networks rename home") == .remote(.edit(.network(.rename("home", to: nil))), launch: true))
        #expect(parse("networks rename home house") == .remote(.edit(.network(.rename("home", to: "house"))), launch: true))
        #expect(parse("networks use-current home") == .remote(.edit(.network(.useCurrent("home", anyRouter: false))), launch: true))
        #expect(parse("networks use-current home --any-router")
                == .remote(.edit(.network(.useCurrent("home", anyRouter: true))), launch: true))
        #expect(parse("networks forget home --yes") == .remote(.edit(.network(.forget("home", confirmed: true))), launch: true))
        #expect(parse("networks forget -x") == .remote(.edit(.network(.forget("-x", confirmed: false))), launch: true))
        for bad in ["networks x", "networks add eduroam", "networks add --ssid e", "networks rename",
                    "networks rename a b c", "networks use-current", "networks forget", "networks add-current a b", "networks name",
                    "networks --json x", "networks add e --ssid"] {
            guard case .usage = parse(bad) else { Issue.record("\(bad) should be a usage error"); continue }
        }
    }

    @Test func describedWithTheCondition() throws {
        var p = config.profiles
        _ = try ProfileEdit.host(.profile("lab"), host: "x", HostChanges(condition: .network("campus"), timeout: 3, at: 1))
            .apply(to: &p, networks: config.networks)
        #expect(p[1].candidates[0] == Config.Candidate(host: "x", whenNetwork: "campus", connectTimeoutSeconds: 3))
        #expect(ConfigDiff.describe(p[1]).contains("x (on campus, 3 s)"))
    }
}

/// `giftunnel networks` (§12).
@Suite struct NetworksReportTests {
    @Test func currentNamedAndKnown() {
        let report = NetworksReport(config: config, wifi: .name(Data("example-wifi".utf8)),
                                    gateway: Gateway(interface: "en0", ip: "203.0.113.1", mac: homeMac),
                                    link: "Wi-Fi", known: ["example-wifi", "other-wifi"])
        #expect(report.lines == [
            "Current network",
            "  [Wi-Fi]  \"example-wifi\"  = campus",
            "  [Router] \(homeMac) via Wi-Fi  = home",
            "Named networks",
            "  [Wi-Fi]  campus  Wi-Fi \"example-wifi\", any router  (current)  — frontdoor › wifi-gw",
            "  [Router] home    \(homeMac)  (current)  — frontdoor › gw, lab › lab-gw",
            "  [Router] office  \(officeMac)  — lab › office-gw",
            "Wi-Fi known by macOS",
            "  [Wi-Fi]  \"example-wifi\"",
            "  [Wi-Fi]  \"other-wifi\"",
        ])
        #expect(report.current.networks == ["campus", "home"])
    }

    @Test func unknownWifiAndUnnamedRouter() {
        let report = NetworksReport(config: config, wifi: .unknown("Location access refused"),
                                    gateway: Gateway(interface: "en7", ip: "10.0.0.1", mac: "00:00:5e:00:53:04"),
                                    link: "USB 10/100/1000 LAN", known: nil)
        #expect(report.lines[1] == "  [Wi-Fi]  unknown (Location access refused)")
        #expect(report.lines[2]
                == "  [Router] 00:00:5e:00:53:04 via USB 10/100/1000 LAN  (no name yet: giftunnel networks add-current [<network>])")
        #expect(report.lines.last == "  unavailable without Location access")
        #expect(report.networks[0].knownByMacOS == nil)
    }

    @Test func wifiNotKnownByMacOSIsFlaggedAndUnusedShown() {
        var c = config
        c.networks["cafe"] = .router("00:00:5e:00:53:04")
        let report = NetworksReport(config: c, wifi: .unknown("Wi-Fi off"), gateway: nil, link: nil, known: [])
        #expect(report.lines.contains("  [Wi-Fi]  campus  Wi-Fi \"example-wifi\", any router  (not known by macOS)  — frontdoor › wifi-gw"))
        #expect(report.lines.contains("  [Router] cafe    00:00:5e:00:53:04  — unused"))
        #expect(report.lines.contains("  [Router] not identified"))
    }
}

/// ARP entry missing right after a switch: the path waits for the MAC (§7).
@Suite struct ARPRetryTests {
    private func setUp() -> (Harness, SystemEventHandler) {
        let h = Harness()
        let handler = SystemEventHandler(supervisor: h.supervisor, scheduler: h.scheduler, logger: h.logger)
        handler.handle(.networkPath(satisfied: true, primaryInterface: "en0"))
        h.supervisor.start(Harness.frontdoor)
        h.becomeReady()
        return (h, handler)
    }

    @Test func macReadAfterAFewSecondsIsNoChange() {
        let (h, handler) = setUp()
        h.network.currentGateway = Gateway(interface: "en7", ip: "203.0.113.1", mac: nil)  // Ethernet, ARP pending
        handler.handle(.networkPath(satisfied: true, primaryInterface: "en7"))
        h.scheduler.advance(2 + 2)
        #expect(h.isRunning)                         // still waiting for the MAC
        h.atHome()                                   // same box
        h.scheduler.advance(1)
        #expect(h.isRunning)
        #expect(!h.logger.contains("cut: network change"))
    }

    @Test func stillMissingAfter5sIsNotIdentified() {
        let (h, handler) = setUp()
        h.network.currentGateway = Gateway(interface: "en7", ip: "203.0.113.1", mac: nil)
        handler.handle(.networkPath(satisfied: true, primaryInterface: "en7"))
        h.scheduler.advance(2 + 5)
        #expect(h.state() == .cut(reason: .networkChange))
    }

    @Test func vpnIsNotWaitedFor() {
        let (h, handler) = setUp()
        h.behindVPN()
        handler.handle(.networkPath(satisfied: true, primaryInterface: "utun4"))
        h.scheduler.advance(2)
        #expect(h.state() == .cut(reason: .networkChange))
    }
}

/// The Settings sheet adding a network (§8.3): a Wi-Fi by default, the current router
/// when chosen, and the place already named the other way reported.
@Suite struct NewNetworkTests {
    private let onWiFi = NetworkNow(reading: CurrentReading(wifi: "box-wifi", gatewayMac: homeMac), link: NetworkNow.wifiLink)
    private let onCable = NetworkNow(reading: CurrentReading(wifi: nil, gatewayMac: homeMac), link: "USB 10/100/1000 LAN")
    private let empty = Config(networks: [:])

    @Test func wifiByDefaultRouterByDefaultOnCable() {
        let wifi = NewNetwork(ssid: "box-wifi", now: onWiFi, in: empty)
        #expect(!wifi.byRouter && wifi.canMatchRouter)
        #expect(wifi.name == "box-wifi")
        #expect(wifi.network == .wifi("box-wifi"))
        let cable = NewNetwork(ssid: "", now: onCable, in: empty)
        #expect(cable.byRouter && cable.canMatchRouter)
        #expect(cable.network == .router(homeMac))
    }

    @Test func routerOnlyForTheWiFiItIsReachedOver() {
        var new = NewNetwork(ssid: "box-wifi", now: onWiFi, in: empty)
        new.byRouter = true
        #expect(new.network == .router(homeMac))
        new.setSSID("elsewhere", in: empty)
        #expect(!new.canMatchRouter)
        #expect(new.network == .wifi("elsewhere"))
        new.setSSID("", in: empty)
        #expect(new.canMatchRouter)
        #expect(new.network == .router(homeMac))
        let unidentified = NewNetwork(ssid: "", now: NetworkNow(reading: CurrentReading(wifi: "box-wifi")), in: empty)
        #expect(!unidentified.canMatchRouter && !unidentified.byRouter)
    }

    @Test func nameFollowsTheWiFiUntilEdited() {
        var new = NewNetwork(ssid: "box-wifi", now: onWiFi, in: empty)
        new.setSSID("other", in: empty)
        #expect(new.name == "other")
        new.name = "mine"
        new.setSSID("third", in: empty)
        #expect(new.name == "mine")
    }

    @Test func problemsAndSamePlaceNote() {
        let routerNamed = Config(networks: ["home": .router(homeMac)])
        var new = NewNetwork(ssid: "box-wifi", now: onWiFi, in: routerNamed)
        #expect(routerNamed.problem(adding: new) == nil)
        #expect(routerNamed.samePlaceNote(adding: new) == "this router is already named \"home\" (router): both will match here")
        new.byRouter = true
        #expect(routerNamed.problem(adding: new) == "the router \(homeMac) is already named \"home\"")

        let wifiNamed = Config(networks: ["box-wifi": .wifi("box-wifi")])
        new = NewNetwork(ssid: "box-wifi", now: onWiFi, in: wifiNamed)
        #expect(new.name == "box-wifi-2")
        #expect(wifiNamed.problem(adding: new) != nil)
        new.byRouter = true
        #expect(wifiNamed.problem(adding: new) == nil)
        #expect(wifiNamed.samePlaceNote(adding: new) == "the Wi-Fi \"box-wifi\" is already named \"box-wifi\" (any router): both will match here")

        // On cable, or another Wi-Fi: not the same place.
        #expect(routerNamed.samePlaceNote(adding: NewNetwork(ssid: "box-wifi", now: onCable, in: routerNamed)) == nil)
        var other = NewNetwork(ssid: "box-wifi", now: onWiFi, in: routerNamed)
        other.setSSID("elsewhere", in: routerNamed)
        #expect(routerNamed.samePlaceNote(adding: other) == nil)
    }
}

/// The same sheet editing a network (§8.3): a Wi-Fi made the current router, a router
/// made a Wi-Fi, hosts following a new name.
@Suite struct EditNetworkTests {
    private let onWiFi = NetworkNow(reading: CurrentReading(wifi: "box-wifi", gatewayMac: homeMac), link: NetworkNow.wifiLink)
    private let base = Config(profiles: [
        Config.Profile(name: "p", port: 8080, candidates: [.init(host: "gw", whenNetwork: "box-wifi")]),
    ], networks: ["box-wifi": .wifi("box-wifi"), "box": .router(homeMac), "office": .router(officeMac)])

    @Test func aWiFiBecomesTheCurrentRouter() {
        var c = base
        c.networks["box"] = nil
        var new = NewNetwork(editing: "box-wifi", now: onWiFi, in: c)
        #expect(new.ssid == "box-wifi" && !new.byRouter && new.canMatchRouter && new.name == "box-wifi")
        #expect(c.problem(adding: new) == nil)
        new.byRouter = true
        #expect(new.network == .router(homeMac))
        #expect(c.problem(adding: new) == nil)
        c.apply(new)
        #expect(c.networks == ["box-wifi": .router(homeMac), "office": .router(officeMac)])
        #expect(c.uses(of: "box-wifi").count == 1)
    }

    @Test func theRouterAlreadyNamedElsewhereIsAProblem() {
        var new = NewNetwork(editing: "box-wifi", now: onWiFi, in: base)
        #expect(base.samePlaceNote(adding: new) == "this router is already named \"box\" (router): both will match here")
        new.byRouter = true
        #expect(base.problem(adding: new) == "the router \(homeMac) is already named \"box\"")
    }

    @Test func aRouterKeepsItsMacOrBecomesAWiFi() {
        // Not the current router: its own MAC is kept, no Wi-Fi proposed.
        let office = NewNetwork(editing: "office", now: onWiFi, in: base)
        #expect(office.byRouter && office.canMatchRouter && office.ssid.isEmpty)
        #expect(office.routerMac == officeMac && office.network == .router(officeMac))
        #expect(base.problem(adding: office) == nil)

        // The current router reached over Wi-Fi: its Wi-Fi proposed, and the rename too.
        var c = base
        c.networks["box-wifi"] = nil
        c.profiles[0].candidates[0].whenNetwork = "box"
        var box = NewNetwork(editing: "box", now: onWiFi, in: c)
        #expect(box.ssid == "box-wifi" && box.name == "box-wifi" && box.byRouter)
        box.byRouter = false
        #expect(box.network == .wifi("box-wifi"))
        #expect(c.problem(adding: box) == nil)
        c.apply(box)
        #expect(c.networks == ["box-wifi": .wifi("box-wifi"), "office": .router(officeMac)])
        #expect(c.uses(of: "box-wifi").count == 1)
    }

    @Test func renameOnlyChecksTheName() {
        var new = NewNetwork(editing: "office", now: NetworkNow(), in: base)
        new.name = "box"
        #expect(base.problem(adding: new) == "a network named \"box\" already exists")
        new.name = "work"
        var c = base
        c.apply(new)
        #expect(c.networks["work"] == .router(officeMac) && c.networks["office"] == nil)
    }
}
