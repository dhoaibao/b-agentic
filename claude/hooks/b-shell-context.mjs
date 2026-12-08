#!/usr/bin/env bun
// b-agentic shell context: a Claude Code SessionStart hook (matcher
// `startup|resume|clear|compact`) that tells the model which shell the Bash
// tool runs, even when there is no active b-flow run.
//
// Resolution follows Claude Code's documented Bash tool precedence: valid
// Bash/Zsh CLAUDE_CODE_SHELL, then valid Bash/Zsh SHELL, then zsh before bash
// on PATH and standard install locations. Candidates are checked as executable
// files without running them, and unsafe or oversized strings are ignored. With another event or source, malformed input,
// input it cannot read before its deadline, no usable shell, or any error it
// prints nothing and exits 0, so it can never wedge a session.
//
// Known limit: Claude Code drops SessionStart context intermittently for
// `startup` and `fork` sources (anthropics/claude-code#10373, #93458), so this
// advisory is best effort.
//
// Contract: stdin is the hook JSON; stdout is the JSON
// `{"hookSpecificOutput":{"hookEventName":"SessionStart","additionalContext":"..."}}`
// when a shell is found, and the exit code is always 0.
import {
  accessSync,
  constants,
  readSync,
  realpathSync,
  statSync,
} from "node:fs";
import { basename, delimiter, isAbsolute, join } from "node:path";
import { pathToFileURL } from "node:url";

export const SOURCES = new Set(["startup", "resume", "clear", "compact"]);
const MAX_DISPLAY = 256;
const SUPPORTED_SHELLS = new Set(["bash", "zsh"]);
export const STANDARD_DIRS = [
  "/bin",
  "/usr/bin",
  "/usr/local/bin",
  "/opt/homebrew/bin",
];

export function isSafeDisplay(value) {
  if (
    typeof value !== "string" ||
    value.length === 0 ||
    value.length > MAX_DISPLAY
  ) {
    return false;
  }
  for (let i = 0; i < value.length; i += 1) {
    const code = value.charCodeAt(i);
    if (
      code <= 0x1f ||
      (code >= 0x7f && code <= 0x9f) ||
      code === 0x2028 ||
      code === 0x2029
    ) {
      return false;
    }
  }
  return true;
}

function isExecutableFile(path) {
  if (!isSafeDisplay(path) || !isAbsolute(path)) return false;
  try {
    if (!statSync(path).isFile()) return false;
    accessSync(path, constants.X_OK);
    return true;
  } catch {
    return false;
  }
}

function searchDirs(pathEnv, standardDirs) {
  const dirs = [];
  if (typeof pathEnv === "string" && pathEnv !== "") {
    for (const dir of pathEnv.split(delimiter)) {
      if (isAbsolute(dir) && isSafeDisplay(dir) && !dirs.includes(dir)) {
        dirs.push(dir);
      }
    }
  }
  for (const dir of standardDirs) {
    if (isAbsolute(dir) && isSafeDisplay(dir) && !dirs.includes(dir)) {
      dirs.push(dir);
    }
  }
  return dirs;
}

function resolveCandidate(raw, pathEnv, standardDirs) {
  if (!isSafeDisplay(raw)) return null;
  if (!SUPPORTED_SHELLS.has(basename(raw))) return null;
  if (raw.includes("/") || raw.includes("\\")) {
    return isExecutableFile(raw) ? raw : null;
  }
  for (const dir of searchDirs(pathEnv, standardDirs)) {
    const full = join(dir, raw);
    if (isExecutableFile(full)) return full;
  }
  return null;
}

export function resolveShell(env = process.env, standardDirs = STANDARD_DIRS) {
  const pathEnv = env?.PATH;
  return (
    resolveCandidate(env?.CLAUDE_CODE_SHELL, pathEnv, standardDirs) ??
    resolveCandidate(env?.SHELL, pathEnv, standardDirs) ??
    resolveCandidate("zsh", pathEnv, standardDirs) ??
    resolveCandidate("bash", pathEnv, standardDirs)
  );
}

export function buildContext(shell) {
  if (!isSafeDisplay(shell)) return "";
  return `b-agentic shell context: Claude Code Bash tool shell: ${shell}.`;
}

function main() {
  let event;
  try {
    event = JSON.parse(readStdin());
  } catch {
    return 0;
  }
  try {
    if (
      event?.hook_event_name !== "SessionStart" ||
      !SOURCES.has(event?.source)
    )
      return 0;
    const context = buildContext(resolveShell(process.env));
    if (context === "") return 0;
    process.stdout.write(
      `${JSON.stringify({
        hookSpecificOutput: {
          hookEventName: "SessionStart",
          additionalContext: context,
        },
      })}\n`,
    );
  } catch {
    // Fail open: a broken hook must never block startup or compaction.
  }
  return 0;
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

function isEntryPoint() {
  try {
    return (
      import.meta.url === pathToFileURL(realpathSync(process.argv[1])).href
    );
  } catch {
    return false;
  }
}

if (isEntryPoint()) process.exitCode = main();
