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

/// A server profile as the app sees it: never its keys.
struct ProfileSummary: Codable, Equatable, Identifiable {
    var id: UUID
    /// The person's own name; empty when the stored name is only an address (the app then shows
    /// the exit's country).
    var name: String
    var exitIPv4: String?
    var country: String?
    var zone: String?
    /// "UDP", "TCP": the masked kinds of the key.
    var kinds: [String]
    /// The SSH address, port and user of a server this app installed and can manage.
    var managedHost: String?
    var managedPort: Int?
    var managedUser: String?
    /// This Mac's own device name on that server.
    var managedDevice: String?
}

struct ProfileList: Codable, Equatable {
    var profiles: [ProfileSummary]
    var activeID: UUID?
    /// The stored servers could not be read: nothing may be written until that is fixed.
    var problem: Notice?
}

/// Why the exit is being checked again.
enum RouteIssue: Codable, Equatable {
    case noReply(kinds: [String], websiteResponded: Bool)
    case noAgreement
    case localGateway
}

enum RouteStatus: Codable, Equatable {
    case idle
    case starting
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

    static let idle = RouteSnapshot(profile: nil, status: .idle, admittedExit: nil, offline: false, proof: "", checkedAt: nil)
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
    /// A stored profile this key would update instead of adding a new one.
    var existing: ProfileSummary?
}

struct InstallRequest: Codable, Equatable {
    var host: String
    var port: Int
    var user: String
    var password: String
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
