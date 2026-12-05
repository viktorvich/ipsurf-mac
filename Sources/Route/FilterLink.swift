import Foundation

/// The route service's registration with the network filter: the gate port the browser may reach,
/// and a probe port nothing may reach. The registration lives exactly as long as this connection.
final class FilterLink {
    private var connection: NSXPCConnection?
    /// The filter process went away (stopped, disabled, replaced or crashed). Main queue.
    var onLost: (() -> Void)?

    func register(gate: Int, probe: Int, completion: @escaping (Bool) -> Void) {
        close()
        let next = NSXPCConnection(machServiceName: Identifiers.filterService)
        next.setCodeSigningRequirement(Identifiers.requirement(Identifiers.filter))
        next.remoteObjectInterface = NSXPCInterface(with: FilterRegistryXPC.self)
        let lost = { [weak self, weak next] in
            DispatchQueue.main.async {
                guard let self, let next, self.connection === next else { return }
                self.close()
                self.onLost?()
            }
        }
        next.interruptionHandler = lost
        next.invalidationHandler = lost
        connection = next
        next.resume()
        let once = Once(completion)
        let proxy = next.remoteObjectProxyWithErrorHandler { _ in once.finish(false) } as? FilterRegistryXPC
        proxy?.register(gate: gate, probe: probe) { once.finish($0) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { once.finish(false) }
    }

    /// True when the filter has just denied a connection to our probe port. A reset can reach the
    /// browser's connect() just before the filter records the flow, so the answer is awaited briefly.
    func consumeProbeDenial(completion: @escaping (Bool) -> Void) {
        let deadline = Date().addingTimeInterval(0.8)
        let once = Once(completion)
        func ask() {
            guard let connection else {
                once.finish(false)
                return
            }
            let proxy = connection.remoteObjectProxyWithErrorHandler { _ in once.finish(false) } as? FilterRegistryXPC
            proxy?.consumeProbeDenial { denied in
                DispatchQueue.main.async {
                    if denied || Date() > deadline {
                        once.finish(denied)
                    } else {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { ask() }
                    }
                }
            }
        }
        ask()
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { once.finish(false) }
    }

    func close() {
        let old = connection
        connection = nil
        old?.invalidate()
    }

    /// A reply delivered once, on the main queue, whichever of reply, error and timeout comes first.
    private final class Once {
        private var completion: ((Bool) -> Void)?
        private let lock = NSLock()
        init(_ completion: @escaping (Bool) -> Void) { self.completion = completion }
        func finish(_ value: Bool) {
            lock.lock()
            let done = completion
            completion = nil
            lock.unlock()
            if let done { DispatchQueue.main.async { done(value) } }
        }
    }
}
