import Foundation
import Security

/// Where an encoded library lives.
protocol ProfileVault {
    /// nil when nothing is stored yet; throws when it exists but cannot be read.
    func load() throws -> Data?
    func save(_ data: Data) throws
    func delete()
}

/// The login Keychain of this Mac's user: never iCloud, never a file of the app. The item's access
/// list names the route service's signature, so no other program reads it without asking.
struct KeychainVault: ProfileVault {
    var service = "app.ipsurf.mac.profiles"
    /// "v2": profiles, servers and subscriptions (0.2.18); "v1": profiles that carried their server (until 0.2.17).
    var account = "v2"

    private var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
            kSecAttrAccount as String: account, kSecAttrSynchronizable as String: false,
        ]
    }

    func load() throws -> Data? {
        var read = query
        read[kSecReturnData as String] = true
        var out: CFTypeRef?
        let status = SecItemCopyMatching(read as CFDictionary, &out)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = out as? Data else {
            throw Notice("keychain.read", detail: "\(status)")
        }
        return data
    }

    func save(_ data: Data) throws {
        var add = query
        add[kSecValueData as String] = data
        add[kSecAttrLabel as String] = "IPSurf for Mac servers"
        var status = SecItemAdd(add as CFDictionary, nil)
        if status == errSecDuplicateItem {
            status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        }
        guard status == errSecSuccess else { throw Notice("keychain.write", detail: "\(status)") }
    }

    func delete() { SecItemDelete(query as CFDictionary) }
}

/// Profiles, servers and subscriptions with their credentials. Used on the main queue.
///
/// A profile is a browser (its website data, tabs, bookmarks, history and clock) going out through one server;
/// servers are the person's own (installed or added by key) and those of subscriptions. One profile, «Напрямую»,
/// always exists and has no server: this Mac's own way. Until 0.2.17 a profile kept its server inside it (Keychain
/// item "v1"); it moves out once, under the same id, and the old item goes.
final class ProfileStore {
    /// What the Keychain item holds.
    struct Library: Codable, Equatable {
        struct Entry: Codable, Equatable {
            var id: UUID
            var name: String
            /// nil: «Напрямую».
            var server: UUID?
            var created: Date
        }
        var profiles: [Entry] = []
        var servers: [Server] = []
        var sources: [Source] = []
    }

    /// One server of a subscription or a pasted list, as Kit read it.
    struct Choice: Equatable {
        let name: String
        let host: String
        let links: [String]
        let doors: [String]
    }

    private let vault: ProfileVault
    private let legacy: ProfileVault?
    private(set) var library = Library()
    /// Set while the stored library cannot be read: nothing is ever written over it.
    private(set) var problem: Notice?

    /// Every profile joined with its server, in the order they were made.
    var profiles: [ServerProfile] { library.profiles.map(view) }
    var servers: [Server] { library.servers }
    var sources: [Source] { library.sources }
    var direct: ServerProfile? { profiles.first(where: \.isDirect) }

    /// The library of this Mac's user, and the item of 0.2.17 and before that moves into it.
    static func keychain() -> ProfileStore {
        ProfileStore(vault: KeychainVault(), legacy: KeychainVault(account: "v1"))
    }

    init(vault: ProfileVault, legacy: ProfileVault? = nil) {
        self.vault = vault
        self.legacy = legacy
        reload()
    }

    private func view(_ e: Library.Entry) -> ServerProfile {
        guard let sid = e.server, let s = library.servers.first(where: { $0.id == sid }) else {
            // Keep a broken binding visible and editable. Only an unbound profile is Direct.
            return ServerProfile(
                id: e.id, name: e.name, links: [], exitIPv4: nil, origin: .imported, created: e.created,
                management: nil, serverID: e.server, serverName: nil, direct: e.server == nil)
        }
        return ServerProfile(
            id: e.id, name: e.name, links: s.links, exitIPv4: s.exitIPv4, origin: s.origin, created: e.created,
            management: s.management, serverID: s.id, serverName: s.name, direct: nil)
    }

    func reload() {
        do {
            var loaded = try load()
            var seen = Set<UUID>()
            loaded.profiles = loaded.profiles.filter { seen.insert($0.id).inserted }
            // «Напрямую» always exists (its id names its browser data, so it is stored at once).
            if !loaded.profiles.contains(where: { $0.server == nil }) {
                loaded.profiles.append(.init(id: UUID(), name: "", server: nil, created: Date()))
                try vault.save(try JSONEncoder().encode(loaded))
            }
            library = loaded
            problem = nil
        } catch {
            library = Library()
            problem = (error as? Notice) ?? Notice("keychain.read", detail: error.localizedDescription)
        }
    }

