# hanko (判子)

A macOS menu bar item that signs chitin's queued `--as bobby` intents with Touch ID. chitin stays the transport; hanko only lists, answers, and re-reads.

- **Menu bar:** a 判 seal, with the number of intents that can still be signed beside it. VoiceOver reads it as "Hanko: N waiting for your signature". Each intent's submenu shows its origin, then the queuer's unverified brief, then the exact signed text line by line, then pins, and then Approve with Touch ID and Decline. It handles one item per press. No window, no Dock icon (`LSUIElement`).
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
- Build: `flake.nix` (nixpkgs swiftc, as chitin builds chitin-se) gives `Applications/Hanko.app`. home takes this flake as an input, so its `flake.lock` is the pin and home's CI builds it. There is no self-updater. `swift test` runs the HankoKit tests under SwiftPM.
- Design: `~/.local/state/fleet-decisions/HANKO-NATIVE-DESIGN-2026-12-13.md` on phobos.
