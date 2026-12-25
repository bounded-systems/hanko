// hanko's signature checks: no host state, no network, no dependencies beyond node:crypto. The caller reads the trust root and the
// record and passes both in. Ported from chitin's src/identity.ts, src/webauthn.ts and src/verify.ts.
//
// Every check here is stateless. It proves who signed which bytes. It does not say that an approval is unused or still wanted: a caller
// that acts on one keeps that state itself. Only `checkFreshPasskeyApproval` checks a stored approval's age.

import { createHash, createPublicKey, verify as cryptoVerify, type KeyObject } from "node:crypto";
import { canonical, payloadFields, type Frame } from "./canonical.ts";

export { canonical, payloadFields, payloadJSON, type Frame } from "./canonical.ts";

// ---- The trust root: the signing fields of one title's seats.json record.

export type Credential = { id: string; cose: string; label?: string; added: string; nonce: string; endorsement: string };
export type RelyingParty = { rpId: string; origin: string };
export type Root = {
  /** base64 SPKI DER, Ed25519 or ECDSA P-256. */
  publicKey: string;
  /** Set when the key is held by an external signer. An approval record is refused without it. */
  signer?: string;
  webauthn?: RelyingParty & { credentials?: Credential[] };
};

const B64U = /^[A-Za-z0-9_-]*$/;
const B64 = /^[A-Za-z0-9+/]+={0,2}$/;
const ISO = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3}Z$/;
const NONCE = /^[0-9a-f]{32}$/;
const RP_ID = /^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+$/;
const ORIGIN = /^https:\/\/[a-z0-9.-]+(:\d{1,5})?$/;
const ID = /^[0-9a-f]{12}$/;
const APPROVAL_TAG = "chitin-approval.v1";

const isObject = (v: unknown): v is Record<string, unknown> => typeof v === "object" && v !== null && !Array.isArray(v);
const matches = (v: unknown, re: RegExp, max = Infinity): v is string => typeof v === "string" && v.length <= max && re.test(v);
const onlyKeys = (v: Record<string, unknown>, keys: string[]) => Object.keys(v).every((k) => keys.includes(k));

const isCredential = (c: unknown): c is Credential =>
  isObject(c) &&
  onlyKeys(c, ["id", "cose", "label", "added", "nonce", "endorsement"]) &&
  matches(c.id, B64U, 1400) &&
  c.id !== "" &&
  matches(c.cose, B64U, 400) &&
  c.cose !== "" &&
  (c.label === undefined || (typeof c.label === "string" && c.label.length <= 64)) &&
  matches(c.added, ISO) &&
  matches(c.nonce, NONCE) &&
  matches(c.endorsement, B64);

/** Why `root` is not a usable trust root, or null. One bad credential refuses the whole root. */
function rootFault(root: Root): string | null {
  const r: unknown = root;
  if (!isObject(r) || typeof r.publicKey !== "string" || !r.publicKey) return "the trust root has no publicKey";
  // An external signer is "se" or the absolute path of one. Anything else would pass for a signer without being one.
  if (r.signer !== undefined && !(typeof r.signer === "string" && (r.signer === "se" || r.signer.startsWith("/"))))
    return 'the trust root\'s signer is neither "se" nor an absolute path';
  const w = r.webauthn;
  if (w === undefined) return null;
  if (!isObject(w) || !onlyKeys(w, ["rpId", "origin", "credentials"])) return "the webauthn block is malformed";
  if (!matches(w.rpId, RP_ID) || !matches(w.origin, ORIGIN)) return "the webauthn rpId or origin is malformed";
  const host = w.origin.slice("https://".length).replace(/:\d+$/, "");
  if (host !== w.rpId && !host.endsWith("." + w.rpId)) return "webauthn.origin must be https on rpId or a subdomain of it";
  const creds = w.credentials === undefined ? [] : w.credentials;
  if (!Array.isArray(creds) || creds.length > 16 || !creds.every(isCredential)) return "a webauthn credential is malformed";
  return null;
}

