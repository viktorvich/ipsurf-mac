import Foundation

/// Bundle identifiers and code-signing requirements shared by the app, its route service and
/// its network filter. The team identifier comes from the signed bundle's Info.plist.
enum Identifiers {
    static let app = "app.ipsurf.mac"
    /// Chromium's helper apps (renderer, GPU, network and other utility processes).
    static let helperPrefix = "app.ipsurf.mac.helper"
    static let route = "app.ipsurf.mac.route"
    static let filter = "app.ipsurf.mac.filter"
    static let testBundle = "app.ipsurf.mac.tests"

    static var team: String { Bundle.main.object(forInfoDictionaryKey: "IPSurfTeam") as? String ?? "" }

    /// The network filter's XPC name. It starts with the filter's app group (macOS requires that) and
    /// ends with the filter's build number: after a replacement macOS keeps the old filter's name
    /// registered until a restart, and a new filter on the same name gets «Operation not permitted»
    /// for its listener, so the browser could never start (Apple's FB17032197; measured on a Mac
    /// with SIP on, 04.12.2026). One setting in Config/Version.xcconfig builds both sides: the filter
    /// reads its NEMachServiceName (what launchd knows), the route service its IPSurfFilterService.
    static var filterService: String {
        if let provider = Bundle.main.object(forInfoDictionaryKey: "NetworkExtension") as? [String: Any],
            let name = provider["NEMachServiceName"] as? String
        {
            return name
        }
        return Bundle.main.object(forInfoDictionaryKey: "IPSurfFilterService") as? String ?? ""
    }

    /// «Signed by our team, with exactly this identifier»: for XPC peers.
    static func requirement(_ identifier: String, team: String = Identifiers.team) -> String {
        "anchor apple generic and identifier \"\(identifier)\" and certificate leaf[subject.OU] = \"\(team)\""
    }

    static func isBrowser(_ identifier: String) -> Bool {
        identifier == app || identifier == helperPrefix || identifier.hasPrefix(helperPrefix + ".")
    }
}
