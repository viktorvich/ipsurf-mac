import Foundation

/// The route service's channel to the network filter. A registration lives as long as the XPC
/// connection: if the service dies, its ports close to the browser at once.
@objc(IPSurfFilterRegistry) protocol FilterRegistryXPC {
    /// The loopback port the browser may reach (the gate) and a second port nothing may reach
    /// (the probe: a connection to it proves the filter is enforcing).
    func register(gate: Int, probe: Int, reply: @escaping (Bool) -> Void)
    /// True once for each denied connection to this registration's probe port since the last call.
    func consumeProbeDenial(reply: @escaping (Bool) -> Void)
}
