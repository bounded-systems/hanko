import AppKit
#if SWIFT_PACKAGE
import HankoKit  // the nix build compiles HankoKit and the app as one module (flake.nix)
#endif

/// hanko as a menu bar item: a 判 seal with the number of intents waiting for Bobby's signature. No window, no Dock icon
/// (LSUIElement). Built on NSStatusItem and NSMenu, which VoiceOver reads row by row.
///
/// `Hanko --dump` prints the menu as text and exits (no window server needed).
@main
enum HankoMain {
    static func main() {
        let chitin = Chitin(path: Chitin.defaultPath())
        if CommandLine.arguments.contains("--dump") {
            let sem = DispatchSemaphore(value: 0)
            Task.detached { // detached: the main thread waits in sem.wait(), so a main-actor task would never run
                do { print(SealMenu(items: try await chitin.list()).dump) } catch { print(SealMenu.unavailable(error.localizedDescription).dump) }
                sem.signal()
            }
            sem.wait()
            return
        }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let bar = SealBar(chitin: chitin)
        withExtendedLifetime(bar) { app.run() }
    }
}

@MainActor
final class SealBar: NSObject, NSMenuDelegate {
    private let chitin: Chitin
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private var items: [PendingItem] = []
    private var menuModel = SealMenu(items: [])
    private var lastAnswer: String?
    private var busy = false
    private var watch: QueueWatch?
    /// While the menu is open it is never rebuilt (VoiceOver would lose its place); a change waits for menuDidClose.
    private var menuOpen = false
    private var stale = false

    init(chitin: Chitin) {
        self.chitin = chitin
        super.init()
        let menu = NSMenu(title: "Hanko")
        menu.delegate = self
        menu.autoenablesItems = false
        item.menu = menu
        item.button?.image = Self.seal()
        item.button?.imagePosition = .imageLeading
        render()
        // Be told, not poll: re-list when chitin's pending directory changes, when the menu opens, and after an answer.
        let w = QueueWatch(path: QueueWatch.defaultPath()) { [weak self] in
            // A let, not the weak var: swiftc 5.10 (nixpkgs, the shipped build) refuses a captured var in a Task.
            let bar = self
            Task { @MainActor in await bar?.reload() }
        }
        w.start()
        watch = w
        Task { await reload() }
    }

    /// Opening re-lists too (an item can expire without touching the pending dir), but only the button is updated
    /// while the menu is open.
    func menuWillOpen(_ menu: NSMenu) {
        menuOpen = true
        Task { await reload() }
    }

    func menuDidClose(_ menu: NSMenu) {
        menuOpen = false
        if stale { stale = false; render() }
    }

    func reload() async {
        let before = menuModel
        do {
            items = try await chitin.list()
            menuModel = SealMenu(items: items)
        } catch {
            items = []
            menuModel = .unavailable(error.localizedDescription)
        }
        guard menuModel != before else { return }
        if menuOpen {
            // The open menu keeps what it shows; each answer is bound to the item it showed, so a stale row is safe.
            renderButton()
            stale = true
        } else {
            render()
        }
    }

    // MARK: rendering

    private func renderButton() {
        let m = menuModel
        if let b = item.button {
            b.title = m.waiting > 0 ? " \(m.waiting)" : ""
            b.setAccessibilityLabel(m.summary)
            b.toolTip = m.summary
        }
    }

