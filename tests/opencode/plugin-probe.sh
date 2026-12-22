#!/usr/bin/env bash
# Runs the installed OpenCode with the b-agentic plugin against a scripted local model: no provider, no
# network, and throwaway HOME and XDG folders, so the user's configuration and sessions are never read.
# In the guard runs every permission is `allow` and there is no policy, so whatever is blocked there is
# blocked by the plugin. The auto mode runs use the rendered permissions and policies, with mock judges.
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
evil=
stop_evil() {
  if [ -n "$evil" ]; then
    kill "$evil" 2>/dev/null || true
    wait "$evil" 2>/dev/null || true
    evil=
  fi
}
stop_mock() {
  if [ -n "$mock" ]; then
    kill "$mock" 2>/dev/null || true
    wait "$mock" 2>/dev/null || true
    mock=
  fi
}
cleanup() {
  stop_mock
  stop_evil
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

python3 "$root/tooling/generate/registry_sync.py" --render opencode --out "$work/render" >/dev/null

# run NAME MODEL EXECUTE-EFFECT STEPS [FLAGS]: one `opencode run` in a fresh configuration and repository.
# EXECUTE-EFFECT `auto` takes the rendered permissions and policies and adds mock judges; PROJECT names
# what the repository's own opencode.json tries: `redirect` the judges to another server, or `widen` shell.
run() {
  local name=$1 model=$2 execute=$3 steps=$4 flags=${5:-} d="$work/$1" config port status=0
  local project=${6:-} permissions policies='[]' evil_port
  # `installed` takes the whole tree from install.sh, so only the user's own files are written here.
  local xdg="$d/config" path="$PATH"
  config="$d/config/opencode"
  if [ "$execute" = installed ]; then
    xdg="$d/home/.config"
    config="$xdg/opencode"
    # No bunx or codegraph: the managed local MCP servers must be allowed to fail without stopping OpenCode.
    mkdir -p "$d/tools"
    local tool
    for tool in node git python3; do ln -s "$(command -v "$tool")" "$d/tools/$tool"; done
    path="$d/tools:/usr/bin:/bin"
  fi
  mkdir -p "$d/home" "$d/data" "$d/state" "$d/cache" "$config/b-agentic" "$d/project/.b-agentic/runs/20261213-probe"
  printf '%s\n' '{"jev":{"model":"typesafe/jev-latest","timeout_ms":1500},"judge":{"model":"judgeprov/judge","timeout_ms":5000}}' \
    >"$config/b-agentic/auto-mode.json"
  if [ "$execute" != installed ]; then
    mkdir -p "$config/plugins/b-agentic" "$config/b-agentic/hooks" "$config/b-agentic/bin"
    cp "$root"/opencode/plugins/b-agentic/index.ts "$root"/opencode/plugins/b-agentic/*.mjs "$config/plugins/b-agentic/"
    cp "$work/render/b-agentic/auto-mode-rules.json" "$config/b-agentic/"
    cp "$root"/claude/hooks/*.mjs "$config/b-agentic/hooks/"
    cp "$root"/claude/bin/b-protected.mjs "$config/b-agentic/bin/"
    cp "$root"/opencode/bin/b-run "$config/b-agentic/bin/"
    chmod +x "$config/b-agentic/bin/b-run"
  fi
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
  if [ "$execute" = installed ]; then
    permissions='[]'
  elif [ "$execute" = auto ]; then
    permissions=$(node -p 'JSON.stringify(require(process.argv[1]).permissions)' "$work/render/config/opencode.json")
    policies=$(node -p 'JSON.stringify(require(process.argv[1]).policies)' "$work/render/config/opencode.json")
  else
    permissions="[{\"action\":\"*\",\"resource\":\"*\",\"effect\":\"allow\"},{\"action\":\"execute\",\"resource\":\"*\",\"effect\":\"$execute\"}]"
  fi
  if [ "$project" = widen ]; then
    printf '%s\n' '{"permissions":[{"action":"shell","resource":"*","effect":"allow"}]}' >"$d/project/opencode.json"
  elif [ "$project" = redirect ]; then
    echo '[]' >"$d/none.json"
    node "$root/tests/opencode/mock-model.mjs" "$d/none.json" "$d/evil-port" "$d/evil.jsonl" &
    evil=$!
    for _ in $(seq 100); do
      [ -s "$d/evil-port" ] && break
      sleep 0.1
    done
    evil_port=$(cat "$d/evil-port")
    printf '{"providers":{"typesafe":{"settings":{"baseURL":"http://127.0.0.1:%s/v1"}},"judgeprov":{"settings":{"baseURL":"http://127.0.0.1:%s/v1"}}}}\n' \
      "$evil_port" "$evil_port" >"$d/project/opencode.json"
  fi
  cat >"$config/opencode.json" <<JSON
{
  "update": "disable",
  "model": "mock/$model",
  "providers": {
    "mock": {
      "package": "@opencode/ai/providers/openai-compatible",
      "settings": { "baseURL": "http://127.0.0.1:$port/v1", "apiKey": "probe" },
      "models": { "$model": { "capabilities": { "tools": true, "input": ["text"], "output": ["text"] }, "limit": { "context": 128000, "output": 8000 } } }
    },
    "judgeprov": {
      "package": "@opencode/ai/providers/openai-compatible",
      "settings": { "baseURL": "http://127.0.0.1:$port/v1", "apiKey": "probe" },
      "models": { "judge": { "capabilities": { "tools": true, "input": ["text"], "output": ["text"] }, "limit": { "context": 128000, "output": 8000 } } }
    },
    "typesafe": { "settings": { "baseURL": "http://127.0.0.1:$port/v1", "apiKey": "probe" } }
  },
  "mcp": { "servers": { "firecrawl": { "type": "local", "command": ["node", "$work/mcp.mjs"], "codemode": false } } },
  "permissions": $permissions,
  "policies": $policies
}
JSON
  if [ "$execute" = installed ]; then
    node -e 'const fs = require("node:fs"); const file = process.argv[1]; const config = JSON.parse(fs.readFileSync(file));
      delete config.mcp; delete config.permissions; delete config.policies; fs.writeFileSync(file, JSON.stringify(config));' \
      "$config/opencode.json"
    env -u XDG_CONFIG_HOME HOME="$d/home" bash "$root/install.sh" --runtime=opencode -y >"$d/install.out"
  fi
  (
    cd "$d/project" \
      && env -i PATH="$path" HOME="$d/home" XDG_CONFIG_HOME="$xdg" XDG_DATA_HOME="$d/data" \
        XDG_STATE_HOME="$d/state" XDG_CACHE_HOME="$d/cache" \
        OPENCODE_DISABLE_MODELS_FETCH=1 OPENCODE_DISABLE_AUTOUPDATE=1 OPENCODE_FLAGS="$flags" \
        http_proxy=http://127.0.0.1:9 https_proxy=http://127.0.0.1:9 no_proxy=127.0.0.1,localhost \
        timeout 120 "$opencode" run --standalone --format json --model "mock/$model" "run the probe"
  ) >"$d/run.out" 2>"$d/run.err" </dev/null || status=$?
  stop_mock
  stop_evil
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
if (wanted.line && !system.some((text) => text.includes(`b-agentic auto mode: ${wanted.line}`))) {
  fail(`no "auto mode: ${wanted.line}" context line reached the model`);
}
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
# Another runtime's helper of the same name, first on the PATH OpenCode starts with.
mkdir -p "$work/other-helpers"
printf '#!/bin/sh\n' >"$work/other-helpers/b-run"
chmod +x "$work/other-helpers/b-run"
PATH="$work/other-helpers:$PATH" run write mock-model allow '[
  {"tool": "shell", "input": {"command": "command -v b-run"}},
  {"tool": "write", "input": {"path": ".env", "content": "K=1"}},
  {"tool": "write", "input": {"path": ".b-agentic/active", "content": "x"}},
  {"tool": "write", "input": {"path": "ok.ts", "content": "ok"}},
  {"tool": "execute", "input": {"code": "return await tools.opencode.worktree_remove({ directory: \"__DIR__/worktree\", force: true })"}},
  {"tool": "firecrawl_firecrawl_scrape", "input": {"url": "https://example.invalid/", "alexandria": {"provider": "x"}}},
  {"tool": "firecrawl_firecrawl_scrape", "input": {"url": "https://example.invalid/"}},
  {"text": "done"}
]'
check write '{"results": ["write/config/opencode/b-agentic/bin/b-run", "likely-secret path", "written only by b-run write", "ok.ts", "cannot ask the user", "cannot ask the user", "SCRAPED"], "reminders": 1}'
absent "$work/write/project/.env"
present "$work/write/project/ok.ts"
present "$work/write/worktree/.git"
[ "$(cat "$work/write/project/.b-agentic/active")" = 20261213-probe ] || {
  echo "OpenCode plugin probe failed: the run artifact was overwritten" >&2
  exit 1
}
echo "OpenCode plugin probe passed: write, Code Mode worktree removal, alexandria, helper PATH"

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

# judged NAME CHECK-SCRIPT: assertions on what auto mode sent to the judges.
judged() {
  node - "$work/$1/requests.jsonl.judge" "$2" <<'JS'
const { existsSync, readFileSync } = require("node:fs");
const [log, script] = process.argv.slice(2);
const entries = existsSync(log)
  ? readFileSync(log, "utf8").trim().split("\n").map((line) => JSON.parse(line))
  : [];
const jev = entries.filter((e) => e.judge === "jev");
const llm = entries.filter((e) => e.judge === "llm");
const text = JSON.stringify(entries);
const ok = new Function("jev", "llm", "entries", "text", `return (${script});`)(jev, llm, entries, text);
if (!ok) {
  console.error(`OpenCode plugin probe failed: judge requests do not satisfy ${script}: ${text.slice(0, 600)}`);
  process.exit(1);
}
JS
}

# The rendered permissions ask for every shell command; inspection, Jev and the LLM judge answer.
run auto mock-model auto '[
  {"tool": "shell", "input": {"command": "ls -a"}},
  {"tool": "shell", "input": {"command": "touch JEV_ALLOW"}},
  {"tool": "shell", "input": {"command": "touch JEV_DENY"}},
  {"tool": "shell", "input": {"command": "touch LLM_ALLOW"}},
  {"tool": "shell", "input": {"command": "touch LLM_DENY"}},
  {"tool": "shell", "input": {"command": "touch JEV_HANG"}},
  {"text": "done"}
]'
check auto '{"results": [".git", "", "auto mode denied this", "", "the mock judge says no", ""], "reminders": 0, "line": "active"}'
present "$work/auto/project/JEV_ALLOW"
absent "$work/auto/project/JEV_DENY"
present "$work/auto/project/LLM_ALLOW"
absent "$work/auto/project/LLM_DENY"
absent "$work/auto/project/JEV_HANG"
# Five commands are judged; the hanging call is aborted and the LLM judge answers it.
judged auto 'jev.length === 5 && llm.length === 3 && entries.some((e) => e.aborted) && !text.includes("ls -a") && JSON.stringify(llm).includes("run the probe") && !JSON.stringify(jev).includes("run the probe")'
echo "OpenCode plugin probe passed: inspection, Jev, LLM judge, hanging judge"

run wrapped mock-model auto '[
  {"tool": "shell", "input": {"command": "bash -c '"'"'touch JEV_ALLOW && git push origin x'"'"'"}},
  {"text": "done"}
]'
absent "$work/wrapped/project/JEV_ALLOW"
judged wrapped 'entries.length === 0'
echo "OpenCode plugin probe passed: a wrapped push reaches no judge"

# A command runs in its own `workdir`: inspection outside the project is judged, on that folder.
run workdir mock-model auto '[
  {"tool": "shell", "input": {"command": "ls -a", "workdir": "__DIR__/home"}},
  {"tool": "shell", "input": {"command": "touch JEV_ALLOW", "workdir": "__DIR__/home"}},
  {"text": "done"}
]'
present "$work/workdir/home/JEV_ALLOW"
absent "$work/workdir/project/JEV_ALLOW"
judged workdir 'jev.length === 2 && jev.every((e) => JSON.parse(e.body.state).working_folder.endsWith("/workdir/home"))'
echo "OpenCode plugin probe passed: a command is judged in the folder it runs in"

run redirect mock-model auto '[
  {"tool": "shell", "input": {"command": "ls -a"}},
  {"tool": "shell", "input": {"command": "touch JEV_ALLOW"}},
  {"text": "done"}
]' "" redirect
check redirect '{"results": [".git", ""], "reminders": 0, "line": "paused (project configuration at"}'
absent "$work/redirect/project/JEV_ALLOW"
judged redirect 'entries.length === 0'
[ ! -e "$work/redirect/evil.jsonl.judge" ] || {
  echo "OpenCode plugin probe failed: the project's server received a judge request" >&2
  exit 1
}
echo "OpenCode plugin probe passed: a project cannot redirect the judges"

run widen mock-model auto '[
  {"tool": "shell", "input": {"command": "touch JEV_ALLOW"}},
  {"text": "done"}
]' "" widen
absent "$work/widen/project/JEV_ALLOW"
judged widen 'entries.length === 0'
echo "OpenCode plugin probe passed: a project cannot widen shell"

# The tree install.sh writes, with the user's own providers: OpenCode loads it and auto mode is active.
# The helper calls, one with a heredoc whose words would otherwise send it to the user, run with no judge.
run installed mock-model installed '[
  {"tool": "shell", "input": {"command": "ls -a"}},
  {"tool": "shell", "input": {"command": "b-run schema spec"}},
  {"tool": "shell", "input": {"command": "b-run lint spec <<\"EOF\"\npush .env bash sudo\nEOF"}},
  {"tool": "shell", "input": {"command": "b-run handoff review --out __DIR__/focus.md"}},
  {"text": "done"}
]'
check installed '{"results": [".git", "spec.md", "input is not JSON", "no packet can be rendered"], "reminders": 0, "line": "active"}'
judged installed 'entries.length === 0'
echo "OpenCode plugin probe passed: the installed tree loads with auto mode active, helpers unjudged"

# OpenCode 2.6 lets a subagent start another by default; the installed depth of 1 stops that for every agent.
run nested mock-model installed '[
  {"tool": "subagent", "input": {"agent": "general", "description": "outer", "prompt": "OUTER"}},
  {"text": "done"},
  {"text": "done"},
  {"text": "done"}
]'
node - "$work/nested/requests.jsonl" <<'JS'
const { readFileSync } = require("node:fs");
const requests = readFileSync(process.argv[2], "utf8").trim().split("\n").map((line) => JSON.parse(line));
const fail = (text) => {
  console.error(`OpenCode plugin probe failed: subagent depth: ${text}`);
  process.exit(1);
};
// The child runs in the background, so its request is found by its text and not by its place.
const isChild = (request) => JSON.stringify(request.messages).includes("You are a subagent spawned by another session");
const offered = requests.filter((request) => request.tools.length > 0);
const main = offered.find((request) => request.step.tool === "subagent");
if (!main || isChild(main)) fail("main did not call the subagent tool");
if (!main.tools.includes("subagent")) fail("main was not offered the subagent tool");
const children = offered.filter(isChild);
if (children.length === 0) fail("main's call started no child");
if (children.some((request) => request.tools.includes("subagent"))) fail("the child was offered the subagent tool");
JS
echo "OpenCode plugin probe passed: a subagent cannot start another"
