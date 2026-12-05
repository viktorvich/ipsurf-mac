import Foundation
import Network
import NetworkExtension
import os.log

/// The system extension: asked about every new socket flow, it applies `FilterPolicy`.
/// macOS creates the provider itself, so the registry the XPC listener fills is shared here.
final class FilterProvider: NEFilterDataProvider {
    static let registry = PortRegistry()
    private static let log = Logger(subsystem: Identifiers.filter, category: "flows")
    private let classifier = SenderClassifier(team: Identifiers.team)
    private let unknown = OSAllocatedUnfairLock(initialState: 0)

    override func startFilter(completionHandler: @escaping (Error?) -> Void) {
        // Loopback flows are filtered only when a rule asks for them explicitly: the browser
        // must not reach local services other than its own gate.
        let networks: [(Network.NWEndpoint.Host, Int)] = [("127.0.0.1", 8), ("::1", 128)]
        let loopbacks = networks.map { host, prefix in
            NEFilterRule(
                networkRule: NENetworkRule(
                    destinationNetworkEndpoint: .hostPort(host: host, port: .any), prefix: prefix, protocol: .any),
                action: .filterData)
        }
        apply(NEFilterSettings(rules: loopbacks, defaultAction: .filterData), completionHandler: completionHandler)
    }

    override func stopFilter(with reason: NEProviderStopReason, completionHandler: @escaping () -> Void) {
        Self.log.notice("filter stopping, reason \(reason.rawValue, privacy: .public)")
        completionHandler()
    }

    override func handleNewFlow(_ flow: NEFilterFlow) -> NEFilterNewFlowVerdict {
        let process = classifier.classify(flow.sourceProcessAuditToken)
        let app = classifier.classify(flow.sourceAppAuditToken)
        if process == .unknown, app == .unknown {
            let count = unknown.withLock { state -> Int in
                state += 1
                return state
            }
            if count == 1 || count % 100 == 0 {
                Self.log.info("flows with an unidentifiable sender so far: \(count, privacy: .public)")
            }
        }
        guard process == .browser || app == .browser else { return .allow() }
        let shape = Self.shape(of: flow)
        switch FilterPolicy.decide(process: process, app: app, flow: shape, ports: Self.registry.ports) {
        case .allow:
            return .allow()
        case .dropProbe(let port):
            Self.registry.recordProbeDenial(port: port)
            return .drop()
        case .drop:
            Self.log.notice(
                "denied a browser flow: tcp=\(shape.tcp, privacy: .public) outbound=\(shape.outbound, privacy: .public) to \(shape.remoteHost ?? "?", privacy: .private):\(shape.remotePort ?? 0, privacy: .public)"
            )
            return .drop()
        }
    }

    private static func shape(of flow: NEFilterFlow) -> FlowShape {
        guard let socket = flow as? NEFilterSocketFlow else {
            return FlowShape(outbound: flow.direction == .outbound, tcp: false, ipv4: false)
        }
        let tcp = socket.socketType == SOCK_STREAM
            && (socket.socketProtocol == IPPROTO_TCP || socket.socketProtocol == 0)
        var shape = FlowShape(outbound: flow.direction == .outbound, tcp: tcp, ipv4: socket.socketFamily == AF_INET)
        if case .hostPort(let host, let port) = socket.remoteFlowEndpoint {
            shape.remoteHost = name(of: host)
            shape.remotePort = Int(port.rawValue)
        }
        return shape
    }

    /// An address in its plain form, without a scope suffix.
    private static func name(of host: Network.NWEndpoint.Host) -> String {
        switch host {
        case .ipv4(let address): return address.rawValue.map(String.init).joined(separator: ".")
        case .name(let name, _): return name
        default: return "\(host)"
        }
    }
}
