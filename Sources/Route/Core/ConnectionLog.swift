import Foundation
import Network

/// What happened to the tunnel, in time order: networks, core starts, exit checks and diagnoses.
/// It holds no website address and no key, and it stays on this Mac (the person can copy it). It
/// exists so that «it keeps reconnecting» can be answered with facts. Used on the main queue.
final class ConnectionLog {
    struct Entry: Codable {
        let date: Date
        let text: String
    }

    private(set) var entries: [Entry] = []
    private let limit = 400
    private let file: URL?
    private let heading: String
    private var saveScheduled = false

    /// - Parameters:
    ///   - file: where the log is kept; nil keeps it in memory only.
    ///   - heading: the first line of the copied text (versions).
    init(file: URL?, heading: String) {
        self.file = file
        self.heading = heading
        if let file, let data = try? Data(contentsOf: file),
            let list = try? JSONDecoder().decode([Entry].self, from: data)
        {
            entries = list
        }
    }

    func add(_ text: String) {
        entries.append(Entry(date: Date(), text: text))
        if entries.count > limit { entries.removeFirst(entries.count - limit) }
        guard file != nil, !saveScheduled else { return }
        saveScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.save() }
    }

    private func save() {
        saveScheduled = false
        guard let file, let data = try? JSONEncoder().encode(entries) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }

    func clear() {
        entries.removeAll()
        if let file { try? FileManager.default.removeItem(at: file) }
    }

    var text: String {
        let f = DateFormatter()
        f.dateFormat = "dd.MM HH:mm:ss"
        return ([heading] + entries.map { f.string(from: $0.date) + "  " + $0.text }).joined(separator: "\n")
    }

    /// The copy a person shares (often in a public bug report): every IPv4 address hidden.
    var shareableText: String { Self.hidingAddresses(text) }

    static func hidingAddresses(_ text: String) -> String {
        text.replacingOccurrences(of: #"\b(?:\d{1,3}\.){3}\d{1,3}\b"#, with: "•.•.•.•", options: .regularExpression)
    }

    /// «Wi-Fi», «wired», «other + wired», «no network»: the route the core's connections take now.
    static func describe(_ path: NWPath) -> String {
        guard path.status == .satisfied else { return "no network (\(path.status))" }
        func name(_ t: NWInterface.InterfaceType) -> String {
            switch t {
            case .wifi: return "Wi-Fi"
            case .cellular: return "mobile"
            case .wiredEthernet: return "wired"
            case .loopback: return "loopback"
            default: return "other"
            }
        }
        var seen: [String] = []
        for i in path.availableInterfaces {
            let n = name(i.type)
            if !seen.contains(n) { seen.append(n) }
        }
        return seen.joined(separator: " + ") + (path.isExpensive ? " · expensive" : "")
            + (path.isConstrained ? " · low data" : "")
    }
}
