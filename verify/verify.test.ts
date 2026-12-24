// Keys are made at run time; nothing here reads a key file. Run with `node --test verify/verify.test.ts` (Node 24).

import assert from "node:assert/strict";
import { createHash, generateKeyPairSync, sign, type KeyObject } from "node:crypto";
import { readFileSync } from "node:fs";
import { test } from "node:test";
import {
  b64u,
  canonical,
  challengeFor,
  checkApprovalFor,
  checkSignedRecord,
  coseP256,
  endorsementInput,
  keyIdOf,
  passkeysOf,
  payloadJSON,
  SIG_PREFIX,
  verify,
  type Frame,
  type Root,
} from "./verify.ts";

const sha256 = (b: Uint8Array | string) => createHash("sha256").update(b).digest();

test("canonical form matches chitin's golden vectors", () => {
  const { vectors } = JSON.parse(readFileSync(new URL("./goldens/frames.json", import.meta.url), "utf8")) as {
    vectors: { name: string; to: string; frame: Frame; payload_json: string; canonical: string }[];
  };
  assert.ok(vectors.length > 14);
  for (const v of vectors) {
    assert.equal(payloadJSON(v.frame), v.payload_json, v.name);
    assert.equal(canonical(v.frame, v.to), v.canonical, v.name);
  }
});

test("an op that carries no signature is refused", () => {
  assert.throws(() => payloadJSON({ op: "ping", from: "a", nonce: "n" }));
});

const spki = (k: KeyObject) => k.export({ format: "der", type: "spki" }).toString("base64");
const p256 = () => generateKeyPairSync("ec", { namedCurve: "prime256v1" });
const signB64 = (k: KeyObject, bytes: string) => sign("sha256", Buffer.from(bytes), { key: k, dsaEncoding: "der" }).toString("base64");

// The CBOR of an ES256 COSE_Key: {1: 2, 3: -7, -1: 1, -2: x, -3: y}.
function cose(k: KeyObject): string {
  const jwk = k.export({ format: "jwk" });
  const bytes = (s: string) => Buffer.concat([Buffer.from([0x58, 32]), Buffer.from(s, "base64url")]);
  return b64u.enc(Buffer.concat([Buffer.from([0xa5, 0x01, 0x02, 0x03, 0x26, 0x20, 0x01, 0x21]), bytes(jwk.x!), Buffer.from([0x22]), bytes(jwk.y!)]));
}

const rp = { rpId: "sign.example", origin: "https://sign.example" };
const owner = p256();
const passkey = p256();
const credential = { id: "cred1", cose: cose(passkey.publicKey), label: "phone", added: "2026-01-01T00:00:00.000Z", nonce: "a".repeat(32) };
const root: Root = {
  publicKey: spki(owner.publicKey),
  signer: "se",
  webauthn: { ...rp, credentials: [{ ...credential, endorsement: signB64(owner.privateKey, endorsementInput("owner", rp, credential).bytes) }] },
};

const frame = { op: "say" as const, from: "owner", nonce: "b".repeat(32), text: "approve this\nsubject: example@1" };
const bytes = canonical(frame, "router");
const at = "2026-01-02T00:00:00.000Z";

type Claims = { iat?: string; flags?: number; origin?: string; over?: string; rpId?: string; type?: string; crossOrigin?: boolean; extra?: object };

function assertion(o: Claims = {}): string {
  const iat = o.iat ?? at;
  const ad = Buffer.concat([sha256(o.rpId ?? rp.rpId), Buffer.from([o.flags ?? 0x05]), Buffer.from([0, 0, 0, 7])]);
  const claims = { type: o.type ?? "webauthn.get", challenge: b64u.enc(challengeFor(o.over ?? bytes, iat)), origin: o.origin ?? rp.origin, crossOrigin: o.crossOrigin };
  const cd = Buffer.from(JSON.stringify(claims));
  const s = sign("sha256", Buffer.concat([ad, sha256(cd)]), { key: passkey.privateKey, dsaEncoding: "der" });
  const env = { v: 1, id: "cred1", ad: b64u.enc(ad), cd: b64u.enc(cd), s: b64u.enc(s), iat, ...o.extra };
  return SIG_PREFIX + b64u.enc(Buffer.from(JSON.stringify(env)));
}

const record = (sig: string, extra: object = {}) => ({ v: 1, id: "0123456789ab", as: "owner", to: "agent", hop: "router", frame, sig, at, ...extra });
const seSig = signB64(owner.privateKey, bytes);
const stored = { stored: true };

// A refusal must be for the reason under test.
function refused(out: { ok: boolean; reason?: string }, why: RegExp): void {
  assert.equal(out.ok, false, String(why));
  assert.match(out.reason!, why);
}

