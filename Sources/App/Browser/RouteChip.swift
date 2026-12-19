import Foundation

/// What the toolbar of every window says about the route: the profile and the confirmed exit
/// address, or why pages wait.
struct RouteChip: Equatable {
    let label: String
    let hint: String
    let state: IPSRouteState

    static func make(_ snapshot: RouteSnapshot, name: String, flag: String, time: (Date) -> String) -> RouteChip {
        let title = "\(flag) \(name)"
        if snapshot.keyOnTrial, !snapshot.offline {
            switch snapshot.status {
            case .starting, .reconnecting:
                return RouteChip(label: "\(title) · " + L("chip.tryingKey"), hint: L("chip.hint.tryingKey"), state: .checking)
            default: break
            }
        }
        switch snapshot.status {
        case .direct:
            return RouteChip(label: "\(title) · " + L("chip.direct"), hint: L("chip.hint.direct"), state: .verified)
        case .verified(let ip):
            var hint = L("chip.hint.verified", ip)
            if let checked = snapshot.checkedAt { hint += "\n" + L("chip.hint.checked", time(checked), snapshot.proof) }
            return RouteChip(label: "\(title) · \(ip)", hint: hint, state: .verified)
        case .starting:
            return RouteChip(label: "\(title) · " + L("chip.starting"), hint: L("chip.hint.waiting"), state: .checking)
        case .reconnecting(let issue):
            if snapshot.offline {
                return RouteChip(label: "\(title) · " + L("chip.offline"), hint: L("chip.hint.offline"), state: .closed)
            }
            let why = L10n.issue(issue)
            if let ip = snapshot.admittedExit {
                return RouteChip(
                    label: "\(title) · \(ip) · " + L("chip.rechecking"),
                    hint: [L("chip.hint.rechecking", ip), why].filter { !$0.isEmpty }.joined(separator: "\n"),
                    state: .checking)
            }
            return RouteChip(
                label: "\(title) · " + L("chip.reconnecting"),
                hint: [L("chip.hint.waiting"), why].filter { !$0.isEmpty }.joined(separator: "\n"), state: .checking)
        case .mismatch(let expected, let seen):
            return RouteChip(label: "\(title) · " + L("chip.mismatch"), hint: L("mismatch.detail", seen, expected), state: .closed)
        case .failed(let notice):
            return RouteChip(label: "\(title) · " + L("chip.failed"), hint: notice.text, state: .closed)
        case .idle:
            return RouteChip(label: "\(title) · " + L("chip.noServer"), hint: L("chip.hint.waiting"), state: .closed)
        }
    }
}
