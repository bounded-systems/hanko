import Foundation

/// What the menu bar item shows, built from `chitin pending` (docs/HANKO.md "List"). Plain data, so tests and `--dump`
/// read exactly what VoiceOver will read. Every state is words; nothing is carried by colour or the icon alone.
public struct SealMenu: Equatable, Sendable {
    public struct Entry: Equatable, Sendable {
        public var id: String
        /// The item's row in the menu: ask (or the text's first line), then origin, then age.
        public var title: String
        /// The submenu, top to bottom: `rows` (origin first, then the queuer's brief, labelled unverified), then the
        /// `textTitle` row whose own submenu holds the exact signed text line by line with nothing cut (a structural
        /// boundary: a text line can never pass for one of hanko's rows), then `after` (pins, why it can't be signed).
        /// Approve and Decline are added after these by the app.
        public var rows: [String]
        public var textTitle: String
        /// The lines of `text` exactly, so `textRows.joined(separator: "\n") == item.text`. Blank lines are shown as "(blank line)".
        public var textRows: [String]
        public var after: [String]
        /// What an approval binds to: the sha256 of the text these rows show.
        public var textSHA256: String
        /// nil when the item may be approved; otherwise why only Decline is offered.
        public var unsignable: String?
        /// The approve row's label. It says so when the touch also starts jobs, or may (`startOnSign`), and the item can be signed.
        public var approveTitle: String
    }

    /// Items that can still be signed: the number beside the seal.
    public var waiting: Int
    /// Listed but not signable (expired, declined, a bad blob, unpinned): named separately, never counted.
    public var stale: Int
    /// The status item's accessibility label and the menu's first row.
    public var summary: String
    public var entries: [Entry]

    public init(items: [PendingItem]) {
        entries = items.map(Self.entry)
        waiting = entries.filter { $0.unsignable == nil }.count
        stale = entries.count - waiting
        var s = waiting == 0 ? "Hanko: nothing waiting for your signature"
            : "Hanko: \(waiting) waiting for your signature"
        if stale > 0 { s += ", \(stale) that can only be declined" }
        summary = s
    }

    /// The menu when chitin could not be read: said in words, with the reason.
    public static func unavailable(_ why: String) -> SealMenu {
        var m = SealMenu(items: [])
        m.summary = "Hanko: could not read chitin: \(why)"
        return m
    }

    static func entry(_ item: PendingItem) -> Entry {
        let lines = item.text.components(separatedBy: "\n")
        var rows = [item.originLine]
        if let q = item.queued_by { rows.append("It named itself \(q), unchecked") }
        if let b = item.brief {
            rows.append("Written by \(item.queued_by ?? "the queuer"), unverified, not part of what is signed:")
            rows.append("Ask: \(b.ask)")
            rows.append("Why: \(b.why)")
            rows.append("Effect: \(b.effect)")
            if let u = b.undo { rows.append("Undo: \([u.can, u.how].compactMap { $0 }.joined(separator: ", "))") }
        } else {
            rows.append("No explanation was given.")
        }
        let textTitle = "What you sign, to \(item.to): \(lines.count) \(lines.count == 1 ? "line" : "lines")"
        var after: [String] = []
        for p in item.pins ?? [] { after.append("Pinned: \(p.repo)#\(p.pr) at \(String(p.sha.prefix(12)))") }
        let unsignable = item.unsignableReason
        // Bobby's rule (2026-12-20): one touch per decision. Say so before the touch, in the words fleet rows use, and only
        // when the touch can happen: an item that can only be declined starts nothing.
        var approveTitle = "Approve with Touch ID"
        switch unsignable == nil ? item.startOnSign : nil {
        case .job(let id, let start):
            after.append("Signing this starts praxis job \(id) at once on \(PendingItem.serveNode(start)).")
            approveTitle = "Approve and start with Touch ID"
        case .batch(let count, let start):
            let jobs = count == 1 ? "1 job" : "\(count) jobs"
            after.append("Signing this starts \(jobs) at once on \(PendingItem.serveNode(start)).")
            approveTitle = "Approve and start \(jobs) with Touch ID"
        case .dry:
            after.append("Praxis will not start a job from this: it is signed for a dry run only.")
        case .unreadable:
            after.append("Caution: hanko cannot fully read how this text starts jobs. Signing this may also start one or more jobs. Read the exact text first.")
            approveTitle = "Approve with Touch ID, may also start jobs"
        case nil:
            break
        }
        if let u = unsignable { after.append("Cannot be signed: \(u) You may decline it.") }
        let head = item.brief?.ask ?? lines.first ?? item.id
        let title = [head, item.originLine, item.ageLine].filter { !$0.isEmpty }.joined(separator: ". ")
        return Entry(id: item.id, title: unsignable == nil ? title : "Decline only: \(title)", rows: rows,
                     textTitle: textTitle, textRows: lines, after: after, textSHA256: item.textSHA256, unsignable: unsignable,
                     approveTitle: approveTitle)
    }

    /// A text line as a menu row: an empty line is said in words.
    public static func shown(_ line: String) -> String { line.isEmpty ? "(blank line)" : line }

    /// `--dump`: the menu as text, one row per line, submenus indented.
    public var dump: String {
        var out = [summary]
        for e in entries {
            out.append("")
            out.append(e.title)
            out += e.rows.map { "  " + $0 }
            out.append("  " + e.textTitle)
            out += e.textRows.map { "    " + Self.shown($0) }
            out += e.after.map { "  " + $0 }
            out.append(e.unsignable == nil ? "  [\(e.approveTitle)] [Decline]" : "  [Decline]")
        }
        return out.joined(separator: "\n")
    }
}
