import Foundation

/// Proof, again and again, that the network filter enforces this browser's session: nothing gets
/// through to the probe port - a loopback port nothing in this browser may reach - and the filter
/// reports that it dropped the attempt (`FilterProbe`). Without that proof the browser does not run.
final class FilterGuard {
    enum Verdict: Equatable {
        case enforcing
        /// No proof (yet): the filter did not report the drop, or the attempt failed otherwise.
        case unproven
        /// A byte went through and came back: nothing filters this app.
        case open
    }

    private let route: RouteClient
    var probePort: Int
    private var timer: DispatchWorkItem?
    private var failures = 0
    private var running = false
    private let queue = DispatchQueue(label: "app.ipsurf.mac.guard")

    /// Called once when the session can no longer be proven; the browser must stop.
    var onLost: (() -> Void)?

    init(route: RouteClient, probePort: Int) {
        self.route = route
        self.probePort = probePort
    }

    func check(_ done: @escaping (Verdict) -> Void) {
        let port = probePort
        queue.async {
            let attempt = FilterProbe.attempt(port: port)
            DispatchQueue.main.async {
                if attempt.reached {
                    self.route.send(.confirmGuard(reached: true))
                    done(.open)
                    return
                }
                self.route.send(.confirmGuard(reached: false)) { reply in
                    if case .confirmed(true) = reply, attempt.blocked {
                        done(.enforcing)
                    } else {
                        done(.unproven)
                    }
                }
            }
        }
    }

    @MainActor
    func check() async -> Verdict {
        await withCheckedContinuation { continuation in
            check { continuation.resume(returning: $0) }
        }
    }

    func start(after delay: TimeInterval = 2) {
        running = true
        failures = 0
        schedule(delay)
    }

    func stop() {
        running = false
        timer?.cancel()
        timer = nil
    }

    private func schedule(_ delay: TimeInterval) {
        timer?.cancel()
        let next = DispatchWorkItem { [weak self] in
            guard let self, self.running else { return }
            self.check { verdict in
                guard self.running else { return }
                switch verdict {
                case .enforcing:
                    self.failures = 0
                    self.schedule(2)
                case .unproven:
                    self.failures += 1
                    if self.failures < 4 { self.schedule(0.5) } else { self.lose() }
                case .open:
                    self.lose()
                }
            }
        }
        timer = next
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: next)
    }

    private func lose() {
        stop()
        onLost?()
    }
}
