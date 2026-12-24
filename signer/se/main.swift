// chitin-se: a Secure Enclave signer for chitin (docs/PROTOCOL.md "External signers").
//
//   chitin-se keygen <title> [--force]   seal a new P-256 key in the Secure Enclave, write its
//                                        blob to $STATE/keys/<title>.se (0600), print the public
//                                        key as base64 SPKI DER (the seats.json `publicKey`)
//   chitin-se pubkey <title>             print that public key again (no Touch ID)
//   chitin-se sign <title>               canonical bytes on stdin, base64 DER ECDSA P-256/SHA-256
//                                        signature on stdout; Touch ID every time, the prompt naming
//                                        what is signed (CHITIN_SIGN_FIELDS, see promptReason)
//   chitin-se reason <title>             print that prompt text for the same input; no key, no prompt
//   chitin-se sign-night <title>         a `night.v1 ...` line on stdin; signs the OpenSSH SSHSIG blob of it (namespace chitin-night), Touch ID, prompt
//                                        derived from the line; night-reason / night-blob print the prompt / the blob (hex) with no key
//                                        (see src/sshsig.ts)
//
// The private key never leaves the Enclave: the .se file is an Enclave-wrapped blob that only
// this Mac's Enclave can use, and every signature needs the current enrolled fingerprints
// (.biometryCurrentSet: no password fallback; enrolling or removing a finger kills the key).
// Exit codes: 0 ok, 1 error, 2 cancelled or not authenticated, 64 usage.
import CryptoKit
import Foundation
import LocalAuthentication
import Security

func fail(_ msg: String, _ code: Int32 = 1) -> Never {
  FileHandle.standardError.write(Data("chitin-se: \(msg)\n".utf8))
  exit(code)
}

func stateDir() -> URL {
  let env = ProcessInfo.processInfo.environment
  if let d = env["CHITIN_STATE_DIR"], !d.isEmpty { return URL(fileURLWithPath: d) }
  if let x = env["XDG_STATE_HOME"], !x.isEmpty { return URL(fileURLWithPath: x).appendingPathComponent("chitin") }
  return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/state/chitin")
}

// The same title rule as chitin's proto.ts, so a title can never escape keys/.
func blobPath(_ title: String) -> URL {
  guard title.range(of: "^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$", options: .regularExpression) != nil else {
    fail("bad title \(title)", 64)
  }
  return stateDir().appendingPathComponent("keys").appendingPathComponent("\(title).se")
}

func load(_ title: String, _ ctx: LAContext? = nil) -> SecureEnclave.P256.Signing.PrivateKey {
  let path = blobPath(title)
  guard let blob = try? Data(contentsOf: path) else { fail("no Secure Enclave key for \(title) at \(path.path) (chitin-se keygen \(title))") }
  do {
    return try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: blob, authenticationContext: ctx)
  } catch {
    fail("\(path.path) is not a usable Secure Enclave key on this Mac: \(error)")
  }
}

func keygen(_ title: String, force: Bool) {
  guard SecureEnclave.isAvailable else { fail("this Mac has no Secure Enclave") }
  let path = blobPath(title)
  let fm = FileManager.default
  if fm.fileExists(atPath: path.path) && !force { fail("\(path.path) exists; pass --force to overwrite") }
  #if CHITIN_SE_TEST
  // Test builds only (never packaged): no presence check, so a throwaway title can be exercised
  // on real hardware without a Touch ID prompt.
  let flags: SecAccessControlCreateFlags = [.privateKeyUsage]
  #else
  let flags: SecAccessControlCreateFlags = [.privateKeyUsage, .biometryCurrentSet]
  #endif
  var err: Unmanaged<CFError>?
  guard let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, flags, &err) else {
    fail("access control: \(err!.takeRetainedValue())")
  }
  let key: SecureEnclave.P256.Signing.PrivateKey
  do { key = try SecureEnclave.P256.Signing.PrivateKey(accessControl: access) } catch { fail("keygen: \(error)") }
  do {
    try fm.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    if fm.fileExists(atPath: path.path) { try fm.removeItem(at: path) }
    guard fm.createFile(atPath: path.path, contents: key.dataRepresentation, attributes: [.posixPermissions: 0o600]) else {
      fail("could not write \(path.path)")
    }
  } catch { fail("write \(path.path): \(error)") }
  print(key.publicKey.derRepresentation.base64EncodedString())
}

