import Foundation

/// Only IPSurf's own app may talk to the service.
final class RouteListener: NSObject, NSXPCListenerDelegate {
    private let service: RouteService

    init(_ service: RouteService) { self.service = service }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        connection.setCodeSigningRequirement(Identifiers.requirement(Identifiers.app))
        connection.exportedInterface = NSXPCInterface(with: RouteServiceXPC.self)
        connection.exportedObject = service
        connection.remoteObjectInterface = NSXPCInterface(with: RouteEventsXPC.self)
        service.attach(connection)
        connection.resume()
        return true
    }
}

let info = Bundle.main.infoDictionary ?? [:]
let version = (info["CFBundleShortVersionString"] as? String ?? "?") + " (" + (info["CFBundleVersion"] as? String ?? "?") + ")"
let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    .appendingPathComponent("IPSurf for Mac", isDirectory: true)
let heading = "IPSurf for Mac \(version) · Xray \(XrayEngine.version) · macOS \(ProcessInfo.processInfo.operatingSystemVersionString)"
let script = Bundle.main.url(forResource: "install", withExtension: "sh").flatMap { try? Data(contentsOf: $0) } ?? Data()
let service = RouteService(
    store: ProfileStore(vault: KeychainVault()), region: Region(),
    log: ConnectionLog(file: support.appendingPathComponent("connection-log.json"), heading: heading),
    installScript: script)
let delegate = RouteListener(service)
let listener = NSXPCListener.service()
listener.delegate = delegate
listener.resume()
