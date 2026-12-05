import Foundation
import SQLite3

/// The new-tab page, as on IPSurf for iPhone: the favourites (the bookmarks bar) and the sites
/// opened lately, one per host. It is made from the profile's own browser files each time it opens;
/// it runs no script and loads nothing.
struct StartPage {
    struct Words {
        var language = "en"
        var title = "New Tab"
        var favourites = "Favorites"
        var recent = "Recent"
    }

    struct Link: Equatable {
        let title: String
        let url: URL
    }

    /// The browser's profile folder, which holds its Bookmarks and History files.
    let folder: URL

    func html(_ words: Words) -> Data {
        let favourites = self.favourites()
        let recent = self.recent(excluding: favourites)
        var body = ""
        if !favourites.isEmpty {
            body += "<h2>\(Self.escape(words.favourites))</h2><div class=\"tiles\">"
            body += favourites.map { "<a href=\"\(Self.escape($0.url.absoluteString))\">\(Self.tile($0))<span>\(Self.escape($0.title))</span></a>" }
                .joined()
            body += "</div>"
        }
        if !recent.isEmpty {
            body += "<h2>\(Self.escape(words.recent))</h2><div class=\"list\">"
            body += recent.map {
                "<a href=\"\(Self.escape($0.url.absoluteString))\">\(Self.tile($0))<div><b>\(Self.escape($0.title))</b>"
                    + "<small>\(Self.escape(Self.bare($0.url.host ?? "")))</small></div></a>"
            }.joined()
            body += "</div>"
        }
        let page = """
            <!doctype html><html lang="\(Self.escape(words.language))"><head><meta charset="utf-8">
            <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'">
            <meta name="color-scheme" content="light dark"><meta name="viewport" content="width=device-width">
            <title>\(Self.escape(words.title))</title><style>\(Self.style)</style></head><body><main>\(body)</main></body></html>
            """
        return Data(page.utf8)
    }

    /// The addresses on the bookmarks bar.
    func favourites() -> [Link] {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("Bookmarks")),
            let file = try? JSONDecoder().decode(BookmarkFile.self, from: data)
        else { return [] }
        let links = (file.roots.bar.children ?? []).compactMap { node in
            node.url.flatMap(Self.web).map { Link(title: node.name.isEmpty ? Self.bare($0.host ?? "") : node.name, url: $0) }
        }
        return Array(links.prefix(24))
    }

    /// The sites opened lately, newest first, one per host, without the favourites themselves. The
    /// browser keeps its history file locked, so it is read as it lies on disk, without a lock; a
    /// read that meets the browser's own write just shows no recent sites this time.
    func recent(excluding favourites: [Link], limit: Int = 6) -> [Link] {
        var address = URLComponents()
        address.scheme = "file"
        address.path = folder.appendingPathComponent("History").path
        address.queryItems = [URLQueryItem(name: "immutable", value: "1")]
        var database: OpaquePointer?
        defer { sqlite3_close(database) }
        guard let uri = address.string, sqlite3_open_v2(uri, &database, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK
        else { return [] }
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        let query = "SELECT url, title FROM urls WHERE hidden = 0 AND last_visit_time > 0 ORDER BY last_visit_time DESC LIMIT 500"
        guard sqlite3_prepare_v2(database, query, -1, &statement, nil) == SQLITE_OK else { return [] }
        let shown = Set(favourites.map { Self.key($0.url) })
        var hosts = Set<String>()
        var links: [Link] = []
        while links.count < limit, sqlite3_step(statement) == SQLITE_ROW {
            guard let url = Self.web(Self.text(statement, 0)), !shown.contains(Self.key(url)),
                hosts.insert(Self.bare(url.host ?? "")).inserted
            else { continue }
            let title = Self.text(statement, 1)
            links.append(Link(title: title.isEmpty ? Self.bare(url.host ?? "") : title, url: url))
        }
        return links
    }

    private struct BookmarkFile: Decodable {
        struct Node: Decodable {
            let name: String
            let url: String?
            let children: [Node]?
        }
        struct Roots: Decodable {
            let bar: Node
            private enum CodingKeys: String, CodingKey { case bar = "bookmark_bar" }
        }
        let roots: Roots
    }

    private static func text(_ statement: OpaquePointer?, _ column: Int32) -> String {
        sqlite3_column_text(statement, column).map { String(cString: $0) } ?? ""
    }

    /// Web addresses only: a bookmarklet or a file never becomes a tile.
    private static func web(_ string: String) -> URL? {
        guard let url = URL(string: string), let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
            !(url.host ?? "").isEmpty
        else { return nil }
        return url
    }

    private static func bare(_ host: String) -> String {
        host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    private static func key(_ url: URL) -> String {
        var path = url.path
        while path.hasSuffix("/") { path.removeLast() }
        return bare(url.host ?? "") + path + "?" + (url.query ?? "")
    }

    private static func escape(_ text: String) -> String {
        var out = ""
        for character in text {
            switch character {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            case "'": out += "&#39;"
            default: out.append(character)
            }
        }
        return out
    }

    /// A letter on a colour that stays the same for a site, as on iPhone.
    private static func tile(_ link: Link) -> String {
        let host = bare(link.url.host ?? "")
        let letter = String(link.title.first ?? host.first ?? "•").uppercased()
        let palette = ["#3378f2", "#ed4d45", "#29a878", "#fa9921", "#8c5cf2", "#1a9ebf", "#d94a99", "#667385"]
        let hash = host.unicodeScalars.reduce(0) { $0 &* 31 &+ Int($1.value) }
        return "<i style=\"background-color:\(palette[Int(hash.magnitude % UInt(palette.count))])\">\(escape(letter))</i>"
    }

    private static let style = """
        body{margin:0;font:13px/1.4 -apple-system,system-ui,sans-serif;background:#fff;color:#1d1d1f}
        main{max-width:640px;margin:0 auto;padding:56px 24px}
        h2{font-size:20px;font-weight:700;margin:0 0 16px}
        a{color:inherit;text-decoration:none}
        a:focus-visible{outline:3px solid #0a84ff;outline-offset:2px;border-radius:12px}
        i{display:flex;flex:none;align-items:center;justify-content:center;width:60px;height:60px;border-radius:14px;
          color:#fff;font:600 25px ui-rounded,-apple-system,sans-serif;background-image:linear-gradient(rgba(255,255,255,.18),rgba(255,255,255,0))}
        a:hover i{filter:brightness(1.08)}
        .tiles{display:grid;grid-template-columns:repeat(auto-fill,minmax(80px,1fr));gap:20px 12px;margin-bottom:40px}
        .tiles a{display:flex;flex-direction:column;align-items:center;gap:8px;min-width:0}
        .tiles span{max-width:100%;overflow:hidden;white-space:nowrap;text-overflow:ellipsis;font-size:12px}
        .list{background:#f2f2f7;border-radius:16px;padding:4px 14px}
        .list a{display:flex;align-items:center;gap:12px;padding:9px 0;border-top:1px solid rgba(60,60,67,.12)}
        .list a:first-child{border-top:0}
        .list i{width:34px;height:34px;border-radius:8px;font-size:15px}
        .list div{min-width:0}
        .list b,.list small{display:block;overflow:hidden;white-space:nowrap;text-overflow:ellipsis}
        .list b{font-weight:500}
        .list small{color:#6e6e73;font-size:12px}
        @media (prefers-color-scheme:dark){body{background:#1c1c1e;color:#f2f2f7}.list{background:#2c2c2e}
          .list a{border-top-color:rgba(255,255,255,.1)}.list small{color:#98989f}}
        """
}
