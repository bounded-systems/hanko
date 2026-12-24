# signer

The Secure Enclave signer, `chitin-se`: the program that asks for Touch ID and signs a chitin message, or a night-mode line.

**This is a copy of the source, and nothing uses it.** It is not built into Hanko.app, not built by `flake.nix` or `Package.swift`,
not installed and not released. The signer that runs today is still built from chitin. Changing that is a separate, later step.

## Where it came from

| Here | In bdelanghe/chitin at 7e9cc9e7ec03ac2be7ceae2fec36689b30169678 | git blob |
|---|---|---|
| `se/main.swift` | `signer/se/main.swift` | 204efc236d058959c0803e23a014e45537572c30 |
| `goldens/*.txt` | `test/goldens/signer/*.txt` | changed, see below |

`se/main.swift` is byte for byte the same file. In the goldens, host names, recipient names and one sample message are replaced
by made-up or already public ones; `reason-presence-away.txt` and `reason-presence-back.txt` are unchanged. History was not imported.

## What stays the same when it moves

- The commands: `keygen`, `pubkey`, `sign`, `reason`, `sign-night`, `night-reason`, `night-blob`. The top of `se/main.swift` says what each does.
- `sign <title>`: the bytes to sign on stdin, `CHITIN_SIGN_FIELDS` in the environment, a base64 signature on stdout.
  Exit 0 is done, 1 an error, 2 cancelled or not authenticated, 64 wrong usage.
- The key file's place, `keys/<title>.se` under chitin's state folder, and the binary's name, `chitin-se`.
- No new key. The key never leaves the Secure Enclave, and a new build of the same source uses the same key file.

## What is checked

The `signer` workflow compiles `se/main.swift` on a hosted Mac and checks that it prints its usage and refuses an empty command.
It runs only on a version tag or by hand, never on a pull request or a push to main. A runner has no Secure Enclave, so this
proves the build, not a signature.

## Not here yet

- The tests of the Touch ID prompt text (the goldens) and of signing. They stay in chitin for now, because they use chitin's code to
  build the input. The goldens are here so that a port of the prompt test has its expected text.
- Any build output. Nothing in a release contains this program.
