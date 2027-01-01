import Foundation
import XCTest
@testable import HankoKit

final class FakeRunner: CommandRunner, @unchecked Sendable {
    var calls: [[String]] = []
    let reply: CommandResult
    init(_ reply: CommandResult) { self.reply = reply }
    func run(_ program: String, _ args: [String]) async -> CommandResult {
        calls.append([program] + args)
        return reply
    }
}

final class HankoKitTests: XCTestCase {
    func fixture(_ name: String) throws -> Data {
        let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"))
        return try Data(contentsOf: url)
    }

    /// chitin's own contract fixture (test/fixtures/hanko/list.json) decodes: drift in chitin's list fails here.
    func testDecodesChitinListFixture() throws {
        let items = try PendingDecoder.decode(fixture("list"))
        let it = try XCTUnwrap(items.first)
        XCTAssertEqual(it.id, "e6070e991555")
        XCTAssertEqual(it.as, "bobby")
        XCTAssertEqual(it.brief?.undo?.can, "partly")
        XCTAssertEqual(it.pins?.first?.pr, 80)
        XCTAssertEqual(it.originLine, "From test-queuer on test-host, routed")
        XCTAssertNil(it.unsignableReason)
    }

    /// The approval binds to the full sha256 of the exact text: it agrees with chitin's 8-hex text_hash and with answer-approve.json.
    func testTextSHA256MatchesChitin() throws {
        let it = try XCTUnwrap(PendingDecoder.decode(fixture("list")).first)
        XCTAssertEqual(String(it.textSHA256.prefix(8)), it.text_hash)
        let answer = try JSONSerialization.jsonObject(with: fixture("answer-approve")) as? [String: Any]
        XCTAssertEqual(answer?["text_sha256"] as? String, it.textSHA256)
    }

    func testUnsignableItemsOfferDeclineOnly() throws {
        var it = try XCTUnwrap(PendingDecoder.decode(fixture("list")).first)
        it.expired = true
        XCTAssertNotNil(it.unsignableReason)
        it.expired = false
        it.blobs_ok = false
        XCTAssertNotNil(it.unsignableReason)
        it.blobs_ok = true
        it.unpinned = "it asks to merge a pull request it does not pin"
        XCTAssertEqual(it.unsignableReason, "it asks to merge a pull request it does not pin")
    }

    func testCannotRunShowsWhyEvenWhenExpired() throws {
        let json = #"[{"id":"e6070e991555","as":"bobby","to":"x","text":"t","expired":true,"cannot_run":"cannot run: a/b#1: head red: eval (required)"}]"#
        var it = try XCTUnwrap(PendingDecoder.decode(Data(json.utf8)).first)
        XCTAssertEqual(it.unsignableReason, "It cannot run: a/b#1: head red: eval (required).")
        it.cannot_run = "a/b#1: pin moved"
        XCTAssertEqual(it.unsignableReason, "It cannot run: a/b#1: pin moved.")
    }

    func testEmptyCannotRunIsStillDeclineOnly() async throws {
        var it = try XCTUnwrap(PendingDecoder.decode(fixture("list")).first)
        XCTAssertNil(it.unsignableReason)
        it.cannot_run = ""
        XCTAssertEqual(it.unsignableReason, "It cannot run (chitin gave no reason).")
        let r = FakeRunner(CommandResult(status: 0, stdout: "", stderr: ""))
        let res = await Chitin(path: "/fake/chitin", runner: r).approve(it)
        XCTAssertEqual(res.status, 2)
        XCTAssertEqual(r.calls, [], "approve must never reach chitin for an item that cannot run")
    }

    func testCommandsAreExactlyOneItem() async throws {
        let it = try XCTUnwrap(PendingDecoder.decode(fixture("list")).first)
        let r = FakeRunner(CommandResult(status: 0, stdout: "", stderr: ""))
        let c = Chitin(path: "/fake/chitin", runner: r)
        _ = await c.approve(it)
        _ = await c.decline(it)
        XCTAssertEqual(r.calls, [
            ["/fake/chitin", "approve", "e6070e991555", "--text-sha256", it.textSHA256],
            ["/fake/chitin", "decline", "e6070e991555"],
        ])
    }

    func testListKeepsOnlyBobbysItemsAndReportsFailure() async throws {
        let json = String(decoding: try fixture("list"), as: UTF8.self)
        let ok = Chitin(path: "/c", runner: FakeRunner(CommandResult(status: 0, stdout: json, stderr: "")))
        let items = try await ok.list()
        XCTAssertEqual(items.map(\.id), ["e6070e991555"])
        let bad = Chitin(path: "/c", runner: FakeRunner(CommandResult(status: 1, stdout: "", stderr: "boom")))
        do {
            _ = try await bad.list()
            XCTFail("expected a failure")
        } catch {
            XCTAssertEqual(error as? ChitinError, .failed("boom"))
        }
    }

    func testStateReadsIntentJSON() async {
        let c = Chitin(path: "/c", runner: FakeRunner(CommandResult(status: 0, stdout: #"{"state":"approved","id":"x"}"#, stderr: "")))
        let s = await c.state("x")
        XCTAssertEqual(s, "approved")
    }

    func testDefaultPathPrefersDefaults() {
        let d = UserDefaults(suiteName: "hanko-test-\(UUID().uuidString)")!
        XCTAssertEqual(Chitin.defaultPath(home: "/Users/x", defaults: d), "/Users/x/.nix-profile/bin/chitin")
        d.set("/nix/store/abc/bin/chitin", forKey: "chitinPath")
        XCTAssertEqual(Chitin.defaultPath(home: "/Users/x", defaults: d), "/nix/store/abc/bin/chitin")
    }
}
