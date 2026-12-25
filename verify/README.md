# verify

hanko's signature checks as a TypeScript library. It uses `node:crypto` and nothing else: no host state, no network. A consumer can
vendor this folder, pinned by hash.

| Export | Use |
|---|---|
| `canonical`, `payloadJSON` | the exact bytes a signature covers |
| `verify(title, root, canonicalBytes, sig)` | the delivery check: external-signer, key-file or passkey (`wa1.`) signature |
| `checkSignedRecord(id, record, {as, root})` | is this approval record signed by `as` |
| `checkApprovalFor(id, record, {as, root, line})` | the same, and the signed text carries `line` |
| `checkFreshPasskeyApproval(id, record, {as, root, hop, toFinal, text, now})` | is it a passkey approval, issued less than 24 hours ago, of exactly `text` |

`root` is the signing part of a title's record in `seats.json`: `publicKey`, `signer` and `webauthn`. The caller reads it from a place
it trusts.

## Passkey credentials

The caller must add the passkey credentials to `root.webauthn.credentials`: the seat record does not declare them. Without them,
passkey-signed approvals are refused. Each credential counts only if its endorsement verifies against `publicKey`.

One bad entry, or more than 16 entries, refuses the whole root, and with it every signature, passkey or not.

Do not replace chitin's check with this library until it has been tried on a real record.

## Fresh passkey approvals

`checkFreshPasskeyApproval` compares the whole signed text and the address, and refuses an approval that signs anything else, such as a
conversation or reply id. Its time is the issue time the passkey signed, never the record's `at`. It returns signed values only. It keeps
no state: the caller passes the current time in and records each use itself.

## What a pass does not mean

These checks are stateless. They prove who signed which bytes, not that an approval is unused or still wanted. Only
`checkFreshPasskeyApproval` checks a stored approval's age and the nonce's shape.

- The signature covers `hop`, and in `frame` only the op, the sender, the nonce and the named fields of that op
  (`payloadFields`). Any other field of `frame` or of the record is not signed. Do not act on it.
- To use an approval once, record its use under `(frame.from, frame.nonce)`, never under `id`: `id` is not signed.
- Only the passkeys in `root.webauthn.credentials` count. The library reads no other source.
- A subject pin proves that the line was signed, not that the text approves it. A signed text may quote a line in order to refuse it.

`goldens/frames.json` is copied from chitin's wire vectors and pins the canonical form while chitin keeps its own copy.

Test: `node --test verify/verify.test.ts` (Node 24).
