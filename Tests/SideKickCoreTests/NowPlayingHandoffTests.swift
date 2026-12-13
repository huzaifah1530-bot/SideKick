import XCTest
@testable import SideKickCore

final class NowPlayingHandoffTests: XCTestCase {
    func testRoundTripsThroughTheSharedJSONShape() throws {
        let note = NowPlayingHandoff(bundleID: "com.spotify.client", scheme: "spotify",
                                     timestamp: Date(timeIntervalSince1970: 1_733_270_000))
        let data = try XCTUnwrap(note.jsonData())
        let decoded = try XCTUnwrap(NowPlayingHandoff(data: data))
        XCTAssertEqual(decoded, note)
    }

    func testParsesTheObjectiveCReporterPayload() throws {
        // The exact JSON the injected reporter writes: short keys, epoch seconds.
        let json = #"{"b":"com.google.ios.youtube","s":"youtube","t":1733270000}"#
        let note = try XCTUnwrap(NowPlayingHandoff(data: Data(json.utf8)))
        XCTAssertEqual(note.bundleID, "com.google.ios.youtube")
        XCTAssertEqual(note.scheme, "youtube")
        XCTAssertEqual(note.openURL, URL(string: "youtube://"))
    }

    func testRejectsEmptyOrMalformedNotes() {
        XCTAssertNil(NowPlayingHandoff(data: Data("{}".utf8)))
        XCTAssertNil(NowPlayingHandoff(data: Data(#"{"b":"","s":"x","t":1}"#.utf8)))
        XCTAssertNil(NowPlayingHandoff(data: Data("not json".utf8)))
    }

    func testDefaultWindowCoversOneRefreshButNotAStoppedApp() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        // The reporter refreshes every 10s, so a note one interval old must still count.
        let refreshed = NowPlayingHandoff(bundleID: "a.b", scheme: "a", timestamp: now.addingTimeInterval(-12))
        let stopped = NowPlayingHandoff(bundleID: "a.b", scheme: "a", timestamp: now.addingTimeInterval(-120))
        XCTAssertTrue(refreshed.isFresh(now: now))
        XCTAssertFalse(stopped.isFresh(now: now))
    }

    func testFreshnessWindow() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let recent = NowPlayingHandoff(bundleID: "a.b", scheme: "a", timestamp: now.addingTimeInterval(-60))
        let stale = NowPlayingHandoff(bundleID: "a.b", scheme: "a", timestamp: now.addingTimeInterval(-3600))
        let future = NowPlayingHandoff(bundleID: "a.b", scheme: "a", timestamp: now.addingTimeInterval(120))
        XCTAssertTrue(recent.isFresh(now: now, within: 900))
        XCTAssertFalse(stale.isFresh(now: now, within: 900))
        XCTAssertFalse(future.isFresh(now: now, within: 900))
    }
}
