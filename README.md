# hanko (判子)

A macOS menu bar item that signs chitin's queued `--as bobby` intents with Touch ID. chitin stays the transport; hanko only lists, answers, and re-reads.

- **Menu bar:** a 判 seal, with the number of intents that can still be signed beside it. VoiceOver reads it as "Hanko: N waiting for your signature". Each intent's submenu shows its origin, then the requester's summary, then the exact signed text line by line, then pins, and then Approve with Touch ID and Decline. It handles one item per press. No window, no Dock icon (`LSUIElement`).
- **What is checked and what is not:** nobody checks the requester's summary (ask, why, effect, undo). A row of its own before it says so: `Unverified summary, not part of what is signed. Written by "work-assistant":`. The item's title says who queued it and when first, then "Unverified ask:" and the ask. The requester's words are always in quotes and cut when long, with the cut said after the quotes, so they cannot pass for hanko's own words.
  - The name is the requester's own, in quotes, on one line, cut at 60 characters. With no name the row says "a requester that gave no name".
  - The signed text is in its own submenu, "Exact text that is signed, to work-assistant: 2 lines".
- **Be told, not poll:** it re-lists when chitin's pending directory changes (a debounced kqueue watch), when the menu opens, and after an answer. There is no timer.
- **One touch per decision:** one Touch ID can be both the approval and the start. When the signed text's `praxis-start:` line is `serve-starts on <node> as uid <uid>` and its mode is apply, praxis's serve pass starts the work when the approval lands, and the submenu says so before the touch. hanko reads the lines as praxis does, byte by byte.
  - One job: "Signing this starts praxis job 0123456789ab at once on phobos", and the button reads Approve and start with Touch ID.
  - A batch (`praxis-batch-job` lines): "Signing this starts 3 jobs at once on phobos", and the button reads Approve and start 3 jobs with Touch ID.
  - A dry run: "Praxis will not start a job from this", because the serve pass refuses a dry signature. The button is plain.
  - A start that hanko cannot fully read: a row that begins "Caution", and the button reads Approve with Touch ID, may also start jobs.
  - A start by hand, or no start line: no row, and the plain button. An item that can only be declined says nothing about starting.
- **`Hanko --dump`** prints the menu as text and exits.

- Contract: bdelanghe/chitin `docs/HANKO.md`. Its fixtures are copied in `Tests/HankoKitTests/Fixtures`, so drift in chitin fails here.
- v1 shells out to `chitin pending --as bobby --json`, `chitin approve <id> --text-sha256 <sha>` (needs bdelanghe/chitin#249), `chitin decline <id>` and `chitin intent <id> --as bobby --json`. The signature comes from chitin-se (Secure Enclave plus Touch ID), exactly as `chitin approve` signs today.
- chitin path: `~/.nix-profile/bin/chitin`, or `defaults write place.bdelanghe.hanko chitinPath <path>`.
- Build: `flake.nix` (nixpkgs swiftc, as chitin builds chitin-se) gives `Applications/Hanko.app`. There is no self-updater. `swift test` runs the HankoKit tests under SwiftPM.
- Release: `.github/workflows/release.yml` stops with a message today: it needs a Mac runner of our own, and this repo has none. With one, it tests, builds and checks the arm64 app, then publishes `Hanko-<version>-arm64.zip` with its sha256. It runs on a `v1.2.3` tag, or by hand (a dry run unless `publish` is ticked). home pins that zip by hash and compiles nothing.
  - The app is signed ad hoc: enough for Apple silicon to run it, but it names no developer and is not notarized. Gatekeeper refuses a copy downloaded with a browser.
- Design: `~/.local/state/fleet-decisions/HANKO-NATIVE-DESIGN-2026-12-13.md` on phobos.