// ---- Keys.

type Alg = "ed25519" | "p256";
function algOf(k: KeyObject): Alg | null {
  if (k.asymmetricKeyType === "ed25519") return "ed25519";
  if (k.asymmetricKeyType === "ec" && k.asymmetricKeyDetails?.namedCurve === "prime256v1") return "p256";
  return null;
}
const spkiKey = (publicKeyB64: string): KeyObject => createPublicKey({ key: Buffer.from(publicKeyB64, "base64"), format: "der", type: "spki" });
const sha256 = (b: Uint8Array | string): Buffer => createHash("sha256").update(b).digest();

/** Names a key without chitin: sha256 of its SPKI DER, in hex. */
export const keyIdOf = (key: KeyObject): string => sha256(key.export({ format: "der", type: "spki" })).toString("hex");

/** True iff `sig` (base64) is a valid signature by `publicKeyB64` (SPKI; the key type picks the algorithm) over `bytes`. */
export function verifyBytes(publicKeyB64: string, bytes: string, sig: string): boolean {
  if (!sig) return false;
  try {
    const key = spkiKey(publicKeyB64);
    const alg = algOf(key);
    if (!alg) return false;
    return cryptoVerify(alg === "p256" ? "sha256" : null, Buffer.from(bytes), alg === "p256" ? { key, dsaEncoding: "der" } : key, Buffer.from(sig, "base64"));
  } catch {
    return false;
  }
}

// ---- CBOR (RFC 8949), only what WebAuthn needs: definite lengths, ints, byte/text strings, arrays, maps, false/true/null.

export const b64u = {
  enc: (b: Uint8Array): string => Buffer.from(b).toString("base64url"),
  dec: (s: string): Buffer => {
    if (!B64U.test(s)) throw new Error("not base64url");
    return Buffer.from(s, "base64url");
  },
};

export function decodeCbor(buf: Uint8Array, pos = 0, depth = 0): { value: unknown; end: number } {
  if (depth > 8) throw new Error("cbor: too deep");
  if (pos >= buf.length) throw new Error("cbor: truncated");
  const ib = buf[pos]!;
  const major = ib >> 5,
    info = ib & 31;
  let p = pos + 1;
  const need = (n: number) => {
    if (p + n > buf.length) throw new Error("cbor: truncated");
  };
  let arg: number;
  if (info < 24) arg = info;
  else if (info === 24) (need(1), (arg = buf[p]!), (p += 1));
  else if (info === 25) (need(2), (arg = (buf[p]! << 8) | buf[p + 1]!), (p += 2));
  else if (info === 26) (need(4), (arg = Buffer.from(buf.subarray(p, p + 4)).readUInt32BE(0)), (p += 4));
  else if (info === 27) {
    need(8);
    const big = Buffer.from(buf.subarray(p, p + 8)).readBigUInt64BE(0);
    if (big > BigInt(Number.MAX_SAFE_INTEGER)) throw new Error("cbor: integer too large");
    arg = Number(big);
    p += 8;
  } else throw new Error("cbor: indefinite or reserved length");
  switch (major) {
    case 0:
      return { value: arg, end: p };
    case 1:
      return { value: -1 - arg, end: p };
    case 2:
      need(arg);
      return { value: Uint8Array.from(buf.subarray(p, p + arg)), end: p + arg };
    case 3:
      need(arg);
      return { value: new TextDecoder("utf-8", { fatal: true }).decode(buf.subarray(p, p + arg)), end: p + arg };
    case 4: {
      if (arg > 64) throw new Error("cbor: array too long");
      const out: unknown[] = [];
      for (let i = 0; i < arg; i++) {
        const r = decodeCbor(buf, p, depth + 1);
        out.push(r.value);
        p = r.end;
      }
      return { value: out, end: p };
    }
    case 5: {
      if (arg > 64) throw new Error("cbor: map too long");
      const m = new Map<unknown, unknown>();
      for (let i = 0; i < arg; i++) {
        const k = decodeCbor(buf, p, depth + 1);
        const v = decodeCbor(buf, k.end, depth + 1);
        if (typeof k.value !== "number" && typeof k.value !== "string") throw new Error("cbor: map key must be an int or text");
        if (m.has(k.value)) throw new Error("cbor: duplicate map key");
        m.set(k.value, v.value);
        p = v.end;
      }
      return { value: m, end: p };
    }
    case 7:
      if (info === 20) return { value: false, end: p };
      if (info === 21) return { value: true, end: p };
      if (info === 22) return { value: null, end: p };
      throw new Error("cbor: unsupported simple value");
    default:
      throw new Error("cbor: tags are not supported");
  }
}

