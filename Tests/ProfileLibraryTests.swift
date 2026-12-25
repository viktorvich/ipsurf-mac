import CryptoKit
import XCTest

/// 0.2.18: profiles apart from servers, subscriptions, «Напрямую», the country most location services give, SSH keys.
final class ProfileLibraryTests: XCTestCase {
    /// A library in memory, as the Keychain item would hold it.
    final class MemoryVault: ProfileVault {
        var data: Data?
        func load() throws -> Data? { data }
        func save(_ data: Data) throws { self.data = data }
        func delete() { data = nil }
    }

    // Made-up servers on documentation addresses: nothing here opens any server.
    private let user = UUID().uuidString.lowercased()
    private var hop: String { "hy2://\(user)@203.0.113.10:443/?sni=example.net&obfs=salamander&obfs-password=\(user)#HOP" }
    private var reality: String {
        "vless://\(user)@203.0.113.20:443?security=reality&sni=example.com&fp=chrome"
            + "&pbk=Q0J6GSASPrbVeF_HGpCjqmkihL7Tim3aFjOtML1zMSY&sid=01&type=tcp#REALITY"
    }

    func testMissingServerKeepsTheBindingAndNeverBecomesDirect() throws {
        var library = ProfileStore.Library()
        let missing = UUID(), protectedID = UUID(), directID = UUID()
        library.profiles = [
            .init(id: protectedID, name: "Protected", server: missing, created: Date()),
            .init(id: directID, name: "Direct", server: nil, created: Date()),
        ]
        let vault = MemoryVault()
        let original = try JSONEncoder().encode(library)
        vault.data = original
        let store = ProfileStore(vault: vault)
        let selected = try XCTUnwrap(store.profile(protectedID))
        XCTAssertEqual(store.direct?.id, directID)
        XCTAssertEqual(vault.data, original)
        XCTAssertFalse(selected.isDirect)
        XCTAssertEqual(selected.serverID, missing)
        XCTAssertTrue(selected.links.isEmpty)
    }

    func testVersion1ProfilesMoveTheirServerOutOnceUnderTheSameIds() throws {
        var a = ServerProfile(name: "Example", links: [hop], exitIPv4: "203.0.113.10", origin: .installed)
        a.management = .init(host: "203.0.113.10", port: 22, user: "root", hostKey: "ssh-ed25519 AAA", privateKeyPEM: "k", device: "mac-1")
        let b = ServerProfile(name: "LV", links: [reality], exitIPv4: "203.0.113.20", origin: .imported)
        let legacy = MemoryVault()
        legacy.data = try JSONEncoder().encode([a, b])
        let vault = MemoryVault()

        let store = ProfileStore(vault: vault, legacy: legacy)
        XCTAssertNil(store.problem)
        let moved = store.profiles.filter { !$0.isDirect }
        XCTAssertEqual(moved.map(\.id), [a.id, b.id], "the profiles keep their ids (their browser data)")
        XCTAssertEqual(moved.map(\.serverID), [a.id, b.id], "each server moves out under its profile's id")
        XCTAssertEqual(moved[0].management, a.management)
        XCTAssertEqual(moved[0].links, a.links)
        XCTAssertEqual(store.profiles.filter(\.isDirect).count, 1, "«Напрямую» always exists")
        XCTAssertNil(legacy.data, "the old item goes")
        let again = ProfileStore(vault: vault, legacy: legacy)
        XCTAssertEqual(again.profiles.map(\.id), store.profiles.map(\.id), "moved once: the same library after a restart")
    }

    /// 0.2.18 (41) started a new library with «Напрямую» only and left the old item: the next start takes its profiles in.
    func testOldProfilesJoinALibraryStartedWithoutThem() throws {
        let a = ServerProfile(name: "Example", links: [hop], exitIPv4: "203.0.113.10", origin: .installed)
        let legacy = MemoryVault()
        legacy.data = try JSONEncoder().encode([a])
        let vault = MemoryVault()
        let started = ProfileStore(vault: vault)
        XCTAssertEqual(started.profiles.map(\.isDirect), [true])
        let directID = started.profiles[0].id

        let store = ProfileStore(vault: vault, legacy: legacy)
        XCTAssertNil(store.problem)
        XCTAssertEqual(store.profiles.map(\.id), [a.id, directID], "the old profile joins; «Напрямую» keeps its id")
        XCTAssertEqual(store.profiles[0].serverID, a.id)
        XCTAssertNil(legacy.data, "the old item goes")
        XCTAssertEqual(ProfileStore(vault: vault, legacy: legacy).profiles.map(\.id), [a.id, directID])
    }

