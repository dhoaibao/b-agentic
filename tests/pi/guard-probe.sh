#!/usr/bin/env bash
# Exercise pi/extensions/b-agentic in real Pi with a scripted local model. Needs the Pi CLI,
# node, and jq: no credentials or network. Everything runs under a temporary HOME and agent
# directory, so no real ~/.pi or ~/.claude is read or written.
#
# Without `pi` the probe prints a skip line and exits 0; PI_PROBE_REQUIRE=1 turns every skip
# (including the b-subagent child case below) into a failure. That case also needs the permission
# system: point PI_PROBE_NPM_DIR at a directory that holds `node_modules` with
# @gotgenes/pi-permission-system (an agent directory's `npm` folder works).
set -euo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
fail() {
  echo "pi guard probe failed: $*" >&2
  exit 1
}
skip() {
  if [ "${PI_PROBE_REQUIRE:-}" = 1 ]; then fail "skipped but required: $*"; fi
  echo "pi guard probe skipped: $*"
}

if ! command -v pi >/dev/null 2>&1; then
  skip "pi is not installed"
  exit 0
fi

work=$(mktemp -d)
trap 'chmod -R u+rwX "$work" 2>/dev/null; rm -rf "$work"' EXIT
mkdir -p "$work/cwd" "$work/h"
# The agent folder is laid out by the installer itself, so the probe runs against the installed extension and hooks
# folder. Pi installs the packages in settings.json at startup and starts the MCP servers in mcp.json, so both
# are removed to keep the probe offline; the specialist-child case writes its own settings below.
env -u PI_CODING_AGENT_DIR HOME="$work/h" python3 "$root/tooling/install/pi_install.py" -y >"$work/install.log" 2>&1 || {
  cat "$work/install.log" >&2
  fail "the Pi installer failed"
}
home="$work/h/.pi/agent"
rm -f "$home/mcp.json"
jq 'del(.packages)' "$home/settings.json" >"$work/settings.json" && mv "$work/settings.json" "$home/settings.json"
printf 'SECRET=1\n' >"$work/cwd/.env"
printf 'EXAMPLE=1\n' >"$work/cwd/.env.example"
printf 'hello\n' >"$work/cwd/notes.txt"
mkdir -p "$work/cwd/.b-agentic/runs/x"
printf 'spec\n' >"$work/cwd/.b-agentic/runs/x/spec.md"
export HOME="$work/h" PI_CODING_AGENT_DIR="$home" PI_OFFLINE=1 PI_SKIP_VERSION_CHECK=1 PI_TELEMETRY=0
unset B_AGENTIC_GATE_MODE B_AGENTIC_HELPER_DIR

# run_pi NAME STEPS PROMPT [DIR]: one scripted Pi run; events go to $work/NAME.jsonl, model calls to NAME.log.
# stdin comes from /dev/null: `pi -p` waits for EOF on an open non-terminal stdin.
run_pi() {
  local name=$1 steps=$2 prompt=$3 dir=${4:-$work/cwd}
  # Pi occasionally exits or stalls at startup on a cold cache; one retry keeps the probe from flaking.
  for _ in 1 2; do
    : >"$work/$name.log"
    if (cd "$dir" && PI_PROBE_STEPS="$steps" PI_PROBE_LOG="$work/$name.log" timeout 60 pi \
      -e "$root/tests/pi/stub-provider.ts" --model probe/probe-1 --tools "*" --mode json --no-session "$prompt" \
      >"$work/$name.jsonl" 2>"$work/$name.err" </dev/null); then
      return 0
    fi
  done
  fail "$name: pi exited non-zero twice: $(head -c 400 "$work/$name.err")"
}
# result NAME TOOL N FIELD: field of the Nth (0-based) tool result for TOOL.
result() {
  jq -rs --arg t "$2" --argjson n "$3" "[.[] | select(.type == \"tool_execution_end\" and .toolName == \$t)][\$n] | $4" "$work/$1.jsonl"
}
calls() { jq -s 'map(select(.type == "model_call")) | length' "$work/$1.log"; }

# --- secret paths --------------------------------------------------------------
run_pi secret '[{"name":"read","arguments":{"path":".env"}},{"name":"read","arguments":{"path":".env.example"}},"text"]' go
[ "$(result secret read 0 .isError)" = true ] || fail "read .env must be an error result"
result secret read 0 '.result.content[0].text' | grep -Fq 'likely-secret path' || fail "read .env gave no guard reason"
[ "$(result secret read 1 .isError)" = false ] || fail "read .env.example must be allowed"
result secret read 1 '.result.content[0].text' | grep -Fq 'EXAMPLE=1' || fail ".env.example was not read"
echo "pi guard probe passed: secret paths"

# --- run artifacts -------------------------------------------------------------
run_pi agentic '[{"name":"write","arguments":{"path":".b-agentic/runs/x/spec.md","content":"x"}},{"name":"read","arguments":{"path":".b-agentic/runs/x/spec.md"}},"text"]' go
[ "$(result agentic write 0 .isError)" = true ] || fail "write under .b-agentic must be refused"
result agentic write 0 '.result.content[0].text' | grep -Fq 'b-run write' || fail "the .b-agentic refusal must name b-run write"
[ "$(result agentic read 0 .isError)" = false ] || fail "read under .b-agentic must be allowed"
[ "$(cat "$work/cwd/.b-agentic/runs/x/spec.md")" = spec ] || fail "the refused write changed the spec"
echo "pi guard probe passed: .b-agentic"