/** The P-256 public key in a COSE_Key: kty EC2 (2), alg ES256 (-7), crv P-256 (1), 32-byte x and y. Anything else throws. */
export function coseP256(cose: Uint8Array): KeyObject {
  const { value, end } = decodeCbor(cose);
  if (end !== cose.length) throw new Error("COSE key: trailing bytes");
  if (!(value instanceof Map)) throw new Error("COSE key: not a map");
  if (value.get(1) !== 2 || value.get(3) !== -7 || value.get(-1) !== 1) throw new Error("COSE key: only ES256 on P-256 (kty 2, alg -7, crv 1)");
  const x = value.get(-2),
    y = value.get(-3);
  if (!(x instanceof Uint8Array) || !(y instanceof Uint8Array) || x.length !== 32 || y.length !== 32) throw new Error("COSE key: bad x/y");
  return createPublicKey({ key: { kty: "EC", crv: "P-256", x: b64u.enc(x), y: b64u.enc(y) }, format: "jwk" });
}

// ---- Passkeys: which ones count for a title.

/** The registration statement the title's signer endorses: five lines, the last the sha256 of the fields. */
export function endorsementInput(title: string, rp: RelyingParty, c: Omit<Credential, "endorsement">): { bytes: string; fields: string } {
  const fields = JSON.stringify([c.id, c.cose, rp.origin, c.label ?? "", c.added]);
  return { bytes: `webauthn_register\n${title}\n${rp.rpId}\n${c.nonce}\n${sha256(fields).toString("hex")}`, fields };
}

export type Passkeys = { rp: RelyingParty; credentials: (Credential & { key: KeyObject })[]; rejected: { id: string; reason: string }[] };

/** The credentials in `root` whose endorsement verifies against its publicKey, or null when it declares no passkeys. */
export function passkeysOf(title: string, root: Root): Passkeys | null {
  const wa = root.webauthn;
  if (!wa || rootFault(root)) return null;
  const rp = { rpId: wa.rpId, origin: wa.origin };
  const out: Passkeys = { rp, credentials: [], rejected: [] };
  const seen = new Set<string>();
  for (const c of wa.credentials ?? []) {
    if (seen.has(c.id)) continue;
    if (!verifyBytes(root.publicKey, endorsementInput(title, rp, c).bytes, c.endorsement)) {
      out.rejected.push({ id: c.id, reason: "endorsement does not verify against the title's declared publicKey" });
      continue;
    }
    try {
      out.credentials.push({ ...c, key: coseP256(b64u.dec(c.cose)) });
      seen.add(c.id);
    } catch (e) {
      out.rejected.push({ id: c.id, reason: e instanceof Error ? e.message : String(e) });
    }
  }
  return out;
}

// ---- Passkey signatures (`wa1.`).

export const SIG_PREFIX = "wa1.";
/** A live assertion's iat may be at most this old, and 60 s ahead. A stored record is exempt. */
export const IAT_PAST_MS = 10 * 60 * 1000;
export const IAT_AHEAD_MS = 60 * 1000;

export type Assertion = { id: string; ad: string; cd: string; s: string };
export type Envelope = Assertion & { v: 1; iat: string };

export const isWebauthnSig = (sig: string) => sig.startsWith(SIG_PREFIX);

