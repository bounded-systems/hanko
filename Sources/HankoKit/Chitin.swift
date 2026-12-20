import Foundation

/// The result of running one chitin command.
public struct CommandResult: Equatable, Sendable {
    public var status: Int32
    public var stdout: String
    public var stderr: String
    public init(status: Int32, stdout: String, stderr: String) {
        self.status = status
        self.stdout = stdout
        self.stderr = stderr
    }
}

/// Runs a program with arguments. Injected so tests never start chitin.
public protocol CommandRunner: Sendable {
    func run(_ program: String, _ args: [String]) async -> CommandResult
}

public struct ProcessRunner: CommandRunner {
    public init() {}
    public func run(_ program: String, _ args: [String]) async -> CommandResult {
        // Off the main actor; both pipes are drained while the process runs, so a large listing cannot fill a pipe and hang.
        await Task.detached {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: program)
            p.arguments = args
            let out = Pipe(), err = Pipe()
            p.standardOutput = out
            p.standardError = err
            p.standardInput = FileHandle.nullDevice
            do {
                try p.run()
            } catch {
                return CommandResult(status: -1, stdout: "", stderr: "could not start \(program): \(error.localizedDescription)")
            }
            async let e = Task.detached { err.fileHandleForReading.readDataToEndOfFile() }.value
            let o = out.fileHandleForReading.readDataToEndOfFile()
            let eData = await e
            p.waitUntilExit()
            return CommandResult(status: p.terminationStatus, stdout: String(decoding: o, as: UTF8.self), stderr: String(decoding: eData, as: UTF8.self))
        }.value
    }
}

/// hanko's three things with chitin (docs/HANKO.md): list, answer, and re-read one intent's state.
/// It never sends a message, reads an inbox, or approves more than one item per press.
public struct Chitin: Sendable {
    public static let signer = "bobby"
    public let path: String
    let runner: CommandRunner

    public init(path: String, runner: CommandRunner = ProcessRunner()) {
        self.path = path
        self.runner = runner
    }

    /// The default chitin: the user's nix profile. Overridden with `defaults write place.bdelanghe.hanko chitinPath <path>`.
    public static func defaultPath(home: String = NSHomeDirectory(), defaults: UserDefaults = .standard) -> String {
        if let p = defaults.string(forKey: "chitinPath"), !p.isEmpty { return p }
        return home + "/.nix-profile/bin/chitin"
    }

    public static func listArgs() -> [String] { ["pending", "--as", signer, "--json"] }
    public static func approveArgs(_ item: PendingItem) -> [String] { ["approve", item.id, "--text-sha256", item.textSHA256] }
    public static func declineArgs(_ item: PendingItem) -> [String] { ["decline", item.id] }
    public static func intentArgs(_ id: String) -> [String] { ["intent", id, "--as", signer, "--json"] }

    public func list() async throws -> [PendingItem] {
        let r = await runner.run(path, Self.listArgs())
        guard r.status == 0 else { throw ChitinError.failed(r.stderr.isEmpty ? "chitin pending exited \(r.status)" : r.stderr) }
        return try PendingDecoder.decode(Data(r.stdout.utf8)).filter { $0.as == Self.signer }
    }

    /// Approve exactly this item, bound to the text shown. chitin-se raises Touch ID.
    public func approve(_ item: PendingItem) async -> CommandResult {
        // A refusal, not a crash: in the menu bar app a crash would take the seal away.
        if let why = item.unsignableReason { return CommandResult(status: 2, stdout: "", stderr: "not approved: \(why)") }
        return await runner.run(path, Self.approveArgs(item))
    }

    public func decline(_ item: PendingItem) async -> CommandResult {
        await runner.run(path, Self.declineArgs(item))
    }

    /// The intent's state after an answer ("approved", "declined", "waiting", ...).
    public func state(_ id: String) async -> String {
        let r = await runner.run(path, Self.intentArgs(id))
        guard let obj = try? JSONSerialization.jsonObject(with: Data(r.stdout.utf8)) as? [String: Any],
              let s = obj["state"] as? String else { return "unknown" }
        return s
    }
}

public enum ChitinError: Error, LocalizedError, Equatable {
    case failed(String)
    public var errorDescription: String? {
        switch self { case .failed(let m): return m }
    }
}