test("an external-signer signature verifies and names its key", () => {
  assert.deepEqual(verify("owner", root, bytes, seSig), { ok: true, kind: "p256", keyId: keyIdOf(owner.publicKey) });
  refused(verify("owner", root, bytes + "x", seSig), /does not verify/);
  refused(verify("owner", root, bytes, ""), /does not verify/);
});

test("a signature in raw r||s form is refused", () => {
  const raw = sign("sha256", Buffer.from(bytes), { key: owner.privateKey, dsaEncoding: "ieee-p1363" }).toString("base64");
  refused(verify("owner", root, bytes, raw), /does not verify/);
});

test("a machine seat's Ed25519 signature verifies", () => {
  const seat = generateKeyPairSync("ed25519");
  const theirs = canonical({ ...frame, from: "seat" }, "router");
  const sig = sign(null, Buffer.from(theirs), seat.privateKey).toString("base64");
  assert.equal(verify("seat", { publicKey: spki(seat.publicKey) }, theirs, sig).ok, true);
});

test("the signed bytes must name the title as their sender", () => {
  const other = canonical({ ...frame, from: "agent" }, "router");
  refused(verify("owner", root, other, signB64(owner.privateKey, other)), /are not from owner/);
  refused(verify("owner", root, other, assertion({ over: other }), stored), /are not from owner/);
});

test("a passkey assertion verifies; a live one ages out and a stored one does not", () => {
  const now = Date.parse(at);
  const late = now + 11 * 60 * 1000;
  assert.deepEqual(verify("owner", root, bytes, assertion(), { now }), { ok: true, kind: "webauthn", keyId: keyIdOf(passkey.publicKey) });
  refused(verify("owner", root, bytes, assertion(), { now: late }), /outside the 10-minute window/);
  assert.equal(verify("owner", root, bytes, assertion(), { now: late, stored: true }).ok, true);
});

test("a live passkey assertion from more than a minute ahead is refused", () => {
  const issued = Date.parse(at);
  assert.equal(verify("owner", root, bytes, assertion(), { now: issued - 60_000 }).ok, true);
  refused(verify("owner", root, bytes, assertion(), { now: issued - 61_000 }), /outside the 10-minute window/);
});

test("each part of a passkey assertion is checked", () => {
  const ask = (o: Claims) => verify("owner", root, bytes, assertion(o), stored);
  refused(ask({ over: bytes + "x" }), /challenge does not match/);
  refused(ask({ type: "webauthn.create" }), /not webauthn\.get/);
  refused(ask({ origin: "https://evil.example" }), /origin .* is not/);
  refused(ask({ crossOrigin: true }), /cross-origin/);
  refused(ask({ rpId: "other.example" }), /rpId is not/);
  refused(ask({ flags: 0x01 }), /\(UV\) not set/);
  refused(ask({ flags: 0x04 }), /\(UP\) not set/);
  refused(ask({ extra: { more: 1 } }), /malformed passkey assertion/);
});

test("a passkey assertion only approves a say", () => {
  const permit = canonical({ op: "permit", from: "owner", nonce: "c".repeat(32), request_id: "r", behavior: "allow" }, "router");
  refused(verify("owner", root, permit, assertion({ over: permit }), stored), /only approves a say/);
});

test("a credential endorsed for another title or by another key does not count", () => {
  const theirs = canonical({ ...frame, from: "other" }, "router");
  refused(verify("other", root, theirs, assertion({ over: theirs }), stored), /unknown credential/);
  const forged = { ...root, publicKey: spki(p256().publicKey) };
  refused(verify("owner", forged, bytes, assertion(), stored), /unknown credential/);
  assert.match(passkeysOf("owner", forged)!.rejected[0]!.reason, /endorsement does not verify/);
});

test("only the passkeys the root declares count", () => {
  const none: Root = { ...root, webauthn: { ...rp } };
  refused(verify("owner", none, bytes, assertion(), stored), /unknown credential/);
});

test("a COSE key with the wrong algorithm or a repeated map key is refused", () => {
  const good = b64u.dec(credential.cose);
  const alg = Buffer.from(good);
  alg[4] = 0x27; // alg -8 instead of -7
  assert.throws(() => coseP256(alg), /only ES256/);
  const twice = Buffer.concat([Buffer.from([0xa6, 0x01, 0x02]), good.subarray(1)]);
  assert.throws(() => coseP256(twice), /duplicate map key/);
});