// ---- What the Touch ID prompt says -------------------------------------------------------------
// The prompt must name what is being signed, and what it names must come from the exact bytes
// signed, never from a side channel a caller could lie in. The canonical bytes carry op, from,
// to and nonce in the clear, but the message itself only as the sha256 of a JSON array of
// strings (src/proto.ts `canonical`). chitin therefore also hands over that exact JSON string in
// CHITIN_SIGN_FIELDS; we re-hash it and compare with the digest line of the bytes we sign. If it
// does not match we refuse to sign at all (exit 1). Absent, the prompt shows op/from/to only.
// The prompt is PLAIN TEXT a person reads, never escape sequences: line 1 is `as <from> -> <to> · <verb>
// · <n> chars · #<hash>` (who, to whom, what, how long, and a fingerprint `chitin flow` also prints, so the
// prompt can be matched to a flow line); line 2 is the message in real quotes. The characters WE use as
// markers mean only what the signer produced: a line break in the message shows as ⏎ (runs collapse into
// one), but a literal ⏎, …, □ or any quote-like mark (“ ” „ ‟ « » …) in the message is shown as □, three
// dots or a plain " so it can neither close our quote nor pass for a marker; bidi overrides and other
// controls show as □ (visible, never obeyed); zero-width and other invisible format characters are
// dropped and do NOT count towards the budget; runs of spaces collapse to one. The body is wrapped in
// a bidi isolate (FSI ... PDI) so right-to-left text cannot reorder the quotes around it. A body longer
// than `bodyShown` characters shows its HEAD and its TAIL with the hidden count between (a cut must not
// hide the end, where the instruction often is); a message over `bodyRefuse` characters is not signed at
// all until a review window can show it whole. Not covered: look-alike letters (homoglyphs) and
// combining marks, which are ordinary text.
let bodyHead = 200
let bodyTail = 100
let bodyRefuse = 800 // one constant: raise it when a review window can show a long message whole
let otherMax = 60
let lineBreakMark = "⏎"

/// Bidi controls: shown as □ so an override is visible, never applied.
func isBidiControl(_ u: Unicode.Scalar) -> Bool {
  switch u.value {
  case 0x061C, 0x200E, 0x200F, 0x202A...0x202E, 0x2066...0x2069: return true
  default: return false
  }
}

/// Quote-like marks that could close or fake our quotes.
func isDoubleQuoteLike(_ u: Unicode.Scalar) -> Bool {
  switch u.value {
  case 0x22, 0x201C...0x201F, 0x00AB, 0x00BB, 0x2039, 0x203A, 0x2033, 0x2036, 0x301D...0x301F, 0xFF02,
       0x275B...0x2760, 0x276E, 0x276F, 0x2E42, 0x1F676...0x1F678: return true  // incl. dingbat and ornament quotes
  default: return false
  }
}

/// What a message shows as, one token per displayed character: whitespace and line-break runs collapsed (a break wins), markers neutralised.
func shownTokens(_ s: String) -> [String] {
  var out: [String] = []
  var pendingWS = false, pendingBreak = false
  func flush() {
    if !out.isEmpty { if pendingBreak { out.append(lineBreakMark) } else if pendingWS { out.append(" ") } }  // trailing/leading runs are not shown
    pendingWS = false
    pendingBreak = false
  }
  for u in s.unicodeScalars {
    switch u {
    case "\n", "\r", "\u{85}": pendingBreak = true; continue
    case "\t", " ": pendingWS = true; continue
    default: break
    }
    if isBidiControl(u) { flush(); out.append("□"); continue }
    switch u.properties.generalCategory {
    case .lineSeparator, .paragraphSeparator: pendingBreak = true; continue
    case .spaceSeparator: pendingWS = true; continue
    case .format: continue  // zero-width joiners, soft hyphen, BOM...: invisible, dropped, not counted
    case .control, .surrogate, .privateUse, .unassigned: flush(); out.append("□"); continue
    default: break
    }
    flush()
    if isDoubleQuoteLike(u) { out.append("\"") }
    else if u.value == 0x2018 || u.value == 0x2019 || u.value == 0x201A || u.value == 0x201B { out.append("'") }
    else if u.value == 0x23CE || u.value == 0x25A1 || u.value == 0x27E6 || u.value == 0x27E7 { out.append("□") }  // our markers (⏎ □ ⟦ ⟧), when they come from the message
    else if u.value == 0x2026 { out.append("...") }
    else { out.append(String(u)) }
  }
  return out
}

/// A name or a short field for line 1: at most `max` displayed characters, then "…".
func plain(_ s: String, max: Int) -> String {
  let t = shownTokens(s)
  return t.count > max ? t[0..<max].joined() + "…" : t.joined()
}