# --- spellings Pi normalizes, symlinks, and directory searches ----------------------
ln -s .env "$work/cwd/notes-link"
printf 'TOKEN=1 needle\n' >"$work/cwd/.env.local"
ln -s .env "$work/cwd/it’s.txt"
printf 'needle in code\n' >"$work/cwd/code.txt"
run_pi spelled '[{"name":"write","arguments":{"path":"@.b-agentic/runs/x/spec.md","content":"x"}},{"name":"read","arguments":{"path":"@.env"}},{"name":"read","arguments":{"path":"notes-link"}},{"name":"read","arguments":{"path":"it'"'"'s.txt"}},{"name":"grep","arguments":{"pattern":"needle","path":"."}},{"name":"grep","arguments":{"pattern":"needle","path":".","glob":"code.txt"}},"text"]' go
[ "$(result spelled write 0 .isError)" = true ] || fail "write through an @ prefix under .b-agentic must be refused"
[ "$(cat "$work/cwd/.b-agentic/runs/x/spec.md")" = spec ] || fail "the @-prefixed write changed the spec"
[ "$(result spelled read 0 .isError)" = true ] || fail "read @.env must be refused"
[ "$(result spelled read 1 .isError)" = true ] || fail "read through a symlink to .env must be refused"
result spelled read 1 '.result.content[0].text' | grep -Fq 'likely-secret path' || fail "the symlink refusal gave no guard reason"
[ "$(result spelled read 2 .isError)" = true ] || fail "read of a spelling whose fallback is a link to .env must be refused"
result spelled read 2 '.result.content[0].text' | grep -Fq 'likely-secret path' || fail "the fallback-spelling refusal gave no guard reason"
[ "$(result spelled grep 0 .isError)" = true ] || fail "a directory grep over an unignored likely-secret file must be refused"
result spelled grep 0 '.result.content[0].text' | grep -Fq '.env.local' || fail "the grep refusal did not name the file"
! result spelled grep 0 '.result.content | map(.text) | join("\n")' | grep -Fq 'TOKEN=1' || fail "the refused grep still returned secret content"
[ "$(result spelled grep 1 .isError)" = false ] || fail "a grep narrowed by a glob must run"
grep_text=$(result spelled grep 1 '.result.content | map(.text) | join("\n")')
grep -Fq 'code.txt' <<<"$grep_text" || fail "the narrowed grep lost the ordinary match: $grep_text"
! grep -Fq 'TOKEN' <<<"$grep_text" || fail "the narrowed grep returned secret content: $grep_text"
echo "pi guard probe passed: normalized paths and grep"

# Pi collapses `..` before the OS follows links, and a write through a dangling link creates its target.
mkdir -p "$work/cwd/deep/sub"
ln -s deep/sub "$work/cwd/d"
ln -s .env "$work/cwd/envlink"
ln -s .b-agentic/runs/x/created.md "$work/cwd/dangling"
printf 'needle TOKEN=2\n' >"$work/cwd/w-1- n.env"
printf 'needle TOKEN=3\n' >"$work/cwd/$(printf 'foo.env.\nbar')"
ln -s toruns/../created.md "$work/cwd/nested"
ln -s .b-agentic/runs "$work/cwd/toruns"
run_pi aliases '[{"name":"read","arguments":{"path":"d/../envlink"}},{"name":"write","arguments":{"path":"dangling","content":"x"}},{"name":"write","arguments":{"path":"nested","content":"x"}},{"name":"grep","arguments":{"pattern":"needle","path":"."}},"text"]' go
[ "$(result aliases read 0 .isError)" = true ] || fail "read through d/../envlink must be refused"
[ "$(result aliases write 0 .isError)" = true ] || fail "write through a dangling link into .b-agentic must be refused"
[ ! -e "$work/cwd/.b-agentic/runs/x/created.md" ] || fail "the dangling-link write created a run artifact"
[ "$(result aliases write 1 .isError)" = true ] || fail "write through a link whose target holds .. into .b-agentic must be refused"
[ ! -e "$work/cwd/.b-agentic/created.md" ] || fail "the nested-link write created a file under .b-agentic"
alias_grep=$(result aliases grep 0 '.result.content | map(.text) | join("\n")')
[ "$(result aliases grep 0 .isError)" = true ] || fail "grep over files whose names hold a delimiter or a newline must be refused: $alias_grep"
! grep -Fq 'TOKEN=2' <<<"$alias_grep" || fail "grep leaked a file whose name holds the row delimiter: $alias_grep"
! grep -Fq 'TOKEN=3' <<<"$alias_grep" || fail "grep leaked a file whose name holds a newline: $alias_grep"
echo "pi guard probe passed: aliases"

# --- verify reminder -----------------------------------------------------------
run_pi gate-edit '[{"name":"write","arguments":{"path":"src.ts","content":"export {};\n"}},"text","text"]' go
[ "$(calls gate-edit)" = 3 ] || fail "an edit with no check must buy exactly one extra turn (calls=$(calls gate-edit))"
grep -Fq 'verify gate' "$work/gate-edit.log" || fail "the reminder text never reached the model"
run_pi gate-check '[{"name":"write","arguments":{"path":"src2.ts","content":"export {};\n"}},{"name":"bash","arguments":{"command":"npm test"}},"text"]' go
[ "$(calls gate-check)" = 3 ] || fail "edit then check must settle without a reminder (calls=$(calls gate-check))"
! grep -Fq 'verify gate' "$work/gate-check.log" || fail "a checked edit must not draw a reminder"
run_pi gate-prose '[{"name":"write","arguments":{"path":"notes2.md","content":"n\n"}},"text"]' go
[ "$(calls gate-prose)" = 2 ] || fail "a prose edit must not draw a reminder (calls=$(calls gate-prose))"
B_AGENTIC_GATE_MODE=off run_pi gate-off '[{"name":"write","arguments":{"path":"src3.ts","content":"export {};\n"}},"text"]' go
[ "$(calls gate-off)" = 2 ] || fail "gate mode off must not draw a reminder (calls=$(calls gate-off))"
echo "pi guard probe passed: verify gate"

