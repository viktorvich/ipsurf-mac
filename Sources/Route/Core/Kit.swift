import Crypto
import Foundation
import LibXray
import NIOSSH
import Security

/// Kit (Kit/, the Go part IPSurf for iPhone, Mac and Android share), linked into LibXray beside the core: a
/// subscription or a pasted text as servers, the User-Agent a subscription server needs, SSH keys in every common
/// format. It never logs keys or links.
enum Kit {
    struct Found {
        let format: String
        let servers: [ProfileStore.Choice]
        let skipped: Int
    }

    /// Servers in a subscription document or a pasted text (mihomo/Clash or Stash YAML, Xray JSON, Base64, share
    /// links): only those the app can reach with encryption to the server, each as the links of one host.
    static func servers(_ text: String) throws -> Found {
        var error: NSError?
        let json = IpsurfkitServers(text, &error)
        if error != nil { throw Notice("kit.none") }
        guard let o = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any],
            let list = o["servers"] as? [[String: Any]]
        else { throw Notice("kit.none") }
        var out: [ProfileStore.Choice] = []
        for s in list {
            guard let host = s["host"] as? String, let links = s["links"] as? [String], !links.isEmpty,
                (try? XrayEngine.validate(links: links)) != nil
            else { continue }
            out.append(
                .init(
                    name: (s["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? host, host: host, links: links,
                    doors: s["doors"] as? [String] ?? []))
        }
        guard !out.isEmpty else { throw Notice("kit.none") }
        return Found(
            format: o["format"] as? String ?? "", servers: out,
            skipped: (o["skipped"] as? Int ?? 0) + list.count - out.count)
    }

    /// The User-Agent the subscription at `url` answers its full document to.
    static func agent(_ url: String) -> String { IpsurfkitSubscriptionAgent(url) + " (IPSurf)" }

    struct SSHKey {
        let key: NIOSSHPrivateKey
        /// «Ed25519», «ECDSA P-256»…
        let kind: String
        let fingerprint: String
    }

    /// A private key a person has: OpenSSH (encrypted too), PEM PKCS#1/PKCS#8/SEC1 (encrypted too), PuTTY .ppk.
    /// Ed25519 and ECDSA P-256/384/521 log in; RSA is read but swift-nio-ssh has no RSA client keys.
    static func sshKey(_ text: String, passphrase: String) throws -> SSHKey {
        var error: NSError?
        let json = IpsurfkitSSHKey(text, passphrase, &error)
        if let error {
            throw Notice(error.localizedDescription.contains("passphrase") ? "sshkey.passphrase" : "sshkey.invalid")
        }
        guard let o = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any],
            let type = o["type"] as? String, let raw = (o["private"] as? String).flatMap({ Data(base64Encoded: $0) })
        else { throw Notice("sshkey.invalid") }
        let fingerprint = o["fingerprint"] as? String ?? ""
        let key: NIOSSHPrivateKey
        let kind: String
        do {
            switch type {
            case "ssh-ed25519": (key, kind) = (NIOSSHPrivateKey(ed25519Key: try .init(rawRepresentation: raw)), "Ed25519")
            case "ecdsa-sha2-nistp256": (key, kind) = (NIOSSHPrivateKey(p256Key: try .init(rawRepresentation: raw)), "ECDSA P-256")
            case "ecdsa-sha2-nistp384": (key, kind) = (NIOSSHPrivateKey(p384Key: try .init(rawRepresentation: raw)), "ECDSA P-384")
            case "ecdsa-sha2-nistp521": (key, kind) = (NIOSSHPrivateKey(p521Key: try .init(rawRepresentation: raw)), "ECDSA P-521")
            case "ssh-rsa": throw Notice("sshkey.rsa")
            default: throw Notice("sshkey.invalid")
            }
        } catch let notice as Notice {
            throw notice
        } catch {
            throw Notice("sshkey.invalid")
        }
        return SSHKey(key: key, kind: kind, fingerprint: fingerprint)
    }
}

/// This Mac's own SSH key for logging in to a new server: made once, kept in this user's login Keychain (never
/// iCloud), its public line given to the hoster (or the server's authorized_keys) so the app can install a server
/// without its password.
enum DeviceIdentity {
    private static let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "app.ipsurf.mac.devicekey",
        kSecAttrAccount as String: "ssh-ed25519", kSecAttrSynchronizable as String: false,
    ]

    static func signingKey() throws -> Curve25519.Signing.PrivateKey {
        var read = query
        read[kSecReturnData as String] = true
        var out: CFTypeRef?
        if SecItemCopyMatching(read as CFDictionary, &out) == errSecSuccess, let data = out as? Data,
            let stored = try? Curve25519.Signing.PrivateKey(rawRepresentation: data)
        {
            return stored
        }
        let made = Curve25519.Signing.PrivateKey()
        var add = query
        add[kSecValueData as String] = made.rawRepresentation
        add[kSecAttrLabel as String] = "IPSurf for Mac SSH"
        SecItemDelete(query as CFDictionary)
        let status = SecItemAdd(add as CFDictionary, nil)
        guard status == errSecSuccess else { throw Notice("keychain.write", detail: "\(status)") }
        return made
    }

    /// «ssh-ed25519 AAAA… ipsurf-mac»
    static func publicLine() throws -> String {
        String(openSSHPublicKey: NIOSSHPrivateKey(ed25519Key: try signingKey()).publicKey) + " ipsurf-mac"
    }
}
