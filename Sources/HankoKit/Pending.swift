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
    public var blobs_ok: Bool?
    public var text_hash: String?
    public var gated: Bool?

    /// Full sha256 (64 lowercase hex) of the exact text shown: what an approval binds to.
    public var textSHA256: String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// The praxis job a touch would also start, or nil. Each field is read the way praxis reads it (bdelanghe/praxis
    /// src/approval.rs `field`: the first line starting `<key>: `, value trimmed; lines split as Rust's `lines()` does),
    /// and each must be one praxis itself would accept:
    /// - no line starts `praxis-batch-job: `: praxis reads any such text as a batch (approval.rs `is_batch`), whatever else
    ///   it says, so a text mixing one job's binding with batch lines is not a one-job start;
    /// - `praxis-job:` is a job id: 12 lowercase hex (model.rs `id_ok`);
    /// - `praxis-digest:` is `sha256:` and 64 lowercase hex digits: the exact job content the sign is bound to;
    /// - `praxis-mode:` is `apply` or `dry` (model.rs `Mode::parse`);
    /// - `praxis-start:` is exactly `serve-starts on <node> as uid <n>`, with `<node>` a plain node id (model.rs `node_ok`)
    ///   and `<n>` ASCII digits that fit a u32 (approval.rs `StartRule::parse`, `parse_uid`): praxis's serve pass on that
    ///   node starts it when the approval lands.
    /// Anything else (a terminal start, a malformed binding, a batch, a text that is not a praxis job) still needs a start
    /// after the sign, or would not start at all, so hanko must not say the touch starts it. nil is the safe answer: the
    /// plain label promises nothing more.
    public struct StartOnSign: Equatable, Sendable {
        public var job: String
        public var digest: String
        public var mode: String
        public var start: String
    }

    public var startOnSign: StartOnSign? {
        // Rust's str::lines: a line ends at \n or \r\n. (Swift reads \r\n as one Character, so fold it to \n first; a lone
        // \r is not a line end to either.)
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false)
        func field(_ key: String) -> String? {
            let prefix = key + ": "
            guard let line = lines.first(where: { $0.hasPrefix(prefix) }) else { return nil }
            return line.dropFirst(prefix.count).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        func lowerHex(_ s: Substring, count: Int) -> Bool {
            s.utf8.count == count && s.utf8.allSatisfy { (0x30...0x39).contains($0) || (0x61...0x66).contains($0) }
        }
        guard !lines.contains(where: { $0.hasPrefix("praxis-batch-job: ") }),
              let job = field("praxis-job"), lowerHex(Substring(job), count: 12),
              let digest = field("praxis-digest"), digest.hasPrefix("sha256:"), lowerHex(digest.dropFirst(7), count: 64),
              let mode = field("praxis-mode"), mode == "apply" || mode == "dry",
              let start = field("praxis-start"), Self.isServeStart(start) else { return nil }
        return StartOnSign(job: job, digest: digest, mode: mode, start: start)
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
        let uidOK = !uid.isEmpty && uid.utf8.allSatisfy { (0x30...0x39).contains($0) } && UInt32(uid) != nil
        return nodeOK && uidOK
    }

    /// Why this item may only be declined, or nil when it may be signed.
    public var unsignableReason: String? {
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