/// The message for line 2 and what line 1 must say about it.
struct Shown {
  let line: String   // the quoted body inside a bidi isolate
  let hidden: Int    // displayed characters left out of the middle (0 = all shown)
  let removed: Int   // raw characters that do not appear at all (invisible, collapsed, repeated)
}

/// All of it up to head+tail displayed characters, else the head, `⟦ n not shown ⟧`, the tail. The delimiter uses ⟦ ⟧, which a message cannot type (they show as □).
func shownBody(_ s: String) -> Shown {
  let t = shownTokens(s)
  let hidden = t.count <= bodyHead + bodyTail ? 0 : t.count - bodyHead - bodyTail
  let text = hidden == 0 ? t.joined() : t[0..<bodyHead].joined() + "⟦ \(hidden) not shown ⟧" + t[(t.count - bodyTail)...].joined()
  return Shown(line: "“\u{2068}\(text)\u{2069}”", hidden: hidden, removed: max(0, s.unicodeScalars.count - t.count))
}

/// The line-1 notes a reader must not miss: a hidden middle, and a lot of characters that never show.
func bodyNotes(_ b: Shown) -> String {
  var n = ""
  if b.hidden > 0 { n += " · PART NOT SHOWN (\(b.hidden) chars)" }
  if b.removed > 20 { n += " · (\(b.removed) invisible/repeated characters removed)" }
  return n
}

func hexSHA256(_ s: String) -> String {
  SHA256.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined()
}

/// A release or drop that names the held frame (`held_hash`, the second field) shows its first 16 hex, as `chitin held` lists it; none, nothing.
func heldHashNote(_ h: String) -> String {
  h.isEmpty ? "" : " #\(plain(String(h.prefix(16)), max: 16))"
}

/// "2026-10-20 08:00 CEST" for a UTC ISO time with milliseconds, in this Mac's time zone; nil if it does not parse.
func localTime(_ iso: String) -> String? {
  let p = ISO8601DateFormatter()
  p.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
  guard let d = p.date(from: iso) else { return nil }
  let f = DateFormatter()
  f.locale = Locale(identifier: "en_US_POSIX")
  f.dateFormat = "yyyy-MM-dd HH:mm zzz"
  return f.string(from: d)
}

struct Refusal: Error { let text: String; init(_ t: String) { text = t } }

