import Foundation
import Network

/// One server: the share links of its masked kinds and, if this Mac installed it, the access to
/// manage it. Every outbound of a profile ends on the same machine, so switching between its kinds
/// never changes the exit address. Each profile is a separate browser with its own website data.
struct ServerProfile: Codable, Identifiable, Equatable {
    enum Origin: String, Codable { case installed, imported }

    var id = UUID()
    /// The person's own name; empty = shown by the exit's country.
    var name: String
    /// Share links (hy2:// = HOP over UDP, vless:// = XHTTP over TCP). They contain credentials, so
    /// the whole profile list lives only in the Keychain.
    var links: [String]
    /// The exit address the browser must see before any website opens. Installed servers report it;
    /// imported keys without one pin the first verified address.
    var exitIPv4: String?
    var origin: Origin
    var created = Date()
    var management: Management?

    struct Management: Codable, Equatable {
        var host: String
        var port: Int
        var user: String
        var hostKey: String  // OpenSSH public host key, pinned on first install
        var privateKeyPEM: String  // this Mac's own ed25519 key, added to authorized_keys
        var device: String  // this Mac's credential name on the server
    }

    func isolatedCopy(named name: String) -> ServerProfile {
        ServerProfile(name: name, links: links, exitIPv4: exitIPv4, origin: .imported)
    }

    var kinds: [String] { links.compactMap(AccessKey.kind(of:)) }

    /// Normalized dial endpoints of the share links (distinct from the exit address).
    var dialHosts: Set<String> { Set(links.compactMap { AccessKey.Link($0)?.host }) }

    /// The name the person sees as their own: empty when it is only an address.
    var ownName: String {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        return IPv4Address(trimmed) != nil || trimmed == management?.host ? "" : trimmed
    }
}