export function decodeSig(sig: string): Envelope | null {
  if (!isWebauthnSig(sig) || sig.length > 12_000) return null;
  try {
    const e: unknown = JSON.parse(b64u.dec(sig.slice(SIG_PREFIX.length)).toString("utf8"));
    const ok =
      isObject(e) &&
      onlyKeys(e, ["v", "id", "ad", "cd", "s", "iat"]) &&
      e.v === 1 &&
      matches(e.id, B64U, 1400) &&
      matches(e.ad, B64U, 2048) &&
      matches(e.cd, B64U, 4096) &&
      matches(e.s, B64U, 200) &&
      matches(e.iat, ISO);
    return ok ? (e as Envelope) : null;
  } catch {
    return null;
  }
}

/** The WebAuthn challenge for one set of canonical bytes: sha256 of the domain tag, the bytes and the issue time. */
export const challengeFor = (canonicalBytes: string, iat: string): Buffer => sha256(`chitin-webauthn.v1\n${canonicalBytes}\n${iat}`);

// UP (user present) and UV (user verified).
export const FLAG_UP = 0x01,
  FLAG_UV = 0x04;

export type AssertionCheck = { ok: true; credId: string; signCount: number } | { ok: false; reason: string };

/** Verify one assertion against the passkeys that count and the challenge it must carry. signCount is returned, not checked. */
export function verifyAssertion(pk: Passkeys, challenge: Uint8Array, a: Assertion): AssertionCheck {
  const cred = pk.credentials.find((c) => c.id === a.id);
  if (!cred) return { ok: false, reason: "unknown credential" };
  let ad: Buffer, cdBytes: Buffer, s: Buffer;
  try {
    ad = b64u.dec(a.ad);
    cdBytes = b64u.dec(a.cd);
    s = b64u.dec(a.s);
  } catch {
    return { ok: false, reason: "assertion is not base64url" };
  }
  let cd: { type?: unknown; challenge?: unknown; origin?: unknown; crossOrigin?: unknown };
  try {
    cd = JSON.parse(new TextDecoder("utf-8", { fatal: true }).decode(cdBytes));
    if (!isObject(cd)) return { ok: false, reason: "clientDataJSON is not an object" };
  } catch {
    return { ok: false, reason: "clientDataJSON is not JSON" };
  }
  if (cd.type !== "webauthn.get") return { ok: false, reason: `clientDataJSON.type is ${JSON.stringify(cd.type)}, not webauthn.get` };
  if (cd.challenge !== b64u.enc(challenge)) return { ok: false, reason: "challenge does not match this frame" };
  if (cd.origin !== pk.rp.origin) return { ok: false, reason: `origin ${JSON.stringify(cd.origin)} is not ${pk.rp.origin}` };
  if (cd.crossOrigin === true) return { ok: false, reason: "cross-origin assertion" };
  if (ad.length < 37) return { ok: false, reason: "authenticatorData too short" };
  if (!ad.subarray(0, 32).equals(sha256(pk.rp.rpId))) return { ok: false, reason: `rpId is not ${pk.rp.rpId}` };
  const flags = ad[32]!;
  if (!(flags & FLAG_UP)) return { ok: false, reason: "user presence (UP) not set" };
  if (!(flags & FLAG_UV)) return { ok: false, reason: "user verification (UV) not set" };
  let good = false;
  try {
    good = cryptoVerify("sha256", Buffer.concat([ad, sha256(cdBytes)]), { key: cred.key, dsaEncoding: "der" }, s);
  } catch {
    good = false;
  }
  if (!good) return { ok: false, reason: "bad assertion signature" };
  return { ok: true, credId: cred.id, signCount: ad.readUInt32BE(33) };
}

// ---- The verify hook: what a transport calls at delivery.

export type VerifyResult = { ok: true; kind: "ed25519" | "p256" | "webauthn"; keyId: string } | { ok: false; reason: string };

/**
 * Is `sig` a signature by `title` over `canonicalBytes`, which must name `title` as the sender? `stored` skips the age check on a passkey assertion, for a frame that was
 * queued or recorded. A passkey assertion only approves a say.
 */