/// The reason string for signing `canonical` as key `title`, or an error text (never sign then).
func promptReason(title: String, canonical: String, fieldsJSON: String?) -> Result<String, Refusal> {
  let lines = canonical.components(separatedBy: "\n")
  guard lines.count == 5, lines[4].count == 64, lines[4].allSatisfy({ "0123456789abcdef".contains($0) }) else {
    // Not the shape chitin signs (an SSHSIG night blob, say, belongs to sign-night with its own checks): refused, never signed undescribed (finding 14).
    return .failure(Refusal("\(canonical.utf8.count) bytes are not a chitin frame; not signing them (a night.v1 line goes to sign-night)"))
  }
  let (op, from, to, digest) = (lines[0], lines[1], lines[2], lines[4])
  // The first 8 hex of sha256 of the exact bytes we sign (op, sender, recipient, NONCE and the fields' digest): `chitin flow` prints it as #<hash>.
  // The nonce is never logged, so a flow reader cannot confirm a guessed short message ("yes", "approve") against it.
  let hash = String(hexSHA256(canonical).prefix(8))
  var who0 = "as \(plain(from, max: otherMax))"
  if from != title { who0 += " [KEY IS \(plain(title, max: otherMax))]" }
  var f: [String]? = nil
  if let json = fieldsJSON {
    guard hexSHA256(json) == digest else { return .failure(Refusal("CHITIN_SIGN_FIELDS does not match the digest of the bytes to sign")) }
    guard let data = json.data(using: .utf8), let arr = (try? JSONSerialization.jsonObject(with: data)) as? [String] else {
      return .failure(Refusal("CHITIN_SIGN_FIELDS is not a JSON array of strings"))
    }
    f = arr
  }
  func at(_ i: Int) -> String { (f != nil && i < f!.count) ? f![i] : "" }
  // Line 1: who, to whom (the final recipient when the frame goes through the router), what, how long, and the hash.
  func header(to dest: String, verb: String, chars: Int? = nil, notes: String = "") -> String {
    var s = "\(who0) → \(plain(dest, max: otherMax))"
    // to_final sits at a different index per op (src/proto.ts payloadFields): say 3, permission_request 6, permit 2.
    let ri = op == "say" ? 3 : op == "permission_request" ? 6 : op == "permit" ? 2 : -1
    if ri >= 0 && !at(ri).isEmpty { s = "\(who0) → \(plain(at(ri), max: otherMax)) (via \(plain(dest, max: otherMax)))" }
    s += " · \(verb)"
    if let c = chars { s += " · \(c) chars" }
    return s + notes + " · #\(hash)"
  }
  /// Line 1 + line 2 for a message: the notes (hidden middle, removed characters) go on LINE 1, where they cannot be clipped away.
  func withBody(verb: String, text: String, extraVerb: String = "") -> String {
    let b = shownBody(text)
    return header(to: to, verb: verb + extraVerb, chars: text.unicodeScalars.count, notes: bodyNotes(b)) + "\n" + b.line
  }
  // Until a review window can show a long message whole, a message that cannot be shown fairly is not signed.
  let longest = op == "say" ? at(0).unicodeScalars.count : op == "permission_request" ? at(2).unicodeScalars.count : 0
  if longest > bodyRefuse { return .failure(Refusal("message is \(longest) characters; too long to show in the Touch ID prompt (limit \(bodyRefuse)): shorten it")) }
  // An op whose meaning is in its fields (the words, the verdict, the away time, the passkey) is never signed unseen: one touch would sign what nobody read.
  let mustShow: Set<String> = ["say", "permission_request", "permit", "presence", "webauthn_register"]
  if f == nil && mustShow.contains(op) { return .failure(Refusal("\(plain(op, max: otherMax)) needs CHITIN_SIGN_FIELDS so the prompt can show what is signed; not signing it unseen")) }
  // An op chitin does not send gets no generic prompt: what it would do is not known, so it is not signed (finding 14).
  let known: Set<String> = mustShow.union(["release", "drop", "later", "flow", "subscribe", "publish", "topic_sub", "topic_unsub", "ack"])
  if !known.contains(op) { return .failure(Refusal("\(plain(op, max: otherMax)) is not an operation chitin signs; not signing it")) }
  guard f != nil else { return .success("\(header(to: to, verb: plain(op, max: otherMax)))\n(content not available to show)") }
  // A reply is signed with what it answers (in_reply_to): line 1 names that message, so a short "yes" cannot answer a question nobody showed.
  func replyNote(_ id: String) -> String { id.isEmpty ? "" : " in reply to \(plain(id, max: otherMax))" }
  switch op {
  case "say":
    return .success(withBody(verb: "say", text: at(0), extraVerb: replyNote(at(2))))
  case "permission_request":
    // The tool input (input_preview) is signed too but not shown; its length and a short hash stand for it.
    return .success(withBody(verb: "ask to approve tool \(plain(at(1), max: otherMax))", text: at(2), extraVerb: " (tool input: \(at(3).unicodeScalars.count) chars, #\(hexSHA256(at(3)).prefix(8)))" + replyNote(at(5))))
  case "permit":
    return .success(header(to: to, verb: "verdict on request \(plain(at(0), max: otherMax)): \(plain(at(1), max: otherMax))"))
  case "release":
    return .success(header(to: to, verb: "release held message \(plain(at(0), max: otherMax))\(heldHashNote(at(1)))"))
  case "drop":
    return .success(header(to: to, verb: "drop held message \(plain(at(0), max: otherMax))\(heldHashNote(at(1)))"))
  case "flow":
    return .success(header(to: to, verb: "read its flow log (seat \(at(1).isEmpty ? "all" : plain(at(1), max: otherMax)))"))
  case "subscribe":
    return .success(header(to: to, verb: "watch its flow (seat \(at(0).isEmpty ? "all" : plain(at(0), max: otherMax)))"))
  case "presence":
    // [kind, until, sleep, travel, iat]: the router records it and tells the seats named in its holds.json.
    // The time is shown in UTC (what is signed) and in this Mac's local time (what a person reads at midnight).
    let flags = at(3) == "1" ? ", travel" : (at(2) == "1" ? ", sleep" : "")
    let until = plain(at(1), max: otherMax)
    let local = localTime(at(1)).map { " (local \($0))" } ?? ""
    if at(0) == "away" { return .success(header(to: to, verb: "tell your seats you are AWAY until \(until)\(local)\(flags). Your next signed message ends this")) }
    return .success(header(to: to, verb: "tell your seats you are BACK (valid until \(until)\(local))"))
  case "webauthn_register":
    // [credential id, COSE key, origin, label, added] (src/webauthn.ts endorsementInput); `to` is the relying party id. Endorsing a passkey lets
    // it approve queued messages as this title from a phone, so the prompt says that, plus a tag over the credential id AND its COSE key (the same
    // one the phone page shows: src/approve-webauthn.ts credentialTag), so a swapped key shows a different tag, and its label.
    let tag = stride(from: 0, to: 16, by: 4).map { i in String(Array(hexSHA256(at(0) + "\n" + at(1)))[i..<i + 4]) }.joined(separator: " ")
    return .success(header(to: to, verb: "ADD A PASSKEY that can approve your queued messages from \(plain(at(2), max: otherMax)): credential #\(tag) \"\(plain(at(3), max: otherMax))\""))
  case "later":
    // [to, not_before, frame.nonce, frame.sig]: the delayed say itself was signed (and shown) on its own; this hands it to the router.
    return .success(header(to: to, verb: "deliver your signed say to \(plain(at(0), max: otherMax)) later, at \(plain(at(1), max: otherMax))"))
  case "publish":
    // [topic, id, type, subject, time, dataref]
    return .success(header(to: to, verb: "publish \(plain(at(2), max: otherMax)) on topic \(plain(at(0), max: otherMax)): \(plain(at(3), max: otherMax))"))
  case "topic_sub":
    return .success(header(to: to, verb: "subscribe to topics \(plain(at(0), max: otherMax))"))
  case "topic_unsub":
    return .success(header(to: to, verb: "unsubscribe from topics \(plain(at(0), max: otherMax))"))
  case "ack":
    // [ref, state, why, artifact, iat]
    return .success(header(to: to, verb: "report \(plain(at(1), max: otherMax)) for message \(plain(at(0), max: otherMax))"))
  default:
    return .failure(Refusal("\(plain(op, max: otherMax)) is not an operation chitin signs; not signing it"))
  }
}

