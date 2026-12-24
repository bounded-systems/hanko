// The canonical form: the exact bytes a signature covers. Ported from chitin's src/proto.ts; verify/goldens pins the two together
// until chitin calls this library instead of keeping its own copy.

import { createHash } from "node:crypto";

/** A frame as signed: every field but `sig`. Read from JSON, so only `op`, `from` and `nonce` are typed. */
export type Frame = { op: string; from: string; nonce: string; [field: string]: unknown };

type Routed = { to_final?: unknown; via?: unknown; original_from?: unknown };

/** A record's entries as JSON, sorted by key (a say's `meta` and `bridge` each sign as one field). */
const sortedField = (m: unknown): string =>
  JSON.stringify(Object.entries(m as Record<string, unknown>).sort(([a], [b]) => (a < b ? -1 : a > b ? 1 : 0)));

const routedFields = (f: Routed): unknown[] =>
  f.to_final || f.via || f.original_from ? [f.to_final ?? "", f.via ?? "", f.original_from ?? ""] : [];

/** The signed fields of `f`, in order. Throws on an op that carries no signature. */
export function payloadFields(f: Frame): unknown[] {
  const x = f as Record<string, any>;
  switch (f.op) {
    case "say": {
      const head = [x.text, x.conversation_id ?? "", x.in_reply_to ?? ""];
      const routed = routedFields(x).length ? routedFields(x) : ["", "", ""];
      // `kind` and the bridge mark are appended only when present, after fixed-position slots, so a frame without them keeps its
      // older field list and older signatures still hold.
      if (x.kind || x.bridge) return [...head, ...routed, x.meta ? sortedField(x.meta) : "", x.kind ?? "", x.bridge ? sortedField(x.bridge) : ""];
      return [...head, ...(x.meta ? [...routed, sortedField(x.meta)] : routedFields(x))];
    }
    case "permission_request":
      return [x.request_id, x.tool_name, x.description, x.input_preview, x.conversation_id ?? "", x.in_reply_to ?? "", ...routedFields(x)];
    case "permit":
      return [x.request_id, x.behavior, ...routedFields(x)];
    case "release":
    case "drop":
      return x.held_hash ? [x.msg_id, x.held_hash] : [x.msg_id];
    case "later":
      return [x.to, x.not_before, x.frame.nonce, x.frame.sig];
    case "relay":
      return [x.to, x.frame.nonce, x.frame.sig];
    case "flow":
      return [x.since ?? "", x.seat ?? "", x.limit === undefined ? "" : String(x.limit)];
    case "subscribe":
      return [x.seat ?? ""];
    case "publish":
      return [x.topic, x.id, x.type, x.subject, x.time, x.dataref ?? ""];
    case "topic_sub":
    case "topic_unsub":
      return [x.pattern];
    case "presence":
      return [x.kind, x.until, x.sleep ? "1" : "0", x.travel ? "1" : "0", x.iat];
    case "ack":
      return [x.ref, x.state, x.why ?? "", x.artifact ?? "", x.iat];
    default:
      throw new Error(`op ${JSON.stringify(f.op)} carries no signature`);
  }
}

/** The string whose sha256 is the last line of `canonical`: what a signer may show a person, and re-hash to check. */
export const payloadJSON = (f: Frame): string => JSON.stringify(payloadFields(f));

/** The exact string a signature over frame `f`, addressed to `to`, covers. */
export function canonical(f: Frame, to: string): string {
  const digest = createHash("sha256").update(payloadJSON(f)).digest("hex");
  return `${f.op}\n${f.from}\n${to}\n${f.nonce}\n${digest}`;
}
