import Foundation

/// The app asks its route service (an XPC service inside the app). Requests, replies and events
/// are JSON-encoded Swift values, so the XPC interface itself stays two methods.
@objc(IPSurfRouteService) protocol RouteServiceXPC {
    func send(_ request: Data, reply: @escaping (Data) -> Void)
}

@objc(IPSurfRouteEvents) protocol RouteEventsXPC {
    func receive(_ event: Data)
}

enum RouteRequest: Codable {
    case profiles
    /// Start the gate and the tunnel for this profile and register the gate with the filter.
    /// `preferredPort`: the port the browser already uses (the service was restarted).
    case openSession(profile: UUID, preferredPort: Int?)
    /// The app tried to reach the probe port; `reached` = the connection went through.
    case confirmGuard(reached: Bool)
    case retry
    case acceptExit(String)
    case sleepChanged(asleep: Bool)
    case previewKey(String)
    case addKey(String, update: UUID?)
    case rename(UUID, String)
    case duplicate(UUID, name: String)
    case remove(UUID)
    case accessKey(UUID)
    case install(InstallRequest)
    case devices(UUID)
    case addDevice(UUID, name: String)
    case revokeDevice(UUID, name: String)
    case connectionLog
    case clearLog
}

enum RouteReply: Codable {
    case done
    case profiles(ProfileList)
    case session(SessionInfo)
    case confirmed(Bool)
    case keyPreview(KeyPreview)
    case profile(ProfileSummary)
    case installed(ProfileSummary, warnings: [InstallProgress.Kind])
    case text(String)
    case devices([String])
    case failed(Notice)
    case installFailed(InstallFailure)
}

enum RouteEvent: Codable {
    case snapshot(RouteSnapshot)
    case profiles(ProfileList)
    case installProgress(InstallProgress)
    /// The filter is gone: the browser must stop at once.
    case filterLost
}

enum Wire {
    static func encode<T: Encodable>(_ value: T) -> Data { (try? JSONEncoder().encode(value)) ?? Data() }
    static func decode<T: Decodable>(_ type: T.Type, from data: Data) -> T? { try? JSONDecoder().decode(type, from: data) }
}
