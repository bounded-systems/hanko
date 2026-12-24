import Foundation

/// What the menu bar item shows, built from `chitin pending` (docs/HANKO.md "List"). Plain data, so tests and `--dump`
/// read exactly what VoiceOver will read. Every state is words; nothing is carried by colour or the icon alone.
public struct SealMenu: Equatable, Sendable {
    public struct Entry: Equatable, Sendable {
        public var id: String
        /// The item's row in the menu: origin, then age, then the ask, labelled unverified (or the text's first line,
        /// labelled so). The requester's words come last, quoted and cut, so nothing of hanko's is heard after them.
        public var title: String
        /// The submenu, top to bottom: `rows` (origin first, then a row saying the summary is unverified, unsigned and whose
        /// it is, then the summary), then the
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
        let origin = Self.oneLine(item.originLine)
        var rows = [origin]
        let author = Self.author(item.queued_by)
        if let q = author { rows.append("It named itself \(q), unchecked") }
        if let b = item.brief {
            // The fixed words come first, so no author name can push them out of hearing.
            rows.append("Unverified summary, not part of what is signed. Written by \(author ?? "a requester that gave no name"):")
            rows.append("Ask: \(Self.quoted(b.ask, max: Self.askMax))")
            rows.append("Why: \(Self.quoted(b.why, max: Self.detailMax))")
            rows.append("Effect: \(Self.quoted(b.effect, max: Self.detailMax))")
            if let u = b.undo {
                rows.append("Undo: \(Self.quoted([u.can, u.how].compactMap { $0 }.joined(separator: ", "), max: Self.detailMax))")
            }
        } else {
            rows.append("No explanation was given.")
        }
        let textTitle = "Exact text that is signed, to \(Self.oneLine(item.to)): \(lines.count) \(lines.count == 1 ? "line" : "lines")"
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
        // The ask is heard here, before the submenu opens, so it carries its own label. It goes last: quote marks are
        // often not spoken, so an ask that imitates the origin and age must come after the real ones.
        let words = item.brief.map { "Unverified ask: \(Self.quoted($0.ask, max: Self.askMax))" }
            ?? (Self.oneLine(lines[0]).isEmpty ? "Text to sign begins with a blank line"
                : "Text to sign begins: \(Self.quoted(lines[0], max: Self.askMax))")
        let title = [origin, item.ageLine, words].filter { !$0.isEmpty }.joined(separator: ". ")
        return Entry(id: item.id, title: unsignable == nil ? title : "Decline only: \(title)", rows: rows,
                     textTitle: textTitle, textRows: lines, after: after, textSHA256: item.textSHA256, unsignable: unsignable,
                     approveTitle: approveTitle)
    }

    /// Someone else's words as part of one row: line breaks, controls and runs of spaces become one space, and invisible
    /// characters (zero-width, text-direction) are dropped, so the words cannot start a row of their own or reorder one.
    /// Only for hanko's rows. The signed text is never passed through here, except its first line in an item's title.
    static func oneLine(_ s: String) -> String {
        var out = String.UnicodeScalarView()
        var gap = false
        for u in s.unicodeScalars {
            let p = u.properties
            if p.isWhitespace || p.generalCategory == .control { gap = true; continue }
            if p.isDefaultIgnorableCodePoint || p.generalCategory == .format { continue }
            if gap && !out.isEmpty { out.append(" ") }
            gap = false
            out.append(u)
        }
        return String(out)
    }

    /// The longest author name a row shows, in Unicode scalars (so stacked accents count too).
    static let authorMax = 60

    /// The longest ask, and the longest why, effect or undo, a row shows, in Unicode scalars.
    static let askMax = 200
    static let detailMax = 500

    /// The requester's own name for itself, quoted and cut at `authorMax`. nil when it gave no name.
    static func author(_ name: String?) -> String? {
        oneLine(name ?? "").isEmpty ? nil : quoted(name ?? "", max: authorMax, cutNote: "name cut")
    }

    /// Someone else's words in quotes: one line, their own double quotes made single so they cannot close them, and cut
    /// at `max` with the cut said outside them.
    static func quoted(_ words: String, max: Int, cutNote: String = "cut") -> String {
        let quotes: Set<Unicode.Scalar> = ["\"", "\u{201C}", "\u{201D}", "\u{201E}", "\u{201F}", "\u{2033}", "\u{FF02}"]
        let all = oneLine(words).unicodeScalars.map { quotes.contains($0) ? "'" : $0 }
        var kept = String.UnicodeScalarView()
        kept.append(contentsOf: all.prefix(max))
        return "\"\(String(kept))\"" + (all.count > max ? " (\(cutNote), \(all.count) characters)" : "")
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