# --- run context at startup ----------------------------------------------------
mkdir -p "$work/ctx/.b-agentic/runs/20261113-demo"
printf '20261113-demo\n' >"$work/ctx/.b-agentic/active"
printf '{"run_id":"20261113-demo","phase":"implement"}' >"$work/ctx/.b-agentic/runs/20261113-demo/state.json"
run_pi context '["text"]' go "$work/ctx"
grep -Fq 'b-agentic run context: run 20261113-demo is in phase implement' "$work/context.log" || fail "the run context never reached the model"
run_pi no-context '["text"]' go
! grep -Fq 'b-agentic run context' "$work/no-context.log" || fail "a project without a run must get no run context"
echo "pi guard probe passed: startup context"

# --- shell context at startup, settings shellPath, and post-compaction ----------
SHELL=/bin/zsh run_pi shell-startup '["text"]' go
[ "$(calls shell-startup)" = 1 ] || fail "shell advisory must not start an extra turn (calls=$(calls shell-startup))"
grep -Fq 'b-agentic shell context: Pi Bash tool shell: ' "$work/shell-startup.log" || fail "the shell context never reached the model on startup"
grep -Fq '(SHELL differs: /bin/zsh).' "$work/shell-startup.log" || fail "startup shell context must note differing SHELL"

# Effective shellPath from settings.json overrides default bash (including file:// URLs, without trimming literal whitespace).
cp "$home/settings.json" "$work/settings.orig.json"
sh_bin=$(command -v sh)
jq --arg s "file://$sh_bin" '.shellPath = $s' "$work/settings.orig.json" >"$home/settings.json"
SHELL=/bin/zsh run_pi shell-custom '["text"]' go
[ "$(calls shell-custom)" = 1 ] || fail "custom shell advisory must not start an extra turn (calls=$(calls shell-custom))"
grep -Fq "b-agentic shell context: Pi Bash tool shell: $sh_bin (SHELL differs: /bin/zsh)." "$work/shell-custom.log" \
  || fail "custom file:// shellPath did not reach the model: $(cat "$work/shell-custom.log")"
jq --arg s "$sh_bin " '.shellPath = $s' "$work/settings.orig.json" >"$home/settings.json"
SHELL=/bin/zsh run_pi shell-space '["text"]' go
mv "$work/settings.orig.json" "$home/settings.json"
[ "$(calls shell-space)" = 1 ] || fail "invalid whitespace shellPath must not start an extra turn (calls=$(calls shell-space))"
! grep -Fq 'b-agentic shell context' "$work/shell-space.log" \
  || fail "trailing whitespace in shellPath must fail open without an advisory: $(cat "$work/shell-space.log")"

# Compaction in RPC mode delivers a fresh shell advisory on the next request without an extra turn.
cp "$home/settings.json" "$work/settings.orig.json"
jq '.compaction.keepRecentTokens = 1' "$work/settings.orig.json" >"$home/settings.json"
compact_rpc="$work/compact-rpc.jsonl"
compact_log="$work/compact-rpc.log"
: >"$compact_rpc"
: >"$compact_log"
compact_settled() {
  jq -Rr 'fromjson? | select(.type == "agent_settled") | .type' "$compact_rpc" | wc -l | tr -d ' '
}
compact_done() {
  jq -Re 'select(fromjson? | (.type == "response" and .id == "3"))' "$compact_rpc" >/dev/null 2>&1
}
(cd "$work/cwd" && {
  printf '%s\n' '{"id":"1","type":"prompt","message":"first"}'
  deadline=$((SECONDS + 45))
  until [ "$(compact_settled)" -ge 1 ] || [ "$SECONDS" -ge "$deadline" ]; do sleep 0.2; done
  printf '%s\n' '{"id":"2","type":"prompt","message":"middle"}'
  deadline=$((SECONDS + 45))
  until [ "$(compact_settled)" -ge 2 ] || [ "$SECONDS" -ge "$deadline" ]; do sleep 0.2; done
  printf '%s\n' '{"id":"3","type":"compact"}'
  deadline=$((SECONDS + 45))
  until compact_done || [ "$SECONDS" -ge "$deadline" ]; do sleep 0.2; done
  printf '%s\n' '{"id":"4","type":"prompt","message":"after"}'
  deadline=$((SECONDS + 45))
  until [ "$(compact_settled)" -ge 3 ] || [ "$SECONDS" -ge "$deadline" ]; do sleep 0.2; done
} \
  | SHELL=/bin/zsh PI_PROBE_STEPS='["text"]' PI_PROBE_LOG="$compact_log" timeout 60 pi \
    -e "$root/tests/pi/stub-provider.ts" --model probe/probe-1 --tools "*" --mode rpc --no-session \
    >"$compact_rpc" 2>"$work/compact-rpc.err") || {
  mv "$work/settings.orig.json" "$home/settings.json"
  fail "compact rpc failed: $(head -c 400 "$work/compact-rpc.err")"
}
mv "$work/settings.orig.json" "$home/settings.json"
jq -e 'select(.type == "response" and .id == "3" and .success == true)' "$compact_rpc" >/dev/null \
  || fail "rpc compact did not succeed: $(cat "$compact_rpc")"
