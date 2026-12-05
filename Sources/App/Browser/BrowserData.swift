import Foundation

/// A server profile's browser data on this Mac: cookies, history, bookmarks, tabs.
enum BrowserData {
    static var root: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("IPSurf for Mac/Profiles", isDirectory: true)
    }

    static func directory(_ id: UUID) -> URL { root.appendingPathComponent(id.uuidString, isDirectory: true) }

    /// The directory, made for the owner of this account alone; a new profile starts with the
    /// favourites of IPSurf.
    static func prepare(_ id: UUID) throws -> URL {
        let directory = directory(id)
        let profile = directory.appendingPathComponent("Default", isDirectory: true)
        try FileManager.default.createDirectory(at: profile, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        let bookmarks = profile.appendingPathComponent("Bookmarks")
        let preferences = profile.appendingPathComponent("Preferences")
        if !FileManager.default.fileExists(atPath: bookmarks.path), !FileManager.default.fileExists(atPath: preferences.path) {
            try favourites().write(to: bookmarks, options: .atomic)
        }
        return directory
    }

    static func remove(_ id: UUID) {
        try? FileManager.default.removeItem(at: directory(id))
    }

    /// Pages see the server's time zone, or UTC while it is unknown: never this Mac's. Processes
    /// started from now on inherit it. Running pages learn it from Chromium's time zone monitor,
    /// which reads the zone again on the system's own notification (posted on the main thread, where
    /// the monitor lives).
    static func apply(zone: String?) {
        setenv("TZ", zone.flatMap { TimeZone(identifier: $0) != nil ? $0 : nil } ?? "UTC", 1)
        tzset()
        NotificationCenter.default.post(name: .NSSystemTimeZoneDidChange, object: nil)
    }

    static let startFavourites: [(String, String)] = [
        ("Google", "https://www.google.com/"), ("YouTube", "https://www.youtube.com/"),
        ("Wikipedia", "https://www.wikipedia.org/"), ("Gmail", "https://mail.google.com/"),
        ("ChatGPT", "https://chatgpt.com/"), ("Claude", "https://claude.ai/"),
        ("GitHub", "https://github.com/"), ("DuckDuckGo", "https://duckduckgo.com/"),
    ]

    /// Chromium's bookmark file with the favourites on the bar (it recomputes the checksum itself).
    private static func favourites() throws -> Data {
        // Chromium counts microseconds since 1601.
        let now = String(Int64((Date().timeIntervalSince1970 + 11_644_473_600) * 1_000_000))
        let entries: [[String: Any]] = startFavourites.enumerated().map { index, entry in
            [
                "date_added": now, "guid": UUID().uuidString.lowercased(), "id": String(index + 4), "name": entry.0,
                "type": "url", "url": entry.1,
            ]
        }
        func folder(_ id: String, _ guid: String, _ name: String, _ children: [[String: Any]]) -> [String: Any] {
            ["children": children, "date_added": now, "date_modified": "0", "guid": guid, "id": id, "name": name, "type": "folder"]
        }
        let file: [String: Any] = [
            "version": 1,
            "roots": [
                "bookmark_bar": folder("1", "0bc5d13f-2cba-5d74-951f-3f233fe6c908", "Bookmarks bar", entries),
                "other": folder("2", "82b081ec-3dd3-529c-8475-ab6c344590dd", "Other bookmarks", []),
                "synced": folder("3", "4cf2e351-0e85-532b-bb37-df045d8f8d0f", "Mobile bookmarks", []),
            ],
        ]
        return try JSONSerialization.data(withJSONObject: file, options: [.prettyPrinted, .sortedKeys])
    }
}