func reasonCommand(_ title: String) {
  let message = FileHandle.standardInput.readDataToEndOfFile()
  let env = ProcessInfo.processInfo.environment["CHITIN_SIGN_FIELDS"]
  switch promptReason(title: title, canonical: String(decoding: message, as: UTF8.self), fieldsJSON: env) {
  case .success(let r): print(r)
  case .failure(let e): fail(e.text)
  }
}

func sign(_ title: String) {
  let message = FileHandle.standardInput.readDataToEndOfFile()
  if message.isEmpty { fail("nothing to sign on stdin", 64) }
  let reason: String
  switch promptReason(title: title, canonical: String(decoding: message, as: UTF8.self), fieldsJSON: ProcessInfo.processInfo.environment["CHITIN_SIGN_FIELDS"]) {
  case .success(let r): reason = r
  case .failure(let e): fail("not signed: \(e.text)")
  }
  let ctx = LAContext()
  ctx.localizedReason = reason
  ctx.touchIDAuthenticationAllowableReuseDuration = 0
  let key = load(title, ctx)
  do {
    // CryptoKit hashes with SHA-256 here: the signature is ECDSA P-256 over SHA-256(message).
    let sig = try key.signature(for: message)
    print(sig.derRepresentation.base64EncodedString())
  } catch let e as LAError {
    fail("not signed: \(e.localizedDescription)", 2)
  } catch {
    let ns = error as NSError
    // Cancelled or failed presence surfaces as an LAError or a CryptoKit-wrapped Security error.
    if ns.domain == LAErrorDomain || ns.code == Int(errSecUserCanceled) || ns.code == Int(errSecAuthFailed) {
      fail("not signed: \(error)", 2)
    }
    fail("sign: \(error)")
  }
}

// ---- night mode: an OpenSSH SSHSIG over ONE ASCII line (src/sshsig.ts, docs/PROTOCOL.md "Night mode") ----------------------------------
// stdin is the message `night.v1 <on|off> <ttl_s> <iat_epoch> <nonce>` with NO trailing newline (that exact byte string is what is signed). This signer builds the SSHSIG blob ITSELF from that line, and the prompt
// is derived from the same line, so what the person reads is what is signed. It signs nothing that is not exactly that shape, with a sane ttl and an
// issue time within two minutes of this Mac's clock.
let nightNamespace = "chitin-night"

func sshString(_ d: Data) -> Data {
  var n = UInt32(d.count).bigEndian
  return Data(bytes: &n, count: 4) + d
}