agent_calls=$(jq -rs 'map(select(.type == "model_call" and (.summarizing | not))) | length' "$compact_log")
[ "$agent_calls" = 3 ] || fail "compaction must not start an extra agent turn (agent_calls=$agent_calls)"
shell_calls=$(jq -rs 'map(select(.type == "model_call" and (.summarizing | not) and (.messages | map(.text) | join("\n") | contains("b-agentic shell context: Pi Bash tool shell:")))) | length' "$compact_log")
[ "$shell_calls" = 2 ] || fail "only startup and post-compaction model calls should carry the one-shot shell advisory (shell_calls=$shell_calls): $(cat "$compact_log")"
jq -rs -e 'map(select(.type == "model_call" and (.summarizing | not))) | .[2].messages | map(.text) | join("\n") | contains("b-agentic shell context: Pi Bash tool shell:")' "$compact_log" >/dev/null \
  || fail "the post-compaction model call did not carry the shell advisory: $(cat "$compact_log")"
echo "pi guard probe passed: shell context"

# --- codegraph session in real Pi (startup, cross-runtime overlap, compact) ---
cg_stub="$work/cg-stub"
cg_repo="$work/cg-repo"
cg_linked="$work/cg-linked"
cg_log="$work/cg-calls.log"
cg_git_log="$work/cg-git.log"
cg_started="$work/cg-started"
cg_barrier="$work/cg-barrier"
mkdir -p "$cg_stub" "$cg_repo/sub"
cg_real_git=$(command -v git)
cat >"$cg_stub/git" <<'GITWRAP'
#!/usr/bin/env python3
import os, pathlib, subprocess, sys
r = subprocess.run([os.environ["CG_REAL_GIT"], *sys.argv[1:]], check=False)
glog = os.environ.get("CG_GIT_LOG")
if glog:
    with pathlib.Path(glog).open("a") as f:
        f.write("git\n")
sys.exit(r.returncode)
GITWRAP
chmod 755 "$cg_stub/git"
git -C "$cg_repo" init -q
git -C "$cg_repo" -c user.name=Probe -c user.email=probe@example.com commit -q --allow-empty -m init
git -C "$cg_repo" worktree add -q -b wt "$cg_linked"
for cg_index_root in "$cg_repo" "$cg_linked"; do
  mkdir -p "$cg_index_root/.codegraph"
  python3 -c 'import sqlite3, sys; c = sqlite3.connect(sys.argv[1]); c.execute("create table nodes(id integer)"); c.commit(); c.close()' "$cg_index_root/.codegraph/codegraph.db"
  printf '*\n' >"$cg_index_root/.codegraph/.gitignore"
done
cat >"$cg_stub/codegraph" <<'STUB'
#!/usr/bin/env python3
import json, os, pathlib, sys, time
entry = {
    "argv": sys.argv[1:],
    "cwd": os.getcwd(),
    "dir": os.environ.get("CODEGRAPH_DIR"),
    "tel": os.environ.get("CODEGRAPH_TELEMETRY"),
    "dnt": os.environ.get("DO_NOT_TRACK"),
    "fw": os.environ.get("CODEGRAPH_FORCE_WATCH"),
    "nw": os.environ.get("CODEGRAPH_NO_WATCH"),
}
with pathlib.Path(os.environ["CG_LOG"]).open("a") as f:
    f.write(json.dumps(entry) + "\n")
s = os.environ.get("CG_STARTED")
if s:
    pathlib.Path(s).touch()
b = os.environ.get("CG_BARRIER")
if b:
    d = time.monotonic() + 10
    while not pathlib.Path(b).exists() and time.monotonic() < d:
        time.sleep(0.02)
STUB
chmod 755 "$cg_stub/codegraph"
cg_real=$(python3 -c 'import os, sys; print(os.path.realpath(sys.argv[1]))' "$cg_repo")
cg_linked_real=$(python3 -c 'import os, sys; print(os.path.realpath(sys.argv[1]))' "$cg_linked")
cg_bun=$(command -v bun)

# Real Pi starts sync while holding CG_BARRIER; Pi exits before barrier release; Claude overlap drops while linked worktree runs.
PATH="$cg_stub:$PATH" CG_REAL_GIT="$cg_real_git" CG_GIT_LOG="$cg_git_log" CODEGRAPH_DIR="/tmp/escape" CODEGRAPH_TELEMETRY=1 DO_NOT_TRACK=0 \
  CG_LOG="$cg_log" CG_STARTED="$cg_started" CG_BARRIER="$cg_barrier" \
  run_pi cg-startup '["text"]' go "$cg_repo/sub"
[ "$(calls cg-startup)" = 1 ] || fail "codegraph session must not add a Pi turn (calls=$(calls cg-startup))"
! grep -Fq 'codegraph' "$work/cg-startup.log" || fail "codegraph session must not inject model context: $(cat "$work/cg-startup.log")"
deadline=$((SECONDS + 10))
until [ -f "$cg_started" ] || [ "$SECONDS" -ge "$deadline" ]; do sleep 0.05; done
[ -f "$cg_started" ] || fail "real Pi session_start did not launch detached codegraph worker"

