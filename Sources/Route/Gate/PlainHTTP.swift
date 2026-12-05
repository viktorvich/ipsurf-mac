import Foundation

/// A plain `http://` request as a browser sends it to a proxy (absolute-form), turned into the
/// request the site itself receives through a CONNECT tunnel: origin-form, without anything meant
/// for the proxy, and one request per connection, so no later request with proxy headers can ever
/// follow it down the tunnel.
struct PlainRequest: Equatable {
    let host: String
    let port: Int
    /// The head for the site, ending in the empty line. Body bytes follow it unchanged.
    let head: Data

    var authority: String { "\(host.contains(":") ? "[\(host)]" : host):\(port)" }

    /// Headers that belong to this hop only (RFC 9110 7.6.1) and the proxy's own.
    private static let hopHeaders: Set<String> = [
        "connection", "keep-alive", "proxy-authorization", "proxy-authenticate", "proxy-connection", "te",
        "trailer", "upgrade",
    ]

    /// - Parameters:
    ///   - lines: the request head split by CRLF; the first is the request line.
    init?(lines: [String]) {
        guard let line = lines.first else { return nil }
        let parts = line.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        guard parts.count == 3, parts[2] == "HTTP/1.1" || parts[2] == "HTTP/1.0",
            parts[0].allSatisfy({ $0.isASCII && ($0.isUppercase || $0 == "-") }),
            parts[0] != "CONNECT"
        else { return nil }
        let target = parts[1]
        guard target.utf8.count <= 16_384, target.lowercased().hasPrefix("http://") else { return nil }
        let afterScheme = target.dropFirst("http://".count)
        let end = afterScheme.firstIndex(where: { "/?#".contains($0) }) ?? afterScheme.endIndex
        let authority = afterScheme[..<end]
        guard !authority.isEmpty, !authority.contains("@"), let parsed = Self.hostAndPort(authority) else {
            return nil
        }
        var path = String(afterScheme[end...])
        if let fragment = path.firstIndex(of: "#") { path = String(path[..<fragment]) }
        if !path.hasPrefix("/") { path = "/" + path }

        var named = Set<String>()
        for header in lines.dropFirst() where header.lowercased().hasPrefix("connection:") {
            for token in header.dropFirst("connection:".count).split(separator: ",") {
                named.insert(token.trimmingCharacters(in: .whitespaces).lowercased())
            }
        }
        var kept: [String] = []
        var hasHost = false
        for header in lines.dropFirst() where !header.isEmpty {
            guard let colon = header.firstIndex(of: ":") else { return nil }
            let name = header[..<colon].lowercased()
            guard !name.contains(" "), !name.contains("\t") else { return nil }
            if Self.hopHeaders.contains(name) || named.contains(name) { continue }
            hasHost = hasHost || name == "host"
            kept.append(header)
        }
        if !hasHost { kept.insert("Host: \(authority)", at: 0) }
        kept.append("Connection: close")
        host = parsed.host
        port = parsed.port
        head = Data((["\(parts[0]) \(path) \(parts[2])"] + kept).joined(separator: "\r\n").utf8) + Data("\r\n\r\n".utf8)
    }

    private static func hostAndPort(_ authority: Substring) -> (host: String, port: Int)? {
        var host: Substring
        var rest: Substring
        if authority.hasPrefix("[") {
            guard let close = authority.firstIndex(of: "]") else { return nil }
            host = authority[authority.index(after: authority.startIndex)..<close]
            rest = authority[authority.index(after: close)...]
        } else {
            let colon = authority.lastIndex(of: ":") ?? authority.endIndex
            host = authority[..<colon]
            rest = authority[colon...]
            guard !host.contains(":") else { return nil }
        }
        guard !host.isEmpty, host.allSatisfy({ !$0.isWhitespace }) else { return nil }
        if rest.isEmpty { return (String(host), 80) }
        guard rest.hasPrefix(":"), let port = Int(rest.dropFirst()), (1...65535).contains(port) else { return nil }
        return (String(host), port)
    }
}

/// The site's response head on a plain connection, marked as the last one on this connection: the
/// browser must not send its next request (with the proxy's headers) down the same tunnel. Informational
/// responses pass unchanged; after the final head every byte passes as it is.
struct ResponseHeadRewriter {
    private var buffer = Data()
    private(set) var passing = false
    static let limit = 128 * 1024

    /// The bytes to send to the browser for what has arrived (empty while the head is incomplete),
    /// or nil when the head is not one (the connection must end).
    mutating func feed(_ data: Data) -> Data? {
        if passing { return data }
        buffer.append(data)
        var out = Data()
        while !passing {
            guard let end = buffer.range(of: Data("\r\n\r\n".utf8)) else {
                guard buffer.count <= Self.limit else { return nil }
                return out
            }
            let head = Data(buffer[buffer.startIndex..<end.lowerBound])
            let rest = Data(buffer[end.upperBound...])
            guard let text = String(data: head, encoding: .isoLatin1) else { return nil }
            let lines = text.components(separatedBy: "\r\n")
            let status = lines[0].split(separator: " ")
            guard status.count >= 2, status[0].hasPrefix("HTTP/1."), let code = Int(status[1]) else { return nil }
            if (100..<200).contains(code), code != 101 {
                out.append(head + Data("\r\n\r\n".utf8))
                buffer = rest
                continue
            }
            var kept = [lines[0]]
            kept += lines.dropFirst().filter { line in
                let name = line.prefix { $0 != ":" }.lowercased()
                return !["connection", "keep-alive", "proxy-connection"].contains(name)
            }
            kept.append("Connection: close")
            out.append(kept.joined(separator: "\r\n").data(using: .isoLatin1) ?? head)
            out.append(Data("\r\n\r\n".utf8))
            out.append(rest)
            buffer = Data()
            passing = true
        }
        return out
    }
}
