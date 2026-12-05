import Foundation
import NetworkExtension

/// The XPC side of the registry: only IPSurf's route service (our team's signature) may connect.
final class RegistryListener: NSObject, NSXPCListenerDelegate {
    private let listener = NSXPCListener(machServiceName: Identifiers.filterService)

    func start() {
        listener.setConnectionCodeSigningRequirement(Identifiers.requirement(Identifiers.route))
        listener.delegate = self
        listener.resume()
    }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        let session = RegistrationSession(registry: FilterProvider.registry)
        connection.exportedInterface = NSXPCInterface(with: FilterRegistryXPC.self)
        connection.exportedObject = session
        connection.invalidationHandler = { session.close() }
        connection.interruptionHandler = { session.close() }
        connection.resume()
        return true
    }
}

private final class RegistrationSession: NSObject, FilterRegistryXPC {
    private let id = UUID()
    private let registry: PortRegistry
    private let lock = NSLock()
    private var closed = false

    init(registry: PortRegistry) { self.registry = registry }

    func register(gate: Int, probe: Int, reply: @escaping (Bool) -> Void) {
        lock.lock()
        let accepted = !closed && registry.register(owner: id, gate: gate, probe: probe)
        lock.unlock()
        reply(accepted)
    }

    func consumeProbeDenial(reply: @escaping (Bool) -> Void) { reply(registry.consumeProbeDenial(owner: id)) }

    func close() {
        lock.lock()
        defer { lock.unlock() }
        closed = true
        registry.remove(owner: id)
    }
}

autoreleasepool { NEProvider.startSystemExtensionMode() }
let registryListener = RegistryListener()
registryListener.start()
dispatchMain()