    private func render() {
        renderButton()
        let m = menuModel
        guard let menu = item.menu else { return }
        menu.removeAllItems()
        menu.addItem(info(m.summary))
        if let a = lastAnswer { menu.addItem(info("Last answer: \(a)")) }
        // SealMenu(items:) keeps the order of `items`, so entry i shows items[i]: the snapshot its answers carry.
        for (e, shown) in zip(m.entries, items) {
            menu.addItem(.separator())
            let row = NSMenuItem(title: e.title, action: nil, keyEquivalent: "")
            let sub = NSMenu(title: e.title)
            sub.autoenablesItems = false
            for r in e.rows { sub.addItem(info(r)) }
            // The signed text sits in its own submenu: nothing in it can be mistaken for one of hanko's rows.
            let textRow = NSMenuItem(title: e.textTitle, action: nil, keyEquivalent: "")
            let textMenu = NSMenu(title: e.textTitle)
            textMenu.autoenablesItems = false
            for line in e.textRows { textMenu.addItem(info(SealMenu.shown(line))) }
            textRow.submenu = textMenu
            sub.addItem(textRow)
            for r in e.after { sub.addItem(info(r)) }
            sub.addItem(.separator())
            if e.unsignable == nil {
                sub.addItem(answer("Approve with Touch ID", shown, #selector(approve(_:)), busy: busy))
            }
            sub.addItem(answer("Decline", shown, #selector(decline(_:)), busy: busy))
            row.submenu = sub
            menu.addItem(row)
        }
        menu.addItem(.separator())
        let reloadItem = NSMenuItem(title: "Reload", action: #selector(reloadNow), keyEquivalent: "r")
        reloadItem.target = self
        menu.addItem(reloadItem)
        let quit = NSMenuItem(title: "Quit Hanko", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quit)
    }

    /// An information row: enabled (so VoiceOver does not call it dimmed); choosing it copies the line.
    private func info(_ title: String) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: #selector(copyRow(_:)), keyEquivalent: "")
        i.target = self
        i.representedObject = title
        i.toolTip = "Choose to copy this line"
        return i
    }

    /// An answer row carries the item exactly as shown, so Approve signs the text that was read (its textSHA256),
    /// never whatever has that id by the time it is pressed.
    private func answer(_ title: String, _ shown: PendingItem, _ sel: Selector, busy: Bool) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: sel, keyEquivalent: "")
        i.target = self
        i.representedObject = shown
        i.isEnabled = !busy
        return i
    }

    // MARK: actions: one item per press, never approve-all (docs/HANKO.md "Answer")

    @objc private func approve(_ sender: NSMenuItem) { answerItem(sender, approve: true) }
    @objc private func decline(_ sender: NSMenuItem) { answerItem(sender, approve: false) }

    private func answerItem(_ sender: NSMenuItem, approve: Bool) {
        guard !busy, let it = sender.representedObject as? PendingItem else { return }
        busy = true
        Task {
            // chitin approve re-checks the text against --text-sha256; chitin-se raises Touch ID with its own reason text.
            let r = approve ? await chitin.approve(it) : await chitin.decline(it)
            let state = await chitin.state(it.id)
            let said = (r.stdout + r.stderr).trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "\n").last.map(String.init) ?? ""
            lastAnswer = "\(it.id) is \(state)." + (said.isEmpty ? "" : " \(said)")
            busy = false
            // Announced only after his own press; new items arriving are never announced.
            NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                                 userInfo: [.announcement: lastAnswer ?? "", .priority: NSAccessibilityPriorityLevel.high.rawValue])
            await reload()
            if menuOpen { stale = true } else { render() }  // "Last answer" changed even if the queue did not
        }
    }

    @objc private func reloadNow() { Task { await reload() } }

    @objc private func copyRow(_ sender: NSMenuItem) {
        guard let s = sender.representedObject as? String else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
    }

    // MARK: the seal

    /// 判 in a square border, drawn as a template image (so it follows the menu bar's appearance). Drawn in code so the
    /// bundle needs no image resource.
    static func seal() -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let img = NSImage(size: size, flipped: false) { rect in
            let border = NSBezierPath(roundedRect: rect.insetBy(dx: 1, dy: 1), xRadius: 2.5, yRadius: 2.5)
            border.lineWidth = 1.5
            NSColor.black.setStroke()
            border.stroke()
            let glyph = NSAttributedString(string: "判", attributes: [
                .font: NSFont.systemFont(ofSize: 12, weight: .bold),
                .foregroundColor: NSColor.black,
            ])
            let g = glyph.size()
            glyph.draw(at: NSPoint(x: (rect.width - g.width) / 2, y: (rect.height - g.height) / 2))
            return true
        }
        img.isTemplate = true
        img.accessibilityDescription = "Hanko seal"
        return img
    }
}
