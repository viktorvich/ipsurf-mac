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
    /// What a pasted text is (a key, a list, a subscription link).
    case previewImport(String)
    case previewKey(String)
    case addKey(String, update: UUID?)
    /// «Replace anyway»: the key that did not verify on trial becomes the profile's key.
    case replaceKey(UUID)
    /// One server of a pasted list, by its host: a new profile through it.
    case addChoice(String, host: String)
    /// Fetch a subscription through the proven exit (or this Mac's own way when the person agreed).
    case addSubscription(String, deviceWay: Bool)
    case refreshSource(UUID, deviceWay: Bool)
    case renameSource(UUID, String)
    case removeSource(UUID)
    /// The profile goes out through this server from now on (its browser data stays).
    case assign(UUID, server: UUID)
    /// A new profile (its own browser) through this server.
    case newProfile(server: UUID, name: String)
    case renameServer(UUID, String)
    case removeServer(UUID)
    /// This Mac's own SSH public key line, to add at a hoster.
    case deviceKey
    /// A private key file's type and fingerprint, read with its passphrase.
    case readSSHKey(String, passphrase: String)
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
    /// IPSurf's own update: what the route service knows; a check of the feed now; the package's download. Through the
    /// proven exit; this Mac's own way only when the person agreed (`deviceWay`).
    case updateStatus
    case checkUpdate(deviceWay: Bool)
    case downloadUpdate(deviceWay: Bool)
}

enum RouteReply: Codable {
    case done
    case profiles(ProfileList)
    case session(SessionInfo)
    case confirmed(Bool)
    case keyPreview(KeyPreview)
    case importPreview(ImportPreview)
    case source(SourceSummary)
    case profile(ProfileSummary)
    case installed(ProfileSummary, warnings: [InstallProgress.Kind])
    case text(String)
    case devices([String])
    case failed(Notice)
    case installFailed(InstallFailure)
    case update(UpdateStatus)
}

enum RouteEvent: Codable {
    case snapshot(RouteSnapshot)
    case profiles(ProfileList)
    case installProgress(InstallProgress)
    /// A new key tried for a stored profile did not reach its exit; the saved access went on.
    case keyTrialFailed(KeyTrialFailure)
    /// The filter is gone: the browser must stop at once.
    case filterLost
    case update(UpdateStatus)
}

enum Wire {
    static func encode<T: Encodable>(_ value: T) -> Data { (try? JSONEncoder().encode(value)) ?? Data() }
    static func decode<T: Decodable>(_ type: T.Type, from data: Data) -> T? { try? JSONDecoder().decode(type, from: data) }
}
