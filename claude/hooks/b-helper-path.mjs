#!/usr/bin/env bun
// b-agentic helper path: a Claude Code SessionStart hook (matcher
// `startup|resume|clear|compact`) that lets the session's Bash commands call
// b-run, b-state, and b-snapshot by name (ADR-045).
//
// Claude Code runs the contents of CLAUDE_ENV_FILE before each Bash command.
// This hook appends two fixed lines to it, each once per file, and writes
// nothing else. The first line puts the Claude Code helper folder first unless
// it already is, so sourcing it again changes nothing, and it wins over a
// same-named helper of another runtime inherited from the launching shell. An
// empty PATH gets no trailing colon, which would add the current folder. The
// second line makes zsh pass an unmatched glob through literally, as bash does:
// agents write bash-style commands such as --include=*.md, which zsh otherwise
// aborts. With another event or source, a missing or relative CLAUDE_ENV_FILE,
// malformed input, or any error it exits 0 without output, so it can never
// wedge a session.
//
// Contract: stdin is the hook JSON; stdout is empty; the exit code is always 0.
import { appendFileSync, readFileSync, readSync, realpathSync } from "node:fs";
import { isAbsolute } from "node:path";
import { pathToFileURL } from "node:url";

export const SOURCES = new Set(["startup", "resume", "clear", "compact"]);
const DIR = "$HOME/.claude/b-agentic/bin";
export const PATH_LINE = `case ":$PATH:" in ":${DIR}:"*) ;; *) export PATH="${DIR}\${PATH:+:$PATH}" ;; esac`;
export const ZSH_LINE =
  'if [ -n "${ZSH_VERSION:-}" ]; then setopt nonomatch; fi';

export function addEnvLines(file) {
  if (typeof file !== "string" || !isAbsolute(file)) return false;
  let text = "";
  try {
    text = readFileSync(file, "utf8");
  } catch (error) {
    if (error?.code !== "ENOENT") throw error;
  }
  const present = text.split("\n");
  const missing = [PATH_LINE, ZSH_LINE].filter(
    (line) => !present.includes(line),
  );
  if (missing.length === 0) return false;
  const lead = text === "" || text.endsWith("\n") ? "" : "\n";
  appendFileSync(file, `${lead}${missing.join("\n")}\n`);
  return true;
}

function main() {
  try {
    const event = JSON.parse(readStdin());
    if (event?.hook_event_name === "SessionStart" && SOURCES.has(event?.source))
      addEnvLines(process.env.CLAUDE_ENV_FILE);
  } catch {
    // Fail open: without the lines a helper call says `command not found`.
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
