import Crypto
import Foundation
import Network

/// IPSurf's own updates. ipsurf.org keeps a feed signed with the site's Ed25519 update key; it is read, and the package
/// downloaded, only through the running profile's proven server door — like subscriptions, so the site sees the
/// server's address, never this Mac's — and this Mac's own way only when the person asks for it. Nothing is installed
/// on the feed's word alone: the package must have the size and SHA-256 the signed feed names and carry Apple's
/// notarized Developer ID Installer signature of IPSurf's team.
enum Updates {
    static let site = URL(string: "https://ipsurf.org")!
    static let feed = URL(string: "https://ipsurf.org/updates/v1/mac.json")!
    /// The public half of the site's update key (ipsurf-site tools/feed.py).
    static let publicKey = "0F/BLU5UjnIo7WkN8/hW4Q45MzAi6vTO8HNBsLHrX8k="
    static let team = "WFY99289Q7"
    /// How often a running IPSurf looks, once a server's exit is proven.
    static let every: TimeInterval = 6 * 3600
    static let feedLimit = 64 << 10

    typealias Door = (door: XrayEngine.Door, user: String, password: String)

    struct Payload: Decodable {
        let format: String
        let app: String
        let version: String
        let build: Int
        let file: String
        let url: String
        let size: Int
        let sha256: String
        let notes: [String: String]
    }

