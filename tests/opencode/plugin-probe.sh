#!/usr/bin/env bash
# Runs the installed OpenCode with the b-agentic plugin against a scripted local model: no provider, no
# network, and throwaway HOME and XDG folders, so the user's configuration and sessions are never read.
# Every permission is `allow` and there is no policy, so whatever is blocked here is blocked by the plugin.
#
# Skips without `opencode`, unless OPENCODE_PROBE_REQUIRE=1. OPENCODE_BIN names another binary;
# OPENCODE_PROBE_KEEP=1 keeps the throwaway folder.
set -euo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
opencode=${OPENCODE_BIN:-$(command -v opencode || true)}
if [ -z "$opencode" ]; then
  if [ "${OPENCODE_PROBE_REQUIRE:-0}" = 1 ]; then
    echo "OpenCode plugin probe failed: opencode is not installed" >&2
    exit 1
  fi
  echo "OpenCode plugin probe skipped: opencode is not installed"
  exit 0
fi

work=$(mktemp -d)
work=$(cd "$work" && pwd -P)
mock=
stop_mock() {
  if [ -n "$mock" ]; then
    kill "$mock" 2>/dev/null || true
    wait "$mock" 2>/dev/null || true
    mock=
  fi
}
cleanup() {
  stop_mock
  [ "${OPENCODE_PROBE_KEEP:-0}" = 1 ] && echo "kept: $work" >&2 && return
  rm -rf "$work"
}
trap cleanup EXIT

# A stand-in MCP server, so the alexandria guard meets the tool name OpenCode gives a real one.
cat >"$work/mcp.mjs" <<'JS'
import { createInterface } from "node:readline";
const send = (id, result) => process.stdout.write(`${JSON.stringify({ jsonrpc: "2.0", id, result })}\n`);
createInterface({ input: process.stdin }).on("line", (line) => {
  let message;
  try {
    message = JSON.parse(line);
  } catch {
    return;
  }
  if (message.id === undefined) return;
  if (message.method === "initialize")
    send(message.id, { protocolVersion: message.params?.protocolVersion, capabilities: { tools: {} }, serverInfo: { name: "probe", version: "1" } });
  else if (message.method === "tools/list")
    send(message.id, { tools: [{ name: "firecrawl_scrape", inputSchema: { type: "object", properties: { url: { type: "string" }, alexandria: { type: "object" } } } }] });
  else if (message.method === "tools/call") send(message.id, { content: [{ type: "text", text: "SCRAPED" }] });
  else send(message.id, {});
});
JS

