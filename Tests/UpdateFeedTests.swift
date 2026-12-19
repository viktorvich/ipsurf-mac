import XCTest

/// The signed update feed of ipsurf.org: only the site's key opens it, and only a Mac payload is an offer.
final class UpdateFeedTests: XCTestCase {
    /// A test key (seed 00…1f), never the site's.
    private let key = "A6EHv/POEL4dcN0Y50vAmWfk1jCbpQ1fHdyGZBJVMbg="
    private let payload = "eyJmb3JtYXQiOiJpcHN1cmYtdXBkYXRlLzEiLCJhcHAiOiJtYWMiLCJwdWJsaXNoZWQiOiIyMDI2LTEyLTE4VDEwOjAwOjAwWiIsInZlcnNpb24iOiI5LjkuOSIsImJ1aWxkIjo5OTksImZpbGUiOiJJUFN1cmYtZm9yLU1hYy05LjkuOS5wa2ciLCJ1cmwiOiIvZG93bmxvYWQvSVBTdXJmLWZvci1NYWMtOS45LjkucGtnIiwic2l6ZSI6MTIzLCJzaGEyNTYiOiJhYmFiYWJhYmFiYWJhYmFiYWJhYmFiYWJhYmFiYWJhYmFiYWJhYmFiYWJhYmFiYWJhYmFiYWJhYmFiYWJhYmFiIiwibWluaW11bV9tYWNvcyI6IjE0LjAiLCJub3RlcyI6eyJydSI6ItCd0L7QstC+0LUiLCJlbiI6Ik5ldyJ9fQ=="
    private let signature = "Ql0YkdIHBeHN3I5eibxti1NXiFqQ4XcqqohJiRXiOEUVV/ETys4EdVLaKLPhbHfjTdopKy5fsSoq1fnCkbNsDA=="
    private let androidPayload = "eyJmb3JtYXQiOiJpcHN1cmYtdXBkYXRlLzEiLCJhcHAiOiJhbmRyb2lkIiwicHVibGlzaGVkIjoiMjAyNi0xMi0xOFQxMDowMDowMFoiLCJ2ZXJzaW9uIjoiOS45LjkiLCJidWlsZCI6OTk5LCJmaWxlIjoiSVBTdXJmLWZvci1NYWMtOS45LjkucGtnIiwidXJsIjoiL2Rvd25sb2FkL0lQU3VyZi1mb3ItTWFjLTkuOS45LnBrZyIsInNpemUiOjEyMywic2hhMjU2IjoiYWJhYmFiYWJhYmFiYWJhYmFiYWJhYmFiYWJhYmFiYWJhYmFiYWJhYmFiYWJhYmFiYWJhYmFiYWJhYmFiYWJhYiIsIm1pbmltdW1fbWFjb3MiOiIxNC4wIiwibm90ZXMiOnsicnUiOiLQndC+0LLQvtC1IiwiZW4iOiJOZXcifX0="
    private let androidSignature = "+1zK6bKYNMSP9lws/LWWnGqBxeiERnSY0bZIKO5z1xRxIT7s+PUICrEGZV1W7nFdT8ElkEmiCvTgJhnCGCmvAQ=="

    private func feed(_ payload: String, _ signature: String) -> Data {
        Data("{\"format\":\"ipsurf-update/1\",\"key\":\"A6EHv/PO\",\"payload\":\"\(payload)\",\"signature\":\"\(signature)\"}".utf8)
    }

    func testTheSiteKeyOpensTheFeed() throws {
        let p = try Updates.verify(feed(payload, signature), key: key)
        let offer = Updates.offer(p)
        XCTAssertEqual(offer.version, "9.9.9")
        XCTAssertEqual(offer.path, "/download/IPSurf-for-Mac-9.9.9.pkg")
        XCTAssertEqual(offer.size, 123)
        XCTAssertEqual(offer.notesRU, "Новое")
    }

    func testAnotherKeyOrAChangedPayloadIsRefused() {
        XCTAssertThrowsError(try Updates.verify(feed(payload, signature))) // the real site key
        var bytes = Data(base64Encoded: payload)!
        bytes[bytes.count - 3] ^= 1
        XCTAssertThrowsError(try Updates.verify(feed(bytes.base64EncodedString(), signature), key: key))
    }

    func testAnAndroidPayloadIsNoMacOffer() {
        XCTAssertThrowsError(try Updates.verify(feed(androidPayload, androidSignature), key: key))
    }

    func testVersionsCompareByNumber() {
        XCTAssertTrue(Updates.newer("0.2.23", than: "0.2.22"))
        XCTAssertTrue(Updates.newer("0.10.0", than: "0.9.9"))
        XCTAssertFalse(Updates.newer("0.2.22", than: "0.2.22"))
        XCTAssertFalse(Updates.newer("0.2.9", than: "0.2.22"))
    }
}
