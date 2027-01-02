// Run with `node --test trial/listen.test.ts` (Node 24). No terminal is needed: the typed lines are given.

import assert from "node:assert/strict";
import { EventEmitter } from "node:events";
import { mkdtempSync, readdirSync, readFileSync, rmSync, statSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { PassThrough } from "node:stream";
import { test, type TestContext } from "node:test";
import { CARDS, FIRST_CODE, refusal, run, SECOND_CODE, sit, spokenCode, unexpected, type Part, type Report } from "./listen.ts";

/** Runs one part with these typed lines. After the last one the input ends. */
async function sitting(part: Part, typed: string[]) {
  const out: string[] = [];
  const left = [...typed];
  const report = await run(part, { write: (line) => void out.push(line), read: async () => left.shift() ?? null });
  return { out, left, report };
}

const enter = (code: string) => [code.slice(0, 4), "", code.slice(4, 8), "", code.slice(8), ""];
const A = FIRST_CODE;
const B = SECOND_CODE.shown;
const HEAR = ["trial", "", "R", "", "Y", "Y", "Y", "R", "", "Y", "Y", "Y"];
const PORTS = ["N", "Y"];
const TAIL = [...CARDS.map((c) => c.act), "2", "2", "2"];
const TYPE = ["trial", ...PORTS, ...enter(A), "1", ...enter(B), "2", ...enter(B), "3", ...TAIL];
const BOTH = [["hear", HEAR], ["type", TYPE]] as const;

test("a code is said as single digits in three groups", () => {
  assert.equal(spokenCode(A), "7 5 5 3, 9 2 7 7, 2 5 5 9");
  for (const code of [A, B, SECOND_CODE.waiting]) assert.match(code, /^\d{12}$/);
  assert.notEqual(B, SECOND_CODE.waiting);
});

test("the first part: both codes, R says a code again, and no surprise", async () => {
  const { out, left, report } = await sitting("hear", HEAR);
  assert.deepEqual(left, []);
  assert.equal(report.finished, true);
  assert.deepEqual(unexpected(report.answers), []);
  assert.equal(out.filter((line) => line === `Trial: ${spokenCode(A)}`).length, 2);
  assert.equal(out.filter((line) => line === `Trial: ${spokenCode(B)}`).length, 2);
  assert.equal(out.filter((line) => line.startsWith("First type R")).length, 1);
});

test("a code that sounds different the second time is a finding", async () => {
  const { report } = await sitting("hear", [...HEAR.slice(0, -1), "N"]);
  assert.deepEqual(unexpected(report.answers).map((a) => a.question), ["Did it sound the same each time? Y or N."]);
});

test("the second part: a match, two times no match, and every answer as expected", async () => {
  const { out, left, report } = await sitting("type", TYPE);
  assert.deepEqual(left, []);
  assert.equal(report.finished, true);
  assert.deepEqual(unexpected(report.answers), []);
  assert.equal(out.filter((line) => line === "Trial. Match. The comparison is stored.").length, 1);
  assert.equal(out.filter((line) => line === "Trial. No match.").length, 2);
});

test("it always says that it is a trial", async () => {
  const results = /\d \d \d \d|^\W*(No match|Match|All right|Not all right|The code is right|Two keys|This code)/;
  for (const [part, typed] of BOTH) {
    const { out } = await sitting(part, [...typed]);
    assert.match(out[0]!, /^Trial\./);
    assert.match(out[1]!, /^Nothing it shows is real/);
    assert.equal(out.at(-1), "Trial. Nothing was real, paired, pinned or approved.");
    for (const line of out) if (results.test(line)) assert.match(line, /^Trial/);
  }
});

test("R is announced before the first question", async () => {
  for (const part of ["hear", "type"] as const) {
    const { out } = await sitting(part, []);
    assert.ok(out.includes("R says the last code or result again."));
  }
});

test("no line has more than 80 characters, also with every answer wrong", async () => {
  const allWrong = ["trial", "Y", "N", ...enter("000000000000"), "3", ...enter("000000000000"), "1"];
  allWrong.push(...enter("111111111111"), "1", ...enter("111111111111"), "2");
  allWrong.push(...CARDS.map((c) => (c.act === "1" ? "3" : "1")), "3", "3", "1");
  const { out, left, report } = await sitting("type", allWrong);
  assert.deepEqual(left, []);
  assert.equal(unexpected(report.answers).length, report.answers.length);
  const help = await sitting("type", ["what", "trial", "what", "R", "q"]);
  const all = [...out, ...help.out];
  for (const [part, typed] of BOTH) all.push(...(await sitting(part, [...typed])).out);
  for (const line of all) assert.ok(line.length <= 80, line);
});

test("nothing is shown before the person has typed the word trial", async () => {
  const { out, report } = await sitting("hear", ["", "yes"]);
  assert.equal(report.finished, false);
  assert.ok(!out.some((line) => /\d \d/.test(line)));
});

test("no result before the third group, and a stop gives none", async () => {
  const groups = enter(A);
  for (let n = 0; n < groups.length; n++) {
    for (const stop of [[], ["q"]]) {
      const { out, report } = await sitting("type", ["trial", ...PORTS, ...groups.slice(0, n), ...stop]);
      assert.equal(report.finished, false);
      assert.ok(!out.some((line) => /match/i.test(line)));
    }
  }
});

test("a wrong group is never named: the lines after it are the same for each", async () => {
  const seen = ["0000" + A.slice(4), A.slice(0, 4) + "0000" + A.slice(8), A.slice(0, 8) + "0000", A.slice(4) + A.slice(0, 4)];
  const after: string[][] = [];
  for (const wrong of seen) {
    const { out } = await sitting("type", ["trial", ...PORTS, ...enter(wrong)]);
    assert.ok(out.includes("Trial. No match."));
    after.push(out.slice(out.indexOf("Trial. No match.")));
  }
  for (const lines of after) assert.deepEqual(lines, after[0]);
});

test("a slip on the first try, then the right code, is a match", async () => {
  const typed = ["trial", ...PORTS, ...enter("7553" + "9276" + "2559"), "2", ...enter(A), "1"];
  const { out, report } = await sitting("type", typed);
  assert.ok(out.includes("Trial. Match. The comparison is stored."));
  assert.deepEqual(unexpected(report.answers).map((a) => a.question), ["digits typed"]);
});

test("a group: spaces are allowed, anything else is asked again, R repeats and C types it anew", async () => {
  const typed = ["trial", ...PORTS, "", "755", "75535", "7x53", "7 5 5 4", "r", "c", "7 5 5 3", "", ...enter(A).slice(2)];
  const { out } = await sitting("type", typed);
  assert.equal(out.filter((line) => line === "Group 1 of 3. Type four digits.").length, 6);
  assert.equal(out.filter((line) => line === "Trial. Group 1: 7 5 5 4").length, 2);
  assert.ok(out.includes("Trial. Match. The comparison is stored."));
});

test("a wrong answer is written down, and named only at the end", async () => {
  const typed = [...TYPE];
  typed[typed.length - 4] = "1"; // "another key": going on would be wrong
  const { out, report } = await sitting("type", typed);
  assert.deepEqual(unexpected(report.answers).map((a) => a.step), ["another key"]);
  assert.equal(out.filter((line) => line.includes("Expected:")).length, 1);
  assert.deepEqual(out.slice(-3, -1), ["Trial. another key.", "Trial. You: 1. Expected: 3."]);
});

test("R says a result again with its question", async () => {
  const typed = [...TYPE];
  typed.splice(1, 0, "R");
  const { out, report } = await sitting("type", typed);
  assert.equal(out.filter((line) => line === "Trial. Not all right.").length, 2);
  assert.deepEqual(unexpected(report.answers), []);
});

test("it starts only at a keyboard, and never as root", () => {
  const good = { input: true, output: true, env: {}, uid: 501 };
  assert.equal(refusal(good), null);
  for (const bad of [{ input: false }, { output: false }, { uid: 0 }, { env: { SSH_TTY: "x" } }, { env: { SSH_CONNECTION: "x" } }])
    assert.equal(typeof refusal({ ...good, ...bad }), "string");
});

// ---- With streams in place of the keyboard and the screen ---------------------------------------------------------------------------

const NOW = new Date("2026-01-02T03:04:05.678Z");
const FILE = "trial-hear-2026-01-02T03-04-05-678Z.json";

function place(t: TestContext) {
  const folder = mkdtempSync(join(tmpdir(), "listen-"));
  t.after(() => rmSync(folder, { recursive: true, force: true }));
  const input = new PassThrough();
  const output = new PassThrough();
  const signals = new EventEmitter();
  let screen = "";
  output.on("data", (data) => (screen += data));
  /** Waits until this text has been shown. The test's own time limit ends it if that never comes. */
  const shown = async (text: string) => {
    while (!screen.includes(text)) await new Promise((resolve) => setImmediate(resolve));
  };
  const saved = (): Report => JSON.parse(readFileSync(join(folder, FILE), "utf8"));
  return { at: { input, output, signals, folder, now: NOW }, input, signals, folder, shown, saved };
}

test("a whole part is saved in one new file that only its owner can read", { timeout: 10_000 }, async (t) => {
  const { at, input, signals, folder, shown, saved } = place(t);
  input.write(HEAR.join("\n") + "\n");
  assert.equal(await sit("hear", at), 0);
  await shown(FILE);
  assert.deepEqual(readdirSync(folder), [FILE]);
  assert.equal(statSync(join(folder, FILE)).mode & 0o777, 0o600);
  assert.equal(saved().trial, true);
  assert.equal(saved().finished, true);
  assert.equal(signals.listenerCount("SIGINT"), 0);
});

test("Control-C stops it, drops what was typed ahead, and saves the answers so far", { timeout: 10_000 }, async (t) => {
  const { at, input, signals, shown, saved } = place(t);
  const done = sit("hear", at);
  input.write("trial\nR\n\nY\n");
  await shown("Did a pause set the three groups apart?");
  input.write("Y\nY\n");
  signals.emit("SIGINT");
  assert.equal(await done, 0);
  await shown("Trial. Stopped.");
  assert.equal(saved().finished, false);
  assert.deepEqual(saved().answers.map((a) => a.answer), ["1", "Y"]);
});

test("the end of the input stops it, and the file says so", { timeout: 10_000 }, async (t) => {
  const { at, input, shown, saved } = place(t);
  input.end("trial\n");
  assert.equal(await sit("hear", at), 0);
  await shown("Trial. Stopped.");
  assert.equal(saved().finished, false);
});

test("an older file is never overwritten, and a failed save is said", { timeout: 10_000 }, async (t) => {
  const first = place(t);
  first.input.end("trial\n");
  assert.equal(await sit("hear", first.at), 0);
  const before = readFileSync(join(first.folder, FILE), "utf8");
  const second = place(t);
  second.input.write(HEAR.join("\n") + "\n");
  assert.equal(await sit("hear", { ...second.at, folder: first.folder }), 1);
  await second.shown("Trial. Your answers could not be saved.");
  assert.equal(readFileSync(join(first.folder, FILE), "utf8"), before);
});

test("the program uses only these modules: no network, no other program, no key", () => {
  const source = readFileSync(new URL("./listen.ts", import.meta.url), "utf8");
  const modules = [...source.matchAll(/^import .* from "(.*)";$/gm)].map((m) => m[1]);
  assert.deepEqual(modules, ["node:events", "node:fs", "node:os", "node:path", "node:readline", "node:stream", "node:url"]);
  assert.doesNotMatch(source, /\bfetch\(|\bimport\(|\brequire\(|WebSocket/);
});
