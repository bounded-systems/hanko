import Foundation
import XCTest
@testable import HankoKit

final class MenuModelTests: XCTestCase {
    func item() throws -> PendingItem {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "list", withExtension: "json", subdirectory: "Fixtures"))
        return try XCTUnwrap(PendingDecoder.decode(Data(contentsOf: url)).first)
    }

    /// The menu shows the exact signed text: its rows rejoin to the text byte for byte, nothing cut.
    func testTextRowsRejoinToExactText() throws {
        var it = try item()
        it.text = "line one\n\nline three with a long tail " + String(repeating: "x", count: 600) + "\n"
        let e = try XCTUnwrap(SealMenu(items: [it]).entries.first)
        XCTAssertEqual(e.textRows.joined(separator: "\n"), it.text)
        XCTAssertEqual(e.textTitle, "What you sign, to \(it.to): 4 lines")
        XCTAssertEqual(e.textSHA256, it.textSHA256)
        // The text lives only in its own submenu, never among hanko's own rows.
        XCTAssertFalse(e.rows.contains(where: { $0.hasPrefix("line one") }))
        XCTAssertTrue(SealMenu(items: [it]).dump.contains("\n    (blank line)\n"))
    }

    /// Origin is the first row; the brief is labelled as the queuer's unverified words; pins are shown.
    func testOriginFirstBriefLabelledPinsShown() throws {
        let it = try item()
        let e = try XCTUnwrap(SealMenu(items: [it]).entries.first)
        XCTAssertEqual(e.rows.first, it.originLine)
        XCTAssertTrue(e.rows.contains("Written by test-queuer, unverified, not part of what is signed:"))
        XCTAssertTrue(e.after.contains(where: { $0.hasPrefix("Pinned: bdelanghe/chitin#80 at ") }))
        XCTAssertNil(e.unsignable)
        XCTAssertTrue(e.title.hasPrefix(it.brief!.ask))
    }

    /// Only signable items are counted; the rest are named in words and offer Decline only.
    func testCountsOnlySignableAndNamesTheRest() throws {
        let ok = try item()
        var old = try item(); old.id = "aaaaaaaaaaaa"; old.expired = true
        let m = SealMenu(items: [ok, old])
        XCTAssertEqual(m.waiting, 1)
        XCTAssertEqual(m.stale, 1)
        XCTAssertEqual(m.summary, "Hanko: 1 waiting for your signature, 1 that can only be declined")
        XCTAssertEqual(m.entries[1].unsignable, "It has expired.")
        XCTAssertTrue(m.entries[1].title.hasPrefix("Decline only: "))
        XCTAssertTrue(m.dump.contains("  [Decline]\n") || m.dump.hasSuffix("  [Decline]"))
        XCTAssertEqual(SealMenu(items: []).summary, "Hanko: nothing waiting for your signature")
    }

    /// One touch per decision: a praxis job signed to start on signing says, before the touch, that the touch starts it.
    /// Any other start (a terminal) or a text that is not a praxis job keeps the plain approve label.
    func testSaysWhenSigningAlsoStartsTheJob() throws {
        let head = "praxis-job: 0123456789ab\npraxis-digest: sha256:" + String(repeating: "a", count: 64) + "\npraxis-mode: apply\npraxis-boundary: session\n"
        var serve = try item()
        serve.text = head + "praxis-start: serve-starts on phobos as uid 501\npraxis: darwin switch"
        var terminal = try item(); terminal.id = "bbbbbbbbbbbb"
        terminal.text = head + "praxis-start: uid 501 at a terminal\npraxis: darwin switch"
        // praxis reads the first praxis-start line; so does hanko.
        var first = try item(); first.id = "cccccccccccc"
        first.text = head + "praxis-start: uid 501 at a terminal\npraxis-start: serve-starts on phobos as uid 501"
        let plain = try item()

        XCTAssertEqual(serve.startsOnSign, "serve-starts on phobos as uid 501")
        XCTAssertNil(terminal.startsOnSign)
        XCTAssertNil(first.startsOnSign)
        XCTAssertNil(plain.startsOnSign)

        let m = SealMenu(items: [serve, terminal, plain])
        XCTAssertEqual(m.entries[0].approveTitle, "Approve and start with Touch ID")
        XCTAssertTrue(m.entries[0].after.contains("Signing this also starts the job: serve-starts on phobos as uid 501."))
        XCTAssertEqual(m.entries[1].approveTitle, "Approve with Touch ID")
        XCTAssertFalse(m.entries[1].after.contains(where: { $0.hasPrefix("Signing this also starts") }))
        XCTAssertEqual(m.entries[2].approveTitle, "Approve with Touch ID")
        XCTAssertTrue(m.dump.contains("  [Approve and start with Touch ID] [Decline]"))
        // The label changes nothing that is signed: the approval still binds the exact text.
        XCTAssertEqual(m.entries[0].textSHA256, serve.textSHA256)
    }

    /// An unsignable item is refused without running chitin (a guard, not a crash).
    func testApproveRefusesUnsignableWithoutRunningChitin() async throws {
        var it = try item(); it.expired = true
        let r = FakeRunner(CommandResult(status: 0, stdout: "", stderr: ""))
        let out = await Chitin(path: "/c", runner: r).approve(it)
        XCTAssertEqual(out.status, 2)
        XCTAssertTrue(r.calls.isEmpty)
    }

    func testPendingDirFollowsChitinStateDir() {
        XCTAssertEqual(QueueWatch.defaultPath(env: [:], home: "/Users/x"), "/Users/x/.local/state/chitin/pending")
        XCTAssertEqual(QueueWatch.defaultPath(env: ["XDG_STATE_HOME": "/s"], home: "/Users/x"), "/s/chitin/pending")
        XCTAssertEqual(QueueWatch.defaultPath(env: ["CHITIN_STATE_DIR": "/c", "XDG_STATE_HOME": "/s"], home: "/Users/x"), "/c/pending")
    }

    /// A burst of queue changes is folded into one call.
    func testQueueWatchFiresOnceForABurst() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("hanko-watch-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let fired = expectation(description: "fired")
        let count = Counter()
        let w = QueueWatch(path: dir.path, debounce: 0.3) { count.bump(); fired.fulfill() }
        XCTAssertTrue(w.start())
        for n in 0..<5 { try Data("{}".utf8).write(to: dir.appendingPathComponent("\(n).json")) }
        wait(for: [fired], timeout: 3)
        Thread.sleep(forTimeInterval: 0.6)
        XCTAssertEqual(count.value, 1)
        w.stop()
        XCTAssertFalse(QueueWatch(path: dir.path + "/missing") {}.start())
    }
}

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    func bump() { lock.lock(); n += 1; lock.unlock() }
    var value: Int { lock.lock(); defer { lock.unlock() }; return n }
}