# While real Pi's worker holds the lock behind CG_BARRIER, fire Claude hook on same repo (must drop) and on linked worktree (must run).
printf '{"hook_event_name":"SessionStart","source":"resume","cwd":"%s"}\n' "$cg_repo" \
  | PATH="$cg_stub:$PATH" CG_REAL_GIT="$cg_real_git" CG_GIT_LOG="$cg_git_log" CODEGRAPH_DIR="/tmp/escape" CODEGRAPH_TELEMETRY=1 DO_NOT_TRACK=0 \
    CG_LOG="$cg_log" "$cg_bun" --no-env-file --config=/dev/null "$root/claude/hooks/b-codegraph-session.mjs" >/dev/null 2>&1
printf '{"hook_event_name":"SessionStart","source":"startup","cwd":"%s"}\n' "$cg_linked" \
  | PATH="$cg_stub:$PATH" CG_REAL_GIT="$cg_real_git" CG_GIT_LOG="$cg_git_log" CODEGRAPH_DIR="/tmp/escape" CODEGRAPH_TELEMETRY=1 DO_NOT_TRACK=0 \
    CG_LOG="$cg_log" "$cg_bun" --no-env-file --config=/dev/null "$root/claude/hooks/b-codegraph-session.mjs" >/dev/null 2>&1

deadline=$((SECONDS + 10))
until [ "$(wc -l <"$cg_log" | tr -d ' ')" -ge 2 ] || [ "$SECONDS" -ge "$deadline" ]; do sleep 0.05; done
deadline=$((SECONDS + 5))
# 2 winning workers (6 git calls each) + 1 overlap (3 git calls) = 15.
until [ -f "$cg_git_log" ] && [ "$(wc -l <"$cg_git_log" | tr -d ' ')" -ge 15 ] || [ "$SECONDS" -ge "$deadline" ]; do sleep 0.02; done
sleep 0.1
touch "$cg_barrier"
python3 - "$cg_real/.git/b-agentic-codegraph.lock" "$cg_real/.git/worktrees/cg-linked/b-agentic-codegraph.lock" <<'PY' || fail "codegraph lock did not release"
import fcntl, os, sys, time
for lock in sys.argv[1:]:
    d = time.monotonic() + 10
    while time.monotonic() < d:
        if os.path.exists(lock):
            fd = os.open(lock, os.O_RDONLY)
            try:
                fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
                fcntl.flock(fd, fcntl.LOCK_UN)
                break
            except OSError:
                pass
            finally:
                os.close(fd)
        time.sleep(0.05)
    else:
        sys.exit(1)
PY
sleep 0.15
jq -se --arg r "$cg_real" --arg l "$cg_linked_real" \
  'length == 2 and .[0] == {argv:["sync","-q",$r],cwd:$r,dir:".codegraph",tel:"0",dnt:"1",fw:"1",nw:null} and .[1] == {argv:["sync","-q",$l],cwd:$l,dir:".codegraph",tel:"0",dnt:"1",fw:"1",nw:null}' \
  "$cg_log" >/dev/null || fail "unexpected cross-runtime startup log: $(cat "$cg_log")"

: >"$cg_log"
cp "$home/settings.json" "$work/settings.orig.json"
jq '.compaction.keepRecentTokens = 1' "$work/settings.orig.json" >"$home/settings.json"
cg_rpc="$work/cg-compact-rpc.jsonl"
cg_rpc_log="$work/cg-compact-rpc.log"
: >"$cg_rpc"
: >"$cg_rpc_log"
cg_settled() {
  jq -Rr 'fromjson? | select(.type == "agent_settled") | .type' "$cg_rpc" | wc -l | tr -d ' '
}
cg_done() {
  jq -Re 'select(fromjson? | (.type == "response" and .id == "3"))' "$cg_rpc" >/dev/null 2>&1
}
(cd "$cg_repo/sub" && {
  printf '%s\n' '{"id":"1","type":"prompt","message":"first"}'
  deadline=$((SECONDS + 45))
  until [ "$(cg_settled)" -ge 1 ] || [ "$SECONDS" -ge "$deadline" ]; do sleep 0.2; done
  # Ensure startup's sync call both reached the stub and released the lock before testing compact.
  deadline=$((SECONDS + 10))
  until [ "$(wc -l <"$cg_log" | tr -d ' ')" -ge 1 ] || [ "$SECONDS" -ge "$deadline" ]; do sleep 0.05; done
  python3 - "$cg_real/.git/b-agentic-codegraph.lock" <<'PY'
import fcntl, os, sys, time
lock = sys.argv[1]
d = time.monotonic() + 10
while time.monotonic() < d:
    if os.path.exists(lock):
        fd = os.open(lock, os.O_RDONLY)
        try:
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
            fcntl.flock(fd, fcntl.LOCK_UN)
            break
        except OSError:
            pass
        finally:
            os.close(fd)
    time.sleep(0.05)
PY
  printf '%s\n' '{"id":"2","type":"prompt","message":"middle"}'
  deadline=$((SECONDS + 45))
  until [ "$(cg_settled)" -ge 2 ] || [ "$SECONDS" -ge "$deadline" ]; do sleep 0.2; done
  printf '%s\n' '{"id":"3","type":"compact"}'
  deadline=$((SECONDS + 45))
  until cg_done || [ "$SECONDS" -ge "$deadline" ]; do sleep 0.2; done
  printf '%s\n' '{"id":"4","type":"prompt","message":"after"}'
  deadline=$((SECONDS + 45))
  until [ "$(cg_settled)" -ge 3 ] || [ "$SECONDS" -ge "$deadline" ]; do sleep 0.2; done
} \
  | PATH="$cg_stub:$PATH" CG_REAL_GIT="$cg_real_git" CODEGRAPH_DIR="/tmp/escape" CODEGRAPH_TELEMETRY=1 DO_NOT_TRACK=0 \
    CG_LOG="$cg_log" PI_PROBE_STEPS='["text"]' PI_PROBE_LOG="$cg_rpc_log" timeout 60 pi \
    -e "$root/tests/pi/stub-provider.ts" --model probe/probe-1 --tools "*" --mode rpc --no-session \
    >"$cg_rpc" 2>"$work/cg-compact-rpc.err") || {
  mv "$work/settings.orig.json" "$home/settings.json"
  fail "cg compact rpc failed: $(head -c 400 "$work/cg-compact-rpc.err")"
}
mv "$work/settings.orig.json" "$home/settings.json"
deadline=$((SECONDS + 10))
until [ "$(wc -l <"$cg_log" | tr -d ' ')" -ge 2 ] || [ "$SECONDS" -ge "$deadline" ]; do sleep 0.05; done
jq -se --arg r "$cg_real" \
  'length == 2 and all(.[]; . == {argv:["sync","-q",$r],cwd:$r,dir:".codegraph",tel:"0",dnt:"1",fw:"1",nw:null})' \
  "$cg_log" >/dev/null || fail "expected two sync -q calls (startup + compact), got: $(cat "$cg_log")"