export function verify(title: string, root: Root, canonicalBytes: string, sig: string, o: { stored?: boolean; now?: number } = {}): VerifyResult {
  const fault = rootFault(root);
  if (fault) return { ok: false, reason: fault };
  if (canonicalBytes.split("\n")[1] !== title) return { ok: false, reason: `the signed bytes are not from ${title}` };
  if (isWebauthnSig(sig)) {
    if (!canonicalBytes.startsWith("say\n")) return { ok: false, reason: "a passkey assertion only approves a say" };
    const pk = passkeysOf(title, root);
    if (!pk) return { ok: false, reason: `${title} declares no passkey credentials` };
    const env = decodeSig(sig);
    if (!env) return { ok: false, reason: "malformed passkey assertion" };
    if (!o.stored) {
      const age = (o.now ?? Date.now()) - Date.parse(env.iat);
      if (!(age <= IAT_PAST_MS && age >= -IAT_AHEAD_MS)) return { ok: false, reason: `assertion issued at ${env.iat} is outside the ${IAT_PAST_MS / 60000}-minute window` };
    }
    const c = verifyAssertion(pk, challengeFor(canonicalBytes, env.iat), env);
    if (!c.ok) return c;
    return { ok: true, kind: "webauthn", keyId: keyIdOf(pk.credentials.find((x) => x.id === c.credId)!.key) };
  }
  if (!verifyBytes(root.publicKey, canonicalBytes, sig)) return { ok: false, reason: `the signature does not verify by ${title}'s publicKey` };
  const key = spkiKey(root.publicKey);
  return { ok: true, kind: algOf(key)!, keyId: keyIdOf(key) };
}

// ---- Approval records.

/** An approval record as written to approved/<id>.json. The signature covers `frame` and `hop`, and no other field. */
export type ApprovalRecord = { v: 1; id: string; as: string; to: string; hop: string; frame: Frame & { op: "say"; text: string }; sig: string; at: string };

function parseRecord(j: unknown): ApprovalRecord | null {
  if (!isObject(j) || j.v !== 1 || !isObject(j.frame)) return null;
  if (!(["id", "as", "to", "hop", "sig", "at"] as const).every((k) => typeof j[k] === "string")) return null;
  const f = j.frame;
  if (f.op !== "say" || !(["from", "nonce", "text"] as const).every((k) => typeof f[k] === "string")) return null;
  const { v, id, as, to, hop, frame, sig, at } = j as unknown as ApprovalRecord;
  return { v, id, as, to, hop, frame, sig, at };
}

export type SignedRecordOut = { ok: true; rec: ApprovalRecord; signer: "secure-enclave" | "passkey"; keyId: string } | { ok: false; reason: string };

/**
 * The stored record of approval `id` (the parsed JSON): a say from `as`, signed by that title's publicKey held by an external signer,
 * or by a passkey that key endorsed.
 */
export function checkSignedRecord(id: string, record: unknown, want: { as: string; root: Root }): SignedRecordOut {
  if (!ID.test(id)) return { ok: false, reason: `bad id ${JSON.stringify(id).slice(0, 80)}` };
  const rec = parseRecord(record);
  if (!rec) return { ok: false, reason: `the approval record for ${id} is malformed` };
  if (rec.id !== id) return { ok: false, reason: `the record at ${id} names intent ${rec.id}` };
  if (rec.frame.from !== want.as) return { ok: false, reason: `the signed frame is from ${rec.frame.from}, not from ${want.as}` };
  const fault = rootFault(want.root);
  if (fault) return { ok: false, reason: fault };
  if (!want.root.signer) return { ok: false, reason: `${want.as}'s publicKey is not held by an external signer, so a key file could have signed: refused` };
  const v = verify(want.as, want.root, canonical(rec.frame, rec.hop), rec.sig, { stored: true });
  if (!v.ok) return { ok: false, reason: `signature refused: ${v.reason}` };
  return { ok: true, rec, signer: v.kind === "webauthn" ? "passkey" : "secure-enclave", keyId: v.keyId };
}

