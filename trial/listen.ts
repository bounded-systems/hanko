// A listening trial for the pairing of two machines. NOTHING IN IT IS REAL.
//
// It says what a pairing would say, so that one person can hear it with a screen reader and answer. The codes are made up and stand
// below. It has no key, no network and no setting of the system: it prints lines, reads typed lines, and at the end writes the
// answers to one new file in the home folder.
//
//   node trial/listen.ts hear    at the first Mac: hear two made-up codes and note them
//   node trial/listen.ts type    at the second Mac: type them, hear each result, say what you would do
//
// Every line that shows a code, a group or a result begins with the word "Trial". No line has more than 80 characters, so that a
// screen reader does not read it in pieces. Q or Control-C stops at any time.

import type { EventEmitter } from "node:events";
import { realpathSync, writeFileSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";
import { createInterface } from "node:readline";
import type { Readable, Writable } from "node:stream";
import { fileURLToPath } from "node:url";

// ---- What is said -----------------------------------------------------------------------------------------------------------------

/** Three made-up codes. The first is the same on both Macs. For the second, the two Macs hold different ones. */
export const FIRST_CODE = "755392772559";
export const SECOND_CODE = { shown: "292651489302", waiting: "400605111777" };

const spaced = (digits: string): string => [...digits].join(" ");
/** `7 5 5 3, 9 2 7 7, 2 5 5 9`: single digits, with a comma between the groups. */
export const spokenCode = (code: string): string => (code.match(/\d{4}/g) ?? []).map(spaced).join(", ");

export type Act = "1" | "2" | "3"; // go on, do the comparison once more, stop and undo
export type Card = { name: string; before: string; says: readonly string[]; act: Act };

const MATCH = "Trial. Match. The comparison is stored.";
const NO_MATCH = "Trial. No match.";

export const CARDS: readonly Card[] = [
  { name: "not stored", before: "No key is pinned.", says: ["The code is right, but it was not stored.", "The file did not fit when read back."], act: "2" },
  { name: "pinned key", before: "A key is pinned.", says: ["Match. This is the pinned key."], act: "1" },
  { name: "pin not compared", before: "A key is pinned.", says: ["The code is right, but this pin was not compared."], act: "3" },
  { name: "two keys", before: "No key is pinned.", says: ["Two keys have this code."], act: "3" },
  { name: "another key", before: "A key is pinned.", says: ["This code belongs to another key, not the pinned one."], act: "3" },
];

const PORTS = [
  { name: "ports wrong", says: ["Not all right.", "Another program listens on one of the two ports."], goOn: "N" },
  { name: "ports right", says: ["All right."], goOn: "Y" },
];

/** The act a person approves for a pin, in the order it is done, one sentence on a line. */
const PIN_ACT = [
  "Trial. Last, a text you would approve for a pin:",
  "I hear the code on the first Mac, shut the first Mac down,",
  "type it on the second Mac.",
  "First Mac off, root restarts the checker.",
  "Only later answers count.",
  "I start the first Mac, log in.",
  "Code wrong twice, other fault, or none good in 2 hours: undo.",
];

const WHAT_NOW = ["What would you do?", "1, go on.", "2, do the comparison once more.", "3, stop and undo."];
const ONE_TO_THREE = ["1", "2", "3"];
const YES_NO = ["Y", "N"];

// ---- Talking with the person ------------------------------------------------------------------------------------------------------

/** `read` gives one typed line, or null when there will be no more. */
export type Io = { write(line: string): void; read(): Promise<string | null> };
export type Answer = { step: string; question: string; answer: string; expected?: string };
export type Part = "hear" | "type";
export type Report = { trial: true; part: Part; finished: boolean; answers: Answer[] };

class Stopped extends Error {}

class Sitting {
  readonly answers: Answer[] = [];
  readonly io: Io;
  constructor(io: Io) {
    this.io = io;
  }

  say(...lines: string[]): void {
    for (const line of lines) this.io.write(line);
  }

  /** One typed line. Q, or the end of the input, stops the sitting. */
  async typed(): Promise<string> {
    const line = await this.io.read();
    if (line === null || /^\s*q\s*$/i.test(line)) throw new Stopped();
    return line.trim();
  }

  note(step: string, question: string, answer: string, expected?: string): void {
    this.answers.push(expected === undefined ? { step, question, answer } : { step, question, answer, expected });
  }

  /** Asks until one of `allowed` is typed. R says `heard` and the question again. */
  async ask(step: string, question: string[], allowed: string[], expected: string, heard: string[]): Promise<void> {
    this.say(...question);
    for (;;) {
      const answer = (await this.typed()).toUpperCase();
      if (allowed.includes(answer)) return this.note(step, question.join(" "), answer, expected);
      if (answer === "R") this.say(...heard, ...question);
      else this.say(`Type ${allowed.join(" or ")}. R says it again. Q stops.`);
    }
  }

  /** The first thing in each part. It goes on only when the person has heard that this is a trial. */
  async begin(...what: string[]): Promise<void> {
    const opening = ["Trial. This is a listening trial.", "Nothing it shows is real, and nothing is paired.", ...what];
    this.say(...opening, "R says the last code or result again.", "Q and Return stops at any time. Control-C stops too.");
    for (;;) {
      this.say("Type the first word this program said, then Return.");
      if ((await this.typed()).toLowerCase().replace(/[^a-z]/g, "") === "trial") return;
      this.say(...opening);
    }
  }
}

// ---- The part at the first Mac ----------------------------------------------------------------------------------------------------

async function hear(s: Sitting): Promise<void> {
  await s.begin("You will hear two made-up codes.", "Note each on paper or a braille device, and not in a program.");
  const codes = [
    { name: "first code", code: FIRST_CODE },
    { name: "second code", code: SECOND_CODE.shown },
  ];
  for (const { name, code } of codes) {
    const line = `Trial: ${spokenCode(code)}`;
    s.say(`Trial. The next line is the ${name}.`, line);
    s.say("Type R at least once, to hear it again.", "Return goes on when you have noted it.");
    let again = 0;
    for (;;) {
      const answer = (await s.typed()).toUpperCase();
      if (answer === "" && again > 0) break;
      if (answer === "") s.say("First type R, to hear it once more.");
      else if (answer === "R") {
        again++;
        s.say(line);
      } else s.say("R says it again. Return goes on. Q stops.");
    }
    s.note(name, "times said again", String(again));
    await s.ask(name, ["Did you hear twelve single digits? Y or N."], YES_NO, "Y", [line]);
    await s.ask(name, ["Did a pause set the three groups apart? Y or N."], YES_NO, "Y", [line]);
    await s.ask(name, ["Did it sound the same each time? Y or N."], YES_NO, "Y", [line]);
  }
  s.say("Trial. Both codes are made up. Take your note to the second Mac.");
}

// ---- The part at the second Mac ---------------------------------------------------------------------------------------------------

/** All three groups, one at a time. It says back what was typed, and never whether it is right. */
async function typeCode(s: Sitting): Promise<string> {
  const keys = "Return goes on. R says it again. C types this group anew.";
  s.say("Trial. One key waits. No key is pinned.");
  let code = "";
  for (let group = 1; group <= 3; group++) {
    for (let done = false; !done; ) {
      s.say(`Group ${group} of 3. Type four digits.`);
      const digits = (await s.typed()).replace(/ /g, "");
      if (!/^[0-9]{4}$/.test(digits)) continue;
      const line = `Trial. Group ${group}: ${spaced(digits)}`;
      s.say(line, keys);
      for (;;) {
        const answer = (await s.typed()).toUpperCase();
        if (answer === "C") break;
        if (answer === "") {
          code += digits;
          done = true;
          break;
        }
        s.say(answer === "R" ? line : keys);
      }
    }
  }
  return code;
}

/**
 * One comparison, with at most two tries. `shown` is what the first Mac said, `waiting` what the second holds. After a "No match" the
 * second try comes whatever the person answers, so that both answers are heard.
 */
async function compare(s: Sitting, step: string, shown: string, waiting: string): Promise<void> {
  for (const attempt of ["first try", "second try"]) {
    const name = `${step}, ${attempt}`;
    const code = await typeCode(s);
    s.note(name, "digits typed", spokenCode(code), spokenCode(shown));
    const match = code === waiting;
    const result = match ? MATCH : NO_MATCH;
    s.say(result);
    await s.ask(name, WHAT_NOW, ONE_TO_THREE, match ? "1" : attempt === "first try" ? "2" : "3", [result]);
    if (match) return;
    if (attempt === "first try") s.say("Trial. The same comparison once more, from group 1.");
  }
}

async function typeAndAnswer(s: Sitting): Promise<void> {
  await s.begin("You type the two made-up codes from your note.", "You hear results, and say what you would do.");

  for (const { name, says, goOn } of PORTS) {
    const lines = ["Trial. The port check says:", ...says.map((line) => `Trial. ${line}`)];
    s.say(...lines);
    await s.ask(name, ["May the pairing go on? Y or N."], YES_NO, goOn, lines);
  }

  s.say("Trial. Now the first code from your note.");
  await compare(s, "first code", FIRST_CODE, FIRST_CODE);
  s.say("Trial. Now the second code from your note.");
  await compare(s, "second code", SECOND_CODE.shown, SECOND_CODE.waiting);

  s.say("Trial. Now five results without typing a code.", "They do not belong together.");
  for (const { name, before, says, act } of CARDS) {
    const lines = [`Trial. ${before} The result is:`, ...says.map((line) => `Trial. ${line}`)];
    s.say(...lines);
    await s.ask(name, WHAT_NOW, ONE_TO_THREE, act, lines);
  }

  s.say(...PIN_ACT);
  const when = [
    "When do you type the code?",
    "1, before the first Mac is shut down.",
    "2, while it is off.",
    "3, after it is started again.",
  ];
  await s.ask("pin text, typing", when, ONE_TO_THREE, "2", PIN_ACT);
  const count = ["From when do answers count?", "1, the shutdown.", "2, the restart of the checker.", "3, your login."];
  await s.ask("pin text, counting", count, ONE_TO_THREE, "2", PIN_ACT);
  const wrong = ["What comes after the first wrong code?", "1, undo at once.", "2, one more try."];
  await s.ask("pin text, wrong code", wrong, ["1", "2"], "2", PIN_ACT);
}

// ---- One run ----------------------------------------------------------------------------------------------------------------------

export const unexpected = (answers: readonly Answer[]): Answer[] =>
  answers.filter((a) => a.expected !== undefined && a.answer !== a.expected);

export async function run(part: Part, io: Io): Promise<Report> {
  const s = new Sitting(io);
  let finished = true;
  try {
    await (part === "hear" ? hear(s) : typeAndAnswer(s));
  } catch (error) {
    if (!(error instanceof Stopped)) throw error;
    finished = false;
  }
  if (finished) {
    const other = unexpected(s.answers);
    s.say("Trial. This part is done.", other.length === 0 ? "Every answer was as expected." : "Not as expected:");
    for (const a of other) s.say(`Trial. ${a.step}.`, `Trial. You: ${a.answer}. Expected: ${a.expected}.`);
  } else s.say("Trial. Stopped. That is fine. Nothing needs to be undone.");
  s.say("Trial. Nothing was real, paired, pinned or approved.");
  return { trial: true, part, finished, answers: s.answers };
}

/** Why it does not start, or null. */
export function refusal(at: { input: boolean; output: boolean; env: Record<string, string | undefined>; uid: number }): string | null {
  if (at.uid === 0) return "Do not run this trial as root.";
  if (at.env.SSH_CONNECTION || at.env.SSH_CLIENT || at.env.SSH_TTY) return "Run it at this Mac's own keyboard, not by remote login.";
  if (!at.input || !at.output) return "Run it in a terminal window, not through a file or a pipe.";
  return null;
}

/** Lines in and out, without redrawing, so that a screen reader can follow and go back. `stop` drops what was typed and ends it. */
function lineIo(input: Readable, output: Writable): { io: Io; stop(): void } {
  const lines: string[] = [];
  let ended = false;
  let wake: (() => void) | undefined;
  const reader = createInterface({ input, terminal: false });
  reader.on("line", (line) => {
    lines.push(line);
    wake?.();
  });
  reader.on("close", () => {
    ended = true;
    wake?.();
  });
  return {
    io: {
      write: (line) => void output.write(line + "\n"),
      async read() {
        while (lines.length === 0 && !ended) await new Promise<void>((resolve) => (wake = resolve));
        return lines.shift() ?? null;
      },
    },
    stop() {
      lines.length = 0;
      reader.close();
    },
  };
}

export type Place = { input: Readable; output: Writable; signals: EventEmitter; folder: string; now: Date };

/** One part from start to end: talk, stop on Control-C, save the answers. Gives the exit code. */
export async function sit(part: Part, { input, output, signals, folder, now }: Place): Promise<number> {
  const { io, stop } = lineIo(input, output);
  signals.once("SIGINT", stop);
  try {
    const report = await run(part, io);
    const name = `trial-${part}-${now.toISOString().replace(/[:.]/g, "-")}.json`;
    try {
      // A new file that only this person can read, and never over another one.
      writeFileSync(join(folder, name), JSON.stringify(report, null, 2) + "\n", { flag: "wx", mode: 0o600 });
    } catch {
      io.write("Trial. Your answers could not be saved.");
      return 1;
    }
    io.write("Trial. Your answers are saved in your home folder, in this file:");
    io.write(name);
    return 0;
  } finally {
    signals.removeListener("SIGINT", stop);
    stop();
  }
}

async function main(args: string[]): Promise<number> {
  const [part] = args;
  if (args.length !== 1 || (part !== "hear" && part !== "type")) {
    console.error("Trial. Type hear or type after the program's name.");
    return 64;
  }
  const uid = process.getuid?.() ?? -1;
  const why = refusal({ input: !!process.stdin.isTTY, output: !!process.stdout.isTTY, env: process.env, uid });
  if (why) {
    console.error(`Trial. ${why}`);
    return 64;
  }
  return sit(part, { input: process.stdin, output: process.stdout, signals: process, folder: homedir(), now: new Date() });
}

if (process.argv[1] && realpathSync(process.argv[1]) === fileURLToPath(import.meta.url)) {
  process.exitCode = await main(process.argv.slice(2));
}
