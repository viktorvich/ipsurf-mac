import SQLite3
import XCTest

/// The start page shows page titles and addresses, which any website chooses: none may become
/// markup. Recent sites come from the browser's history, one per host, without the favourites.
final class StartPageTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("start page \(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let bookmarks: [String: Any] = [
            "roots": [
                "bookmark_bar": [
                    "name": "Bookmarks bar",
                    "children": [
                        ["name": "Example", "type": "url", "url": "https://www.example.com/"],
                        ["name": "Script", "type": "url", "url": "javascript:alert(1)"],
                        ["name": "Folder", "type": "folder", "children": [[String: Any]]()],
                    ],
                ]
            ]
        ]
        try JSONSerialization.data(withJSONObject: bookmarks).write(to: folder.appendingPathComponent("Bookmarks"))
        var database: OpaquePointer?
        XCTAssertEqual(sqlite3_open(folder.appendingPathComponent("History").path, &database), SQLITE_OK)
        defer { sqlite3_close(database) }
        let rows = """
            CREATE TABLE urls(id INTEGER PRIMARY KEY, url TEXT, title TEXT, last_visit_time INTEGER, hidden INTEGER);
            INSERT INTO urls(url, title, last_visit_time, hidden) VALUES
              ('https://example.com/', 'The favourite itself', 90, 0),
              ('https://news.test/<b>', '"><script>alert(1)</script>', 80, 0),
              ('https://news.test/older', 'Older page of the same site', 70, 0),
              ('https://hidden.test/', 'A frame', 60, 1),
              ('file:///etc/hosts', 'A file', 50, 0),
              ('https://www.docs.test/page', '', 40, 0);
            """
        XCTAssertEqual(sqlite3_exec(database, rows, nil, nil, nil), SQLITE_OK)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: folder)
    }

    func testFavouritesAndRecentSites() {
        let page = StartPage(folder: folder)
        let favourites = page.favourites()
        XCTAssertEqual(favourites.map(\.url.absoluteString), ["https://www.example.com/"])
        let recent = page.recent(excluding: favourites)
        XCTAssertEqual(recent.map(\.url.host), ["news.test", "www.docs.test"])
        XCTAssertEqual(recent.last?.title, "docs.test")
    }

    func testPageTitlesCannotBecomeMarkup() throws {
        let html = try XCTUnwrap(String(data: StartPage(folder: folder).html(StartPage.Words()), encoding: .utf8))
        XCTAssertFalse(html.contains("<script"))
        XCTAssertTrue(html.contains("&quot;&gt;&lt;script&gt;alert(1)&lt;/script&gt;"))
        XCTAssertTrue(html.contains("default-src 'none'"))
    }
}
