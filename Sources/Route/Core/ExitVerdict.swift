import Foundation

/// What the witnesses saw through one kind's own door of the core.
struct KindWitness: Equatable {
    let kind: String
    let port: Int
    let ip: String?
    let seconds: TimeInterval
    /// IPv4 observations reported by independent witnesses through this door.
    let witnesses: [String]
    let reachedWitness: Bool

    init(
        kind: String, port: Int, ip: String?, seconds: TimeInterval,
        witnesses: [String]? = nil, reachedWitness: Bool = false
    ) {
        self.kind = kind
        self.port = port
        self.ip = ip
        self.seconds = seconds
        self.witnesses = witnesses ?? (ip.map { [$0] } ?? [])
        self.reachedWitness = reachedWitness || !self.witnesses.isEmpty
    }
}

/// Collect replies from the three independent services on one door. A result
/// becomes final once there is agreement, a conflict, or no request left.
struct WitnessRound {
    private var remaining: Int
    private(set) var observations: [String] = []
    private(set) var reachedWitness = false
    private(set) var finished = false

    init(requests: Int) { remaining = requests }

    mutating func receive(_ ip: String?, reached: Bool) -> Bool {
        guard !finished else { return false }
        remaining -= 1
        reachedWitness = reachedWitness || reached
        if let ip { observations.append(ip) }
        finished = remaining == 0 || observations.count >= 2
        return finished
    }

    var agreedIP: String? {
        guard observations.count >= 2 && Set(observations).count == 1 else { return nil }
        return observations.first
    }
}

/// The decision over one round of witnesses (unit-tested): websites open only when every kind
/// that answered left from one address (confirmed by agreeing witnesses) and it is the profile's.
enum ExitVerdict: Equatable {
    /// None of the services returned a response through any door.
    case silent
    /// A service responded through the tunnel, but its address could not be confirmed.
    case unconfirmed
    /// Witnesses or kinds of one key leave from different addresses (split egress or misconfigured
    /// key/server): nothing the person could accept.
    case kindsDiffer(String)
    /// A kind leaves from another address than the profile's.
    case mismatch(kind: String, expected: String, seen: String)
    /// The exit, and the doors that showed it, fastest first.
    case open(exit: String, doors: [KindWitness])

    static func decide(_ results: [KindWitness], expected: String?) -> ExitVerdict {
        let observed = results.filter { !$0.witnesses.isEmpty }
        if Set(observed.flatMap(\.witnesses)).count > 1 {
            let detail = observed.map { result in
                let ips = Set(result.witnesses).sorted().joined(separator: " / ")
                return "\(result.kind) → \(ips)"
            }.joined(separator: ", ")
            return .kindsDiffer(detail)
        }
        let answered = results.filter { $0.ip != nil }
        guard let first = answered.first?.ip else {
            return results.contains(where: \.reachedWitness) ? .unconfirmed : .silent
        }
        let exit = expected ?? first
        if let wrong = answered.first(where: { $0.ip != exit }) {
            return .mismatch(kind: wrong.kind, expected: exit, seen: wrong.ip ?? "?")
        }
        return .open(exit: exit, doors: answered.sorted { $0.seconds < $1.seconds })
    }
}
