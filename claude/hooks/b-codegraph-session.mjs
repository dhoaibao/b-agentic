#!/usr/bin/env bun
// b-agentic CodeGraph session launcher: a Claude Code SessionStart hook
// (matcher `startup|resume|clear|compact`) and shared Pi launcher that starts a
// detached background worker that runs `codegraph sync -q` inside a Git
// worktree with a proven local index; the worker skips everything else.
//
// Silent and fail-open: it prints nothing, closes all child stdio streams,
// never waits for the worker, and exits 0 on any missing tool, unsupported
// event, malformed input, or error.
import { spawn } from "node:child_process";
import {
  accessSync,
  constants,
  readSync,
  realpathSync,
  statSync,
} from "node:fs";
import { delimiter, isAbsolute, join } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";

export const SOURCES = new Set(["startup", "resume", "clear", "compact"]);
const DEFAULT_WORKER = fileURLToPath(
  new URL("../bin/b_codegraph_worker.py", import.meta.url),
);

function sanitizePath(rawPath) {
  if (typeof rawPath !== "string" || rawPath === "") return "";
  const dirs = [];
  for (const dir of rawPath.split(delimiter)) {
    if (
      dir !== "" &&
      !dir.includes("\0") &&
      isAbsolute(dir) &&
      !dirs.includes(dir)
    ) {
      dirs.push(dir);
    }
  }
  return dirs.join(delimiter);
}

function isExecutableFile(path) {
  if (typeof path !== "string" || path === "" || path.includes("\0")) {
    return false;
  }
  if (!isAbsolute(path)) return false;
  try {
    if (!statSync(path).isFile()) return false;
    accessSync(path, constants.X_OK);
    return true;
  } catch {
    return false;
  }
}

function resolveExecutable(name, cleanPath) {
  if (!cleanPath) return null;
  for (const dir of cleanPath.split(delimiter)) {
    const candidate = join(dir, name);
    if (isExecutableFile(candidate)) return candidate;
  }
  return null;
}

export function scheduleCodegraph(
  cwd,
  { workerPath = DEFAULT_WORKER, env = process.env, spawnFn = spawn } = {},
) {
  try {
    if (
      typeof cwd !== "string" ||
      cwd === "" ||
      cwd.includes("\0") ||
      !isAbsolute(cwd)
    ) {
      return false;
    }
    if (
      typeof workerPath !== "string" ||
      workerPath === "" ||
      workerPath.includes("\0") ||
      !isAbsolute(workerPath) ||
      !statSync(workerPath).isFile()
    ) {
      return false;
    }
    const cleanPath = sanitizePath(env?.PATH);
    const pythonBin = resolveExecutable("python3", cleanPath);
    if (!pythonBin) return false;
    const child = spawnFn(pythonBin, ["-I", "-B", workerPath, cwd], {
      detached: true,
      stdio: "ignore",
      env: { ...env, PATH: cleanPath },
    });
    child?.on?.("error", () => {});
    child?.unref?.();
    return true;
  } catch {
    return false;
  }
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
    ) {
      return 0;
    }
    scheduleCodegraph(event?.cwd);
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
