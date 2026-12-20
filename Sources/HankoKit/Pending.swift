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