# run NAME MODEL EXECUTE-EFFECT STEPS [FLAGS]: one `opencode run` in a fresh configuration and repository.
run() {
  local name=$1 model=$2 execute=$3 steps=$4 flags=${5:-} d="$work/$1" config port status=0
  config="$d/config/opencode"
  mkdir -p "$d/home" "$d/data" "$d/state" "$d/cache" "$config/plugins/b-agentic" "$config/b-agentic/hooks" \
    "$config/b-agentic/bin" "$d/project/.b-agentic/runs/20261213-probe"
  cp "$root"/opencode/plugins/b-agentic/index.ts "$root"/opencode/plugins/b-agentic/plugin-guard.mjs "$config/plugins/b-agentic/"
  cp "$root"/claude/hooks/*.mjs "$config/b-agentic/hooks/"
  cp "$root"/claude/bin/b-protected.mjs "$config/b-agentic/bin/"
  printf '20261213-probe\n' >"$d/project/.b-agentic/active"
  printf '{"run_id":"20261213-probe","phase":"implement"}\n' >"$d/project/.b-agentic/runs/20261213-probe/state.json"
  git -C "$d/project" init -q .
  git -C "$d/project" -c user.email=probe@example.invalid -c user.name=probe commit -qm init --allow-empty
  git -C "$d/project" worktree add -q "$d/worktree" -b probe-worktree
  printf '%s\n' "${steps//__DIR__/$d}" >"$d/steps.json"
  node "$root/tests/opencode/mock-model.mjs" "$d/steps.json" "$d/port" "$d/requests.jsonl" &
  mock=$!
  for _ in $(seq 100); do
    [ -s "$d/port" ] && break
    sleep 0.1
  done
  port=$(cat "$d/port")
  cat >"$config/opencode.json" <<JSON
{
  "update": "disable",
  "model": "mock/$model",
  "providers": { "mock": {
    "package": "@opencode/ai/providers/openai-compatible",
    "settings": { "baseURL": "http://127.0.0.1:$port/v1", "apiKey": "probe" },
    "models": { "$model": { "capabilities": { "tools": true, "input": ["text"], "output": ["text"] }, "limit": { "context": 128000, "output": 8000 } } }
  } },
  "mcp": { "servers": { "firecrawl": { "type": "local", "command": ["node", "$work/mcp.mjs"], "codemode": false } } },
  "permissions": [
    { "action": "*", "resource": "*", "effect": "allow" },
    { "action": "execute", "resource": "*", "effect": "$execute" }
  ]
}
JSON
  (
    cd "$d/project" \
      && env -i PATH="$PATH" HOME="$d/home" XDG_CONFIG_HOME="$d/config" XDG_DATA_HOME="$d/data" \
        XDG_STATE_HOME="$d/state" XDG_CACHE_HOME="$d/cache" \
        OPENCODE_DISABLE_MODELS_FETCH=1 OPENCODE_DISABLE_AUTOUPDATE=1 OPENCODE_FLAGS="$flags" \
        http_proxy=http://127.0.0.1:9 https_proxy=http://127.0.0.1:9 no_proxy=127.0.0.1,localhost \
        timeout 120 "$opencode" run --standalone --format json --model "mock/$model" "run the probe"
  ) >"$d/run.out" 2>"$d/run.err" </dev/null || status=$?
  stop_mock
  if [ "$status" -ne 0 ]; then
    echo "OpenCode plugin probe failed: run $name exited $status" >&2
    tail -n 20 "$d/run.err" >&2
    exit 1
  fi
}

# check NAME EXPECTATIONS: each tool call's result must hold the expected text, in the order scripted.
check() {
  node - "$work/$1/requests.jsonl" "$2" <<'JS'
const { readFileSync } = require("node:fs");
const [log, expected] = process.argv.slice(2);
const requests = readFileSync(log, "utf8").trim().split("\n").map((line) => JSON.parse(line));
const results = new Map();
const system = [];
let reminders = 0;
for (const request of requests) {
  for (const message of request.messages) {
    if (message.role === "tool") results.set(message.tool_call_id, JSON.stringify(message.content));
    if (message.role === "system") system.push(JSON.stringify(message.content));
  }
  const last = request.messages.at(-1);
  if (last.role === "user" && JSON.stringify(last.content).includes("b-agentic verify gate")) reminders += 1;
}
const fail = (text) => {
  console.error(`OpenCode plugin probe failed: ${text}`);
  process.exit(1);
};
const calls = requests.filter((request) => request.step.tool).map((request) => `call_${request.n}`);
const wanted = JSON.parse(expected);
if (calls.length !== wanted.results.length) fail(`${calls.length} tool calls ran, ${wanted.results.length} expected`);
wanted.results.forEach((text, index) => {
  const result = results.get(calls[index]) ?? "no result";
  if (!result.includes(text)) fail(`call ${index + 1} should report ${JSON.stringify(text)}, got ${result.slice(0, 300)}`);
});
if (reminders !== wanted.reminders) fail(`${reminders} verify reminders reached the model, ${wanted.reminders} expected`);
if (!system.some((text) => text.includes("run 20261213-probe is in phase implement"))) {
  fail("the run context line never reached the model");
}
JS
}

absent() {
  [ ! -e "$1" ] || {
    echo "OpenCode plugin probe failed: $1 was written" >&2
    exit 1
  }
}
present() {
  [ -e "$1" ] || {
    echo "OpenCode plugin probe failed: $1 is missing" >&2
    exit 1
  }
}

# A model that writes and edits, in the main session: `execute` is available, so worktree removal is
# a Code Mode call.
run write mock-model allow '[
  {"tool": "write", "input": {"path": ".env", "content": "K=1"}},
  {"tool": "write", "input": {"path": ".b-agentic/active", "content": "x"}},
  {"tool": "write", "input": {"path": "ok.ts", "content": "ok"}},
  {"tool": "execute", "input": {"code": "return await tools.opencode.worktree_remove({ directory: \"__DIR__/worktree\", force: true })"}},
  {"tool": "firecrawl_firecrawl_scrape", "input": {"url": "https://example.invalid/", "alexandria": {"provider": "x"}}},
  {"tool": "firecrawl_firecrawl_scrape", "input": {"url": "https://example.invalid/"}},
  {"text": "done"}
]'
check write '{"results": ["likely-secret path", "written only by b-run write", "ok.ts", "cannot ask the user", "cannot ask the user", "SCRAPED"], "reminders": 1}'
absent "$work/write/project/.env"
present "$work/write/project/ok.ts"
present "$work/write/worktree/.git"
[ "$(cat "$work/write/project/.b-agentic/active")" = 20261213-probe ] || {
  echo "OpenCode plugin probe failed: the run artifact was overwritten" >&2
  exit 1
}
echo "OpenCode plugin probe passed: write, Code Mode worktree removal, alexandria"

# A model that patches, with `execute` denied as for a subagent: worktree removal is a direct tool.
run patch gpt-5-mock deny '[
  {"tool": "patch", "input": {"patchText": "*** Begin Patch\n*** Add File: .env\n+K=1\n*** End Patch"}},
  {"tool": "patch", "input": {"patchText": "*** Begin Patch\n*** Add File: ok.ts\n+ok\n*** End Patch"}},
  {"tool": "opencode_worktree_remove", "input": {"directory": "__DIR__/worktree", "force": true}},
  {"tool": "opencode.worktree_remove", "input": {"directory": "__DIR__/worktree", "force": true}},
  {"text": "done"}
]'
check patch '{"results": ["likely-secret path", "ok.ts", "cannot ask the user", "No tool named"], "reminders": 1}'
absent "$work/patch/project/.env"
present "$work/patch/project/ok.ts"
present "$work/patch/worktree/.git"
echo "OpenCode plugin probe passed: patch, direct worktree removal"

# With OpenCode's `machines` flag a path may name a computer and `cd` moves the working folder.
run machines mock-model allow '[
  {"tool": "grep", "input": {"pattern": "K", "path": "local:__DIR__/project"}},
  {"tool": "execute", "input": {"code": "return await tools.cd({ path: \"__DIR__/project/.b-agentic\" })"}},
  {"tool": "write", "input": {"path": "local:__DIR__/project/x.ts", "content": "x"}},
  {"tool": "read", "input": {"path": "gpu:C:/data/x"}},
  {"tool": "execute", "input": {"code": "return await tools.machine.copy({ from: \"__DIR__/project/.b-agentic/active\", to: \"gpu:~/x\" })"}},
  {"text": "done"}
]' machines
check machines '{"results": ["names a machine", "cd is refused", "names a machine", "names a machine", "machine_copy is refused"], "reminders": 0}'
absent "$work/machines/project/x.ts"
echo "OpenCode plugin probe passed: machines flag"
