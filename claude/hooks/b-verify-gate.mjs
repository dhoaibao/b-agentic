#!/usr/bin/env bun
// b-agentic verify gate: an advisory, one-shot reminder at the end of a turn.
//
// When the main session edited files after its last non-inspection shell
// command (read-only searches and listings do not count) and is about
// to stop, block the stop once with a short message restating the kernel's
// verify/review rule. It never blocks a tool call and never repeats within one
// session turn. Subagents share the session, so their shell commands (which
// carry an agent_id) never count as the main session's check.
//
// Wired as a PostToolUse hook (Edit|Write|NotebookEdit|Bash) that tracks the
// state and a Stop hook that emits the reminder. Contract: stdin is the hook
// JSON; exit 2 with a stderr reason blocks the stop, any other exit lets it
// finish. It fails open on malformed input, input it cannot read before its
// deadline, and unreadable state.
//
// B_AGENTIC_GATE_MODE selects `enforce` (default), `observe` (log what would
// have been blocked, never block), or `off` (do nothing). Decisions are logged
// to events.jsonl in the private gate directory.
import {
  closeSync,
  constants,
  fstatSync,
  lstatSync,
  mkdirSync,
  openSync,
  readFileSync,
  readSync,
  realpathSync,
  rmSync,
  writeSync,
} from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";
import { pathToFileURL } from "node:url";

// Prose-only edits carry no behavior to verify.
export const PROSE_PATH = /\.(md|mdx|txt|rst)$/i;

export const REMINDER = [
  "b-agentic verify gate: files were edited after the last non-inspection shell command in this run.",
  "Before finishing, run the applicable checks and inspect the changed paths and diff.",
  "When user-confirmed AC-n criteria exist (approved plan or docs/specs/<feature>.md), map each AC-n to its check result or state the gap.",
  "If the change touches a kernel review trigger (security, permissions, contracts,",
  "dependencies, installer or config merge, workflow policy), freeze the checked candidate",
  "and run the independent b-review gate; otherwise state the low-risk exception.",
  "If the work is already verified, or there is nothing to verify, say so in one line and finish.",
].join(" ");

// Read-only searches and listings are not check attempts. Native builds run
// content and name searches through Bash, so counting them would silence the
// reminder after every edit. Anything ambiguous counts as a check, as before.
const INSPECTION = new Set([
  "rg",
  "grep",
  "egrep",
  "fgrep",
  "ugrep",
  "bfs",
  "fd",
  "fdfind",
  "find",
  "ls",
  "eza",
  "cat",
  "head",
  "tail",
  "wc",
  "jq",
  "pwd",
  "echo",
  "stat",
  "diff",
]);
const GIT_READS = new Set([
  "status",
  "diff",
  "log",
  "show",
  "ls-files",
  "rev-parse",
]);

// Options that run another command or write a file, wherever they appear.
const EXECUTING =
  /^(-(exec|execdir|ok|okdir|delete|fprint0?|fprintf|fls)|--(pre|filter|pager|hostname-bin|exec|exec-batch|output|ext-diff|textconv)(=.*)?)$/;
// A cluster of fd/fdfind short options that includes -x or -X.
const FD_EXEC = /^-[A-Za-z0-9]*[xX]/;

// Splits a command into simple commands of decoded words (quotes and escapes
// resolved), or returns null when it holds anything this hook does not
// interpret: redirection, expansion, substitution, or a subshell.
function simpleCommands(command) {
  const commands = [];
  let words = [];
  let word = null;
  // A word that starts with an unquoted glob character could expand to an
  // option name; tracked per simple command.
  let wild = false;
  const endWord = () => {
    if (word !== null) words.push(word);
    word = null;
  };
  const endCommand = () => {
    endWord();
    if (words.length > 0) commands.push({ words, wild });
    words = [];
    wild = false;
  };
  for (let i = 0; i < command.length; i++) {
    const c = command[i];
    if (c === "'") {
      const end = command.indexOf("'", i + 1);
      if (end < 0) return null;
      word = (word ?? "") + command.slice(i + 1, end);
      i = end;
    } else if (c === '"') {
      let text = "";
      let j = i + 1;
      for (; j < command.length && command[j] !== '"'; j++) {
        if (command[j] === "`" || command[j] === "$") return null;
        if (command[j] === "\\") {
          j += 1;
          if (j >= command.length) return null;
          if (command[j] === "\n") continue;
          if (!'$`"\\'.includes(command[j])) text += "\\";
        }
        text += command[j];
      }
      if (j >= command.length) return null;
      word = (word ?? "") + text;
      i = j;
    } else if (c === "\\") {
      if (i + 1 >= command.length) return null;
      i += 1;
      if (command[i] !== "\n") word = (word ?? "") + command[i];
    } else if (c === " " || c === "\t") {
      endWord();
    } else if (c === "\n" || c === ";" || c === "|" || c === "&") {
      endCommand();
    } else if ("<>`$()".includes(c)) {
      return null;
    } else if (c === "{") {
      // Brace expansion can build an option name; a literal `{}` is fine.
      if (command[i + 1] !== "}") return null;
      word = (word ?? "") + "{}";
      i += 1;
    } else if ("*?[".includes(c)) {
      // A glob could expand to an option name.
      if ((word ?? "").startsWith("-")) return null;
      if ((word ?? "") === "") wild = true;
      word = (word ?? "") + c;
    } else {
      word = (word ?? "") + c;
    }
  }
  endCommand();
  return commands;
}

