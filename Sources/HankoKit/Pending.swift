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

    /// The praxis job a touch would also start, or nil. All of these must hold, each read the way praxis reads it (the first
    /// `<key>: ` line, trimmed; bdelanghe/praxis src/approval.rs `field`):
    /// - `praxis-job:` names a job (one token, no spaces): the text binds one job, so a batch or a start order is not this;
    /// - `praxis-digest:` is `sha256:` and 64 lowercase hex digits: the exact job content the sign is bound to;
    /// - `praxis-mode:` is `apply` or `dry`;
    /// - `praxis-start:` is `serve-starts on <node> ...`: praxis's serve pass starts it when the approval lands.
    /// Anything else (a terminal start, a malformed binding, a text that is not a praxis job) still needs a start after the
    /// sign, so hanko must not say the touch starts it. nil is the safe answer: the plain label promises nothing more.
    public struct StartOnSign: Equatable, Sendable {
        public var job: String
        public var digest: String
        public var mode: String
        public var start: String
    }

    public var startOnSign: StartOnSign? {
        let lines = text.components(separatedBy: "\n")
        func field(_ key: String) -> String? {
            let prefix = key + ": "
            guard let line = lines.first(where: { $0.hasPrefix(prefix) }) else { return nil }
            return line.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
        }
        guard let job = field("praxis-job"), !job.isEmpty, !job.contains(" "),
              let digest = field("praxis-digest"), digest.hasPrefix("sha256:"),
              digest.dropFirst(7).count == 64, digest.dropFirst(7).allSatisfy({ "0123456789abcdef".contains($0) }),
              let mode = field("praxis-mode"), mode == "apply" || mode == "dry",
              let start = field("praxis-start"), start.hasPrefix("serve-starts on ") else { return nil }
        return StartOnSign(job: job, digest: digest, mode: mode, start: start)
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
