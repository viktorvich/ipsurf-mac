import Foundation

/// The app's line to its route service. Call it on the main thread; replies and events arrive there.
final class RouteClient: NSObject, RouteEventsXPC {
    var onEvent: ((RouteEvent) -> Void)?
    /// The service went away; the next message starts a fresh one that knows no session.
    var onInterruption: (() -> Void)?
    private var connection: NSXPCConnection?

    func send(_ request: RouteRequest, _ reply: @escaping (RouteReply) -> Void = { _ in }) {
        let answer: (RouteReply) -> Void = { value in DispatchQueue.main.async { reply(value) } }
        let proxy = connected().remoteObjectProxyWithErrorHandler { error in
            answer(.failed(Notice("service.unreachable", detail: error.localizedDescription)))
        }
        guard let service = proxy as? RouteServiceXPC else {
            answer(.failed(Notice("service.unreachable")))
            return
        }
        service.send(Wire.encode(request)) { data in
            answer(Wire.decode(RouteReply.self, from: data) ?? .failed(Notice("request.invalid")))
        }
    }

    @MainActor
    func ask(_ request: RouteRequest) async -> RouteReply {
        await withCheckedContinuation { continuation in
            send(request) { continuation.resume(returning: $0) }
        }
    }

    func receive(_ data: Data) {
        guard let event = Wire.decode(RouteEvent.self, from: data) else { return }
        DispatchQueue.main.async { self.onEvent?(event) }
    }

    private func connected() -> NSXPCConnection {
        if let connection { return connection }
        let new = NSXPCConnection(serviceName: Identifiers.route)
        new.setCodeSigningRequirement(Identifiers.requirement(Identifiers.route))
        new.remoteObjectInterface = NSXPCInterface(with: RouteServiceXPC.self)
        new.exportedInterface = NSXPCInterface(with: RouteEventsXPC.self)
        new.exportedObject = self
        new.interruptionHandler = { [weak self] in DispatchQueue.main.async { self?.onInterruption?() } }
        new.invalidationHandler = { [weak self, weak new] in
            DispatchQueue.main.async {
                if let self, self.connection === new { self.connection = nil }
            }
        }
        new.resume()
        connection = new
        return new
    }
}