// Tools whose options can run a command or write a file.
const OPTION_EXECUTORS = new Set([
  "rg",
  "ugrep",
  "bfs",
  "fd",
  "fdfind",
  "find",
  "git",
]);

function inspectionWords({ words, wild }) {
  const rest = words[0] === "rtk" ? words.slice(1) : words;
  const [name, ...args] = rest;
  if (wild && OPTION_EXECUTORS.has(name)) return false;
  if (args.some((arg) => EXECUTING.test(arg))) return false;
  // `rtk read` is rtk's file reader and the rewrite of cat, head, and tail. A bare
  // `read` is the shell builtin, which consumes input, so it stays a check attempt.
  if (words[0] === "rtk" && name === "read") return true;
  if (name === "git") {
    let i = 0;
    for (;;) {
      if (args[i] === "--no-pager" || args[i] === "--no-optional-locks") i += 1;
      else if (args[i] === "-C" && args.length > i + 1) i += 2;
      else break;
    }
    return GIT_READS.has(args[i]);
  }
  if (name === "fd" || name === "fdfind") {
    if (args.some((arg) => FD_EXEC.test(arg))) return false;
  }
  return INSPECTION.has(name);
}

export function isInspection(command) {
  if (typeof command !== "string") return false;
  const commands = simpleCommands(command);
  return (
    commands !== null && commands.length > 0 && commands.every(inspectionWords)
  );
}

function gateDir() {
  return (
    process.env.B_AGENTIC_GATE_DIR ||
    join(homedir(), ".claude", "b-agentic", "verify-gate")
  );
}

function stateFile(sessionId) {
  return join(
    gateDir(),
    `${String(sessionId).replace(/[^A-Za-z0-9_-]/g, "_")}.json`,
  );
}

// B_AGENTIC_GATE_MODE: `off` never blocks and writes nothing; `observe` never
// blocks and logs what enforce would have blocked; anything else, including an
// unset or misspelled value, is `enforce` so a typo never disables the gate.
export function gateMode() {
  const mode = process.env.B_AGENTIC_GATE_MODE;
  return mode === "off" || mode === "observe" ? mode : "enforce";
}

// The state directory must be a real directory owned by the current user with
// no group/other access, and state files are opened without following symlinks
// and only when regular, so another local user cannot redirect, tamper with, or
// block on the state. Anything else disables the gate (fail open).
const NOFOLLOW = constants.O_NOFOLLOW ?? 0;

function privateDir(dir, create) {
  try {
    if (create) mkdirSync(dir, { recursive: true, mode: 0o700 });
    const info = lstatSync(dir);
    if (!info.isDirectory()) return false;
    if (typeof process.getuid === "function") {
      if (info.uid !== process.getuid() || (info.mode & 0o077) !== 0) {
        return false;
      }
    }
    return true;
  } catch {
    return false;
  }
}

function readState(file) {
  const fallback = { dirty: false, reminded: false };
  let fd;
  try {
    if (!privateDir(join(file, ".."), false)) return fallback;
    fd = openSync(file, constants.O_RDONLY | NOFOLLOW | constants.O_NONBLOCK);
    if (!fstatSync(fd).isFile()) return fallback;
    return JSON.parse(readFileSync(fd, "utf8"));
  } catch {
    return fallback;
  } finally {
    if (fd !== undefined) closeSync(fd);
  }
}

function writeState(file, state) {
  let fd;
  try {
    if (!privateDir(join(file, ".."), true)) return;
    fd = openSync(
      file,
      constants.O_WRONLY |
        constants.O_CREAT |
        constants.O_TRUNC |
        NOFOLLOW |
        constants.O_NONBLOCK,
      0o600,
    );
    if (!fstatSync(fd).isFile()) return;
    writeSync(fd, JSON.stringify(state));
  } catch {
    // Advisory only: an unusable state directory disables the gate.
  } finally {
    if (fd !== undefined) closeSync(fd);
  }
}

function clearState(file) {
  try {
    // Never delete through a state directory that readState/writeState reject.
    if (privateDir(join(file, ".."), false)) rmSync(file, { force: true });
  } catch {
    // Advisory only.
  }
}