    private func load() throws -> Library {
        var stored: Library?
        if let data = try vault.load() {
            do { stored = try JSONDecoder().decode(Library.self, from: data) } catch {
                throw Notice("keychain.read", detail: "decode")
            }
        }
        guard let legacy, let data = try legacy.load() else { return stored ?? Library() }
        let old: [ServerProfile]
        do { old = try JSONDecoder().decode([ServerProfile].self, from: data) } catch {
            throw Notice("keychain.read", detail: "decode")
        }
        // Version 1: each profile carried its server. The server moves out under the profile's id, so the profile
        // keeps its browser data and its server keeps its proven exit and management. 0.2.18 (build 41) wrote a new
        // library without looking at the old item, so a library may already exist here: the old profiles join it.
        var lib = stored ?? Library()
        var seen = Set(lib.profiles.map(\.id)).union(lib.servers.map(\.id))
        var moved: [Library.Entry] = []
        for p in old where seen.insert(p.id).inserted {
            lib.servers.append(
                Server(
                    id: p.id, name: p.name, links: p.links, exitIPv4: p.exitIPv4, origin: p.origin,
                    management: p.management, created: p.created))
            moved.append(.init(id: p.id, name: p.name, server: p.id, created: p.created))
        }
        lib.profiles.insert(contentsOf: moved, at: 0)
        if !lib.profiles.contains(where: { $0.server == nil }) {
            lib.profiles.append(.init(id: UUID(), name: "", server: nil, created: Date()))
        }
        try vault.save(try JSONEncoder().encode(lib))
        legacy.delete()
        return lib
    }

    func profile(_ id: UUID) -> ServerProfile? { profiles.first { $0.id == id } }
    func server(_ id: UUID) -> Server? { library.servers.first { $0.id == id } }

    /// Match an existing profile with a server for a safe in-place update:
    /// 1. the same profile id;
    /// 2. identical non-empty share links;
    /// 3. the same exit address, only when the dial endpoints also intersect (two distinct servers
    ///    behind a shared NAT exit address never silently overwrite each other).
    func existing(for profile: ServerProfile, preferring preferred: UUID? = nil) -> ServerProfile? {
        let all = profiles.filter { !$0.isDirect }
        if let same = all.first(where: { $0.id == profile.id }) { return same }
        if !profile.links.isEmpty {
            let exact = all.filter { Set($0.links) == Set(profile.links) }
            if !exact.isEmpty { return exact.first { $0.id == preferred } ?? exact.first }
        }
        guard let exit = profile.exitIPv4 else { return nil }
        let newHosts = profile.dialHosts
        let sameServer = all.filter { candidate in
            guard candidate.exitIPv4 == exit else { return false }
            let oldHosts = candidate.dialHosts
            if !newHosts.isEmpty && !oldHosts.isEmpty { return !newHosts.isDisjoint(with: oldHosts) }
            return newHosts.isEmpty && oldHosts.isEmpty
        }
        return sameServer.first { $0.id == preferred } ?? sameServer.first
    }

    /// A server for this access: the person's own one with exactly these links, else a new one.
    private func ownServer(for profile: ServerProfile, in next: inout Library) -> UUID {
        if let same = next.servers.first(where: { $0.source == nil && Set($0.links) == Set(profile.links) }) {
            return same.id
        }
        let server = Server(
            name: profile.name, links: profile.links, exitIPv4: profile.exitIPv4, origin: profile.origin,
            management: profile.management)
        next.servers.append(server)
        return server.id
    }

    /// Adds or updates a profile (`updating` pins the target the person chose). The access (links, exit,
    /// management) belongs to the profile's server: every profile through it gets it. Management access is kept
    /// only while the updated links still dial the managed host. An update keeps the stored name unless `renaming`
    /// (the name the person just typed is part of the same write).
    @discardableResult
    func upsert(_ profile: ServerProfile, updating target: UUID? = nil, renaming: Bool = false) throws -> ServerProfile {
        try ensureWritable()
        let (next, id) = merging(profile, updating: target, renaming: renaming)
        try save(next)
        return self.profile(id)!
    }

    /// What `upsert` would store, without storing it: the key tried before it replaces the saved one.
    func merged(_ profile: ServerProfile, updating target: UUID? = nil, renaming: Bool = false) -> ServerProfile {
        let (next, id) = merging(profile, updating: target, renaming: renaming)
        guard let entry = next.profiles.first(where: { $0.id == id }) else { return profile }
        let saved = library
        library = next
        defer { library = saved }
        return view(entry)
    }

