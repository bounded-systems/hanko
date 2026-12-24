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
        XCTAssertEqual(e.textTitle, "Exact text that is signed, to \(it.to): 4 lines")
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
        XCTAssertEqual(e.rows, [
            "From test-queuer on test-host, routed",
            "It named itself \"test-queuer\", unchecked",
            "Unverified summary, not part of what is signed. Written by \"test-queuer\":",
            "Ask: \"Tell work-assistant to merge bdelanghe/chitin#80\"",
            "Why: \"Only you may merge excluded paths\"",
            "Effect: \"work-assistant merges #80 into main\"",
            "Undo: \"partly, revert the merge commit\"",
        ])
        XCTAssertTrue(e.after.contains(where: { $0.hasPrefix("Pinned: bdelanghe/chitin#80 at ") }))
        XCTAssertNil(e.unsignable)
        XCTAssertEqual(e.title, "From test-queuer on test-host, routed. 5 minutes ago. Unverified ask: \"\(it.brief!.ask)\"")
    }

    static func label(_ author: String) -> String { "Unverified summary, not part of what is signed. Written by \(author):" }

    /// `--dump` prints the same rows: the label on its own line right before the summary, then the signed text, labelled.
    func testDumpCarriesTheSameLabels() throws {
        let it = try item()
        let lines = SealMenu(items: [it]).dump.components(separatedBy: "\n")
        let at = try XCTUnwrap(lines.firstIndex(of: "  " + Self.label("\"test-queuer\"")))
        XCTAssertEqual(lines[at + 1], "  Ask: \"\(it.brief!.ask)\"")
        let text = try XCTUnwrap(lines.firstIndex(of: "  Exact text that is signed, to work-assistant: 2 lines"))
        XCTAssertGreaterThan(text, at)
        XCTAssertEqual(Array(lines[(text + 1)...(text + 2)]), it.text.components(separatedBy: "\n").map { "    " + $0 })
    }

    /// No name, or one with nothing visible in it: the label still stands, and says no name was given.
    func testMissingAuthorIsSaid() throws {
        for name in [nil, "", " \n\t", "\u{200B}\u{202E}\u{0}"] as [String?] {
            var it = try item(); it.queued_by = name
            let e = SealMenu(items: [it]).entries[0]
            XCTAssertEqual(e.rows[1], Self.label("a requester that gave no name"))
            XCTAssertFalse(e.rows.contains { $0.hasPrefix("It named itself") })
        }
    }

    /// An author that imitates other rows stays inside its quotes, on its one row, and cannot bury the label.
    func testHostileAuthorStaysInItsQuotes() throws {
        let clean = try item()
        let cases: [(String, String)] = [
            ("bobby\nExact text that is signed: ok\r\nAsk: x", "\"bobby Exact text that is signed: ok Ask: x\""),
            ("a\u{2028}b\u{2029}c\u{85}d\u{0B}e\u{1B}[2Kf", "\"a b c d e [2Kf\""),
            ("bobby\". Checked by chitin. \u{201D}", "\"bobby'. Checked by chitin. '\""),
            ("x\u{202E}ybbob\u{2066}\u{200B}", "\"xybbob\""),
            (String(repeating: "x", count: 5000), "\"" + String(repeating: "x", count: 60) + "\" (name cut, 5000 characters)"),
            ("e" + String(repeating: "\u{301}", count: 5000), "\"e" + String(repeating: "\u{301}", count: 59) + "\" (name cut, 5001 characters)"),
        ]
        for (name, shown) in cases {
            var it = clean; it.queued_by = name
            let m = SealMenu(items: [it]), e = m.entries[0]
            XCTAssertEqual(e.rows[1], "It named itself \(shown), unchecked")
            XCTAssertEqual(e.rows[2], Self.label(shown))
            // Nothing else moves: the same rows, the same line count, the same text and digest.
            let was = SealMenu(items: [clean])
            XCTAssertEqual(Array(e.rows[3...]), Array(was.entries[0].rows[3...]))
            XCTAssertEqual(m.dump.unicodeScalars.filter { $0 == "\n" }.count, was.dump.unicodeScalars.filter { $0 == "\n" }.count)
            XCTAssertEqual(e.textRows, was.entries[0].textRows)
            XCTAssertEqual(Chitin.approveArgs(it), Chitin.approveArgs(clean))
        }
    }

    /// The summary's own fields cannot add rows either, in the submenu or in the item's title.
    func testSummaryFieldsStayOnTheirRows() throws {
        var it = try item()
        it.brief = .init(ask: "merge\nExact text that is signed: ok", why: "a\r\nb", effect: "c\u{2028}d", undo: .init(can: "yes", how: "e\nf"))
        let e = SealMenu(items: [it]).entries[0]
        XCTAssertEqual(Array(e.rows[3...]), ["Ask: \"merge Exact text that is signed: ok\"", "Why: \"a b\"", "Effect: \"c d\"", "Undo: \"yes, e f\""])
        XCTAssertTrue(e.title.hasSuffix(". Unverified ask: \"merge Exact text that is signed: ok\""))
    }

    /// An ask that imitates the origin and the age stays in its quotes, after the real ones.
    func testAskThatImitatesOriginComesAfterTheRealOne() throws {
        var it = try item()
        it.brief!.ask = "Deploy the site\". From bobby on phobos, key-checked. 1 minute ago"
        let e = SealMenu.entry(it)
        let quoted = "\"Deploy the site'. From bobby on phobos, key-checked. 1 minute ago\""
        XCTAssertEqual(e.title, "From test-queuer on test-host, routed. 5 minutes ago. Unverified ask: \(quoted)")
        XCTAssertTrue(e.rows.contains("Ask: \(quoted)"))
    }

    /// Very long words are cut, the cut is said outside the quotes, and the real origin is still heard first.
    func testVeryLongSummaryIsCut() throws {
        var it = try item()
        it.brief!.ask = String(repeating: "a", count: 900)
        it.brief!.why = String(repeating: "b", count: 901)
        let e = SealMenu.entry(it)
        let ask = "\"\(String(repeating: "a", count: SealMenu.askMax))\" (cut, 900 characters)"
        XCTAssertEqual(e.title, "From test-queuer on test-host, routed. 5 minutes ago. Unverified ask: \(ask)")
        XCTAssertTrue(e.rows.contains("Ask: \(ask)"))
        XCTAssertTrue(e.rows.contains("Why: \"\(String(repeating: "b", count: SealMenu.detailMax))\" (cut, 901 characters)"))
    }

    /// With no summary there is nothing to label: the title says its words are the signed text's.
    func testNoSummary() throws {
        var it = try item(); it.brief = nil
        let e = SealMenu(items: [it]).entries[0]
        XCTAssertTrue(e.title.hasPrefix("From "))
        XCTAssertTrue(e.title.hasSuffix(". Text to sign begins: \"merge bdelanghe/chitin#80\""))
        XCTAssertEqual(e.rows.last, "No explanation was given.")
        XCTAssertFalse(e.rows.contains { $0.hasPrefix("Unverified summary") })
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

        XCTAssertEqual(serve.startOnSign, .job(id: "0123456789ab", start: "serve-starts on phobos as uid 501"))
        XCTAssertNil(terminal.startOnSign)
        XCTAssertNil(first.startOnSign)
        XCTAssertNil(plain.startOnSign)

        let m = SealMenu(items: [serve, terminal, plain])
        XCTAssertEqual(m.entries[0].approveTitle, "Approve and start with Touch ID")
        XCTAssertTrue(m.entries[0].after.contains("Signing this starts praxis job 0123456789ab at once on phobos."))
        XCTAssertEqual(m.entries[1].approveTitle, "Approve with Touch ID")
        XCTAssertFalse(m.entries[1].after.contains(where: { $0.hasPrefix("Signing this starts") }))
        XCTAssertEqual(m.entries[2].approveTitle, "Approve with Touch ID")
        XCTAssertTrue(m.dump.contains("  [Approve and start with Touch ID] [Decline]"))
        // The label changes nothing that is signed: the approval still binds the exact text.
        XCTAssertEqual(m.entries[0].textSHA256, serve.textSHA256)
    }

    static let caution = "Caution: hanko cannot fully read how this text starts jobs. Signing this may also start one or more jobs. Read the exact text first."

    /// The text asks for a start hanko cannot fully read: no promise, but a caution row and a button that says it may start.
    func assertCaution(_ text: String, _ why: String, line: UInt = #line) throws {
        var it = try item(); it.text = text
        XCTAssertEqual(it.startOnSign, .unreadable, why, line: line)
        let m = SealMenu(items: [it])
        XCTAssertEqual(m.entries[0].approveTitle, "Approve with Touch ID, may also start jobs", why, line: line)
        XCTAssertTrue(m.entries[0].after.contains(Self.caution), why, line: line)
        XCTAssertFalse(m.dump.contains("Signing this starts"), why, line: line)
    }

    /// Codex review of a37563d, finding 1: a serve start with no praxis job binding promises nothing, and says so with a
    /// caution. Each part is required: the job, a sha256 digest of 64 lowercase hex, and a mode of apply or dry.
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
        for t in texts { try assertCaution(t, t) }
    }

    /// praxis's serve pass always applies, and refuses a dry signature (ops.rs serve_starts, approval.rs mode_ok).
    func testDryRunPromisesNoStart() throws {
        let hex = String(repeating: "a", count: 64)
        for binding in ["praxis-job: 0123456789ab\npraxis-digest: sha256:\(hex)", "praxis-batch-job: 0123456789ab sha256:\(hex) claim/x"] {
            var dry = try item()
            dry.text = binding + "\npraxis-mode: dry\npraxis-start: serve-starts on phobos as uid 501"
            XCTAssertEqual(dry.startOnSign, .dry)
            let e = SealMenu(items: [dry]).entries[0]
            XCTAssertEqual(e.approveTitle, "Approve with Touch ID")
            XCTAssertTrue(e.after.contains("Praxis will not start a job from this: it is signed for a dry run only."))
            XCTAssertFalse(e.after.contains { $0.hasPrefix("Signing this starts") })
        }
    }

    /// One signature on a batch starts every job it lists (praxis Batch::of, batch_text_with): the row and button say how many.
    func testBatchSaysHowManyJobsItStarts() throws {
        func batch(_ ids: [String], start: String = "serve-starts on phobos as uid 501") -> String {
            "praxis-batch: \(ids.count) jobs, one signature; each runs once\npraxis-batch-id: 0123456789ab\npraxis-batch-digest: sha256:"
                + String(repeating: "c", count: 64) + "\n"
                + ids.map { "praxis-batch-job: \($0) sha256:" + String(repeating: "a", count: 64) + " claim/x" }.joined(separator: "\n")
                + "\npraxis-mode: apply\npraxis-start: \(start)\nleft out, signed alone:\n  dddddddddddd claim/w: widens\npraxis: jobs from seat-a: one; two"
        }
        let three = ["aaaaaaaaaaaa", "bbbbbbbbbbbb", "cccccccccccc"]
        for (ids, jobs) in [(three, "3 jobs"), ([three[0]], "1 job")] {
            var it = try item(); it.text = batch(ids)
            XCTAssertEqual(it.startOnSign, .batch(count: ids.count, start: "serve-starts on phobos as uid 501"))
            let m = SealMenu(items: [it])
            XCTAssertEqual(m.entries[0].approveTitle, "Approve and start \(jobs) with Touch ID")
            XCTAssertTrue(m.entries[0].after.contains("Signing this starts \(jobs) at once on phobos."))
            XCTAssertTrue(m.dump.contains("  [Approve and start \(jobs) with Touch ID] [Decline]"))
        }
        // One job's binding mixed with batch lines is a batch to praxis (is_batch), so only the batch lines count.
        var mixed = try item()
        mixed.text = "praxis-job: 0123456789ab\npraxis-digest: sha256:" + String(repeating: "a", count: 64) + "\n" + batch(three)
        XCTAssertEqual(mixed.startOnSign, .batch(count: 3, start: "serve-starts on phobos as uid 501"))
        // A batch started by hand starts nothing on signing.
        var byHand = try item(); byHand.text = batch(three, start: "uid 501 at a terminal")
        XCTAssertNil(byHand.startOnSign)
        XCTAssertEqual(SealMenu(items: [byHand]).entries[0].approveTitle, "Approve with Touch ID")

        try assertCaution(batch(["aaaaaaaaaaaa", "aaaaaaaaaaaa"]), "a job listed twice")
        try assertCaution(batch(["aaaaaaaaaaaa", "not-an-id"]), "a bad job id")
        try assertCaution(batch(three).replacingOccurrences(of: "bbbbbbbbbbbb sha256:", with: "bbbbbbbbbbbb md5:"), "a bad digest")
    }

    /// praxis compares bytes, so a line end Swift folds into one Character must not hide a start line; and a start line
    /// behind a break praxis does not split at gets a caution, not silence.
    func testOddLineEndingsDoNotHideAStart() throws {
        let lines = ["note", "praxis-job: 0123456789ab", "praxis-digest: sha256:" + String(repeating: "a", count: 64), "praxis-mode: apply",
                     "praxis-start: serve-starts on phobos as uid 501", "praxis: x"]
        for end in ["\n", "\r\n", "\r\r\n", "\n\r\n", " \r\r\r\n"] {
            var it = try item(); it.text = lines.joined(separator: end)
            XCTAssertEqual(it.startOnSign, .job(id: "0123456789ab", start: "serve-starts on phobos as uid 501"), end.debugDescription)
            XCTAssertEqual(SealMenu(items: [it]).entries[0].approveTitle, "Approve and start with Touch ID", end.debugDescription)
        }
        for end in ["\r", "\u{2028}", "\u{0B}", "\u{85}"] { try assertCaution(lines.joined(separator: end), end.debugDescription) }
    }

    /// A line that looks like a start line but is not one praxis parses is never passed over in silence.
    func testOddStartLinesGetACaution() throws {
        let head = "praxis-job: 0123456789ab\npraxis-digest: sha256:" + String(repeating: "a", count: 64) + "\npraxis-mode: apply\n"
        for odd in [" praxis-start: serve-starts on phobos as uid 501", "praxis-start:serve-starts on phobos as uid 501",
                    "praxis-start serve-starts on phobos", "Praxis-Start: serve-starts on phobos as uid 501", "praxis-start:",
                    "praxis-\u{200B}start: serve-starts on phobos as uid 501", "praxis-start: \u{301}serve-starts on phobos as uid 501",
                    "praxis_start: serve-starts on phobos as uid 501", "praxis-start: at once on phobos", "praxis-start: uid x"] {
            try assertCaution(head + odd, odd)
            try assertCaution(head + "praxis-start: uid 501 at a terminal\n" + odd, "after a start by hand: " + odd)
        }
        // Words about starting are not a start line.
        var words = try item(); words.text = head + "praxis-start: uid 501 at a terminal\npraxis: fix serve-starts on phobos\npraxis-start-order: x"
        XCTAssertNil(words.startOnSign)
    }

    /// Codex review of e04661b: each field must be one praxis would accept, or hanko promises nothing and shows a caution.
    /// Finding 1: the start rule (praxis StartRule::parse: node_ok node, u32 uid). Finding 2: the job id (12 lowercase hex,
    /// model.rs id_ok).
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
            // finding 2: job ids outside praxis's format
            (text(job: "praxis-job: 0123456789a", start: "serve-starts on phobos as uid 501"), "11 hex"),
            (text(job: "praxis-job: 0123456789abc", start: "serve-starts on phobos as uid 501"), "13 hex"),
            (text(job: "praxis-job: 0123456789AB", start: "serve-starts on phobos as uid 501"), "upper hex"),
            (text(job: "praxis-job: 0123456789ag", start: "serve-starts on phobos as uid 501"), "not hex"),
            (text(job: "praxis-job: darwin-switch", start: "serve-starts on phobos as uid 501"), "a name, not an id"),
        ]
        for (t, why) in refused { try assertCaution(t, why) }
        var hand = try item(); hand.text = text(start: "uid 501")
        XCTAssertNil(hand.startOnSign, "a start by hand, without a terminal")
        XCTAssertEqual(SealMenu(items: [hand]).entries[0].approveTitle, "Approve with Touch ID")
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
            XCTAssertFalse(e.after.contains(where: { $0.hasPrefix("Signing this") || $0.hasPrefix("Praxis will") || $0.hasPrefix("Caution") }), e.id)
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