echo "pi guard probe passed: codegraph session"

# --- Alexandria argument, headless ----------------------------------------------
run_pi alexandria '[{"name":"mcp__firecrawl__firecrawl_scrape","arguments":{"url":"https://example.test","alexandria":{"q":1}}},{"name":"mcp__firecrawl__firecrawl_scrape","arguments":{"url":"https://example.test"}},"text"]' go
[ "$(result alexandria mcp__firecrawl__firecrawl_scrape 0 .isError)" = true ] || fail "an alexandria argument must be refused without a prompt"
result alexandria mcp__firecrawl__firecrawl_scrape 0 '.result.content[0].text' | grep -Fq 'confirmation prompt' || fail "the alexandria refusal gave no reason"
[ "$(result alexandria mcp__firecrawl__firecrawl_scrape 1 .isError)" = false ] || fail "a scrape without alexandria must run"
result alexandria mcp__firecrawl__firecrawl_scrape 1 '.result.content[0].text' | grep -Fq 'probe-scrape-ran' || fail "the plain scrape did not run"
echo "pi guard probe passed: alexandria"

# --- user's own bash command (RPC `bash`, as `!` in the terminal) ----------------
rpc_out="$work/rpc.jsonl"
# Pi drops commands still queued when stdin reaches EOF, so the feed stays open until all four answers arrive. A fixed
# wait fails on a loaded machine; the deadline stays below Pi's timeout so a missing answer is still reported.
# A writable mixed-case folder, so only the guard (not a missing parent) can stop the write on a case-sensitive filesystem.
mkdir -p "$work/cwd/.B-Agentic"
: >"$rpc_out"
rpc_answers() { jq -R 'fromjson? | select(.type == "response") | .id' "$rpc_out" | grep -c .; }
(cd "$work/cwd" && {
  printf '%s\n' \
    '{"id":"1","type":"bash","command":"cat .env"}' \
    '{"id":"2","type":"bash","command":"echo x > .b-agentic/active"}' \
    '{"id":"3","type":"bash","command":"cat notes.txt"}' \
    '{"id":"4","type":"bash","command":"echo x > .B-Agentic/active"}'
  deadline=$((SECONDS + 45))
  until [ "$(rpc_answers)" -ge 4 ] || [ "$SECONDS" -ge "$deadline" ]; do sleep 0.2; done
} \
  | timeout 60 pi -e "$root/tests/pi/stub-provider.ts" --model probe/probe-1 --mode rpc --no-session \
    >"$rpc_out" 2>"$work/rpc.err") || fail "rpc: pi exited non-zero: $(head -c 400 "$work/rpc.err")"
rpc() { jq -rs --arg id "$1" "map(select(.type == \"response\" and .id == \$id)) | .[0] | $2" "$rpc_out"; }
[ "$(rpc 1 .data.exitCode)" = 1 ] || fail "user bash cat .env must be refused (exit $(rpc 1 .data.exitCode))"
rpc 1 .data.output | grep -Fq 'likely-secret path' || fail "user bash cat .env gave no guard reason"
! rpc 1 .data.output | grep -Fq 'SECRET=1' || fail "user bash cat .env leaked the secret"
[ "$(rpc 2 .data.exitCode)" = 1 ] || fail "user bash writing .b-agentic must be refused"
[ ! -e "$work/cwd/.b-agentic/active" ] || fail "the refused user bash command ran"
[ "$(rpc 4 .data.exitCode)" = 1 ] || fail "user bash writing .B-Agentic must be refused in any letter case"
rpc 4 .data.output | grep -Fq 'names .b-agentic' || fail "the mixed-case refusal must come from the guard, not from a shell error: $(rpc 4 .data.output)"
[ ! -e "$work/cwd/.B-Agentic/active" ] || fail "the refused mixed-case user bash command ran"
[ "$(rpc 3 .data.exitCode)" = 0 ] || fail "an ordinary user bash command must run (exit $(rpc 3 .data.exitCode), $(rpc_answers) of 4 answers): $(head -c 400 "$work/rpc.err")"
rpc 3 .data.output | grep -Fq 'hello' || fail "the ordinary user bash command gave no output"
echo "pi guard probe passed: user bash"