    private func merging(_ profile: ServerProfile, updating target: UUID?, renaming: Bool) -> (Library, UUID) {
        var next = library
        let old = (target.flatMap { id in profiles.first { $0.id == id } } ?? existing(for: profile))
            .flatMap { $0.isDirect ? nil : $0 }
        guard let old, let i = next.profiles.firstIndex(where: { $0.id == old.id }),
            let sid = next.profiles[i].server, let s = next.servers.firstIndex(where: { $0.id == sid })
        else {
            let server = ownServer(for: profile, in: &next)
            let id = next.profiles.contains(where: { $0.id == profile.id }) ? UUID() : profile.id
            next.profiles.append(.init(id: id, name: profile.name, server: server, created: Date()))
            return (next, id)
        }
        if old.id == profile.id || renaming { next.profiles[i].name = profile.name }  // else the person's own name stays
        var server = next.servers[s]
        server.links = profile.links
        server.origin = profile.origin
        if let exit = profile.exitIPv4 { server.exitIPv4 = exit }
        if let m = profile.management {
            server.management = m
        } else if let m = server.management, !profile.dialHosts.contains(m.host.lowercased()) {
            server.management = nil
        }
        server.gone = nil
        next.servers[s] = server
        return (next, old.id)
    }

    /// Always a brand-new profile with its own browser data, even for a server already stored (it then goes out
    /// through that server).
    @discardableResult
    func add(_ profile: ServerProfile) throws -> ServerProfile {
        try ensureWritable()
        var next = library
        let id = next.profiles.contains(where: { $0.id == profile.id }) ? UUID() : profile.id
        let server = ownServer(for: profile, in: &next)
        next.profiles.append(.init(id: id, name: profile.name, server: server, created: Date()))
        try save(next)
        return self.profile(id)!
    }

    /// A new profile (its own browser) going out through the same server as `id`: no website data, no SSH key.
    @discardableResult
    func duplicate(_ id: UUID, name: String) throws -> ServerProfile {
        guard let source = profile(id), let server = source.serverID else { throw Notice("profiles.missing") }
        var unique = name
        var suffix = 2
        while profiles.contains(where: { $0.name == unique }) {
            unique = "\(name) \(suffix)"
            suffix += 1
        }
        return try newProfile(named: unique, server: server)
    }

    /// A new profile (its own browser) going out through this server.
    @discardableResult
    func newProfile(named name: String, server: UUID) throws -> ServerProfile {
        try ensureWritable()
        guard library.servers.contains(where: { $0.id == server }) else { throw Notice("profiles.missing") }
        var next = library
        let id = UUID()
        next.profiles.append(.init(id: id, name: name, server: server, created: Date()))
        try save(next)
        return profile(id)!
    }

    /// The profile goes out through another server from now on; its browser data, tabs and bookmarks stay. A profile
    /// still called after its server (never renamed by the person) takes the new server's name.
    @discardableResult
    func assign(_ profileID: UUID, server: UUID) throws -> ServerProfile {
        try ensureWritable()
        var next = library
        guard let i = next.profiles.firstIndex(where: { $0.id == profileID }), next.profiles[i].server != nil,
            let target = next.servers.first(where: { $0.id == server })
        else { throw Notice("profiles.missing") }
        let before = next.servers.first { $0.id == next.profiles[i].server }
        if let before, next.profiles[i].name == before.name { next.profiles[i].name = target.name }
        next.profiles[i].server = server
        try save(next)
        return profile(profileID)!
    }

    /// Profiles going out through this server.
    func users(of server: UUID) -> [ServerProfile] { profiles.filter { $0.serverID == server } }

    func rename(_ id: UUID, to name: String) throws {
        try ensureWritable()
        var next = library
        guard let i = next.profiles.firstIndex(where: { $0.id == id }) else { throw Notice("profiles.missing") }
        next.profiles[i].name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        try save(next)
    }

    /// Removes a profile; «Напрямую» stays. Its own server goes with it when no other profile uses it, as before
    /// servers were shared. Returns the removed profile.
    @discardableResult
    func remove(_ id: UUID) throws -> ServerProfile? {
        try ensureWritable()
        guard let gone = profile(id), !gone.isDirect else { return nil }
        var next = library
        next.profiles.removeAll { $0.id == id }
        if let sid = gone.serverID, !next.profiles.contains(where: { $0.server == sid }),
            next.servers.first(where: { $0.id == sid })?.source == nil
        {
            next.servers.removeAll { $0.id == sid }
        }
        try save(next)
        return gone
    }

    // MARK: servers and subscriptions

