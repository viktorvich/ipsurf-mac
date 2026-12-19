import Foundation
import Network

/// A profile as the route service uses it: the browser (its id, name and browser data on this Mac) joined with the
/// server it goes out through (links, proven exit, management). Several profiles can share one server; a profile's
/// server can change while its data stays (ProfileStore keeps them apart). «Напрямую» is the profile without a
/// server: this Mac's own way. Every outbound of a server ends on the same machine, so its kinds share one exit.
struct ServerProfile: Codable, Identifiable, Equatable {
    enum Origin: String, Codable { case installed, imported }

    var id = UUID()
    /// The person's own name; empty = shown by the exit's country.
    var name: String
    /// Share links (hy2:// = HOP over UDP, vless:// = XHTTP or REALITY over TCP…). They contain credentials, so
    /// the whole library lives only in the Keychain.
    var links: [String]
    /// The exit address the browser must see before any website opens. Installed servers report it; imported keys
    /// and subscriptions pin the first verified address.
    var exitIPv4: String?
    var origin: Origin
    var created = Date()
    var management: Management?
    /// The server this profile goes out through (nil for a key not stored yet, and for «Напрямую»).
    var serverID: UUID?
    /// That server's own name (as the person or its subscription calls it).
    var serverName: String?
    /// «Напрямую»: no server, this Mac's own way.
    var direct: Bool?

    struct Management: Codable, Equatable {
        var host: String
        var port: Int
        var user: String
        var hostKey: String  // OpenSSH public host key, pinned on first install
        var privateKeyPEM: String  // this Mac's own ed25519 key, added to authorized_keys
        var device: String  // this Mac's credential name on the server
    }

    var isDirect: Bool { direct == true }

    var kinds: [String] { links.map(AccessKey.kind(of:)) }

    /// Normalized dial endpoints of the share links (distinct from the exit address).
    var dialHosts: Set<String> { Set(links.compactMap { AccessKey.Link($0)?.host }) }

    /// The name the person sees as their own: empty when it is only an address.
    var ownName: String {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        return IPv4Address(trimmed) != nil || trimmed == management?.host ? "" : trimmed
    }

    /// A server's own entry seen as a profile (sharing its access, managing its devices).
    static func of(_ s: Server) -> ServerProfile {
        ServerProfile(
            id: s.id, name: s.name, links: s.links, exitIPv4: s.exitIPv4, origin: s.origin, created: s.created,
            management: s.management, serverID: s.id, serverName: s.name, direct: nil)
    }

    /// What each door is called in the app: HOP, XHTTP, REALITY, TLS, gRPC, WS, SS…
    static func doorNames(_ links: [String]) -> [String] {
        links.map { link in
            guard let parsed = AccessKey.Link(link) else { return "?" }
            switch parsed.scheme {
            case "hy2", "hysteria2", "hysteria": return "HOP"
            case "tuic": return "TUIC"
            case "ss": return "SS"
            default:
                switch parsed.query["type"]?.lowercased() ?? "" {
                case "xhttp", "splithttp": return "XHTTP"
                case "grpc": return "gRPC"
                case "ws": return "WS"
                case "httpupgrade": return "HTTPUpgrade"
                default: return parsed.query["security"]?.lowercased() == "reality" ? "REALITY" : "TLS"
                }
            }
        }
    }
}

/// Where a profile's connections leave: the person's own server (installed by this app or added by key) or a server
/// of a subscription. Kept in the Keychain with the profiles (its links hold credentials).
struct Server: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var links: [String]
    /// The exit address sites see, proven by the app (installed servers report it; others pin the first proven one).
    var exitIPv4: String?
    var origin: ServerProfile.Origin
    var management: ServerProfile.Management?
    /// The subscription it came from (nil: the person's own).
    var source: UUID?
    /// The subscription no longer lists it; it stays while a profile goes out through it.
    var gone: Bool?
    var created = Date()
    /// Its doors as its subscription names them (Kit).
    var doors: [String]?

    var doorNames: [String] { doors ?? ServerProfile.doorNames(links) }
    var host: String? { links.lazy.compactMap { AccessKey.Link($0)?.host }.first }
}

/// A subscription: an https link to a list of servers its owner keeps current (Stash, Clash/mihomo, v2rayNG, Xray).
/// Fetched through the active profile's proven exit; refreshed after the interval its owner gives.
struct Source: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var url: String
    var hours: Int
    var updated: Date?
    var tried: Date?
    var error: String?
}