    func testAnUnreadableLibraryIsNeverWrittenOver() throws {
        let vault = MemoryVault()
        vault.data = Data("not json".utf8)
        let store = ProfileStore(vault: vault)
        XCTAssertNotNil(store.problem)
        XCTAssertThrowsError(try store.add(ServerProfile(name: "x", links: [hop], exitIPv4: nil, origin: .imported)))
        XCTAssertEqual(vault.data, Data("not json".utf8))
    }

    func testSubscriptionRefreshKeepsServersInUseAndNumbersNames() throws {
        let store = ProfileStore(vault: MemoryVault())
        let fi = ProfileStore.Choice(name: "FI-1", host: "203.0.113.10", links: [hop], doors: ["HOP"])
        let lv = ProfileStore.Choice(name: "LV-2", host: "203.0.113.20", links: [reality], doors: ["REALITY"])
        let source = try store.setSource(nil, name: "family", url: "https://sub.example/a", hours: 12, servers: [fi, lv])
        XCTAssertEqual(store.servers(of: source.id).map(\.name), ["FI-1", "LV-2"])
        XCTAssertEqual(store.servers(of: source.id).map(\.doorNames), [["HOP"], ["REALITY"]])
        let fiServer = store.servers(of: source.id)[0]
        let p = try store.newProfile(named: fiServer.name, server: fiServer.id)
        XCTAssertEqual(p.serverName, "FI-1")
        // The owner drops both: the one a profile uses stays (marked), the other goes.
        let refreshed = try store.setSource(source.id, name: "renamed by owner", url: source.url, hours: 6, servers: [])
        XCTAssertEqual(refreshed.name, "family", "a refresh keeps the name the person sees")
        XCTAssertEqual(store.servers(of: source.id).map(\.name), ["FI-1"])
        XCTAssertEqual(store.servers(of: source.id).first?.gone, true)
        // It comes back with the same host and name: the same server (its proven exit stays).
        _ = try store.setSource(source.id, name: "family", url: source.url, hours: 6, servers: [fi])
        XCTAssertEqual(store.servers(of: source.id).first?.id, fiServer.id)
        XCTAssertNil(store.servers(of: source.id).first?.gone)
        let second = try store.setSource(nil, name: "family", url: "https://sub.example/b", hours: 12, servers: [lv])
        XCTAssertEqual(second.name, "family 2")
        try store.removeSource(source.id)
        XCTAssertEqual(store.profile(p.id)?.serverID, fiServer.id, "a profile keeps its chosen server")
    }

    func testChangingServerKeepsTheProfileAndANewKeyIsMergedBeforeItIsSaved() throws {
        let store = ProfileStore(vault: MemoryVault())
        let own = try store.upsert(ServerProfile(name: "Example", links: [hop], exitIPv4: "203.0.113.10", origin: .installed))
        let src = try store.setSource(nil, name: "s", url: "https://sub.example", hours: 12, servers: [
            .init(name: "LV-2", host: "203.0.113.20", links: [reality], doors: ["REALITY"]),
        ])
        let lv = store.servers(of: src.id)[0]
        let moved = try store.assign(own.id, server: lv.id)
        XCTAssertEqual(moved.id, own.id, "the browser data (its folder is the profile's id) stays")
        XCTAssertEqual(moved.name, "LV-2", "a profile called after its server takes the new server's name")
        XCTAssertEqual(moved.links, lv.links)
        XCTAssertNil(moved.exitIPv4, "a subscription's server proves its exit first")
        XCTAssertEqual(store.ownServers.count, 1, "the old server stays in the catalog")
        try store.rename(own.id, to: "Работа")
        let back = try store.assign(own.id, server: own.serverID!)
        XCTAssertEqual(back.name, "Работа", "a name the person gave stays")
        XCTAssertThrowsError(try store.assign(store.direct!.id, server: lv.id), "«Напрямую» has no server")
        XCTAssertNil(try store.remove(store.direct!.id), "«Напрямую» cannot be removed")
        // A new key for the stored server is only merged (tried) until its exit is seen.
        let candidate = store.merged(ServerProfile(name: "", links: [reality], exitIPv4: nil, origin: .imported), updating: own.id)
        XCTAssertEqual(candidate.id, own.id)
        XCTAssertEqual(candidate.name, "Работа")
        XCTAssertEqual(store.profile(own.id)?.links, [hop], "nothing is saved by merging")
    }