// The decision log: one JSON line per event in the private gate directory. It
// is advisory like the state files: same directory checks, never followed
// through a symlink, capped in size, and silent on any failure. It holds the
// session, time, mode, event, working directory, and last edited path, never a
// command or file content.
const EVENT_LOG = "events.jsonl";
const EVENT_LOG_CAP = 256 * 1024;

function text(value) {
  return typeof value === "string" ? value.slice(0, 512) : undefined;
}

function appendEvent(event, mode, name, state) {
  let fd;
  try {
    const dir = gateDir();
    if (!privateDir(dir, true)) return;
    fd = openSync(
      join(dir, EVENT_LOG),
      constants.O_WRONLY |
        constants.O_APPEND |
        constants.O_CREAT |
        NOFOLLOW |
        constants.O_NONBLOCK,
      0o600,
    );
    const info = fstatSync(fd);
    if (!info.isFile() || info.size >= EVENT_LOG_CAP) return;
    writeSync(
      fd,
      `${JSON.stringify({
        t: new Date().toISOString(),
        session: text(event.session_id),
        mode,
        event: name,
        cwd: text(event.cwd),
        path: text(state.path),
      })}\n`,
    );
  } catch {
    // Advisory only: an unusable log is skipped.
  } finally {
    if (fd !== undefined) closeSync(fd);
  }
}

export function handle(event) {
  const mode = gateMode();
  if (mode === "off") return { code: 0 };
  const file = stateFile(event.session_id ?? "default");
  const state = readState(file);
  if (event.hook_event_name === "PostToolUse") {
    if (event.tool_name === "Bash") {
      // A main-session shell command counts as a check attempt, pass or fail,
      // unless it is plain read-only inspection. After a reminder it also
      // records that the reminder was acted on.
      if (!event.agent_id && !isInspection(event.tool_input?.command)) {
        writeState(file, {
          ...state,
          dirty: false,
          ...(state.reminded ? { acted: true } : {}),
        });
      }
    } else if (["Edit", "Write", "NotebookEdit"].includes(event.tool_name)) {
      const path =
        event.tool_input?.file_path ?? event.tool_input?.notebook_path;
      if (!(typeof path === "string" && PROSE_PATH.test(path))) {
        writeState(file, { ...state, dirty: true, path: text(path) });
      }
    }
    return { code: 0 };
  }
  if (event.hook_event_name === "Stop") {
    // The gate's own continuation, or a later stop, never re-arms it.
    if (event.stop_hook_active || state.reminded || !state.dirty) {
      if (state.reminded) {
        appendEvent(event, mode, state.acted ? "acted" : "dismissed", state);
      }
      clearState(file);
      return { code: 0 };
    }
    if (mode === "observe") {
      appendEvent(event, mode, "would-block", state);
      clearState(file);
      return { code: 0 };
    }
    appendEvent(event, mode, "blocked", state);
    writeState(file, { dirty: false, reminded: true, path: state.path });
    return { code: 2, message: REMINDER };
  }
  return { code: 0 };
}

// Stdin may be non-blocking with no data yet (EAGAIN), so the read retries with
// backoff up to an idle deadline reset on each chunk; any other read error or
// the deadline throws. The probe keeps this reader identical across the hooks
// and the status line.
const STDIN_DEADLINE_MS = 5000;
function readStdin() {
  const chunks = [];
  const buffer = Buffer.alloc(65536);
  const pause = new Int32Array(new SharedArrayBuffer(4));
  let deadline = performance.now() + STDIN_DEADLINE_MS;
  let waitMs = 1;
  for (;;) {
    let length;
    try {
      length = readSync(0, buffer, 0, buffer.length, null);
    } catch (error) {
      if (error?.code === "EOF") break;
      if (error?.code !== "EAGAIN" || performance.now() >= deadline) {
        throw error;
      }
      Atomics.wait(pause, 0, 0, waitMs);
      waitMs = Math.min(waitMs * 2, 10);
      continue;
    }
    if (length === 0) break;
    chunks.push(Buffer.from(buffer.subarray(0, length)));
    deadline = performance.now() + STDIN_DEADLINE_MS;
    waitMs = 1;
  }
  return Buffer.concat(chunks).toString("utf8");
}

function main() {
  let event;
  try {
    event = JSON.parse(readStdin());
  } catch {
    return 0;
  }
  const result = handle(event ?? {});
  if (result.message) process.stderr.write(`${result.message}\n`);
  return result.code;
}

function isEntryPoint() {
  try {
    return (
      import.meta.url === pathToFileURL(realpathSync(process.argv[1])).href
    );
  } catch {
    return false;
  }
}

if (isEntryPoint()) {
  process.exitCode = main();
}