test("a malformed trust root is refused whole, even with a good signature", () => {
  const wa = root.webauthn!;
  const cred = wa.credentials![0]!;
  const ask = (webauthn: object) => verify("owner", { ...root, webauthn } as Root, bytes, seSig);
  refused(ask({ ...wa, credentials: [{ ...cred, extra: 1 }] }), /credential is malformed/);
  refused(ask({ ...wa, credentials: [{ ...cred, id: "" }] }), /credential is malformed/);
  refused(ask({ ...wa, credentials: [{ ...cred, cose: "" }] }), /credential is malformed/);
  refused(ask({ ...wa, credentials: null }), /credential is malformed/);
  refused(ask({ ...wa, origin: "https://sign.other" }), /on rpId or a subdomain/);
});

test("a signer is \"se\" or an absolute path", () => {
  for (const signer of ["none", "false", "", "bin/signer"]) {
    refused(checkSignedRecord("0123456789ab", record(seSig), { as: "owner", root: { ...root, signer } }), /neither "se" nor an absolute path|not held by an external signer/);
  }
  assert.equal(checkSignedRecord("0123456789ab", record(seSig), { as: "owner", root: { ...root, signer: "/opt/signer" } }).ok, true);
});

test("an approval record verifies under either signature kind", () => {
  const se = checkSignedRecord("0123456789ab", record(seSig), { as: "owner", root });
  assert.equal(se.ok && se.signer, "secure-enclave");
  const pk = checkSignedRecord("0123456789ab", record(assertion()), { as: "owner", root });
  assert.equal(pk.ok && pk.signer, "passkey");
});

test("an approval record is refused when it is not the one asked for", () => {
  const rec = record(seSig);
  const want = { as: "owner", root };
  refused(checkSignedRecord("ffffffffffff", rec, want), /names intent/);
  refused(checkSignedRecord("../x", rec, want), /bad id/);
  refused(checkSignedRecord("0123456789ab", rec, { as: "other", root }), /not from other/);
  refused(checkSignedRecord("0123456789ab", rec, { as: "owner", root: { publicKey: root.publicKey } }), /not held by an external signer/);
  refused(checkSignedRecord("0123456789ab", { ...rec, hop: "elsewhere" }, want), /does not verify/);
  refused(checkSignedRecord("0123456789ab", { ...rec, frame: { ...frame, text: "something else" } }, want), /does not verify/);
  refused(checkSignedRecord("0123456789ab", null, want), /malformed/);
});

test("a record must be version 1 and hold a say, even when its signature is good", () => {
  const want = { as: "owner", root };
  refused(checkSignedRecord("0123456789ab", record(seSig, { v: 2 }), want), /malformed/);
  const permit = { op: "permit", from: "owner", nonce: "c".repeat(32), request_id: "r", behavior: "allow", text: "x" };
  const sig = signB64(owner.privateKey, canonical(permit, "router"));
  refused(checkSignedRecord("0123456789ab", record(sig, { frame: permit }), want), /malformed/);
});

test("unsigned fields: a record's extras are dropped, and its id and a frame's extras are not covered", () => {
  const want = { as: "owner", root };
  const extra = checkSignedRecord("0123456789ab", record(seSig, { note: "n" }), want);
  assert.equal(extra.ok && "note" in extra.rec, false);
  assert.equal(checkSignedRecord("ffffffffffff", record(seSig, { id: "ffffffffffff" }), want).ok, true);
  assert.equal(checkSignedRecord("0123456789ab", record(seSig, { frame: { ...frame, job: "j" } }), want).ok, true);
});

const pinned = (text: string, line: string) => {
  const f = { ...frame, text };
  const sig = signB64(owner.privateKey, canonical(f, "router"));
  return checkApprovalFor("0123456789ab", record(sig, { frame: f }), { as: "owner", root, line });
};

test("the subject pin must be a whole line of the signed text", () => {
  assert.equal(pinned(frame.text, "subject: example@1").ok, true);
  refused(pinned(frame.text, "subject: example@"), /does not carry/);
  refused(pinned(frame.text, "subject: example@2"), /does not carry/);
  refused(pinned(frame.text, ""), /one non-empty line/);
});

test("in an approval block, only the block's lines can be pinned", () => {
  const block = ["chitin-approval.v1", "job: j", "requester: r", "request-sha256: " + "a".repeat(64), "nonce: " + "d".repeat(32)].join("\n");
  const prose = "request-sha256: " + "b".repeat(64);
  assert.equal(pinned(`${block}\n\n${prose}`, "request-sha256: " + "a".repeat(64)).ok, true);
  refused(pinned(`${block}\n\n${prose}`, prose), /does not carry/);
  refused(pinned(`${block}\n${prose}`, prose), /approval block is malformed/);
});
