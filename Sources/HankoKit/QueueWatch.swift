import Foundation

/// Calls `onChange` when chitin's pending directory changes: an item queued, answered or pruned. Event-driven (a kqueue
/// vnode watch on the directory), never a timer. Bursts are folded into one call after `debounce` seconds, so the
/// re-list that follows (which may itself prune a stale file) settles instead of looping.
///
/// Expiry is time-based and writes nothing, so an item that expires while nothing else changes is counted until the
/// next event or the next time the menu opens. That is accepted rather than adding a timer.
public final class QueueWatch: @unchecked Sendable {
    private let path: String
    private let debounce: TimeInterval
    private let onChange: @Sendable () -> Void
    private let queue = DispatchQueue(label: "hanko.queue-watch")
    private var source: DispatchSourceFileSystemObject?
    private var pending: DispatchWorkItem?

    /// chitin's pending directory: `$CHITIN_STATE_DIR/pending`, else `$XDG_STATE_HOME/chitin/pending`, else
    /// `~/.local/state/chitin/pending` (chitin src/paths.ts `stateDir`).
    public static func defaultPath(env: [String: String] = ProcessInfo.processInfo.environment, home: String = NSHomeDirectory()) -> String {
        if let s = env["CHITIN_STATE_DIR"], !s.isEmpty { return s + "/pending" }
        let xdg = env["XDG_STATE_HOME"].flatMap { $0.isEmpty ? nil : $0 } ?? home + "/.local/state"
        return xdg + "/chitin/pending"
    }

    public init(path: String, debounce: TimeInterval = 0.5, onChange: @escaping @Sendable () -> Void) {
        self.path = path
        self.debounce = debounce
        self.onChange = onChange
    }

    /// Starts watching. False when the directory cannot be opened (chitin has never queued anything); the menu still
    /// re-lists when it opens and after each answer.
    @discardableResult
    public func start() -> Bool {
        let fd = open(path, O_EVTONLY)
        guard fd >= 0 else { return false }
        let s = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete, .link], queue: queue)
        s.setEventHandler { [weak self] in self?.fire() }
        s.setCancelHandler { close(fd) }
        source = s
        s.resume()
        return true
    }

    public func stop() {
        source?.cancel()
        source = nil
    }

    private func fire() {
        pending?.cancel()
        let w = DispatchWorkItem { [onChange] in onChange() }
        pending = w
        queue.asyncAfter(deadline: .now() + debounce, execute: w)
    }

    deinit { source?.cancel() }
}
