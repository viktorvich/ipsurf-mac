import Foundation

/// A message for the person: a localization key with its arguments, plus technical detail shown as
/// it is. The route service never localizes; the app does.
struct Notice: Codable, Equatable, Error {
    var key: String
    var arguments: [String] = []
    var detail: String = ""

    init(_ key: String, _ arguments: [String] = [], detail: String = "") {
        self.key = key
        self.arguments = arguments
        self.detail = detail
    }
}

/// A newer IPSurf for Mac named by the signed update feed of ipsurf.org.
struct UpdateOffer: Codable, Equatable {
    var version: String
    var build: Int
    var size: Int
    var sha256: String
    /// The package's path on the site, `/download/<file>`.
    var path: String
    var notesRU: String
    var notesEN: String
}

/// IPSurf's own updates as the route service sees them: what the feed offers, how far the package came, and what went
/// wrong. `package`: the downloaded package, checked (SHA-256 of the signed feed, Apple's notarized Developer ID Installer
/// of the team), ready for the person's «Install».
struct UpdateStatus: Codable, Equatable {
    var offer: UpdateOffer?
    var fraction: Double?
    var package: String?
    var problem: Notice?
    var checked: Date?
    var checking = false
}

/// A profile as the app sees it: never its keys.
struct ProfileSummary: Codable, Equatable, Identifiable {
    var id: UUID
    /// The person's own name; empty when the stored name is only an address (the app then shows
    /// the exit's country).
    var name: String
    var exitIPv4: String?
    var country: String?
    var zone: String?
    /// "UDP", "TCP": the kinds of its server's doors.
    var kinds: [String]
    /// «Напрямую»: no server, this Mac's own way.
    var direct = false
    /// The server it goes out through, and that server's own name.
    var serverID: UUID?
    var serverName: String?
    /// HOP, XHTTP, REALITY…
    var doors: [String] = []
    /// How many location services named the country, of how many that answered; Google's own view when it differs.
    var votes: Int?
    var total: Int?
    var google: String?
    /// The SSH address, port and user of a server this app installed and can manage.
    var managedHost: String?
    var managedPort: Int?
    var managedUser: String?
    /// This Mac's own device name on that server.
    var managedDevice: String?
}

/// A server (the person's own, or one of a subscription) as the app sees it: never its links.
struct ServerSummary: Codable, Equatable, Identifiable {
    var id: UUID
    var name: String
    var host: String?
    var exitIPv4: String?
    var country: String?
    var doors: [String]
    /// The subscription it came from; nil = the person's own.
    var source: UUID?
    /// Its subscription no longer lists it (it stays while a profile uses it).
    var gone: Bool
    var managedHost: String?
    var managedPort: Int?
    var managedUser: String?
    var managedDevice: String?
    /// The profiles going out through it.
    var users: [UUID]
}

/// A subscription as the app sees it: its address is a credential, only the host is shown.
struct SourceSummary: Codable, Equatable, Identifiable {
    var id: UUID
    var name: String
    var host: String
    var hours: Int
    var updated: Date?
    var error: String?
}

struct ProfileList: Codable, Equatable {
    var profiles: [ProfileSummary]
    var activeID: UUID?
    /// The stored servers could not be read: nothing may be written until that is fixed.
    var problem: Notice?
    var servers: [ServerSummary] = []
    var sources: [SourceSummary] = []
}

/// What a pasted or scanned text is: one key, a list of servers, or a subscription link.
struct ImportPreview: Codable, Equatable {
    struct Choice: Codable, Equatable {
        var name: String
        var host: String
        var doors: [String]
    }
    var key: KeyPreview?
    var list: [Choice]?
    /// A subscription: its host only.
    var subscription: String?
}

/// Why the exit is being checked again.
enum RouteIssue: Codable, Equatable {
    case noReply(kinds: [String], websiteResponded: Bool)
    case noAgreement
    case localGateway
    /// The exit is proven, not the clock pages must get: the location services did not agree on the country
    /// («FI 1 · GB 1 · US 1») or too few answered («2/7»). Pages wait.
    case zoneUnknown(String)
}

enum RouteStatus: Codable, Equatable {
    case idle
    case starting
    /// «Напрямую»: the core goes this Mac's own way; no exit to prove.
    case direct
    case verified(ip: String)
    case reconnecting(RouteIssue?)
    case mismatch(expected: String, seen: String)
    case failed(Notice)
}

struct RouteSnapshot: Codable, Equatable {
    var profile: UUID?
    var status: RouteStatus
    /// The confirmed exit address while pages may pass (also while it is being re-checked).
    var admittedExit: String?
    /// The Mac itself has no network.
    var offline: Bool
    /// What each kind answered in the last check, for the connection view.
    var proof: String
    var checkedAt: Date?
    /// A new key for this profile is being tried; the saved one stays until its exit is seen.
    var keyOnTrial = false

    static let idle = RouteSnapshot(profile: nil, status: .idle, admittedExit: nil, offline: false, proof: "", checkedAt: nil)
}

/// A new key that did not verify within its trial: the profile keeps its saved access.
struct KeyTrialFailure: Codable, Equatable {
    var profile: UUID
    var seconds: Int
}

/// What a browser needs to start behind the gate.
struct SessionInfo: Codable, Equatable {
    var proxyPort: Int
    var user: String
    var password: String
    /// A second loopback port the browser must never reach: the proof that the filter enforces.
    var probePort: Int
}

struct KeyPreview: Codable, Equatable {
    var name: String
    var exitIPv4: String?
    var kinds: [String]
    var doors: [String] = []
    /// A stored profile this key would update instead of adding a new one.
    var existing: ProfileSummary?
}

struct InstallRequest: Codable, Equatable {
    /// How the person logs in: the password, this Mac's own key (its public line added at the hoster), or their
    /// own key (its text, read from the file they chose; never stored).
    enum Login: String, Codable, CaseIterable { case password, device, key }
    var host: String
    var port: Int
    var user: String
    var password: String
    var login: Login? = nil
    var keyText: String? = nil
    var passphrase: String? = nil
    var name: String
    /// Reinstalling for this profile: it keeps its identity and browser data.
    var replacing: UUID?
    /// A host key the person confirmed after the server presented a new one.
    var trustedHostKey: String?
}

struct InstallProgress: Codable, Equatable {
    enum Kind: Codable, Equatable {
        case connecting(host: String)
        case retrying(attempt: Int)
        /// A step of the server script: number, total and its own text.
        case step(Int, of: Int, String)
        /// A warning of the server script, by code.
        case warning(String, detail: String? = nil)
    }
    var kind: Kind
}

struct InstallFailure: Codable, Equatable, Error {
    var code: String
    var detail: String
    var host: String
    /// For a changed host key: the key the server presented. Trusting it pins exactly this key.
    var presentedHostKey: String?
    var presentedFingerprint: String?
}
