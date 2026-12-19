import Foundation
import Network

/// Subscriptions: a link (https://…) to a list of servers its owner keeps current. It is fetched through the running
/// profile's proven door (on «Напрямую» that is this Mac's own way), so its owner sees the server's address, not the
/// Mac's; only when the person adds one and there is no proven door does it go this Mac's own way, after the person
/// agreed to that.
enum Subscriptions {
    static let limit = 4 << 20
    static let defaultHours = 12

    struct Fetched {
        let text: String
        let title: String
        let hours: Int
    }

    /// A subscription link, not a key: https with a host and no user part.
    static func link(_ text: String) -> URL? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.contains(where: \.isWhitespace), let url = URL(string: t), url.scheme?.lowercased() == "https",
            let host = url.host, !host.isEmpty, url.user == nil
        else { return nil }
        return url
    }

    /// `door`: the proven door of the running core; nil: this Mac's own way (only on the person's word).
    static func fetch(_ url: URL, through door: (door: XrayEngine.Door, user: String, password: String)?) async throws
        -> Fetched
    {
        let c = URLSessionConfiguration.ephemeral
        if let door {
            var proxy = ProxyConfiguration(
                httpCONNECTProxy: .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: UInt16(door.door.port))!))
            proxy.allowFailover = false
            proxy.applyCredential(username: door.user, password: door.password)
            c.proxyConfigurations = [proxy]
        }
        c.timeoutIntervalForRequest = 20
        c.timeoutIntervalForResource = 45
        c.urlCache = nil
        c.httpCookieStorage = nil
        c.httpShouldSetCookies = false
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        let session = URLSession(configuration: c)
        defer { session.finishTasksAndInvalidate() }
        var request = URLRequest(url: url)
        request.setValue(Kit.agent(url.absoluteString), forHTTPHeaderField: "User-Agent")
        request.setValue("*/*", forHTTPHeaderField: "Accept")
        let data: Data
        let response: URLResponse
        do { (data, response) = try await session.data(for: request) } catch {
            throw Notice("sub.failed", detail: error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else { throw Notice("sub.failed") }
        guard http.statusCode == 200 else {
            throw Notice(
                "sub.failed",
                detail: "HTTP \(http.statusCode) " + HTTPURLResponse.localizedString(forStatusCode: http.statusCode))
        }
        guard data.count <= limit else { throw Notice("sub.tooBig") }
        return Fetched(
            text: String(decoding: data, as: UTF8.self),
            title: title(
                http.value(forHTTPHeaderField: "profile-title"),
                disposition: http.value(forHTTPHeaderField: "content-disposition"), url: http.url ?? url),
            hours: hours(http.value(forHTTPHeaderField: "profile-update-interval")))
    }

    /// The name its owner gave (Profile-Title, plain or «base64:…», else the file name), else its host.
    static func title(_ header: String?, disposition: String?, url: URL) -> String {
        var t = (header ?? "").trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("base64:") {
            t = Data(base64Encoded: String(t.dropFirst(7)).trimmingCharacters(in: .whitespaces))
                .map { String(decoding: $0, as: UTF8.self) } ?? ""
        }
        if t.isEmpty, let d = disposition,
            let r = d.range(of: #"filename\*?=(UTF-8'')?"?[^";]+"#, options: .regularExpression)
        {
            var name = String(d[r]).replacingOccurrences(
                of: #"^filename\*?=(UTF-8'')?"?"#, with: "", options: .regularExpression)
            name = name.removingPercentEncoding ?? name
            t = name.replacingOccurrences(of: #"\.(ya?ml|json|txt)$"#, with: "", options: .regularExpression)
        }
        t = String(t.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) })
            .trimmingCharacters(in: .whitespaces)
        if t.count > 60 { t = String(t.prefix(60)) }
        return t.isEmpty ? (url.host ?? "") : t
    }

    static func hours(_ header: String?) -> Int {
        guard let h = header.flatMap({ Int($0.trimmingCharacters(in: .whitespaces)) }), h >= 1, h <= 24 * 7 else {
            return defaultHours
        }
        return h
    }
}
