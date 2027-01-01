import CryptoKit
import Foundation

/// One waiting signing request, as `chitin pending --as bobby --json` prints it (chitin docs/HANKO.md "List").
/// Fields hanko does not know are ignored; the ones it reads are below.
public struct PendingItem: Codable, Identifiable, Equatable, Sendable {
    public struct Brief: Codable, Equatable, Sendable {
        public struct Undo: Codable, Equatable, Sendable {
            public var can: String
            public var how: String?
        }
        public var ask: String
        public var why: String
        public var effect: String
        public var undo: Undo?
    }

    public struct Origin: Codable, Equatable, Sendable {
        public var seat: String
        public var host: String
        public var verified: String?
        public var via: String?
        public var sig: String?
    }

    public struct Pin: Codable, Equatable, Sendable {
        public var repo: String
        public var pr: Int
        public var sha: String
    }

    public var id: String
    public var created_at: String?
    public var age_s: Int?
    public var expired: Bool?
    public var declined: Bool?
    public var `as`: String
    public var to: String
    /// The exact text that gets signed. Shown as plain text, never as markup.
    public var text: String
    public var brief: Brief?
    public var queued_by: String?
    public var origin: Origin?
    public var pins: [Pin]?
    public var unpinned: String?
    /// Why this sign could never run, when chitin sends it: a pin no longer holds (the head moved, a required check is red, the
    /// pull request closed). Decline only.
    public var cannot_run: String?
    public var blobs_ok: Bool?
    public var text_hash: String?
    public var gated: Bool?

    /// Full sha256 (64 lowercase hex) of the exact text shown: what an approval binds to.
    public var textSHA256: String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// What a touch starts besides approving, read from the signed text the way praxis reads it (bdelanghe/praxis
    /// src/approval.rs, src/ops.rs `serve_starts`).
    public enum StartOnSign: Equatable, Sendable {
        /// One praxis job, started by the serve pass that `start` names.
        case job(id: String, start: String)
        /// A batch: the one signature starts each job it lists, once.
        case batch(count: Int, start: String)
        /// Asks for a serve start but is signed for a dry run: the serve pass always applies, and praxis's `mode_ok`
        /// refuses a dry signature for that, so the touch starts nothing.
        case dry
        /// Has a start line, or a serve start's job binding, that hanko cannot fully read. It may start something.
        case unreadable
    }

    /// nil when no start on signing is asked for: no start line, or a start by hand (`uid <n>`, `uid <n> at a terminal`).
    /// Every `praxis-start` line must be one praxis parses, or the answer is `unreadable`, never nil. praxis acts on the first
    /// one. For a serve start the rest must be what praxis would accept, or the answer is `unreadable`:
    /// - any `praxis-batch-job: ` line makes the text a batch (`is_batch`). Each must be `<id> sha256:<digest>`, and list its job
    ///   only once, since praxis starts no job that is listed twice;
    /// - otherwise `praxis-job` (12 lowercase hex) and `praxis-digest` (`sha256:` and 64 lowercase hex);
    /// - `praxis-mode` is `apply` or `dry`.
    public var startOnSign: StartOnSign? {
        let lines = Self.rustLines(text)
        func values(_ key: String) -> [String] {
            let prefix = Array((key + ": ").utf8)
            return lines.filter { $0.starts(with: prefix) }.map { Self.trimmed($0.dropFirst(prefix.count)) }
        }
        func lowerHex(_ s: Substring, count: Int) -> Bool {
            s.utf8.count == count && s.utf8.allSatisfy { (0x30...0x39).contains($0) || (0x61...0x66).contains($0) }
        }
        func digestOK(_ s: Substring) -> Bool { s.hasPrefix("sha256:") && lowerHex(s.dropFirst(7), count: 64) }

        if lines.contains(where: Self.isOddStartLine) { return .unreadable }
        guard let start = values("praxis-start").first, Self.isServeStart(start) else { return nil }
        guard let mode = values("praxis-mode").first, mode == "apply" || mode == "dry" else { return .unreadable }

        let listed = values("praxis-batch-job")
        if !listed.isEmpty {
            let jobs = listed.map { $0.unicodeScalars.split(whereSeparator: \.properties.isWhitespace).map { Substring($0) } }
            guard jobs.allSatisfy({ $0.count >= 2 && lowerHex($0[0], count: 12) && digestOK($0[1]) }),
                  Set(jobs.map { $0[0] }).count == jobs.count else { return .unreadable }
            return mode == "dry" ? .dry : .batch(count: jobs.count, start: start)
        }
        guard let job = values("praxis-job").first, lowerHex(Substring(job), count: 12),
              let digest = values("praxis-digest").first, digestOK(Substring(digest)) else { return .unreadable }
        return mode == "dry" ? .dry : .job(id: job, start: start)
    }

    /// Rust's `str::lines`, on bytes: split at every \n, less one \r before it. Swift's own Characters would hide a line end,
    /// since \r\n is one Character and \r\r\n still has one after folding.
    static func rustLines(_ s: String) -> [ArraySlice<UInt8>] {
        Array(s.utf8).split(separator: 0x0A, omittingEmptySubsequences: false).map { $0.last == 0x0D ? $0.dropLast() : $0 }
    }