    func testCountryIsWhatMostServicesSayAndGoogleIsShownApart() {
        func a(_ s: String, _ c: String, _ z: String? = nil) -> Region.Answer { .init(source: s, country: c, zone: z) }
        let helsinki = Region.decide([
            a("ipinfo", "FI", "Europe/Helsinki"), a("ipwho.is", "FI", "Europe/Helsinki"), a("MaxMind", "US", "America/Chicago"),
            a("IP2Location", "FI"), a("Cloudflare", "FI"), a("Apple", "FI"), a("Google", "GB"),
        ])
        XCTAssertEqual(helsinki?.country, "FI")
        XCTAssertEqual(helsinki?.votes, 5)
        XCTAssertEqual(helsinki?.total, 7)
        XCTAssertEqual(helsinki?.zone, "Europe/Helsinki")
        XCTAssertEqual(helsinki?.google, "GB")
        XCTAssertNil(Region.decide([a("ipinfo", "FI"), a("Apple", "FI")]), "two answers are not a majority of anything")
        // Review regression test: one vote of three, or two against two, decides nothing, in any order.
        for order in [["FI", "GB", "US"], ["US", "GB", "FI"], ["GB", "FI", "US"]] {
            XCTAssertNil(Region.decide(zip(["ipinfo", "Google", "MaxMind"], order).map { a($0, $1) }), "\(order)")
        }
        let split = [a("ipinfo", "FI"), a("Apple", "FI"), a("MaxMind", "US"), a("IP2Location", "US"), a("Google", "GB")]
        XCTAssertNil(Region.decide(split))
        XCTAssertEqual(Region.tally(split), "FI 2 · US 2 · GB 1")
        XCTAssertEqual(Region.tally([a("ipinfo", "FI")]), "1/7")
        XCTAssertEqual(Region.decide([a("MaxMind", "US"), a("IP2Location", "US"), a("Apple", "FI")])?.zone, "America/New_York")
        XCTAssertEqual(Region.answer("Google", Data(#")]}'\n[["en-GB","GB",null,"203.0.113.10"]]"#.utf8))?.country, "GB")
        XCTAssertEqual(Region.answer("Cloudflare", Data("fl=1\nip=203.0.113.10\nloc=FI\ntls=TLSv1.3\n".utf8))?.country, "FI")
        XCTAssertTrue(LocalGate.witnessHosts.contains("www.youtube.com:443"), "the gate lets the location services through")
        XCTAssertFalse(LocalGate.witnessHosts.contains("ipapi.co:443"))
    }

    func testDirectGoesTheMacsWayButNeverLocalAndServersNever() throws {
        let json = try XrayEngine.directConfiguration(user: "u", password: "p", port: 10808)
        let o = try JSONSerialization.jsonObject(with: Data(json.utf8)) as! [String: Any]
        let outbounds = o["outbounds"] as! [[String: Any]]
        XCTAssertEqual(outbounds.map { $0["protocol"] as! String }, ["freedom", "blackhole"])
        let finals = (outbounds[0]["settings"] as! [String: Any])["finalRules"] as! [[String: Any]]
        XCTAssertTrue(finals.contains { ($0["network"] as? String) == "udp" }, "QUIC and STUN stay closed")
        XCTAssertTrue(XrayEngine.localCIDRs.contains("192.168.0.0/16"))
        XCTAssertFalse(XrayEngine.localCIDRs.contains("198.18.0.0/15"), "fake-IP answers of a VPN app must open")
        let server = try XrayEngine.configuration(links: [hop], user: "u", password: "p", doorPorts: [1])
        XCTAssertFalse(server.contains("freedom"), "a server profile never goes the Mac's own way")
        XCTAssertEqual(AccessKey.kind(of: "trojan://p@h:443#T"), "TCP")
        XCTAssertEqual(AccessKey.kind(of: "hysteria2://p@h:443#H"), "UDP")
        XCTAssertEqual(ServerProfile.doorNames([reality, hop]), ["REALITY", "HOP"])
    }

    func testKitReadsSubscriptionsAndKeys() throws {
        let yaml = """
            proxies:
              - {name: FI-1 HOP, type: hysteria2, server: 203.0.113.10, port: 443, password: \(user), sni: example.com}
              - {name: FI-1 XHTTP, type: vless, server: 203.0.113.10, port: 443, uuid: \(user), tls: true, servername: example.com, network: xhttp, xhttp-opts: {path: /x}}
              - {name: plain, type: http, server: 203.0.113.11, port: 8080}
            """
        let found = try Kit.servers(yaml)
        XCTAssertEqual(found.servers.count, 1, "one host, its UDP and TCP doors together; plain HTTP is not a server")
        XCTAssertEqual(found.servers[0].links.count, 2)
        XCTAssertThrowsError(try Kit.servers("hello"))
        XCTAssertTrue(Kit.agent("https://sub.example/stash.yaml").hasPrefix("Stash/"))
        XCTAssertNotNil(Subscriptions.link(" https://sub.example/s/abc "))
        XCTAssertNil(Subscriptions.link("http://sub.example/s"))
        XCTAssertEqual(
            Subscriptions.title("base64:" + Data("Семья".utf8).base64EncodedString(), disposition: nil, url: URL(string: "https://x.example")!),
            "Семья")
        XCTAssertEqual(Subscriptions.hours("0"), 12)
        let p256 = P256.Signing.PrivateKey()
        let read = try Kit.sshKey(p256.pemRepresentation, passphrase: "")
        XCTAssertEqual(read.kind, "ECDSA P-256")
        XCTAssertTrue(read.fingerprint.hasPrefix("SHA256:"))
        XCTAssertThrowsError(try Kit.sshKey("not a key", passphrase: ""))
    }

    /// Real gateway and tunnel core. A lost binding must close even a previously working Direct path.
    @MainActor
    func testLostServerClosesDirectAndKeepsRetriesBlocked() async throws {
        var library = ProfileStore.Library()
        let missing = UUID(), protectedID = UUID(), directID = UUID()
        library.profiles = [
            .init(id: protectedID, name: "Protected", server: missing, created: Date()),
            .init(id: directID, name: "Direct", server: nil, created: Date()),
        ]
        let vault = MemoryVault()
        let original = try JSONEncoder().encode(library)
        vault.data = original
        let store = ProfileStore(vault: vault)
        let suite = "IPSurf.RouteTests." + UUID().uuidString
        let preferences = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { preferences.removePersistentDomain(forName: suite) }
        let controller = TunnelController(
            store: store, region: Region(defaults: preferences), log: ConnectionLog(file: nil, heading: "Test"))
        let ready = expectation(description: "Local gateway")
        controller.boot(preferredPort: nil) { if case .success = $0 { ready.fulfill() } }
        defer { controller.activate(nil) }
        await fulfillment(of: [ready], timeout: 8)
        let gate = controller.gate
        gate.holdLimit = 0.1
        let port = try XCTUnwrap(gate.port?.rawValue)
        func checkBrowser(_ id: UUID, expecting code: Int) async throws {
            let credential = gate.browserCredential(for: id)
            let auth = LocalGate.basic(credential.user, credential.password)
            let client = Client(port: port)
            defer { client.close() }
            // Only exercise admission. This loopback destination is also blocked by the direct core.
            let request = "CONNECT 127.0.0.1:9 HTTP/1.1\r\nHost: 127.0.0.1:9\r\nProxy-Authorization: \(auth)\r\n\r\n"
            client.send(Data(request.utf8))
            let head = await client.receiveHead()
            XCTAssertTrue(head.hasPrefix("HTTP/1.1 \(code) "))
        }
        func settle() async throws {
            for _ in 0..<250 {
                guard controller.status == .starting else { return }
                try await Task.sleep(nanoseconds: 20_000_000)
            }
        }
        for _ in 0..<2 {
            controller.activate(directID)
            try await settle()
            XCTAssertEqual(controller.status, .direct)
            XCTAssertTrue(controller.isOpen)
            XCTAssertEqual(controller.gate.verifiedPorts().count, 1)
            try await checkBrowser(directID, expecting: 200)
            for _ in 0..<2 {
                controller.activate(protectedID)
                XCTAssertFalse(controller.isOpen)
                try await settle()
                XCTAssertEqual(controller.status, .failed(Notice("profiles.chooseServer")))
                try await checkBrowser(protectedID, expecting: 503)
                XCTAssertNil(XrayEngine.current)
                XCTAssertTrue(controller.gate.verifiedPorts().isEmpty)
                XCTAssertFalse(controller.isOpen)
            }
        }
    }
}