/// "SSHSIG" || string(namespace) || string("") || string("sha512") || string(sha512(message)): the bytes the key signs.
func nightBlob(_ message: Data) -> Data {
  Data("SSHSIG".utf8) + sshString(Data(nightNamespace.utf8)) + sshString(Data()) + sshString(Data("sha512".utf8)) + sshString(Data(SHA512.hash(data: message)))
}

struct NightRequest { let on: Bool; let ttl: Int; let iat: Int; let line: String }

func parseNight(_ message: Data) -> Result<NightRequest, Refusal> {
  guard let line = String(data: message, encoding: .utf8), !line.contains("\n") else {
    return .failure(Refusal("not a single night.v1 line without a line break"))
  }
  guard line.range(of: "^night\\.v1 (on|off) [0-9]{1,5} [0-9]{10} [0-9a-f]{32}$", options: .regularExpression) != nil else {
    return .failure(Refusal("not a night.v1 line"))
  }
  let p = line.split(separator: " ")
  let on = p[1] == "on"
  guard let ttl = Int(p[2]), let iat = Int(p[3]) else { return .failure(Refusal("bad numbers")) }
  if on ? (ttl < 60 || ttl > 36000) : ttl != 0 { return .failure(Refusal("ttl \(ttl) is not valid for night.\(p[1])")) }
  if abs(Int(Date().timeIntervalSince1970) - iat) > 120 { return .failure(Refusal("issue time is not within two minutes of this Mac's clock")) }
  return .success(NightRequest(on: on, ttl: ttl, iat: iat, line: line))
}

func nightReasonText(_ title: String, _ r: NightRequest) -> String {
  let hash = String(hexSHA256(r.line).prefix(8))
  let who = "as \(plain(title, max: otherMax))"
  if r.on {
    let h = r.ttl / 3600, m = (r.ttl % 3600) / 60
    let dur = h > 0 ? (m > 0 ? "\(h)h \(m)m" : "\(h)h") : "\(m)m"
    return "\(who) → this Mac (root) · NIGHT MODE ON for \(dur): it will NOT sleep with the lid closed; it reverts on unplug, below 30% battery, thermal pressure or after \(dur) · #\(hash)"
  }
  return "\(who) → this Mac (root) · NIGHT MODE OFF: it may sleep again · #\(hash)"
}

func nightCommand(_ title: String, mode: String) {
  let message = FileHandle.standardInput.readDataToEndOfFile()
  let req: NightRequest
  switch parseNight(message) {
  case .success(let r): req = r
  case .failure(let e): fail("not signed: \(e.text)")
  }
  let reason = nightReasonText(title, req)
  if mode == "reason" { print(reason); return }
  if mode == "blob" { print(nightBlob(message).map { String(format: "%02x", $0) }.joined()); return }
  let ctx = LAContext()
  ctx.localizedReason = reason
  ctx.touchIDAuthenticationAllowableReuseDuration = 0
  let key = load(title, ctx)
  do {
    // ECDSA P-256 over SHA-256(blob), DER: src/sshsig.ts turns r and s into the SSH signature.
    print(try key.signature(for: nightBlob(message)).derRepresentation.base64EncodedString())
  } catch let e as LAError {
    fail("not signed: \(e.localizedDescription)", 2)
  } catch {
    let ns = error as NSError
    if ns.domain == LAErrorDomain || ns.code == Int(errSecUserCanceled) || ns.code == Int(errSecAuthFailed) { fail("not signed: \(error)", 2) }
    fail("sign: \(error)")
  }
}

let args = Array(CommandLine.arguments.dropFirst())
switch (args.first, args.count) {
case ("keygen", 2):
  keygen(args[1], force: false)
case ("keygen", 3) where args[2] == "--force":
  keygen(args[1], force: true)
case ("pubkey", 2):
  print(load(args[1]).publicKey.derRepresentation.base64EncodedString())
case ("sign", 2):
  sign(args[1])
case ("reason", 2):
  reasonCommand(args[1])
case ("sign-night", 2):
  nightCommand(args[1], mode: "sign")
case ("night-reason", 2): // prints the prompt; no key, no biometric prompt
  nightCommand(args[1], mode: "reason")
case ("night-blob", 2): // prints the SSHSIG signed blob as hex; no key, no biometric prompt
  nightCommand(args[1], mode: "blob")
default:
  fail("usage: chitin-se keygen <title> [--force] | pubkey <title> | sign <title> | reason <title> | sign-night <title> | night-reason <title> | night-blob <title>", 64)
}