/**
 * `checkSignedRecord`, plus the subject pin: `line` must be one whole line of the signed text. In a text that opens with an
 * approval block, only the block's five lines count: prose after it binds nothing. A pass proves the line was signed, not that
 * the text around it approves anything.
 */
export function checkApprovalFor(id: string, record: unknown, want: { as: string; root: Root; line: string }): SignedRecordOut {
  const out = checkSignedRecord(id, record, want);
  if (!out.ok) return out;
  if (!want.line || want.line.includes("\n")) return { ok: false, reason: "the subject pin must be one non-empty line" };
  const text = out.rec.frame.text;
  let lines = text.split("\n");
  if (text.startsWith(APPROVAL_TAG)) {
    if (lines[0] !== APPROVAL_TAG || lines.length < 5 || (lines.length > 5 && lines[5] !== "")) return { ok: false, reason: "the signed text's approval block is malformed" };
    lines = lines.slice(0, 5);
  }
  if (!lines.includes(want.line)) return { ok: false, reason: "the signed text does not carry the subject pin" };
  return out;
}

/** A passkey approval is fresh for less than this long after its signed issue time. */
export const APPROVAL_FRESH_MS = 24 * 60 * 60 * 1000;
/** The last refusal `checkFreshPasskeyApproval` can give: everything but the text was as wanted. */
export const OTHER_TEXT = "the signed text is not exactly the expected text";

export type FreshApprovalWant = {
  as: string;
  root: Root;
  /** The address the signature must name: the router, or the recipient itself when the message goes there directly. */
  hop: string;
  /** The final recipient of a routed message. Leave it out for a direct one; the other form is then refused. */
  toFinal?: string;
  /** The whole signed text, character for character. */
  text: string;
  /** The current time, in milliseconds. */
  now: number;
};

/** Signed values only. `from` and `nonce` together name the approval: record its use under both. */
export type FreshApprovalOut = { ok: true; from: string; nonce: string; signedAt: string; keyId: string } | { ok: false; reason: string };

/**
 * `checkSignedRecord`, plus: signed by a passkey, issued less than 24 hours ago, addressed as `want` says, and carrying exactly `want.text` and
 * no other signed content. It keeps no state, so it cannot tell whether the approval was used before. The text is compared last.
 */
export function checkFreshPasskeyApproval(id: string, record: unknown, want: FreshApprovalWant): FreshApprovalOut {
  const out = checkSignedRecord(id, record, want);
  if (!out.ok) return out;
  const { frame, hop, sig } = out.rec;
  const env = out.signer === "passkey" ? decodeSig(sig) : null;
  if (!env) return { ok: false, reason: "the approval is not signed by a passkey" };
  if (!NONCE.test(frame.nonce)) return { ok: false, reason: "the signed nonce is not 32 lowercase hex digits" };
  // The signed fields themselves, so nothing the signature covers goes unseen: three for a direct message, six for a routed one.
  const [text, conversation, reply, toFinal, via = "", originalFrom = "", ...rest] = payloadFields(frame);
  if (conversation !== "" || reply !== "" || via !== "" || originalFrom !== "" || rest.length > 0)
    return { ok: false, reason: "the approval signs more than its text and its recipient" };
  if (hop !== want.hop || toFinal !== want.toFinal) return { ok: false, reason: "the approval is not addressed to the expected recipient" };
  // Written so that a time which does not parse refuses.
  const age = want.now - Date.parse(env.iat);
  if (!(age < APPROVAL_FRESH_MS && age >= -IAT_AHEAD_MS)) return { ok: false, reason: "the approval's signed time is not within the last 24 hours" };
  if (text !== want.text) return { ok: false, reason: OTHER_TEXT };
  return { ok: true, from: frame.from, nonce: frame.nonce, signedAt: env.iat, keyId: out.keyId };
}