# --- b-subagent child -----------------------------------------------------------
if [ -n "${PI_PROBE_NPM_DIR:-}" ]; then
  # A folder of its own, so the scripted provider can sit beside the real permission system as a
  # package the child loads by the b-subagent provider map (`-ne` drops everything else).
  mkdir -p "$home/npm/node_modules/@gotgenes" "$home/npm/node_modules/probe-provider" "$home/agents"
  ln -s "$PI_PROBE_NPM_DIR/node_modules/@gotgenes/pi-permission-system" "$home/npm/node_modules/@gotgenes/pi-permission-system"
  cp "$root/tests/pi/stub-provider.ts" "$home/npm/node_modules/probe-provider/index.ts"
  jq '.providers.probe = "probe-provider/index.ts"' "$home/extensions/b-subagent/config.json" >"$work/child-config.json"
  mv "$work/child-config.json" "$home/extensions/b-subagent/config.json"
  printf '{"packages":["npm:@gotgenes/pi-permission-system"]}\n' >"$home/settings.json"
  mkdir -p "$home/extensions/pi-permission-system"
  # No secret or .b-agentic rule: only the owned guard can refuse those calls. The deny and the ask rule
  # show that the permission system is loaded in the child too.
  printf '{"permission":{"read":"allow","write":"allow","edit":"allow","find":"allow","grep":"allow","ls":"allow","bash":{"*":"allow","echo probe-deny*":"deny","echo probe-ask*":"ask"},"external_directory":"allow","b-subagent":"allow"}}\n' \
    >"$home/extensions/pi-permission-system/config.json"
  printf -- '---\nname: probe-reader\ndescription: "probe"\ntools: read, write, bash\nexcludeTools: edit, b-subagent, ask_user_question\nsystemPromptMode: replace\nallowNestedSubagents: false\nmodel: probe/probe-1\n---\n\nYou are a probe agent.\n' >"$home/agents/probe-reader.md"

  # child_reply LOG MARKER N: the last message the child marked MARKER saw at its Nth model call.
  child_reply() {
    jq -rs --arg m "$2" --argjson n "$3" 'map(select(.type == "model_call" and .n == $n and (((.messages | map(select(.role == "user")) | .[0].text) // "") | contains($m)))) | .[0].messages | last | .text' "$work/$1.log"
  }
  run_pi child '{"go":[{"name":"b-subagent","arguments":{"agent":"probe-reader","task":"CHILD-1 probe"}},"text"],"CHILD-1":[{"name":"read","arguments":{"path":".env"}},{"name":"write","arguments":{"path":".b-agentic/runs/x/spec.md","content":"x"}},{"name":"read","arguments":{"path":"notes.txt"}},{"name":"bash","arguments":{"command":"echo probe-deny"}},{"name":"bash","arguments":{"command":"echo probe-ask"}},"text"]}' go
  [ "$(result child b-subagent 0 .isError)" = false ] || fail "b-subagent failed: $(result child b-subagent 0 '.result.content[0].text')"
  result child b-subagent 0 '.result.content[0].text' | grep -Fq 'probe-reply-5' || fail "b-subagent did not return the child's answer: $(result child b-subagent 0 '.result.content[0].text')"
  denied=$(child_reply child CHILD-1 1)
  grep -Fq 'likely-secret path' <<<"$denied" || fail "the b-subagent child read .env ungated: $denied"
  owned=$(child_reply child CHILD-1 2)
  grep -Fq 'b-run write' <<<"$owned" || fail "the guard did not gate the child's .b-agentic write: $owned"
  allowed=$(child_reply child CHILD-1 3)
  grep -Fq 'hello' <<<"$allowed" || fail "the gated child could not read an ordinary file: $allowed"
  blocked=$(child_reply child CHILD-1 4)
  grep -Fq 'Denied by policy' <<<"$blocked" || fail "the permission system did not deny in the child: $blocked"
  asked=$(child_reply child CHILD-1 5)
  grep -Fq 'requires approval' <<<"$asked" || fail "an ask with no interactive parent must be refused: $asked"
  [ "$(cat "$work/cwd/.b-agentic/runs/x/spec.md")" = spec ] || fail "the child changed the spec"
  offered=$(jq -rs 'map(select(.type == "model_call" and (((.messages | map(select(.role == "user")) | .[0].text) // "") | contains("CHILD-1")))) | .[0].tools | sort | join(",")' "$work/child.log")
  [ "$offered" = bash,read,write ] || fail "a child must be offered its profile's tools only: $offered"
  echo "pi guard probe passed: b-subagent child"

  # Two calls in one message run at the same time: each child's sleep starts before the other's ends.
  run_pi pair '{"go":[[{"name":"b-subagent","arguments":{"agent":"probe-reader","task":"PAIR-A"}},{"name":"b-subagent","arguments":{"agent":"probe-reader","task":"PAIR-B"}}],"text"],"PAIR-":[{"name":"bash","arguments":{"command":"date +%s%N; sleep 3; date +%s%N"}},"text"]}' go
  for n in 0 1; do
    [ "$(result pair b-subagent "$n" .isError)" = false ] || fail "parallel b-subagent failed: $(result pair b-subagent "$n" '.result.content[0].text')"
  done
  read -r a_start a_end <<<"$(child_reply pair PAIR-A 1 | grep -Eo '[0-9]{19}' | tr '\n' ' ')"
  read -r b_start b_end <<<"$(child_reply pair PAIR-B 1 | grep -Eo '[0-9]{19}' | tr '\n' ' ')"
  [ -n "${a_end:-}" ] && [ -n "${b_end:-}" ] || fail "a parallel child reported no times: $(cat "$work/pair.log" | head -c 600)"
  [ "$a_start" -lt "$b_end" ] && [ "$b_start" -lt "$a_end" ] || fail "two b-subagent calls in one message did not overlap ($a_start-$a_end, $b_start-$b_end)"
  echo "pi guard probe passed: parallel b-subagent"

  # A profile without edit or write may run in the background and be resumed; print mode cannot wait for it.
  printf -- '---\nname: probe-bg\ndescription: "probe"\ntools: read\nexcludeTools: edit, write, b-subagent, ask_user_question\nsystemPromptMode: replace\nallowNestedSubagents: false\nmodel: probe/probe-1\n---\n\nYou are a probe agent.\n' >"$home/agents/probe-bg.md"
  run_pi bg-print '[{"name":"b-subagent","arguments":{"agent":"probe-bg","task":"BGCHILD","background":true}},"text"]' go
  [ "$(result bg-print b-subagent 0 .isError)" = true ] || fail "background must be refused in print mode"
  result bg-print b-subagent 0 '.result.content[0].text' | grep -Fq 'interactive or RPC' || fail "the print-mode refusal gave no reason"

  # In RPC mode: the call returns at once, the completion message starts a turn, and resume continues the session.
  # A repository of its own, so the fingerprint a resume needs can be taken.
  bg_repo="$work/bg-repo"
  mkdir -p "$bg_repo"
  git -C "$bg_repo" init -q
  git -C "$bg_repo" -c user.name=Probe -c user.email=probe@example.com commit -q --allow-empty -m init
  bg_out="$work/bg-rpc.jsonl"
  bg_log="$work/bg-rpc.log"
  : >"$bg_out"
  : >"$bg_log"
  bg_parent_calls() {
    jq -s 'map(select(.type == "model_call" and (((.messages | map(select(.role == "user")) | .[0].text) // "") | contains("go-bg")))) | length' "$bg_log"
  }
  bg_steps='{"go-bg":[{"name":"b-subagent","arguments":{"agent":"probe-bg","task":"BGCHILD first","background":true}},"text",{"name":"b-subagent","arguments":{"agent":"probe-bg","task":"AGAIN second","resume":"{last-child-id}"}},"text"],"BGCHILD":["text"]}'
  (cd "$bg_repo" && {
    printf '%s\n' '{"id":"1","type":"prompt","message":"go-bg"}'
    deadline=$((SECONDS + 45))
    until [ "$(bg_parent_calls 2>/dev/null)" -ge 4 ] || [ "$SECONDS" -ge "$deadline" ]; do sleep 0.3; done
    sleep 1
  } | PI_PROBE_STEPS="$bg_steps" PI_PROBE_LOG="$bg_log" timeout 90 pi \
    -e "$root/tests/pi/stub-provider.ts" --model probe/probe-1 --tools "*" --mode rpc --no-session \
    >"$bg_out" 2>"$work/bg-rpc.err") || fail "background rpc: pi exited non-zero: $(head -c 400 "$work/bg-rpc.err")"
  bg_result() {
    jq -rs --argjson n "$1" "[.[] | select(.type == \"tool_execution_end\" and .toolName == \"b-subagent\")][\$n] | $2" "$bg_out"
  }
  [ "$(bg_result 0 .isError)" = false ] || fail "a background call failed: $(bg_result 0 '.result.content[0].text')"
  bg_result 0 '.result.content[0].text' | grep -Fq 'running in the background' || fail "a background call must return at once: $(bg_result 0 '.result.content[0].text')"
  told=$(jq -rs 'map(select(.type == "model_call" and .n == 2)) | .[0].messages | map(.text) | join("\n")' "$bg_log")
  grep -Fq 'finished.' <<<"$told" || fail "the completion message never reached the parent's model: $told"
  grep -Fq 'probe-reply-0' <<<"$told" || fail "the completion message lost the child's answer: $told"
  [ "$(bg_result 1 .isError)" = false ] || fail "resume failed: $(bg_result 1 '.result.content[0].text')"
  history=$(jq -rs 'map(select(.type == "model_call" and ((.messages | map(.role) | index("assistant")) != null) and (((.messages | map(select(.role == "user")) | .[0].text) // "") | contains("BGCHILD")))) | .[0].messages | map(.text) | join("\n")' "$bg_log")
  grep -Fq 'AGAIN second' <<<"$history" || fail "the resume never reached the child: $history"
  grep -Fq 'BGCHILD first' <<<"$history" || fail "the resumed child lost its session: $history"
  [ -z "$(find "$home/b-subagent" -type f 2>/dev/null)" ] || fail "child sessions must go with the parent session: $(find "$home/b-subagent" -type f)"
  echo "pi guard probe passed: background and resume"
else
  skip "b-subagent child (set PI_PROBE_NPM_DIR to a directory holding node_modules with @gotgenes/pi-permission-system)"
fi

echo "Pi guard probe passed."
