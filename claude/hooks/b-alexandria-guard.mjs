#!/usr/bin/env bun
// b-agentic Alexandria guard: a Claude Code PreToolUse hook for firecrawl_scrape. The tool is auto-allowed
// by name, but its `alexandria` argument runs the billed provider calls that the MCP policy keeps behind a
// prompt (alexandria_library_read, people_company_search, people_company_enrich), and permission rules
// cannot match an argument. This hook asks the user when that argument is present and is silent otherwise.
//
// Contract: stdin is the hook JSON; stdout carries a permissionDecision "ask" and exit is 0. The registered
// hook sets `onFailure: "block"`, so a crash or timeout blocks the call, and input it cannot parse, or cannot
// read before its deadline, asks. It reads only the tool name and whether the key exists, and prints a fixed
// reason, never the tool input, which can hold private queries.
import { readSync, realpathSync } from "node:fs";
import { pathToFileURL } from "node:url";

export const GUARDED_TOOL = "mcp__firecrawl__firecrawl_scrape";

const REASON =
  "firecrawl_scrape was called with an alexandria argument, which runs billed provider lookups (the same as alexandria_library_read, people_company_search and people_company_enrich). Approve it only if you want those lookups.";

export function needsAsk(event) {
  if (event === null || typeof event !== "object" || Array.isArray(event))
    return true;
  if (event.tool_name !== GUARDED_TOOL) return false;
  const input = event.tool_input;
  if (input === null || typeof input !== "object") return true;
  return Object.hasOwn(input, "alexandria") && input.alexandria != null;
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
    event = null;
  }
  if (!needsAsk(event)) return 0;
  process.stdout.write(
    `${JSON.stringify({
      hookSpecificOutput: {
        hookEventName: "PreToolUse",
        permissionDecision: "ask",
        permissionDecisionReason: REASON,
      },
    })}\n`,
  );
  return 0;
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
