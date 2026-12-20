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

        XCTAssertEqual(serve.startOnSign, PendingItem.StartOnSign(job: "0123456789ab", digest: "sha256:" + String(repeating: "a", count: 64),
                                                                   mode: "apply", start: "serve-starts on phobos as uid 501"))
        XCTAssertNil(terminal.startOnSign)
        XCTAssertNil(first.startOnSign)
        XCTAssertNil(plain.startOnSign)

        let m = SealMenu(items: [serve, terminal, plain])
        XCTAssertEqual(m.entries[0].approveTitle, "Approve and start with Touch ID")
        XCTAssertTrue(m.entries[0].after.contains("Signing this also starts the job of praxis job 0123456789ab: serve-starts on phobos as uid 501."))
        XCTAssertEqual(m.entries[1].approveTitle, "Approve with Touch ID")
        XCTAssertFalse(m.entries[1].after.contains(where: { $0.hasPrefix("Signing this also starts") }))
        XCTAssertEqual(m.entries[2].approveTitle, "Approve with Touch ID")
        XCTAssertTrue(m.dump.contains("  [Approve and start with Touch ID] [Decline]"))
        // The label changes nothing that is signed: the approval still binds the exact text.
        XCTAssertEqual(m.entries[0].textSHA256, serve.textSHA256)
    }

    /// Codex review of a37563d, finding 1: a serve start with no praxis job binding promises nothing. Each part of the
    /// binding is required: the job, a sha256 digest of 64 lowercase hex, and a mode of apply or dry.
    func testNoStartPromiseWithoutTheJobBinding() throws {
        let digest = "praxis-digest: sha256:" + String(repeating: "a", count: 64)
        let start = "praxis-start: serve-starts on phobos as uid 501"
        let texts = [
            start,                                                                              // no binding at all
            "praxis-start-order: 0123456789ab\n\(digest)\npraxis-mode: apply\n\(start)",           // a start order, not a sign
            "praxis-job: 0123456789ab\npraxis-mode: apply\n\(start)",                              // no digest
            "praxis-job: 0123456789ab\npraxis-digest: deadbeef\npraxis-mode: apply\n\(start)",      // digest not sha256:
            "praxis-job: 0123456789ab\npraxis-digest: sha256:" + String(repeating: "A", count: 64) + "\npraxis-mode: apply\n\(start)", // upper hex
            "praxis-job: 0123456789ab\npraxis-digest: sha256:abc\npraxis-mode: apply\n\(start)",    // short digest
            "praxis-job: 0123456789ab\n\(digest)\n\(start)",                                        // no mode
            "praxis-job: 0123456789ab\n\(digest)\npraxis-mode: maybe\n\(start)",                   // unknown mode
            "praxis-job: \n\(digest)\npraxis-mode: apply\n\(start)",                               // empty job
            "praxis-job: two words\n\(digest)\npraxis-mode: apply\n\(start)",                      // not one token
        ]
        for t in texts {
            var it = try item(); it.text = t
            XCTAssertNil(it.startOnSign, t)
            XCTAssertEqual(SealMenu(items: [it]).entries[0].approveTitle, "Approve with Touch ID", t)
        }
        var dry = try item()
        dry.text = "praxis-job: 0123456789ab\n\(digest)\npraxis-mode: dry\n\(start)"
        XCTAssertEqual(dry.startOnSign?.mode, "dry")
        XCTAssertTrue(SealMenu(items: [dry]).entries[0].after.contains("Signing this also starts a dry run of praxis job 0123456789ab: serve-starts on phobos as uid 501."))
    }

    /// Codex review of e04661b: each field must be one praxis would accept, and a batch is never a one-job start.
    /// Finding 1: the start rule (praxis StartRule::parse: node_ok node, u32 uid). Finding 2: the job id (12 lowercase hex,
    /// model.rs id_ok). Finding 3: any `praxis-batch-job: ` line makes praxis read the text as a batch (is_batch).
    func testNoStartPromiseUnlessPraxisWouldAcceptEveryField() throws {
        let job = "praxis-job: 0123456789ab"
        let digest = "praxis-digest: sha256:" + String(repeating: "a", count: 64)
        let mode = "praxis-mode: apply"
        func text(job: String = job, start: String) -> String { "\(job)\n\(digest)\n\(mode)\npraxis-start: \(start)" }
        let refused: [(String, String)] = [
            // finding 1: start rules praxis would not parse as a serve start
            (text(start: "serve-starts on phobos"), "no uid"),
            (text(start: "serve-starts on phobos as uid"), "empty uid"),
            (text(start: "serve-starts on phobos as uid "), "empty uid, trailing space trimmed"),
            (text(start: "serve-starts on phobos as uid -1"), "negative uid"),
            (text(start: "serve-starts on phobos as uid +501"), "signed uid"),
            (text(start: "serve-starts on phobos as uid 5O1"), "letter in uid"),
            (text(start: "serve-starts on phobos as uid 4294967296"), "uid over u32"),
            (text(start: "serve-starts on phobos as uid 501 x"), "trailing word"),
            (text(start: "serve-starts on phobos as uid ٥٠١"), "non-ASCII digits"),
            (text(start: "serve-starts on  as uid 501"), "empty node"),
            (text(start: "serve-starts on -phobos as uid 501"), "node starts with a dash"),
            (text(start: "serve-starts on bobby@phobos as uid 501"), "node with a user part"),
            (text(start: "serve-starts on pho bos as uid 501"), "node with a space"),
            (text(start: "serve-starts on pho;bos as uid 501"), "node with shell syntax"),
            (text(start: "serve-starts on phöbos as uid 501"), "non-ASCII node"),
            (text(start: "serve-starts on " + String(repeating: "n", count: 101) + " as uid 501"), "node over 100"),
            (text(start: "serve-starts phobos as uid 501"), "no ' on '"),
            (text(start: "uid 501"), "uid start without a terminal"),
            // finding 2: job ids outside praxis's format
            (text(job: "praxis-job: 0123456789a", start: "serve-starts on phobos as uid 501"), "11 hex"),
            (text(job: "praxis-job: 0123456789abc", start: "serve-starts on phobos as uid 501"), "13 hex"),
            (text(job: "praxis-job: 0123456789AB", start: "serve-starts on phobos as uid 501"), "upper hex"),
            (text(job: "praxis-job: 0123456789ag", start: "serve-starts on phobos as uid 501"), "not hex"),
            (text(job: "praxis-job: darwin-switch", start: "serve-starts on phobos as uid 501"), "a name, not an id"),
            // finding 3: one job's binding mixed with batch lines is a batch to praxis
            (text(start: "serve-starts on phobos as uid 501") + "\npraxis-batch-job: 0123456789ab sha256:" + String(repeating: "a", count: 64) + " claim/x", "batch line after"),
            ("praxis-batch-job: ba9876543210 sha256:" + String(repeating: "b", count: 64) + " claim/y\n" + text(start: "serve-starts on phobos as uid 501"), "batch line before"),
            ("praxis-batch: 1 jobs, one signature; each runs once\npraxis-batch-id: 0123456789ab\npraxis-batch-digest: sha256:" + String(repeating: "c", count: 64)
                + "\npraxis-batch-job: 0123456789ab sha256:" + String(repeating: "a", count: 64) + " claim/x\n\(mode)\npraxis-start: serve-starts on phobos as uid 501", "a pure batch"),
        ]
        for (t, why) in refused {
            var it = try item(); it.text = t
            XCTAssertNil(it.startOnSign, why)
            let e = SealMenu(items: [it]).entries[0]
            XCTAssertEqual(e.approveTitle, "Approve with Touch ID", why)
            XCTAssertFalse(e.after.contains { $0.hasPrefix("Signing this also starts") }, why)
        }
        let accepted: [(String, String)] = [
            (text(start: "serve-starts on phobos as uid 501"), "plain"),
            (text(start: "serve-starts on orthrus.tail-net_1 as uid 0"), "node with . _ and digits, uid 0"),
            (text(start: "serve-starts on phobos as uid 4294967295"), "u32 max"),
            (text(start: "serve-starts on phobos as uid 501").replacingOccurrences(of: "\n", with: "\r\n"), "CRLF lines, as Rust lines() reads them"),
        ]
        for (t, why) in accepted {
            var it = try item(); it.text = t
            XCTAssertNotNil(it.startOnSign, why)
            XCTAssertEqual(SealMenu(items: [it]).entries[0].approveTitle, "Approve and start with Touch ID", why)
        }
    }

    /// Codex review of a37563d, finding 2: an item that can only be declined promises no start, whatever its text says.
    func testNoStartPromiseOnAnUnsignableItem() throws {
        let text = "praxis-job: 0123456789ab\npraxis-digest: sha256:" + String(repeating: "a", count: 64)
            + "\npraxis-mode: apply\npraxis-start: serve-starts on phobos as uid 501"
        var expired = try item(); expired.text = text; expired.expired = true
        var declined = try item(); declined.id = "dddddddddddd"; declined.text = text; declined.declined = true
        var badBlob = try item(); badBlob.id = "eeeeeeeeeeee"; badBlob.text = text; badBlob.blobs_ok = false
        var noOrigin = try item(); noOrigin.id = "ffffffffffff"; noOrigin.text = text; noOrigin.origin = nil
        let m = SealMenu(items: [expired, declined, badBlob, noOrigin])
        for e in m.entries {
            XCTAssertNotNil(e.unsignable)
            XCTAssertFalse(e.after.contains(where: { $0.hasPrefix("Signing this also starts") }), e.id)
            XCTAssertEqual(e.approveTitle, "Approve with Touch ID", e.id)
        }
        XCTAssertFalse(m.dump.contains("Approve and start"))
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