    func renameServer(_ id: UUID, to name: String) throws {
        try ensureWritable()
        var next = library
        guard let i = next.servers.firstIndex(where: { $0.id == id }) else { return }
        // Profiles called after it follow its name.
        for p in next.profiles.indices where next.profiles[p].server == id && next.profiles[p].name == next.servers[i].name {
            next.profiles[p].name = name
        }
        next.servers[i].name = name
        try save(next)
    }

    /// A server no profile uses. Returns it (its management key goes with it).
    @discardableResult
    func removeServer(_ id: UUID) throws -> Server? {
        try ensureWritable()
        guard users(of: id).isEmpty, let server = server(id) else { return nil }
        var next = library
        next.servers.removeAll { $0.id == id }
        try save(next)
        return server
    }

    /// The proven exit of a server (its first verified one, or one the person accepted).
    func setExit(_ ip: String, server id: UUID) throws {
        try ensureWritable()
        var next = library
        guard let i = next.servers.firstIndex(where: { $0.id == id }) else { return }
        next.servers[i].exitIPv4 = ip
        try save(next)
    }

    /// A subscription and its servers: new ones are added, those it no longer has go unless a profile uses them, the
    /// rest keep their id and proven exit. A refresh keeps the name the person sees; a new subscription is numbered
    /// when another already has its name. Returns the subscription.
    @discardableResult
    func setSource(_ id: UUID?, name: String, url: String, hours: Int, servers list: [Choice]) throws -> Source {
        try ensureWritable()
        var next = library
        let old = id.flatMap { id in next.sources.first { $0.id == id } }
        var source = old ?? Source(name: name, url: url, hours: hours)
        if old == nil {
            let taken = Set(next.sources.map(\.name))
            var n = 2
            while taken.contains(source.name) {
                source.name = "\(name) \(n)"
                n += 1
            }
        }
        source.url = url
        source.hours = hours
        source.updated = Date()
        source.tried = nil
        source.error = nil
        var kept: [String: UUID] = [:]  // name|host -> server
        for s in next.servers where s.source == source.id { kept[s.name + "|" + (s.host ?? "")] = s.id }
        var seen = Set<UUID>()
        for c in list {
            if let sid = kept[c.name + "|" + c.host], !seen.contains(sid),
                let i = next.servers.firstIndex(where: { $0.id == sid })
            {
                next.servers[i].links = c.links
                next.servers[i].doors = c.doors
                next.servers[i].gone = nil
                seen.insert(sid)
            } else {
                let s = Server(
                    name: c.name, links: c.links, exitIPv4: nil, origin: .imported, source: source.id, doors: c.doors)
                next.servers.append(s)
                seen.insert(s.id)
            }
        }
        for sid in kept.values where !seen.contains(sid) {
            if next.profiles.contains(where: { $0.server == sid }) {
                if let i = next.servers.firstIndex(where: { $0.id == sid }) { next.servers[i].gone = true }
            } else {
                next.servers.removeAll { $0.id == sid }
            }
        }
        if let i = next.sources.firstIndex(where: { $0.id == source.id }) {
            next.sources[i] = source
        } else {
            next.sources.append(source)
        }
        try save(next)
        return source
    }

    func sourceFailed(_ id: UUID, error: String) {
        guard let i = library.sources.firstIndex(where: { $0.id == id }), (try? ensureWritable()) != nil else { return }
        var next = library
        next.sources[i].error = error
        next.sources[i].tried = Date()
        try? save(next)
    }

    func renameSource(_ id: UUID, to name: String) throws {
        try ensureWritable()
        var next = library
        guard let i = next.sources.firstIndex(where: { $0.id == id }) else { return }
        next.sources[i].name = name
        try save(next)
    }

    /// Its servers leave the list; profiles that chose one of them keep going out through it.
    func removeSource(_ id: UUID) throws {
        try ensureWritable()
        var next = library
        for s in next.servers where s.source == id {
            if next.profiles.contains(where: { $0.server == s.id }) {
                if let i = next.servers.firstIndex(where: { $0.id == s.id }) { next.servers[i].gone = true }
            } else {
                next.servers.removeAll { $0.id == s.id }
            }
        }
        next.sources.removeAll { $0.id == id }
        try save(next)
    }

    func servers(of source: UUID) -> [Server] { library.servers.filter { $0.source == source } }
    var ownServers: [Server] { library.servers.filter { $0.source == nil } }

    /// Fail closed: an unreadable or corrupted item is never overwritten.
    private func ensureWritable() throws {
        if problem != nil { reload() }
        if let problem { throw problem }
    }

    private func save(_ next: Library) throws {
        try vault.save(try JSONEncoder().encode(next))
        library = next
    }
}