    /// Rust's `str::trim`: Unicode White_Space off both ends.
    static func trimmed(_ bytes: ArraySlice<UInt8>) -> String {
        let front = String(decoding: bytes, as: UTF8.self).unicodeScalars.drop(while: \.properties.isWhitespace)
        let end = front.lastIndex { !$0.properties.isWhitespace }
        return end.map { String(front[...$0]) } ?? ""
    }

    /// A line that looks like a start line but is not one praxis parses: odd spacing or case, a missing colon, an unknown
    /// or malformed start, or one behind a line break praxis does not split at (a lone \r, U+2028).
    static func isOddStartLine(_ line: ArraySlice<UInt8>) -> Bool {
        let key = Array("praxis-start: ".utf8)
        if line.starts(with: key) {
            let value = trimmed(line.dropFirst(key.count))
            return !isServeStart(value) && !isHandStart(value)
        }
        return String(decoding: line, as: UTF8.self).split(whereSeparator: \.isNewline).contains { piece in
            // Letters, digits and visible marks only, in lower case.
            let bare = String(String.UnicodeScalarView(piece.unicodeScalars.filter {
                !$0.properties.isWhitespace && !$0.properties.isDefaultIgnorableCodePoint && $0.properties.generalCategory != .control
            })).lowercased()
            if bare.contains("serve-starts") && bare.contains("asuid") { return true }
            guard bare.hasPrefix("praxis-start") else { return false }
            let rest = bare.dropFirst("praxis-start".count)
            guard let next = rest.first else { return true }
            return rest.hasPrefix("serve") || !(next.isLetter || next.isNumber || next == "-")
        }
    }

    /// praxis's `StartRule::parse` for a start by hand: `uid <n>`, with or without ` at a terminal`.
    static func isHandStart(_ s: String) -> Bool {
        let tail = " at a terminal"
        let rule = s.hasSuffix(tail) ? s.dropLast(tail.count) : Substring(s)
        return rule.hasPrefix("uid ") && isUID(rule.dropFirst(4))
    }

    /// praxis's `parse_uid`: ASCII digits that fit a u32.
    static func isUID(_ s: Substring) -> Bool {
        !s.isEmpty && s.utf8.allSatisfy { (0x30...0x39).contains($0) } && UInt32(s) != nil
    }

    /// The machine a start that `isServeStart` accepts names, for the menu row. The exact line stays in the signed text.
    static func serveNode(_ start: String) -> String {
        let rest = start.dropFirst("serve-starts on ".count)
        return rest.range(of: " as uid ").map { String(rest[..<$0.lowerBound]) } ?? String(rest)
    }

    /// praxis's `StartRule::parse` for the serve form: `serve-starts on <node> as uid <n>`. The node is split at the first
    /// ` as uid `, as praxis does, and must be a plain node id (`node_ok`: 1 to 100 of ASCII letters, digits, `.`, `_`,
    /// `-`, not starting with `-`); the uid must be ASCII digits that fit a u32.
    static func isServeStart(_ s: String) -> Bool {
        let head = "serve-starts on "
        guard s.hasPrefix(head) else { return false }
        let rest = s.dropFirst(head.count)
        guard let sep = rest.range(of: " as uid ") else { return false }
        let node = rest[rest.startIndex..<sep.lowerBound], uid = rest[sep.upperBound...]
        let nodeOK = !node.isEmpty && node.utf8.count <= 100 && !node.hasPrefix("-")
            && node.unicodeScalars.allSatisfy { $0.isASCII && (CharacterSet.alphanumerics.contains($0) || ".-_".unicodeScalars.contains($0)) }
        return nodeOK && isUID(uid)
    }

    /// Why this item may only be declined, or nil when it may be signed.
    public var unsignableReason: String? {
        // First: such an item can also be marked expired, and "It has expired." would hide why it cannot run.
        // Any value that is present, even an empty one, is decline only.
        if let c = cannot_run {
            if c.isEmpty { return "It cannot run (chitin gave no reason)." }
            return "It \(c.hasPrefix("cannot run") ? "" : "cannot run: ")\(c)."
        }
        if expired == true { return "It has expired." }
        if declined == true { return "It was already declined." }
        if origin == nil { return "It has no verified origin." }
        if blobs_ok == false { return "A long text it names no longer matches its digest." }
        if let u = unpinned, !u.isEmpty { return u }
        return nil
    }

    /// Where it came from, origin first (HANKO.md): seat@host and how chitin checked it.
    public var originLine: String {
        guard let o = origin else { return "Origin unknown" }
        let how = o.sig != nil ? "key-checked" : (o.via == "routed" ? "routed" : (o.verified ?? "unchecked"))
        return "From \(o.seat) on \(o.host), \(how)"
    }

    public var ageLine: String {
        guard let s = age_s else { return "" }
        if s < 60 { return "\(s) seconds ago" }
        if s < 3600 { return "\(s / 60) minutes ago" }
        if s < 86400 { return "\(s / 3600) hours ago" }
        return "\(s / 86400) days ago"
    }
}

public enum PendingDecoder {
    public static func decode(_ data: Data) throws -> [PendingItem] {
        try JSONDecoder().decode([PendingItem].self, from: data)
    }
}
