import Foundation
import Security

/// Where the encoded profile list lives.
protocol ProfileVault {
    /// nil when nothing is stored yet; throws when it exists but cannot be read.
    func load() throws -> Data?
    func save(_ data: Data) throws
}

/// The login Keychain of this Mac's user: never iCloud, never a file of the app. The item's access
/// list names the route service's signature, so no other program reads it without asking.
struct KeychainVault: ProfileVault {
    var service = "app.ipsurf.mac.profiles"
    private let account = "v1"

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
}

/// The server profiles with their credentials. Used on the main queue.
final class ProfileStore {
    private let vault: ProfileVault
    private(set) var profiles: [ServerProfile] = []
    /// Set while the stored list cannot be read: nothing is ever written over it.
    private(set) var problem: Notice?

    init(vault: ProfileVault) {
        self.vault = vault
        reload()
    }

    func reload() {
        do {
            if let data = try vault.load() {
                do {
                    var seen = Set<UUID>()
                    profiles = try JSONDecoder().decode([ServerProfile].self, from: data).filter { seen.insert($0.id).inserted }
                } catch {
                    profiles = []
                    problem = Notice("keychain.read", detail: "decode")
                    return
                }
            } else {
                profiles = []
            }
            problem = nil
        } catch {
            profiles = []
            problem = (error as? Notice) ?? Notice("keychain.read", detail: error.localizedDescription)
        }
    }

    func profile(_ id: UUID) -> ServerProfile? { profiles.first { $0.id == id } }

    /// Match an existing profile for a safe in-place update:
    /// 1. the same profile id;
    /// 2. identical non-empty share links;
    /// 3. the same exit address, only when the dial endpoints also intersect (two distinct servers
    ///    behind a shared NAT exit address never silently overwrite each other).
    func existing(for profile: ServerProfile, preferring preferred: UUID? = nil) -> ServerProfile? {
        if let same = profiles.first(where: { $0.id == profile.id }) { return same }
        if !profile.links.isEmpty {
            let exact = profiles.filter { Set($0.links) == Set(profile.links) }
            if !exact.isEmpty { return exact.first { $0.id == preferred } ?? exact.first }
        }
        guard let exit = profile.exitIPv4 else { return nil }
        let newHosts = profile.dialHosts
        let sameServer = profiles.filter { candidate in
            guard candidate.exitIPv4 == exit else { return false }
            let oldHosts = candidate.dialHosts
            if !newHosts.isEmpty && !oldHosts.isEmpty { return !newHosts.isDisjoint(with: oldHosts) }
            return newHosts.isEmpty && oldHosts.isEmpty
        }
        return sameServer.first { $0.id == preferred } ?? sameServer.first
    }

    /// Adds or updates a profile (`updating` pins the target the person chose). Management access
    /// is kept only while the updated links still dial the managed host. An update keeps the stored
    /// name unless `renaming` (the name the person just typed is part of the same write).
    @discardableResult
    func upsert(_ profile: ServerProfile, updating target: UUID? = nil, renaming: Bool = false) throws -> ServerProfile {
        try ensureWritable()
        var list = profiles
        var stored = profile
        let old = target.flatMap { id in list.first { $0.id == id } } ?? existing(for: profile)
        if let old, let i = list.firstIndex(where: { $0.id == old.id }) {
            if old.id != profile.id {
                stored.id = old.id
                if !renaming { stored.name = old.name }  // the person's own name stays
                stored.created = old.created
                if stored.exitIPv4 == nil { stored.exitIPv4 = old.exitIPv4 }
                if stored.management == nil, let management = old.management,
                    stored.dialHosts.contains(management.host.lowercased())
                {
                    stored.management = management
                }
            }
            list[i] = stored
        } else {
            list.append(stored)
        }
        try save(list)
        return stored
    }

    /// Always a brand-new profile with its own browser data, even for a server already stored.
    @discardableResult
    func add(_ profile: ServerProfile) throws -> ServerProfile {
        try ensureWritable()
        var fresh = profile
        if profiles.contains(where: { $0.id == fresh.id }) { fresh.id = UUID() }
        try save(profiles + [fresh])
        return fresh
    }

    /// Only the server access, with a fresh browser identity: no website data and no SSH key.
    @discardableResult
    func duplicate(_ id: UUID, name: String) throws -> ServerProfile {
        try ensureWritable()
        guard let source = profile(id) else { throw Notice("profiles.missing") }
        var unique = name
        var suffix = 2
        while profiles.contains(where: { $0.name == unique }) {
            unique = "\(name) \(suffix)"
            suffix += 1
        }
        let copy = source.isolatedCopy(named: unique)
        try save(profiles + [copy])  // deliberately not upsert: equal credentials must not merge copies
        return copy
    }

    func rename(_ id: UUID, to name: String) throws {
        try ensureWritable()
        var list = profiles
        guard let i = list.firstIndex(where: { $0.id == id }) else { throw Notice("profiles.missing") }
        list[i].name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        try save(list)
    }

    func remove(_ id: UUID) throws {
        try ensureWritable()
        try save(profiles.filter { $0.id != id })
    }

    /// Fail closed: an unreadable or corrupted item is never overwritten.
    private func ensureWritable() throws {
        if problem != nil { reload() }
        if let problem { throw problem }
    }

    private func save(_ list: [ServerProfile]) throws {
        try vault.save(try JSONEncoder().encode(list))
        profiles = list
    }
}