    /// The version of this running IPSurf.
    static var installed: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    /// «0.2.23» newer than «0.2.22»: numbers compared part by part.
    static func newer(_ candidate: String, than current: String) -> Bool {
        let a = candidate.split(separator: ".").map { Int($0) ?? 0 }
        let b = current.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : 0, y = i < b.count ? b[i] : 0
            if x != y { return x > y }
        }
        return false
    }

    /// The feed's payload, only when its signature is the site's: else `update.badFeed`.
    static func verify(_ data: Data, key: String = publicKey) throws -> Payload {
        struct Envelope: Decodable { let format: String; let payload: String; let signature: String }
        guard let envelope = try? JSONDecoder().decode(Envelope.self, from: data), envelope.format == "ipsurf-update/1",
            let payload = Data(base64Encoded: envelope.payload), let signature = Data(base64Encoded: envelope.signature),
            let raw = Data(base64Encoded: key), let publicKey = try? Curve25519.Signing.PublicKey(rawRepresentation: raw),
            publicKey.isValidSignature(signature, for: payload)
        else { throw Notice("update.badFeed") }
        guard let p = try? JSONDecoder().decode(Payload.self, from: payload), p.format == "ipsurf-update/1", p.app == "mac",
            p.url.hasPrefix("/download/"), !p.url.contains(".."), p.size > 0, p.sha256.count == 64
        else { throw Notice("update.badFeed") }
        return p
    }

    static func offer(_ p: Payload) -> UpdateOffer {
        UpdateOffer(
            version: p.version, build: p.build, size: p.size, sha256: p.sha256.lowercased(), path: p.url,
            notesRU: p.notes["ru"] ?? "", notesEN: p.notes["en"] ?? "")
    }

    static func session(_ door: Door?, timeout: TimeInterval, resource: TimeInterval, delegate: URLSessionDelegate? = nil)
        -> URLSession
    {
        let c = URLSessionConfiguration.ephemeral
        if let door {
            var proxy = ProxyConfiguration(
                httpCONNECTProxy: .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: UInt16(door.door.port))!))
            proxy.allowFailover = false
            proxy.applyCredential(username: door.user, password: door.password)
            c.proxyConfigurations = [proxy]
        }
        c.timeoutIntervalForRequest = timeout
        c.timeoutIntervalForResource = resource
        c.urlCache = nil
        c.httpCookieStorage = nil
        c.httpShouldSetCookies = false
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: c, delegate: delegate, delegateQueue: nil)
    }

    /// What the feed offers now: nil when this IPSurf is the newest.
    static func check(through door: Door?) async throws -> UpdateOffer? {
        let session = session(door, timeout: 20, resource: 45)
        defer { session.finishTasksAndInvalidate() }
        var request = URLRequest(url: feed)
        request.setValue("IPSurf for Mac/\(installed)", forHTTPHeaderField: "User-Agent")
        let (data, response): (Data, URLResponse)
        do { (data, response) = try await session.data(for: request) } catch {
            throw Notice("update.failed", detail: error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw Notice("update.failed", detail: "HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)")
        }
        guard data.count <= feedLimit else { throw Notice("update.badFeed") }
        let p = try verify(data)
        return newer(p.version, than: installed) ? offer(p) : nil
    }

    /// The package, downloaded through the door into `folder`, then checked; its path.
    static func download(_ offer: UpdateOffer, through door: Door?, into folder: URL,
                         progress: @escaping (Double) -> Void) async throws -> URL
    {
        guard let url = URL(string: offer.path, relativeTo: site)?.absoluteURL, url.host == site.host else {
            throw Notice("update.badFeed")
        }
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let target = folder.appendingPathComponent("IPSurf-for-Mac-\(offer.version).pkg")
        let fetcher = Fetcher(expected: offer.size, target: target, progress: progress)
        let session = session(door, timeout: 60, resource: 3 * 3600, delegate: fetcher)
        defer { session.finishTasksAndInvalidate() }
        var request = URLRequest(url: url)
        request.setValue("IPSurf for Mac/\(installed)", forHTTPHeaderField: "User-Agent")
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            fetcher.continuation = continuation
            session.downloadTask(with: request).resume()
        }
        try check(target, offer)
        return target
    }

    /// The package is the one the signed feed names and Apple's notarized Developer ID Installer of the team signed it.
    static func check(_ package: URL, _ offer: UpdateOffer) throws {
        let size = (try? FileManager.default.attributesOfItem(atPath: package.path)[.size] as? Int) ?? -1
        guard size == offer.size, sha256(package) == offer.sha256 else {
            throw Notice("update.mismatch")
        }
        let signature = run("/usr/sbin/pkgutil", ["--check-signature", package.path])
        let assessment = run("/usr/sbin/spctl", ["--assess", "--type", "install", "--verbose=2", package.path])
        guard signature.status == 0, signature.output.contains("Developer ID Installer:"),
            signature.output.contains("(\(team))"), assessment.status == 0,
            assessment.output.contains("source=Notarized Developer ID")
        else {
            throw Notice("update.unsigned", detail: assessment.output.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    static func sha256(_ file: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        var hash = SHA256()
        while let chunk = try? handle.read(upToCount: 4 << 20), !chunk.isEmpty { hash.update(data: chunk) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func run(_ tool: String, _ arguments: [String]) -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do { try process.run() } catch { return (-1, error.localizedDescription) }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    /// One package download: progress as a fraction of the size the feed names; the file moved to its place before the
    /// task ends (the system removes it after the callback).
    private final class Fetcher: NSObject, URLSessionDownloadDelegate {
        let expected: Int
        let target: URL
        let progress: (Double) -> Void
        var continuation: CheckedContinuation<Void, Error>?
        private var last = -1.0
        private var status = 0
        private var moved: Error? = Notice("update.failed")

        init(expected: Int, target: URL, progress: @escaping (Double) -> Void) {
            self.expected = expected
            self.target = target
            self.progress = progress
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData _: Int64,
                        totalBytesWritten written: Int64, totalBytesExpectedToWrite _: Int64)
        {
            let fraction = min(1, Double(written) / Double(max(expected, 1)))
            guard fraction - last >= 0.01 || fraction >= 1 else { return }
            last = fraction
            progress(fraction)
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
            status = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0
            do {
                try FileManager.default.moveItem(at: location, to: target)
                moved = nil
            } catch { moved = error }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            let c = continuation
            continuation = nil
            if let error {
                c?.resume(throwing: Notice("update.failed", detail: error.localizedDescription))
            } else if status != 200 {
                c?.resume(throwing: Notice("update.failed", detail: "HTTP \(status)"))
            } else if let moved {
                c?.resume(throwing: Notice("update.failed", detail: moved.localizedDescription))
            } else {
                c?.resume()
            }
        }
    }
}
