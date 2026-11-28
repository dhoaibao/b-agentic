#!/usr/bin/env bash
# Exercise the Claude Code hooks and the Codex verdict mapper with scripted hook
# JSON and throwaway git repositories. Needs only bun, node (for the fake
# plugin), git, and jq: no credentials, network, Claude Code, or Codex.
# shellcheck disable=SC2016 # Single-quoted shell commands with literal $ are the inputs under test.
set -euo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
# Claude Code runs the hooks and the helper CLIs with bun and the hardening flags the installer writes
# (ADR-018). The fake Codex plugin below is a node script because the real plugin's runtime is node.
js=(bun --no-env-file --config=/dev/null)
# HOOKS_PROBE_PART=hooks runs only the hook sections, cli only the verdict mapper and the review wrapper (the
# slow part); an unset value runs both. tooling/validate/run.sh starts them as separate processes.
part=${HOOKS_PROBE_PART:-all}
pathguard="$root/claude/hooks/b-path-guard.mjs"
verifygate="$root/claude/hooks/b-verify-gate.mjs"
codexguard="$root/claude/hooks/b-codex-guard.mjs"
verdict="$root/claude/bin/b-codex-verdict.mjs"
wrapper="$root/claude/bin/b-codex-review.mjs"
work=$(mktemp -d)
trap 'chmod -R u+rwX "$work" 2>/dev/null; rm -rf "$work"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
export GIT_CEILING_DIRECTORIES="$work"
export B_AGENTIC_GATE_DIR="$work/gate"
# The verify gate reads this; a developer's own setting must not change the probe results.
unset B_AGENTIC_GATE_MODE

fail() { echo "hooks probe failed: $*" >&2; exit 1; }

# run <script> <json> [args...]: capture exit code in $rc and stderr in $err.
rc=0
err=""
run() {
  local script=$1 input=$2
  shift 2
  rc=0
  err=$(printf '%s' "$input" | "${js[@]}" "$script" "$@" 2>&1 >/dev/null) || rc=$?
}
# guard_guidance ERR LABEL: the refusal must give the whole recovery guidance with both installed wrapper paths.
guard_guidance() {
  grep -Fq 'written only by ~/.claude/b-agentic/bin/b-run write <kind> and ~/.claude/b-agentic/bin/b-state; read them with Read' <<<"$1" \
    || fail "$2 must name the installed b-run and b-state wrappers: $1"
  ! grep -Fq 'b_run.py' <<<"$1" || fail "$2 must not name the legacy script: $1"
}
expect() { [ "$rc" = "$1" ] || fail "$2 (exit $rc, expected $1: $err)"; }

make_repo() {
  local dir=$1
  mkdir -p "$dir"
  git -C "$dir" init -q .
  git -C "$dir" config user.email probe@example.invalid
  git -C "$dir" config user.name probe
  printf 'a\n' >"$dir/a.txt"
  git -C "$dir" add .
  git -C "$dir" commit -qm init
}
cg() { jq -cn --arg cwd "$1" --arg command "$2" '{tool_name: "Bash", cwd: $cwd, tool_input: {command: $command}}'; }
review='node "/plugin/scripts/codex-companion.mjs" adversarial-review --wait --scope working-tree check the diff'
repo="$work/repo"
make_repo "$repo"

if [ "$part" != cli ]; then

# --- path guard ----------------------------------------------------------------
pg() { jq -cn --arg tool "$1" --arg key "$2" --arg path "$3" '{tool_name: $tool, tool_input: {($key): $path}}'; }
run "$pathguard" "$(pg Read file_path /repo/.env)"; expect 2 "Read .env must be blocked"
grep -Fq 'likely-secret path' <<<"$err" || fail "path guard gave no reason"
run "$pathguard" "$(pg Edit file_path /repo/config/.env.production)"; expect 2 "Edit .env.production must be blocked"
run "$pathguard" "$(pg Write file_path /repo/keys/server.pem)"; expect 2 "Write .pem must be blocked"
run "$pathguard" "$(pg Read file_path /repo/aws-credentials.json)"; expect 2 "credentials file must be blocked"
run "$pathguard" "$(pg Read file_path /repo/secrets.yaml)"; expect 2 "secrets file must be blocked"
run "$pathguard" "$(pg Grep path /repo/.env)"; expect 2 "Grep on .env must be blocked"
run "$pathguard" "$(pg NotebookEdit notebook_path /repo/secrets.ipynb)"; expect 2 "notebook secrets must be blocked"
run "$pathguard" "$(pg Grep glob '**/.env.production')"; expect 2 "a Grep glob naming .env.production must be blocked"
run "$pathguard" "$(pg Glob pattern '**/*.pem')"; expect 2 "a Glob pattern naming pem files must be blocked"
run "$pathguard" "$(pg Grep pattern 'process.env.NODE_ENV')"; expect 0 "a Grep content regex must not be treated as a path"
run "$pathguard" "$(pg Grep pattern 'foo.pem')"; expect 0 "a Grep regex mentioning .pem must pass"
run "$pathguard" "$(pg Grep glob '**/*.ts')"; expect 0 "an ordinary glob must pass"
run "$pathguard" "$(pg Grep glob '**/.env.example')"; expect 0 "a glob naming .env.example must pass"
run "$pathguard" "$(pg Read file_path /repo/.env.example)"; expect 0 ".env.example is explicitly allowed"
# A case variant is the same file on a case-insensitive filesystem.
run "$pathguard" "$(pg Read file_path /repo/.ENV)"; expect 2 "Read .ENV must be blocked"
run "$pathguard" "$(pg Read file_path /repo/Credentials.json)"; expect 2 "Credentials.json must be blocked"
run "$pathguard" "$(pg Read file_path /repo/SECRETS.yaml)"; expect 2 "SECRETS.yaml must be blocked"
run "$pathguard" "$(pg Write file_path /repo/keys/server.PEM)"; expect 2 "server.PEM must be blocked"
run "$pathguard" "$(pg Read file_path /repo/.ENV.example)"; expect 0 ".ENV.example stays allowed"
run "$pathguard" "$(pg Read file_path /repo/src/app.ts)"; expect 0 "ordinary path must pass"
run "$pathguard" '{"tool_name":"Bash","tool_input":{"command":"ls"}}'; expect 0 "tool without a path must pass"
run "$pathguard" 'not json'; expect 0 "malformed input must fail open"
run "$pathguard" ''; expect 0 "empty input must fail open"
# Run artifacts have a single writer: file-tool writes under .b-agentic are refused, reads pass.
run "$pathguard" "$(pg Write file_path /repo/.b-agentic/runs/20260101-x/spec.md)"; expect 2 "Write under .b-agentic must be blocked"
guard_guidance "$err" "the .b-agentic refusal"
# The folder is matched in any letter case (a case-insensitive filesystem opens the same folder), but only as a whole component.
run "$pathguard" "$(pg Write file_path /repo/.B-Agentic/runs/20260101-x/spec.md)"; expect 2 "Write under .B-Agentic must be blocked"
run "$pathguard" "$(pg Edit file_path /repo/sub/.B-AGENTIC/state.json)"; expect 2 "Edit under .B-AGENTIC must be blocked"
run "$pathguard" "$(pg Read file_path /repo/.B-Agentic/runs/20260101-x/spec.md)"; expect 0 "Read under .B-Agentic must pass"
run "$pathguard" "$(pg Write file_path /repo/docs/B-Agentic-notes.md)"; expect 0 "a name that only contains b-agentic must pass"
run "$pathguard" "$(pg Write file_path /repo/x.B-AGENTIC)"; expect 0 "a name that ends in .B-AGENTIC must pass"
# B_AGENTIC_HELPER_DIR names the wrapper folder another runtime installs; an unsafe value is ignored.
# shellcheck disable=SC2088 # The folder is the literal text ~/... that the guard prints, never expanded.
B_AGENTIC_HELPER_DIR='~/.pi/agent/b-agentic/bin' run "$pathguard" "$(pg Write file_path /repo/.b-agentic/runs/20260101-x/spec.md)"; expect 2 "Write under .b-agentic must be blocked under the override"
grep -Fq 'written only by ~/.pi/agent/b-agentic/bin/b-run write <kind> and ~/.pi/agent/b-agentic/bin/b-state; read them with Read' <<<"$err" \
  || fail "the override folder must reach the .b-agentic refusal: $err"
# shellcheck disable=SC2088 # Same literal ~/... text as above.
! grep -Fq '~/.claude/b-agentic' <<<"$err" || fail "the override refusal must not name the Claude Code folder: $err"
B_AGENTIC_HELPER_DIR='x; rm -rf y' run "$pathguard" "$(pg Write file_path /repo/.b-agentic/runs/20260101-x/spec.md)"; expect 2 "Write under .b-agentic must be blocked under an unsafe override"
guard_guidance "$err" "the .b-agentic refusal under an unsafe override"
run "$pathguard" "$(pg Edit file_path /repo/.b-agentic/runs/20260101-x/state.json)"; expect 2 "Edit under .b-agentic must be blocked"
run "$pathguard" "$(pg NotebookEdit notebook_path /repo/.b-agentic/n.ipynb)"; expect 2 "NotebookEdit under .b-agentic must be blocked"
run "$pathguard" "$(pg Write file_path 'C:\\repo\\.b-agentic\\runs\\x\\plan.md')"; expect 2 "a backslash path under .b-agentic must be blocked"
run "$pathguard" "$(pg Read file_path /repo/.b-agentic/runs/20260101-x/spec.md)"; expect 0 "Read under .b-agentic must pass"
run "$pathguard" "$(pg Grep path /repo/.b-agentic)"; expect 0 "Grep under .b-agentic must pass"
run "$pathguard" "$(pg Write file_path /repo/docs/b-agentic-notes.md)"; expect 0 "a name that merely contains b-agentic must pass"
run "$pathguard" "$(pg Write file_path /repo/x.b-agentic)"; expect 0 "a file named x.b-agentic is not the folder"
# A symlinked directory, a relative path, or `..` cannot hide the folder.
mkdir -p "$work/pg/proj/.b-agentic/runs/20260101-x" "$work/pg/other"
ln -s "$work/pg/proj/.b-agentic/runs/20260101-x" "$work/pg/alias"
pgc() { jq -cn --arg tool "$1" --arg cwd "$2" --arg path "$3" '{tool_name: $tool, cwd: $cwd, tool_input: {file_path: $path}}'; }
run "$pathguard" "$(pgc Write "$work/pg" "$work/pg/alias/state.json")"; expect 2 "a symlinked alias of a run folder must be blocked"
run "$pathguard" "$(pgc Edit "$work/pg" "alias/new-file.md")"; expect 2 "a relative path through an alias must be blocked, even for a new file"
run "$pathguard" "$(pgc Write "$work/pg/other" "../alias/plan.md")"; expect 2 "a .. path through an alias must be blocked"
run "$pathguard" "$(pgc Write "$work/pg/proj" ".b-agentic/runs/x/spec.md")"; expect 2 "a relative .b-agentic path must be blocked"
run "$pathguard" "$(pgc Write "$work/pg" "alias/../20260101-x/state.json")"; expect 2 ".. after a symlink component must be resolved through the link"
run "$pathguard" "$(pgc Edit "$work/pg" "alias/../20260101-x/new.md")"; expect 2 ".. after a symlink component must be blocked for a new file"
run "$pathguard" "$(pgc Write "$work/pg" "$work/pg/alias/./sub/../state.json")"; expect 2 "an absolute path with . and .. through the alias must be blocked"
run "$pathguard" "$(pgc Write "$work/pg/other" "notes.md")"; expect 0 "an ordinary relative path must pass"
run "$pathguard" "$(pgc Write "$work/pg/other" "../other/./notes.md")"; expect 0 "a relative path that stays outside must pass"
run "$pathguard" "$(pgc Write "$work/pg/other" "missing/dir/notes.md")"; expect 0 "a new path under an ordinary folder must pass"
run "$pathguard" "$(pgc Read "$work/pg" "alias/state.json")"; expect 0 "Read through an alias must pass"
# The writer child (ADR-015) is bound by the same guard: its events carry agent_id and agent_type.
pgw() { jq -cn --arg tool "$1" --arg path "$2" '{tool_name: $tool, agent_id: "w1", agent_type: "b-worker", cwd: "/repo", tool_input: {file_path: $path}}'; }
run "$pathguard" "$(pgw Write /repo/.b-agentic/runs/20260101-x/spec.md)"; expect 2 "a worker Write under .b-agentic must be blocked"
guard_guidance "$err" "the worker's .b-agentic refusal"
run "$pathguard" "$(pgw Edit /repo/.b-agentic/runs/20260101-x/state.json)"; expect 2 "a worker Edit of the run state must be blocked"
run "$pathguard" "$(pgw Edit /repo/config/.env.production)"; expect 2 "a worker Edit of a likely-secret path must be blocked"
run "$pathguard" "$(pgw Read /repo/secrets.yaml)"; expect 2 "a worker Read of a secrets file must be blocked"
run "$pathguard" "$(pgw Write /repo/src/app.ts)"; expect 0 "a worker Write of an ordinary path must pass"
# The guard matches names, not the repository: a writer in a folder outside it is bound the same way.
wtdir=/tmp/b-agentic-wt-0123abcd-20261114-x-S-2
run "$pathguard" "$(pgw Write "$wtdir/.b-agentic/runs/20261114-x/spec.md")"; expect 2 "a worker Write under .b-agentic in a worktree must be blocked"
guard_guidance "$err" "the worktree .b-agentic refusal"
run "$pathguard" "$(pgw Edit "$wtdir/config/.env.production")"; expect 2 "a worker Edit of a likely-secret path in a worktree must be blocked"
grep -Fq 'likely-secret path' <<<"$err" || fail "the worktree secret refusal must give the same reason: $err"
run "$pathguard" "$(pgw Write "$wtdir/.env")"; expect 2 "a worker Write of .env in a worktree must be blocked"
run "$pathguard" "$(pgw Write "$wtdir/src/app.ts")"; expect 0 "a worker Write of an ordinary path in a worktree must pass"
echo "hooks probe passed: path-guard"

# --- verify gate ---------------------------------------------------------------
vg() {
  jq -cn --arg event "$1" --arg session "$2" --arg tool "${3:-}" --arg path "${4:-}" --argjson active "${5:-false}" --arg command "${6:-}" \
    '{hook_event_name: $event, session_id: $session, tool_name: $tool, tool_input: ({file_path: $path} + (if $command == "" then {} else {command: $command} end)), stop_hook_active: $active}'
}
# edit then stop: one reminder, then the continuation finishes.
run "$verifygate" "$(vg PostToolUse s1 Edit /repo/src/a.ts)"; expect 0 "PostToolUse never blocks"
run "$verifygate" "$(vg Stop s1)"; expect 2 "edit without a later shell command must remind once"
grep -Fq 'b-agentic verify gate' <<<"$err" || fail "reminder text missing"
grep -Fq 'AC-n' <<<"$err" || fail "reminder must tell the agent to map AC-n criteria to checks"
run "$verifygate" "$(vg Stop s1 '' '' true)"; expect 0 "the continuation must be allowed to stop"
# a shell command after the edit counts as a check.
run "$verifygate" "$(vg PostToolUse s2 Write /repo/src/a.ts)"; expect 0 "write"
run "$verifygate" "$(vg PostToolUse s2 Bash)"; expect 0 "bash"
run "$verifygate" "$(vg Stop s2)"; expect 0 "edit then check must not remind"
# an edit after the check re-arms the reminder.
run "$verifygate" "$(vg PostToolUse s3 Bash)"; expect 0 "bash"
run "$verifygate" "$(vg PostToolUse s3 Edit /repo/src/a.ts)"; expect 0 "edit"
run "$verifygate" "$(vg Stop s3)"; expect 2 "edit after the check must remind"
# prose-only edits carry nothing to verify.
run "$verifygate" "$(vg PostToolUse s4 Edit /repo/README.md)"; expect 0 "prose edit"
run "$verifygate" "$(vg Stop s4)"; expect 0 "prose edit must not remind"
# nothing edited, nothing to remind.
run "$verifygate" "$(vg Stop s5)"; expect 0 "no edits must not remind"
# read-only searches and listings are not check attempts; anything else still is.
run "$verifygate" "$(vg PostToolUse s20 Edit /repo/src/a.ts)"; expect 0 "edit"
run "$verifygate" "$(vg PostToolUse s20 Bash '' false "rtk rg -n 'a|b' src | head -5")"; expect 0 "search"
run "$verifygate" "$(vg PostToolUse s20 Bash '' false 'git status --short && ls src')"; expect 0 "listing"
run "$verifygate" "$(vg Stop s20)"; expect 2 "searches after an edit must not clear the reminder"
run "$verifygate" "$(vg PostToolUse s21 Edit /repo/src/a.ts)"; expect 0 "edit"
run "$verifygate" "$(vg PostToolUse s21 Bash '' false 'rg -n x src && npm test')"; expect 0 "search plus test"
run "$verifygate" "$(vg Stop s21)"; expect 0 "a compound command that runs a check must clear the reminder"
run "$verifygate" "$(vg PostToolUse s22 Edit /repo/src/a.ts)"; expect 0 "edit"
run "$verifygate" "$(vg PostToolUse s22 Bash '' false 'find . -name x -exec node {} ;')"; expect 0 "find exec"
run "$verifygate" "$(vg Stop s22)"; expect 0 "find -exec must count as a check attempt"
run "$verifygate" "$(vg PostToolUse s23 Edit /repo/src/a.ts)"; expect 0 "edit"
run "$verifygate" "$(vg PostToolUse s23 Bash '' false 'cat src/a.ts > /tmp/x')"; expect 0 "redirect"
run "$verifygate" "$(vg Stop s23)"; expect 0 "a redirecting command must count as a check attempt"
# classifier regressions: quoted or escaped arguments are data, executing options are not.
gate_case() { # session, exit code at Stop (2 = still dirty), command, description
  run "$verifygate" "$(vg PostToolUse "$1" Edit /repo/src/a.ts)"; expect 0 "edit"
  run "$verifygate" "$(vg PostToolUse "$1" Bash '' false "$3")"; expect 0 "shell"
  run "$verifygate" "$(vg Stop "$1")"; expect "$2" "$4"
}
gate_case s24 2 'rg foo\|bar src' "an escaped pipe is an argument, not a pipeline"
gate_case s25 2 $'rg -F \'$(name)\' src' "a single-quoted substitution is data"
gate_case s26 2 'git -C . status --short' "git -C with a read subcommand is inspection"
gate_case s27 0 'fdfind . -x npm test' "fd -x executes a command"
gate_case s28 0 "find . '-exec' node {} +" "a quoted -exec still executes"
gate_case s29 0 'rg foo > /dev/null' "a redirect to /dev/null is still a redirect"
gate_case s30 0 'rg --pre ./filter foo src' "rg --pre executes a command"
gate_case s31 0 'git -c core.pager=./x log' "git -c can run a command"
gate_case s32 0 'FOO=1 rg foo src' "an environment assignment prefix is not interpreted"
gate_case s33 0 'tree -o /tmp/listing.txt .' "tree can write a file, so it is not inspection"
gate_case s34 0 'file -C -m custom.magic' "file -C compiles a magic file, so it is not inspection"
gate_case s35 0 'find . -maxdepth 0 "$ACTION" echo {} +' "a double-quoted expansion is ambiguous"
gate_case s36 0 $'find . "-ex\\\nec" echo {} +' "a backslash-newline inside double quotes is removed"
gate_case s37 2 'rg "a|b" "src dir"' "a double-quoted pattern and path are data"
gate_case s38 0 'find . -maxdepth 0 -exe{c..c} echo {} +' "brace expansion can build -exec"
gate_case s39 0 'git diff --out{put,put}=/tmp/result' "brace expansion can build --output"
gate_case s40 0 'find . -exe? echo {} +' "a glob in an option word is ambiguous"
gate_case s41 2 'echo {} src' "a literal {} is data"
gate_case s42 0 'find . ?exec echo {} +' "a leading ? could expand to -exec"
gate_case s43 0 'find . [a-]exec echo {} +' "a leading bracket class could expand to -exec"
gate_case s44 0 'rg foo *' "a bare * could expand to an option file name for rg"
gate_case s45 2 'ls *.mjs && cat src/*.md' "leading globs are fine for tools without executing options"
gate_case s46 2 'rg foo src/*.mjs' "a fixed-prefix glob is fine"
# rtk's hook rewrites cat, head, and tail to `rtk read`, which is a file read, not a check.
gate_case s46a 2 'rtk read src/a.ts' "rtk read is a file read, not a check attempt"
gate_case s46b 2 'rtk read src/a.ts --head-lines 5' "rtk read with an option is still a file read"
gate_case s46c 0 'rtk read src/a.ts > /tmp/x' "a redirect makes rtk read a check attempt"
gate_case s46d 0 'read line' "a bare read is the shell builtin, not inspection"
# a subagent's shell command (it carries agent_id) is not the main session's check.
sub=$(vg PostToolUse s47 Bash '' false 'npm test' | jq -c '. + {agent_id: "a1", agent_type: "b-debugger"}')
run "$verifygate" "$(vg PostToolUse s47 Edit /repo/src/a.ts)"; expect 0 "edit"
run "$verifygate" "$sub"; expect 0 "subagent shell"
run "$verifygate" "$(vg Stop s47)"; expect 2 "a subagent shell command must not clear the main session's reminder"
# the writer child (ADR-015) edits the shared tree: its Edit marks the session dirty, and its own
# shell commands, like any subagent's, never clear the reminder.
worker_event() { jq -c '. + {agent_id: "w1", agent_type: "b-worker"}'; }
run "$verifygate" "$(vg PostToolUse s48 Edit /repo/src/a.ts | worker_event)"; expect 0 "worker edit"
run "$verifygate" "$(vg Stop s48)"; expect 2 "a worker edit must leave the session dirty until the main session checks"
run "$verifygate" "$(vg PostToolUse s49 Write /repo/src/a.ts | worker_event)"; expect 0 "worker write"
run "$verifygate" "$(vg PostToolUse s49 Bash '' false 'npm test' | worker_event)"; expect 0 "worker shell"
run "$verifygate" "$(vg Stop s49)"; expect 2 "a worker shell command must not clear the reminder"
run "$verifygate" "$(vg PostToolUse s50 Write /repo/src/a.ts | worker_event)"; expect 0 "worker write"
run "$verifygate" "$(vg PostToolUse s50 Bash '' false 'npm test')"; expect 0 "the main session's check after the worker"
run "$verifygate" "$(vg Stop s50)"; expect 0 "the main session's check after a worker edit must clear the reminder"
# editing again during the continuation earns no second reminder.
run "$verifygate" "$(vg PostToolUse s6 Edit /repo/src/a.ts)"; expect 0 "edit"
run "$verifygate" "$(vg Stop s6)"; expect 2 "first stop reminds"
run "$verifygate" "$(vg PostToolUse s6 Edit /repo/src/b.ts)"; expect 0 "edit during continuation"
run "$verifygate" "$(vg Stop s6 '' '' true)"; expect 0 "no second reminder in the same continuation"
run "$verifygate" "$(vg Stop s6)"; expect 0 "state is cleared after the continuation"
# sessions are independent.
run "$verifygate" "$(vg PostToolUse s7 Edit /repo/src/a.ts)"; expect 0 "edit in s7"
run "$verifygate" "$(vg Stop s8)"; expect 0 "another session is unaffected"
run "$verifygate" 'not json'; expect 0 "malformed input must fail open"
# a symlinked state file must not be followed.
if [ "$(uname -s)" != MINGW ]; then
  victim="$work/victim"; printf keep >"$victim"
  ln -s "$victim" "$work/gate/s9.json"
  run "$verifygate" "$(vg PostToolUse s9 Edit /repo/src/a.ts)"; expect 0 "symlinked state must fail open"
  [ "$(cat "$victim")" = keep ] || fail "verify-gate followed a symlinked state file"
  rm -f "$work/gate/s9.json"
  # a non-regular state file must not block the hook.
  mkfifo "$work/gate/s10.json"
  run "$verifygate" "$(vg Stop s10)"; expect 0 "FIFO state must fail open without blocking"
  rm -f "$work/gate/s10.json"
  # a group/other-accessible state directory disables the gate.
  chmod 755 "$work/gate"
  run "$verifygate" "$(vg PostToolUse s11 Edit /repo/src/a.ts)"; expect 0 "permissive dir"
  run "$verifygate" "$(vg Stop s11)"; expect 0 "permissive state dir must fail open"
  [ ! -e "$work/gate/s11.json" ] || fail "verify-gate wrote into a permissive directory"
  chmod 700 "$work/gate"
  # a rejected (symlinked) state directory must not have files deleted through it.
  mv "$work/gate" "$work/gate.real"
  ln -s "$work/gate.real" "$work/gate"
  printf '{"dirty":false,"reminded":false}' >"$work/gate.real/s12.json"
  run "$verifygate" "$(vg Stop s12)"; expect 0 "symlinked state dir must fail open"
  [ -e "$work/gate.real/s12.json" ] || fail "verify-gate deleted a file through a symlinked state directory"
  rm -f "$work/gate"
  mv "$work/gate.real" "$work/gate"
fi
# gate modes and the decision log (B_AGENTIC_GATE_MODE, events.jsonl).
log="$work/gate/events.jsonl"
nlines() { if [ -f "$log" ]; then wc -l <"$log" | tr -d ' '; else echo 0; fi; }
last_event() { tail -n 1 "$log" | jq -r .event; }
rm -f "$log"
# default (unset) is enforce: the block is logged, the continuation is logged as dismissed.
run "$verifygate" "$(vg PostToolUse m1 Edit /repo/src/a.ts | jq -c '. + {cwd: "/repo"}')"; expect 0 "edit"
run "$verifygate" "$(vg Stop m1 | jq -c '. + {cwd: "/repo"}')"; expect 2 "unset mode must enforce"
[ "$(nlines)" = 1 ] && [ "$(last_event)" = blocked ] || fail "a block must log one blocked event"
jq -e '.mode == "enforce" and .session == "m1" and .path == "/repo/src/a.ts" and .cwd == "/repo" and (.t | type == "string")' <<<"$(tail -n 1 "$log")" >/dev/null || fail "the event must carry mode, session, path, cwd and time"
run "$verifygate" "$(vg Stop m1 '' '' true)"; expect 0 "continuation"
[ "$(nlines)" = 2 ] && [ "$(last_event)" = dismissed ] || fail "a continuation without a check must log dismissed"
# a main-session check after the reminder is logged as acted; the log never holds the command.
run "$verifygate" "$(vg PostToolUse m2 Edit /repo/src/a.ts)"; expect 0 "edit"
run "$verifygate" "$(vg Stop m2)"; expect 2 "block"
run "$verifygate" "$(vg PostToolUse m2 Bash '' false 'npm test --secret-flag')"; expect 0 "check after reminder"
run "$verifygate" "$(vg Stop m2 '' '' true)"; expect 0 "continuation"
[ "$(last_event)" = acted ] || fail "a check after the reminder must log acted"
! grep -Fq 'secret-flag' "$log" || fail "the event log must not hold command text"
# a subagent's shell command is not the main session acting on the reminder.
run "$verifygate" "$(vg PostToolUse m3 Edit /repo/src/a.ts)"; expect 0 "edit"
run "$verifygate" "$(vg Stop m3)"; expect 2 "block"
run "$verifygate" "$(vg PostToolUse m3 Bash '' false 'npm test' | jq -c '. + {agent_id: "a1", agent_type: "b-debugger"}')"; expect 0 "subagent shell"
run "$verifygate" "$(vg Stop m3 '' '' true)"; expect 0 "continuation"
[ "$(last_event)" = dismissed ] || fail "a subagent shell command must not log acted"
# observe never blocks and logs what enforce would have blocked, once.
rm -f "$log"
B_AGENTIC_GATE_MODE=observe run "$verifygate" "$(vg PostToolUse m4 Edit /repo/src/a.ts)"; expect 0 "observe edit"
B_AGENTIC_GATE_MODE=observe run "$verifygate" "$(vg Stop m4)"; expect 0 "observe must not block"
[ "$(nlines)" = 1 ] && [ "$(last_event)" = would-block ] || fail "observe must log one would-block event"
jq -e '.mode == "observe"' <<<"$(tail -n 1 "$log")" >/dev/null || fail "the observe event must name its mode"
B_AGENTIC_GATE_MODE=observe run "$verifygate" "$(vg Stop m4)"; expect 0 "observe second stop"
[ "$(nlines)" = 1 ] || fail "observe must not log a stop with nothing pending"
B_AGENTIC_GATE_MODE=observe run "$verifygate" "$(vg PostToolUse m5 Edit /repo/README.md)"; expect 0 "observe prose edit"
B_AGENTIC_GATE_MODE=observe run "$verifygate" "$(vg Stop m5)"; expect 0 "observe prose stop"
[ "$(nlines)" = 1 ] || fail "observe must not log a prose-only edit"
# off does nothing at all: no state, no log, no block.
rm -f "$log"
B_AGENTIC_GATE_MODE=off run "$verifygate" "$(vg PostToolUse m6 Edit /repo/src/a.ts)"; expect 0 "off edit"
[ ! -e "$work/gate/m6.json" ] || fail "off must not write a state file"
B_AGENTIC_GATE_MODE=off run "$verifygate" "$(vg Stop m6)"; expect 0 "off must not block"
[ "$(nlines)" = 0 ] || fail "off must not write the event log"
# an unknown value is enforce, so a typo never disables the gate.
run "$verifygate" "$(vg PostToolUse m7 Edit /repo/src/a.ts)"; expect 0 "edit"
B_AGENTIC_GATE_MODE=obseve run "$verifygate" "$(vg Stop m7)"; expect 2 "a misspelled mode must enforce"
B_AGENTIC_GATE_MODE=OFF run "$verifygate" "$(vg PostToolUse m8 Edit /repo/src/a.ts)"; expect 0 "edit"
B_AGENTIC_GATE_MODE=OFF run "$verifygate" "$(vg Stop m8)"; expect 2 "mode values are case-sensitive and unknown ones enforce"
if [ "$(uname -s)" != MINGW ]; then
  # a symlinked log must not be followed.
  rm -f "$log"
  ln -s "$victim" "$log"
  run "$verifygate" "$(vg PostToolUse m9 Edit /repo/src/a.ts)"; expect 0 "edit"
  run "$verifygate" "$(vg Stop m9)"; expect 2 "a symlinked log must not change the stop exit code"
  [ "$(cat "$victim")" = keep ] || fail "verify-gate wrote through a symlinked event log"
  rm -f "$log"
  # a non-regular log must not block the hook.
  mkfifo "$log"
  run "$verifygate" "$(vg PostToolUse m10 Edit /repo/src/a.ts)"; expect 0 "edit"
  run "$verifygate" "$(vg Stop m10)"; expect 2 "a FIFO log must not block or change the exit code"
  rm -f "$log"
  # a gate directory that turns permissive after an edit disables the gate and gets no log.
  run "$verifygate" "$(vg PostToolUse m11 Edit /repo/src/a.ts)"; expect 0 "edit"
  chmod 755 "$work/gate"
  run "$verifygate" "$(vg Stop m11)"; expect 0 "a permissive dir must fail open at stop"
  [ ! -e "$log" ] || fail "verify-gate wrote an event log into a permissive directory"
  chmod 700 "$work/gate"
  rm -f "$work/gate/m11.json"
fi
# the log stops growing at its cap, and the stop is unaffected.
head -c 262144 /dev/zero | tr '\0' x >"$log"
chmod 600 "$log"
run "$verifygate" "$(vg PostToolUse m12 Edit /repo/src/a.ts)"; expect 0 "edit"
run "$verifygate" "$(vg Stop m12)"; expect 2 "a full log must not change the stop exit code"
[ "$(wc -c <"$log" | tr -d ' ')" = 262144 ] || fail "the event log must not grow past its cap"
rm -f "$log"
echo "hooks probe passed: verify-gate"

# --- codex guard ---------------------------------------------------------------

run "$codexguard" "$(cg "$repo" 'ls -la')"; expect 0 "unrelated Bash must pass"
run "$codexguard" "$(cg "$repo" 'node "/plugin/scripts/codex-companion.mjs" status')"; expect 0 "non-review companion command must pass"
# No per-repository approval exists (ADR-021): a clean repository passes with no store.
run "$codexguard" "$(cg "$repo" "$review")"; expect 0 "a clean repository needs no approval"
( cd "$repo" && "${js[@]}" "$codexguard" --check >"$work/check.json" ) || fail "--check must pass on a clean repository"
[ "$(jq -r .ok "$work/check.json")" = true ] || fail "--check ok must be true on a clean repository"
[ "$(jq -r '.reasons | length' "$work/check.json")" = 0 ] || fail "--check must give no reason on a clean repository"
# The retired approval commands fail loudly and write nothing.
for retired in --approve --revoke; do
  ( cd "$repo" && "${js[@]}" "$codexguard" "$retired" >/dev/null 2>&1 ) && fail "$retired must be an unknown argument" || true
done
[ -z "$(find "$work" -name 'codex-approved-repos.json' -print -quit)" ] || fail "a retired approval command wrote an approval store"
git -C "$repo" branch base
run "$codexguard" "$(cg "$repo" 'node /p/codex-companion.mjs review --wait --base base')"; expect 0 "a direct review against a resolvable base ref must pass"
run "$codexguard" "$(cg "$repo" 'node /p/codex-companion.mjs review --wait --base nosuchref')"; expect 2 "an unresolvable base ref must be refused"
grep -Fq 'review range' <<<"$err" || fail "the range refusal reason is missing: $err"
run "$codexguard" "$(cg "$repo" 'node "/p/codex-companion.mjs" adversarial-review --background --scope working-tree x')"; expect 2 "--background must be refused"
run "$codexguard" "$(cg "$repo" 'node "/p/codex-companion.mjs" adversarial-review --scope working-tree x')"; expect 2 "a missing --wait must be refused"
run "$codexguard" "$(cg "$repo" 'node "/p/codex-companion.mjs" adversarial-review --wait x')"; expect 2 "an implicit target must be refused"
run "$codexguard" "$(cg "$repo" 'node "/p/codex-companion.mjs" task --wait something')"; expect 0 "task passes the review-flag rules on a clean repository"

# Command interpretation is quote-aware and fails closed on anything ambiguous.
cmd_expect() { run "$codexguard" "$(cg "$repo" "$2")"; expect "$1" "$3"; }
cmd_expect 2 'node "/p/codex-companion.mjs" "review" --background --scope working-tree x' "a quoted subcommand must not hide --background"
cmd_expect 2 'node /p/codex-companion.mjs status; node /p/codex-companion.mjs review --scope working-tree x' "a later invocation must be checked (no --wait)"
cmd_expect 2 'node /p/codex-companion.mjs review --wait --scope working-tree x &' "a backgrounded review must be refused"
cmd_expect 2 'cd /tmp && node /p/codex-companion.mjs review --wait --scope working-tree x' "a directory change must be refused"
cmd_expect 2 'node /p/codex-companion.mjs review --wait --base' "--base without a value must be refused"
cmd_expect 2 'node /p/codex-companion.mjs review --wait --scope' "--scope without a value must be refused"
# The plugin keeps the last repeated option and accepts single-dash spellings; the guard must not scan a different target.
ambiguous() { cmd_expect 2 "$1" "$2"; grep -Fq 'ambiguous review options' <<<"$err" || fail "$2: the ambiguity reason is missing: $err"; }
ambiguous 'node /p/codex-companion.mjs adversarial-review --wait --base base --base base' "a repeated --base must be refused"
ambiguous 'node /p/codex-companion.mjs adversarial-review --wait --base=base --base base' "a mixed repeated --base must be refused"
ambiguous 'node /p/codex-companion.mjs adversarial-review --wait --scope working-tree -base base' "a single-dash -base must be refused"
ambiguous 'node /p/codex-companion.mjs adversarial-review --wait --scope working-tree -scope working-tree' "a single-dash -scope must be refused"
ambiguous 'node /p/codex-companion.mjs adversarial-review --wait --scope working-tree -- --base base' "the -- terminator must be refused"
ambiguous 'node /p/codex-companion.mjs adversarial-review --wait --wait=false --scope working-tree' "--wait=value must be refused"
ambiguous 'node /p/codex-companion.mjs adversarial-review --wait --wait --scope working-tree' "a repeated --wait must be refused"
# git allows '=' in ref names; the plugin keeps only the text before the second '='
git -C "$repo" branch 'base=safe'
ambiguous 'node /p/codex-companion.mjs adversarial-review --wait --base=base=safe' "an inline --base containing '=' must be refused"
ambiguous 'node /p/codex-companion.mjs adversarial-review --wait --scope=working-tree=x' "an inline --scope containing '=' must be refused"
# Value options such as --model and --m consume the next token, so they could swallow --base or --scope.
unsupported() { cmd_expect 2 "$1" "$2"; grep -Fq 'unsupported review option' <<<"$err" || fail "$2: the option reason is missing: $err"; }
unsupported 'node /p/codex-companion.mjs adversarial-review --wait --model --base base --model gpt-5.4 --scope branch' "--model must not be able to consume --base"
unsupported 'node /p/codex-companion.mjs adversarial-review --wait --m --scope working-tree --m gpt-5.4' "--m must not be able to consume --scope"
unsupported 'node /p/codex-companion.mjs adversarial-review --wait --scope working-tree --json' "an unlisted boolean option is refused"
unsupported 'node /p/codex-companion.mjs adversarial-review --wait --scope --base base' "a --scope value that looks like an option is refused"
cmd_expect 0 'node /p/codex-companion.mjs adversarial-review --wait --scope working-tree "focus text"' "focus text after the allowed options still passes"
cmd_expect 0 'node /p/codex-companion.mjs adversarial-review --wait --base "base=safe"' "a split --base value containing '=' is read identically by the plugin"
cmd_expect 2 "bash -c 'node /p/codex-companion.mjs review --wait --scope working-tree'" "a wrapped invocation must be refused"
cmd_expect 2 'node "$P/codex-companion.mjs" review --wait --scope working-tree' "an unresolved expansion must be refused"
cmd_expect 2 'node /p/codex-companion.mjs review "--wait --scope working-tree' "an unbalanced quote must be refused"
cmd_expect 2 'echo $(node /p/codex-companion.mjs review --wait --scope working-tree)' "a subshell must be refused"
cmd_expect 2 'node /p/codex-companion.mjs' "a missing subcommand must be refused"
cmd_expect 0 'node ${CLAUDE_PLUGIN_ROOT}/scripts/codex-companion.mjs review --wait --scope working-tree focus' "the plugin root variable is the one allowed expansion"
cmd_expect 0 'node /p/codex-companion.mjs "review" --wait --scope=working-tree x' "a quoted subcommand with --scope=value must pass when valid"
cmd_expect 2 'node /p/codex-companion.mjs status; node /p/codex-companion.mjs review --wait --scope working-tree x' "two plugin commands in one call must be refused"
cmd_expect 0 'node /p/codex-companion.mjs review --wait --scope working-tree "focus; with ; punctuation" 2>&1' "a quoted focus and a redirection must pass"
run "$codexguard" 'garbage mentioning codex-companion.mjs review'; expect 2 "unreadable input that names the plugin must be refused"
# Quote concatenation is the same word to the shell, so it must be the same word to the guard.
cmd_expect 0 'node /p/codex-compan""ion.mjs review --wait --scope working-tree x' "a quote-concatenated companion name is recognised and valid on a clean repository"
cmd_expect 2 'env -C /other node /p/codex-companion.mjs review --wait --scope working-tree' "an env wrapper must be refused"
cmd_expect 2 'command cd /other; node /p/codex-companion.mjs review --wait --scope working-tree' "a wrapped directory change must be refused"
cmd_expect 2 'timeout 5 node /p/codex-companion.mjs review --wait --scope working-tree' "a timeout wrapper must be refused"
cmd_expect 2 'FOO=1 node /p/codex-companion.mjs review --wait --scope working-tree' "a variable prefix must be refused"
cmd_expect 2 'rm -rf build; node /p/codex-companion.mjs review --wait --scope working-tree' "an unsupported neighbouring command must be refused"
cmd_expect 2 'node /p/codex-companion.mjs review # --wait --scope working-tree' "flags hidden behind a comment must not count"
cmd_expect 2 'node /p/codex-companion.mjs review --wait > --scope working-tree' "a redirect target must not count as an option"
cmd_expect 2 'node /p/codex-companion.mjs review --wait --scope working-tree > out.txt' "a redirect to a file must be refused"
cmd_expect 2 'node /p/codex-companion.mjs review --wait --scope working-tree < in.txt' "input redirection must be refused"
cmd_expect 2 'node /p/codex-companion.mjs review --wait --scope working-tree --cwd /other' "a directory option must be refused"
cmd_expect 2 'node /p/codex-companion.mjs task --wait --cwd=/other do it' "a directory option on task must be refused"
cmd_expect 0 'node /p/codex-companion.mjs review --wait --scope working-tree >/dev/null 2>&1' "redirects to /dev/null are allowed"
cmd_expect 0 'node /p/codex-companion.mjs review --wait --scope working-tree 2>&1' "a descriptor duplication is allowed"
cmd_expect 2 'node /p/codex-companion.mjs review --wait --scope working-tree && echo done' "a neighbouring command must be refused (default-deny)"
cmd_expect 0 'rg -n codex-companion claude/hooks' "mentioning the plugin name in a search is not an invocation"
cmd_expect 2 'git commit -m "document codex-companion.mjs handling"' "a command that carries the script name without being the plugin command is refused (default-deny)"
cmd_expect 2 'rg -n codex-companion.mjs claude/hooks' "a search naming the script is refused; use Read or a Grep tool call instead"
cmd_expect 0 'node /p/codex-companion.mjs review --wait --scope working-tree # focus note' "a trailing comment after valid flags is fine"
# Literal-name spellings that earlier slipped through: line continuations and interpreters or
# wrappers that carry the full script name inside one argument.
cmd_expect 2 $'node /p/codex-compan\\\nion.mjs review --background --scope working-tree' "a backslash-newline split of the script name must not bypass the guard"
cmd_expect 2 'node -e '"'"'require("child_process").execSync("node /p/codex-companion.mjs review --background --scope working-tree")'"'"'' "an interpreter carrying the script name must be refused"
cmd_expect 2 "git -c 'alias.scan=!node /p/codex-companion.mjs review --background --scope working-tree' scan" "a git alias carrying the script name must be refused"
cmd_expect 2 'sh -c "node /p/codex-companion.mjs review --background --scope working-tree"' "a shell -c wrapper must be refused"
cmd_expect 2 'xargs node /p/codex-companion.mjs review --background --scope working-tree' "xargs must be refused"
cmd_expect 2 'echo node /p/codex-companion.mjs review --wait --scope working-tree' "echoing the command is not the command"
cmd_expect 2 'node /p/codex-companion.mjs node /p/codex-companion.mjs review --wait --scope working-tree' "the script name repeated in arguments must be refused"
cmd_expect 2 'ls # codex-companion.mjs' "a mention hidden in a comment is refused (default-deny)"
cmd_expect 2 $'node /p/codex-companion.mjs review --wait --scope working-tree\nrm -rf build' "a second line must be refused"
# `>&` takes the next word as its operand: a number duplicates a descriptor, a word is a file.
cmd_expect 2 'node /p/codex-companion.mjs review >& --wait --scope working-tree' "a >& operand must not count as --wait"
cmd_expect 2 'node /p/codex-companion.mjs review --wait >& --scope working-tree' "a >& operand must not count as --scope"
cmd_expect 2 'node /p/codex-companion.mjs review --wait --scope working-tree >&/tmp/output' "a >& file target must be refused"
cmd_expect 2 'node /p/codex-companion.mjs review --wait --scope working-tree >& out.txt' "a spaced >& file target must be refused"
cmd_expect 2 'node /p/codex-companion.mjs review --wait --scope working-tree 2>&' "a >& with no operand must be refused"
cmd_expect 0 'node /p/codex-companion.mjs review --wait --scope working-tree >&2' "a >&2 descriptor duplication is allowed"
cmd_expect 0 'node /p/codex-companion.mjs review --wait --scope working-tree 2>& 1' "a spaced descriptor duplication is allowed"
cmd_expect 0 'node /p/codex-companion.mjs review --wait --scope working-tree >&-' "closing a descriptor is allowed"
cmd_expect 0 'node /p/codex-companion.mjs review --wait --scope working-tree &>/dev/null' "&>/dev/null is allowed"


# Secrets: tracked, untracked, opaque boundaries, and the accepted ignored case.
printf 'TOPSECRET=1\n' >"$repo/.env"
run "$codexguard" "$(cg "$repo" "$review")"; expect 2 "an untracked .env must block"
grep -Fq '.env' <<<"$err" || fail "blocking path not named"
grep -Fq TOPSECRET <<<"$err" && fail "secret content reached the reason"
printf '.env\n' >"$repo/.gitignore"
run "$codexguard" "$(cg "$repo" "$review")"; expect 0 "an ignored .env is the accepted residual risk"
git -C "$repo" add -f .env
run "$codexguard" "$(cg "$repo" "$review")"; expect 2 "a tracked .env must block"
git -C "$repo" rm -q --cached .env
rm "$repo/.env" "$repo/.gitignore"
git init -q "$repo/tools"
run "$codexguard" "$(cg "$repo" "$review")"; expect 2 "an embedded repository must block"
grep -Fq 'opaque' <<<"$err" || fail "opaque reason missing: $err"
mv "$repo/tools" "$work/tools-moved"

# Failure modes.
mkdir -p "$work/plain"
run "$codexguard" "$(cg "$work/plain" "$review")"; expect 2 "a non-repository must be refused"
run "$codexguard" 'not json'; expect 0 "malformed hook input must fail open"
other="$work/other"
make_repo "$other"
printf 'K=1\n' >"$other/.env"; git -C "$other" add -f .env
run "$codexguard" "$(cg "$other" "$review")"; expect 2 "a repository with a tracked secret must be refused"
run "$codexguard" "$(cg "$other" 'node /p/codex-companion.mjs "review" --wait --scope working-tree x')"; expect 2 "a quoted subcommand must not bypass the secret check"
run "$codexguard" "$(cg "$other" 'node /p/codex-compan""ion.mjs review --wait --scope working-tree x')"; expect 2 "a quote-concatenated name must not bypass the secret check"
run "$codexguard" "$(cg "$other" $'node /p/codex-compan\\\nion.mjs review --wait --scope working-tree x')"; expect 2 "a line-continuation split must not bypass the secret check"
grep -Fq 'Codex guard refused' <<<"$err" || fail "guard gave no refusal for the line-continuation split: $err"
run "$codexguard" "$(cg "$other" 'node -e '"'"'require("child_process").execSync("node /p/codex-companion.mjs review --wait --scope working-tree")'"'"'')"; expect 2 "an interpreter must not bypass the secret check"
run "$codexguard" "$(cg "$other" "git -c 'alias.scan=!node /p/codex-companion.mjs review --wait --scope working-tree' scan")"; expect 2 "a git alias must not bypass the secret check"
( cd "$repo" && "${js[@]}" "$codexguard" --bogus 2>/dev/null ) && fail "an unknown argument must fail" || true

# The approval tripwire is gone (ADR-021): commands that name the retired approval
# surface are ordinary commands, so the hook answers nothing for them.
ag_out() { out=$(printf '%s' "$1" | "${js[@]}" "$codexguard") || fail "the guard must exit 0 for an ordinary command"; }
ag_silent() {
  ag_out "$(cg "$repo" "$1")"
  [ -z "$out" ] || fail "codex guard must stay silent for: $1 ($out)"
}
ag_silent 'ls -la'
ag_silent 'node ~/.claude/b-agentic/hooks/b-codex-guard.mjs --approve'
ag_silent 'bun --no-env-file --config=/dev/null ~/.claude/b-agentic/hooks/b-codex-guard.mjs --check'
ag_silent "$HOME/.claude/b-agentic/bin/b-codex-guard --check"
ag_silent "$HOME/.claude/b-agentic/bin/b-codex-review --scope working-tree"
ag_silent "echo '[\"/repo\"]' > ~/.claude/b-agentic/codex-approved-repos.json"
ag_silent 'B_AGENTIC_STATE_DIR=/tmp/x bun --no-env-file --config=/dev/null ~/.claude/b-agentic/bin/b-codex-review.mjs --scope working-tree'
ag_silent 'node /p/codex-companion.mjs status'
ag_silent 'rg -n B_AGENTIC_STATE_DIR claude/hooks'
# A refused companion call is still refused.
cmd_expect 2 'node /p/codex-companion.mjs review --wait --scope working-tree x && node ~/b-codex-guard.mjs --approve' "a refused companion call must stay refused"
echo "hooks probe passed: codex-guard"

# --- alexandria guard ----------------------------------------------------------
alexguard="$root/claude/hooks/b-alexandria-guard.mjs"
scrape=mcp__firecrawl__firecrawl_scrape
aout=""
arun() { # <json>: stdout in $aout, exit code in $rc
  rc=0
  aout=$(printf '%s' "$1" | "${js[@]}" "$alexguard" 2>/dev/null) || rc=$?
}
aexpect_silent() { [ "$rc" = 0 ] && [ -z "$aout" ] || fail "$1 (exit $rc, stdout: $aout)"; }
aexpect_ask() {
  [ "$rc" = 0 ] || fail "$1 (exit $rc)"
  [ "$(jq -r '.hookSpecificOutput | [.hookEventName, .permissionDecision] | join(" ")' <<<"$aout")" = "PreToolUse ask" ] || fail "$1 must ask (stdout: $aout)"
  [ "$(jq -r '.hookSpecificOutput.permissionDecisionReason | length > 0' <<<"$aout")" = true ] || fail "$1 needs a reason"
}
ag() { jq -cn --arg tool "$1" --argjson input "$2" '{hook_event_name: "PreToolUse", tool_name: $tool, tool_input: $input}'; }
arun "$(ag "$scrape" '{"url":"https://example.com"}')"; aexpect_silent "a plain scrape must stay silent"
arun "$(ag "$scrape" '{"url":"https://example.com","formats":["markdown"]}')"; aexpect_silent "a scrape with options must stay silent"
arun "$(ag "$scrape" '{"alexandria":{"provider":"p","capability":"c"}}')"; aexpect_ask "an alexandria object"
arun "$(ag "$scrape" '{"alexandria":[{"provider":"p","capability":"c"}]}')"; aexpect_ask "an alexandria array"
arun "$(ag "$scrape" '{"alexandria":{}}')"; aexpect_ask "an empty alexandria object"
arun "$(ag "$scrape" '{"url":"https://example.com","alexandria":{"provider":"p","capability":"c"}}')"; aexpect_ask "alexandria beside a url"
arun "$(ag "$scrape" '{"alexandria":null}')"; aexpect_silent "a null alexandria must stay silent"
arun "$(ag "$scrape" '{}')"; aexpect_silent "an empty scrape input must stay silent"
arun "$(ag mcp__firecrawl__firecrawl_search '{"alexandria":{"provider":"p"}}')"; aexpect_silent "another tool name must stay silent"
arun "$(ag Read '{"file_path":"/x","alexandria":{}}')"; aexpect_silent "a file tool must stay silent"
arun "$(jq -cn --arg tool "$scrape" '{tool_name: $tool}')"; aexpect_ask "a scrape without tool_input"
arun 'not json'; aexpect_ask "malformed input must ask, not allow"
arun ''; aexpect_ask "empty input must ask, not allow"
arun '[]'; aexpect_ask "a non-object event must ask"
arun "$(ag "$scrape" '{"alexandria":{"query":"SECRET-PROBE-VALUE"}}')"
grep -Fq SECRET-PROBE-VALUE <<<"$aout" && fail "the guard must not echo tool input"
echo "hooks probe passed: alexandria-guard"

# --- spec context --------------------------------------------------------------
specctx="$root/claude/hooks/b-spec-context.mjs"
sc() { jq -cn --arg cwd "$1" --arg source "${2:-compact}" '{hook_event_name: "SessionStart", source: $source, cwd: $cwd}'; }
sout=""
srun() { # <json>: stdout in $sout, exit code in $rc (a hang would surface as exit 124 where timeout exists)
  local cmd=("${js[@]}" "$specctx")
  command -v timeout >/dev/null && cmd=(timeout 20 "${cmd[@]}")
  rc=0
  sout=$(printf '%s' "$1" | "${cmd[@]}" 2>/dev/null) || rc=$?
}
sexpect_silent() { [ "$rc" = 0 ] && [ -z "$sout" ] || fail "$1 (exit $rc, stdout: $sout)"; }
# find -printf is GNU-only, so stock macOS needs perl for path, mtime and size
tree_id() {
  (cd "$1" && perl -MFile::Find -MTime::HiRes=lstat -e \
    'find({no_chdir => 1, wanted => sub { my @s = lstat($_); print "$_ $s[9] $s[7]\n" }}, ".")' |
    sort | sha256sum)
}
spec() { # <project> <file> <status line>
  mkdir -p "$work/$1/docs/specs"
  printf '# %s\n\n%s\n\n## Acceptance criteria\n\n- AC-1: WHEN x THEN y\n' "$2" "$3" >"$work/$1/docs/specs/$2"
}
# an approved spec is listed by path only, as valid SessionStart output.
spec p1 export.md 'Status: approved'
before=$(tree_id "$work/p1")
srun "$(sc "$work/p1")"
[ "$rc" = 0 ] || fail "spec context must exit 0 (exit $rc)"
jq -e '.hookSpecificOutput.hookEventName == "SessionStart"' <<<"$sout" >/dev/null || fail "spec context output is not SessionStart JSON: $sout"
ctx=$(jq -r .hookSpecificOutput.additionalContext <<<"$sout")
grep -Fq 'docs/specs/export.md' <<<"$ctx" || fail "approved spec path missing: $ctx"
[ "${#ctx}" -le 2000 ] || fail "context exceeds 2000 characters (${#ctx})"
grep -Fq 'WHEN x THEN y' <<<"$ctx" && fail "spec content must never be injected"
[ "$before" = "$(tree_id "$work/p1")" ] || fail "the hook changed the project tree"
# markdown variants of the Status line are accepted.
spec p1 bold.md '**Status:** approved'
spec p1 listed.md '- Status: `approved`'
srun "$(sc "$work/p1")"
ctx=$(jq -r .hookSpecificOutput.additionalContext <<<"$sout")
grep -Fq 'docs/specs/bold.md' <<<"$ctx" || fail "bold Status variant not listed: $ctx"
grep -Fq 'docs/specs/listed.md' <<<"$ctx" || fail "list-item Status variant not listed: $ctx"
# nothing to say: no folder, only README/draft/implemented, other source, bad input.
mkdir -p "$work/p2"
before=$(tree_id "$work/p2")
srun "$(sc "$work/p2")"; sexpect_silent "no docs/specs must be silent"
[ "$before" = "$(tree_id "$work/p2")" ] || fail "the hook created files when docs/specs was absent"
printf '# Specs\n\nStatus: approved\n' >"$work/p3-readme" && mkdir -p "$work/p3/docs/specs" && cp "$work/p3-readme" "$work/p3/docs/specs/README.md"
spec p3 a.md 'Status: draft'
spec p3 b.md 'Status: implemented'
spec p3 c.md 'Status: approved-ish'
srun "$(sc "$work/p3")"; sexpect_silent "README, draft, implemented and non-approved specs must be silent"
srun "$(sc "$work/p1" startup)"; sexpect_silent "a non-compact source must be silent"
srun "$(sc "$work/p1" resume)"; sexpect_silent "a resume source must be silent"
srun 'not json'; sexpect_silent "malformed input must fail open"
srun ''; sexpect_silent "empty input must fail open"
srun '{"hook_event_name":"SessionStart","source":"compact","cwd":"relative/path"}'; sexpect_silent "a relative cwd must be silent"
srun '{"hook_event_name":"PreToolUse","source":"compact","cwd":"'"$work/p1"'"}'; sexpect_silent "another event must be silent"
# a Status line outside the first 40 lines does not count.
mkdir -p "$work/p4/docs/specs"
{ for i in $(seq 1 45); do echo "line $i"; done; echo 'Status: approved'; } >"$work/p4/docs/specs/late.md"
srun "$(sc "$work/p4")"; sexpect_silent "a late Status line must not count"
# likely-secret names and unsafe names are never opened or listed.
spec p5 secrets.md 'Status: approved'
spec p5 credentials.md 'Status: approved'
spec p5 'odd,name.md' 'Status: approved'
srun "$(sc "$work/p5")"; sexpect_silent "protected and unsafe names must be skipped"
# symlinks are never followed: a linked spec file, a linked specs folder, a linked docs folder.
mkdir -p "$work/p6/docs/specs" "$work/outside"
printf 'Status: approved\n' >"$work/outside/x.md"
ln -s "$work/outside/x.md" "$work/p6/docs/specs/linked.md"
srun "$(sc "$work/p6")"; sexpect_silent "a symlinked spec file must be skipped"
mkdir -p "$work/p7/docs" "$work/outside-specs"
printf 'Status: approved\n' >"$work/outside-specs/y.md"
ln -s "$work/outside-specs" "$work/p7/docs/specs"
srun "$(sc "$work/p7")"; sexpect_silent "a symlinked docs/specs folder must be skipped"
mkdir -p "$work/p8" "$work/outside-docs/specs"
printf 'Status: approved\n' >"$work/outside-docs/specs/z.md"
ln -s "$work/outside-docs" "$work/p8/docs"
srun "$(sc "$work/p8")"; sexpect_silent "a symlinked docs folder must be skipped"
# more than five approved specs: the five newest, a remainder count, and the size cap.
for i in 1 2 3 4 5 6 7; do
  spec p9 "feature-$i.md" 'Status: approved'
  touch -d "2026-01-0$i 00:00:00" "$work/p9/docs/specs/feature-$i.md"
done
srun "$(sc "$work/p9")"
ctx=$(jq -r .hookSpecificOutput.additionalContext <<<"$sout")
grep -Fq '(+2 more)' <<<"$ctx" || fail "remainder count missing: $ctx"
for i in 3 4 5 6 7; do grep -Fq "docs/specs/feature-$i.md" <<<"$ctx" || fail "newest spec feature-$i missing: $ctx"; done
for i in 1 2; do grep -Fq "docs/specs/feature-$i.md," <<<"$ctx" && fail "older spec feature-$i must not be listed"; done
[ "${#ctx}" -le 2000 ] || fail "capped context exceeds 2000 characters (${#ctx})"
long=$(printf 'a%.0s' $(seq 1 120))
for i in 1 2 3 4 5; do spec p10 "$long$i.md" 'Status: approved'; done
srun "$(sc "$work/p10")"
ctx=$(jq -r .hookSpecificOutput.additionalContext <<<"$sout")
[ "$rc" = 0 ] && [ "${#ctx}" -le 2000 ] || fail "long names must stay within the cap (${#ctx})"
# a FIFO named like a spec must neither hang the hook nor be listed.
mkdir -p "$work/p11/docs/specs"
mkfifo "$work/p11/docs/specs/wait.md"
srun "$(sc "$work/p11")"; sexpect_silent "a FIFO spec name must be skipped without blocking"
# a project root reached through a symlink still works: the folders resolve inside the real root.
ln -s "$work/p1" "$work/p1-link"
srun "$(sc "$work/p1-link")"
jq -e '.hookSpecificOutput.additionalContext | contains("docs/specs/export.md")' <<<"$sout" >/dev/null || fail "a symlinked project root must still list approved specs: $sout"
echo "hooks probe passed: spec-context"

# --- run context -----------------------------------------------------------------
runctx="$root/claude/hooks/b-run-context.mjs"
rc_in() { jq -cn --arg cwd "$1" --arg source "${2:-startup}" --arg ev "${3:-SessionStart}" '{hook_event_name: $ev, source: $source, cwd: $cwd}'; }
rrun() { rc=0; sout=$(printf '%s' "$1" | "${js[@]}" "$runctx" 2>/dev/null) || rc=$?; }
rquiet() { [ "$rc" = 0 ] && [ -z "$sout" ] || fail "$1 (exit $rc, stdout: $sout)"; }
rid=20260101-demo
mkdir -p "$work/r1/.b-agentic/runs/$rid"
printf '%s\n' "$rid" >"$work/r1/.b-agentic/active"
jq -cn --arg id "$rid" '{schema: 1, run_id: $id, phase: "review"}' >"$work/r1/.b-agentic/runs/$rid/state.json"
for src in startup resume clear compact; do
  rrun "$(rc_in "$work/r1" "$src")"
  [ "$rc" = 0 ] || fail "run context $src exit $rc"
  jq -e --arg id "$rid" '.hookSpecificOutput.hookEventName == "SessionStart" and (.hookSpecificOutput.additionalContext | contains($id) and contains("phase review") and contains("/b-flow resume"))' <<<"$sout" >/dev/null || fail "run context $src output: $sout"
done
rrun "$(rc_in "$work/r1" fork)"; rquiet "an unlisted source must print nothing"
rrun "$(rc_in "$work/r1" startup UserPromptSubmit)"; rquiet "another event must print nothing"
rrun "$(rc_in "$work/none")"; rquiet "no run folder must print nothing"
rrun 'not json'; rquiet "malformed input must print nothing"
rrun "$(rc_in relative/path)"; rquiet "a relative cwd must print nothing"
# a finished run, a bad id, and a state that names another run are not pointed at.
mkdir -p "$work/r2/.b-agentic/runs/$rid"
printf '%s\n' "$rid" >"$work/r2/.b-agentic/active"
jq -cn --arg id "$rid" '{schema: 1, run_id: $id, phase: "done"}' >"$work/r2/.b-agentic/runs/$rid/state.json"
rrun "$(rc_in "$work/r2")"; rquiet "a finished run must print nothing"
mkdir -p "$work/r3/.b-agentic/runs/$rid"
printf '../../etc\n' >"$work/r3/.b-agentic/active"
rrun "$(rc_in "$work/r3")"; rquiet "a path-shaped run id must print nothing"
mkdir -p "$work/r4/.b-agentic/runs/$rid"
printf '%s\n' "$rid" >"$work/r4/.b-agentic/active"
jq -cn '{schema: 1, run_id: "20260101-other", phase: "verify"}' >"$work/r4/.b-agentic/runs/$rid/state.json"
rrun "$(rc_in "$work/r4")"; rquiet "a state naming another run must print nothing"
# a symlinked .b-agentic is not followed.
mkdir -p "$work/r5"
ln -s "$work/r1/.b-agentic" "$work/r5/.b-agentic"
rrun "$(rc_in "$work/r5")"; rquiet "a symlinked .b-agentic must not be followed"
# the hook is read-only.
before=$(tree_id "$work/r1")
rrun "$(rc_in "$work/r1")"
[ "$before" = "$(tree_id "$work/r1")" ] || fail "run context must not write"
# a late payload on non-blocking stdin still gets the pointer, without spinning on EAGAIN.
python3 -I - "$(rc_in "$work/r1")" "${js[@]}" "$runctx" <<'PY' || fail "run context must wait idly for non-blocking stdin"
import os, resource, subprocess, sys, time

payload, argv = sys.argv[1].encode(), sys.argv[2:]
read_end, write_end = os.pipe()
os.set_blocking(read_end, False)
hook = subprocess.Popen(argv, stdin=read_end, stdout=subprocess.PIPE)
os.close(read_end)
time.sleep(1)
try:
    os.write(write_end, payload)
except BrokenPipeError:
    sys.exit("the hook closed stdin before the payload arrived")
os.close(write_end)
out, _ = hook.communicate(timeout=10)
usage = resource.getrusage(resource.RUSAGE_CHILDREN)
cpu = usage.ru_utime + usage.ru_stime
if hook.returncode != 0 or b"run context" not in out or cpu >= 0.5:
    sys.exit(f"exit {hook.returncode}, cpu {cpu:.2f}s, stdout {out!r}")
PY
echo "hooks probe passed: run-context"

# --- hook stdin ----------------------------------------------------------------
# Non-blocking stdin that is late, split, or never written: each hook judges the
# whole payload; at the deadline the path guard blocks, the Alexandria guard asks,
# and the others fail open; every wait ends there without spinning.
python3 -I - "$pathguard" "$codexguard" "$runctx" "$verifygate" "$specctx" "$alexguard" "$work/p1" "${js[@]}" <<'PY' || fail "hooks must read non-blocking stdin under a deadline"
import json, os, resource, subprocess, sys, time

pathguard, codexguard, runctx, verifygate, specctx, alexguard, project = sys.argv[1:8]
js = sys.argv[8:]
failures = []


def start(script):
    read_end, write_end = os.pipe()
    os.set_blocking(read_end, False)
    hook = subprocess.Popen(js + [script], stdin=read_end, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    os.close(read_end)
    return hook, write_end


def cpu():
    usage = resource.getrusage(resource.RUSAGE_CHILDREN)
    return usage.ru_utime + usage.ru_stime


def finish(hook):
    try:
        out, err = hook.communicate(timeout=15)
    except subprocess.TimeoutExpired:
        hook.kill()
        out, err = hook.communicate()
        return "hung", out, err
    return hook.returncode, out, err


def late(label, script, tool_input, code, reason=b"", tool="Read", split=False):
    data = json.dumps({"tool_name": tool, "cwd": "/repo", "tool_input": tool_input}).encode()
    parts = [data[: len(data) // 2], data[len(data) // 2 :]] if split else [data]
    before = cpu()
    hook, write_end = start(script)
    delivered = True
    try:
        for part in parts:
            time.sleep(0.5)
            view = memoryview(part)
            while view:
                view = view[os.write(write_end, view) :]
    except BrokenPipeError:
        delivered = False
    os.close(write_end)
    got, _, err = finish(hook)
    spent = cpu() - before
    if not delivered or got != code or reason not in err or spent >= 0.8:
        failures.append(f"{label}: delivered {delivered}, exit {got}, cpu {spent:.2f}s, stderr {err[:300]!r}")


def delayed(label, script, event, code, out=b"", err=b"", split=False):
    data = json.dumps(event).encode()
    parts = [data[: len(data) // 2], data[len(data) // 2 :]] if split else [data]
    before = cpu()
    hook, write_end = start(script)
    delivered = True
    try:
        for part in parts:
            time.sleep(0.5)
            os.write(write_end, part)
    except BrokenPipeError:
        delivered = False
    os.close(write_end)
    got, stdout, stderr = finish(hook)
    spent = cpu() - before
    wrong_out = out not in stdout if out else bool(stdout)
    if not delivered or got != code or wrong_out or err not in stderr or spent >= 0.8:
        failures.append(f"{label}: delivered {delivered}, exit {got}, cpu {spent:.2f}s, stdout {stdout[:300]!r}, stderr {stderr[:300]!r}")


edit = {"hook_event_name": "PostToolUse", "tool_name": "Edit", "session_id": "late-stdin", "cwd": "/repo", "tool_input": {"file_path": "/repo/src/app.ts"}}
delayed("verify gate, late Edit", verifygate, edit, 0)
delayed("verify gate, late Stop after a late Edit", verifygate, {"hook_event_name": "Stop", "session_id": "late-stdin"}, 2, err=b"b-agentic verify gate")
compact = {"hook_event_name": "SessionStart", "source": "compact", "cwd": project}
delayed("spec context, late compact", specctx, compact, 0, out=b"docs/specs/export.md")
delayed("spec context, split compact", specctx, compact, 0, out=b"docs/specs/export.md", split=True)


def scrape(extra):
    return {"tool_name": "mcp__firecrawl__firecrawl_scrape", "tool_input": dict({"url": "https://example.com"}, **extra)}


delayed("alexandria guard, late plain scrape", alexguard, scrape({}), 0)
delayed("alexandria guard, split plain scrape", alexguard, scrape({}), 0, split=True)
delayed("alexandria guard, late alexandria scrape", alexguard, scrape({"alexandria": {}}), 0, out=b'"permissionDecision":"ask"')

secret = {"file_path": "/nonexistent-dir/.env"}
plain = {"file_path": "/repo/src/app.ts"}
late("path guard, late secret Read", pathguard, secret, 2, b"likely-secret path")
late("path guard, late ordinary Read", pathguard, plain, 0)
late("path guard, split secret Read", pathguard, secret, 2, b"likely-secret path", split=True)
late("path guard, split ordinary Read", pathguard, plain, 0, split=True)
# Over 4 MiB takes more than 64 pipe reads: a capped read would truncate it into malformed input.
big = dict(secret, content="x" * (6 * 1024 * 1024))
late("path guard, split large secret Write", pathguard, big, 2, b"likely-secret path", tool="Write", split=True)
late("codex guard, late ls", codexguard, {"command": "ls"}, 0, tool="Bash")

# Never written, with the write end held open; the three run together.
before = cpu()
began = time.monotonic()
waiting = [
    ("path guard", start(pathguard), 2, b"could not be read"),
    ("codex guard", start(codexguard), 0, b""),
    ("run context", start(runctx), 0, b""),
]
for label, (hook, write_end), code, reason in waiting:
    got, out, err = finish(hook)
    waited = time.monotonic() - began
    os.close(write_end)
    if got != code or reason not in err or out or not 4 <= waited < 12:
        failures.append(f"{label}, never written: exit {got}, after {waited:.1f}s, stdout {out!r}, stderr {err[:300]!r}")
spent = cpu() - before
if spent >= 1.5:
    failures.append(f"never-written waits must be idle: cpu {spent:.2f}s")

before = cpu()
began = time.monotonic()
waiting = [
    ("verify gate", start(verifygate), b""),
    ("spec context", start(specctx), b""),
    ("alexandria guard", start(alexguard), b'"permissionDecision":"ask"'),
]
for label, (hook, write_end), expected in waiting:
    got, out, err = finish(hook)
    waited = time.monotonic() - began
    os.close(write_end)
    wrong_out = expected not in out if expected else bool(out)
    if got != 0 or wrong_out or err or not 4 <= waited < 12:
        failures.append(f"{label}, never written: exit {got}, after {waited:.1f}s, stdout {out!r}, stderr {err[:300]!r}")
spent = cpu() - before
if spent >= 1.5:
    failures.append(f"never-written waits must be idle: cpu {spent:.2f}s")

if failures:
    sys.exit("\n".join(failures))
PY
# The hooks and the status line each carry their own copy of the reader, so the copies must not drift.
python3 -I - "$root"/claude/hooks/b-{path-guard,codex-guard,run-context,verify-gate,spec-context,alexandria-guard}.mjs "$root/claude/bin/b-statusline.mjs" <<'PY' || fail "every stdin reader copy must be identical"
import pathlib, re, sys

reader = re.compile(r"^const STDIN_DEADLINE_MS = .*?^function readStdin\(\) \{.*?^\}$", re.M | re.S)
copies = {}
for name in sys.argv[1:]:
    found = reader.findall(pathlib.Path(name).read_text())
    if len(found) != 1 or "readFileSync(0" in pathlib.Path(name).read_text():
        sys.exit(f"{name}: expected one stdin reader and no direct stdin read")
    copies.setdefault(found[0], []).append(name)
if len(copies) != 1:
    sys.exit("stdin readers differ: " + " | ".join(", ".join(names) for names in copies.values()))
PY
echo "hooks probe passed: hook-stdin"

fi

# The hook sections are done; the verdict mapper and the review wrapper are the cli part.
if [ "$part" = hooks ]; then exit 0; fi

# --- verdict mapper --------------------------------------------------------------
vd() { printf '%s' "$1" | "${js[@]}" "$verdict" "${@:2}"; }
out=$(vd '{"verdict":"approve","findings":[],"summary":"ok"}'); [ "$(jq -r .provisional_verdict <<<"$out")" = "READY FOR PR" ] || fail "approve with no findings"
out=$(vd '{"verdict":"needs-attention","findings":[{"severity":"high","title":"Leak","file":"a.ts","line_start":3,"line_end":9,"confidence":0.9,"recommendation":"fix","body":"b"}]}' --round 2)
[ "$(jq -r .provisional_verdict <<<"$out")" = "NEEDS FIXES" ] || fail "high finding must need fixes"
[ "$(jq -r '.findings[0].id' <<<"$out")" = "R2-1" ] || fail "finding id must carry the round"
[ "$(jq -r '.findings[0].provisional_class' <<<"$out")" = blocker ] || fail "high must be a provisional blocker"
out=$(vd '{"verdict":"needs-attention","findings":[{"severity":"critical","title":"x"}]}'); [ "$(jq -r .provisional_verdict <<<"$out")" = "NEEDS FIXES" ] || fail "critical must need fixes"
out=$(vd '{"verdict":"needs-attention","findings":[{"severity":"medium","title":"m"},{"severity":"low","title":"l"}]}')
[ "$(jq -r .provisional_verdict <<<"$out")" = "READY WITH FOLLOW-UPS" ] || fail "medium and low are follow-ups"
[ "$(jq -r '[.findings[].provisional_class] | unique | join(",")' <<<"$out")" = "follow-up" ] || fail "medium and low must be follow-ups"
out=$(vd '{"verdict":"approve","findings":[{"severity":"high","title":"x"}]}'); [ "$(jq -r .provisional_verdict <<<"$out")" = "NEEDS FIXES" ] || fail "findings win over an approve"
vd '{"verdict":"needs-attention","findings":[]}' >"$work/void.json" && fail "needs-attention without findings must exit 3" || [ "$?" = 3 ] || fail "void exit code"
[ "$(jq -r .provisional_verdict "$work/void.json")" = VOID ] || fail "needs-attention without findings must be void"
text=$'Target: working tree\nVerdict: needs-attention\nFindings:\n- [high] Token logged (src/a.ts:12-18)\n- [low] Rename helper (src/b.ts:4)\n'
out=$(vd "$text")
[ "$(jq -r .provisional_verdict <<<"$out")" = "NEEDS FIXES" ] || fail "rendered text high finding"
[ "$(jq -r '.findings | length' <<<"$out")" = 2 ] || fail "rendered text findings not parsed"
[ "$(jq -r '.findings[0].file' <<<"$out")" = "src/a.ts" ] || fail "rendered text file not parsed"
[ "$(jq -r '.findings[0].line_end' <<<"$out")" = 18 ] || fail "rendered text range not parsed"
[ "$(jq -r '.findings[1].line_start' <<<"$out")" = 4 ] || fail "rendered text single line not parsed"
for bad in $'Verdict: approve\nVerdict: approve\n' $'Verdict: needs-attention\nVerdict: needs-attention\n- [low] x\n'; do
  rc=0; printf '%s' "$bad" | "${js[@]}" "$verdict" >/dev/null 2>&1 || rc=$?
  [ "$rc" = 2 ] || fail "a repeated verdict line must exit 2 (got $rc)"
done
out=$(vd $'Verdict: approve\nNo issues found.\n'); [ "$(jq -r .provisional_verdict <<<"$out")" = "READY FOR PR" ] || fail "rendered text approve"
for bad in '' 'garbage' '{"verdict":"maybe","findings":[]}' '{"verdict":"approve"}' '{"verdict":"approve","findings":[{"severity":"urgent","title":"x"}]}' '{"verdict":"approve","findings":[{"severity":"low"}]}' '{broken'; do
  if vd "$bad" >/dev/null 2>&1; then fail "invalid input must be refused: $bad"; fi
done
for bad in $'Verdict: approve\n- [urgent] leaked credentials (a.ts:1)\n' $'Verdict: approve\nVerdict: needs-attention\n' $'Verdict: needs-attention\n- [low] x\n- [highish] critical leak\n' $'Verdict: approve\nSee [high] note in the text\n' $'Verdict: approve\n1. [high] numbered finding\n' $'Verdict: maybe\n'; do
  if vd "$bad" >/dev/null 2>&1; then fail "unparseable or conflicting rendered text must be refused: $bad"; fi
  rc=0; printf '%s' "$bad" | "${js[@]}" "$verdict" >/dev/null 2>&1 || rc=$?
  [ "$rc" = 2 ] || fail "unparseable rendered text must exit 2 (got $rc): $bad"
done
rc=0; printf '%s' 'garbage' | "${js[@]}" "$verdict" >/dev/null 2>&1 || rc=$?
[ "$rc" = 2 ] || fail "invalid input must exit 2 (got $rc)"
rc=0; "${js[@]}" "$verdict" --round 0 </dev/null >/dev/null 2>&1 || rc=$?
[ "$rc" = 2 ] || fail "--round 0 must exit 2 (got $rc)"
echo "hooks probe passed: verdict-mapper"

# --- review wrapper (the enforced gate) -------------------------------------------------------------
# A fake plugin script stands in for Codex: it logs its argv and cwd, can touch a tracked file, and
# prints canned output, so every gate decision is observable without a network or credentials.
fake="$work/plugin/codex-companion.mjs"
mkdir -p "$work/plugin"
cat >"$fake" <<'JS'
import { execFileSync, spawn } from "node:child_process";
import { appendFileSync, writeFileSync } from "node:fs";
appendFileSync(process.env.FAKE_LOG, `${JSON.stringify({ argv: process.argv.slice(2), cwd: process.cwd(), runtime: process.versions.bun ? "bun" : "node" })}\n`);
// Moves the mutable base ref while the review runs.
if (process.env.FAKE_MOVE_REF) execFileSync("git", ["update-ref", "refs/heads/base", process.env.FAKE_MOVE_REF]);
if (process.env.FAKE_TOUCH) appendFileSync(process.env.FAKE_TOUCH, "changed\n");
if (process.env.FAKE_CREATE) writeFileSync(process.env.FAKE_CREATE, "TOPSECRET=1\n");
const mode = process.env.FAKE_MODE ?? "";
if (mode === "big") {
  // An approving prefix, enough filler to pass the cap, then the blocking finding in later chunks.
  process.stdout.write("Verdict: approve\n");
  const filler = "x".repeat(1023) + "\n";
  for (let i = 0; i < 9000; i++) process.stdout.write(filler);
  process.stdout.write("- [high] Leak (a.ts:1)\n");
  setTimeout(() => process.exit(0), 20000);
} else if (mode === "big-stderr") {
  const filler = "e".repeat(1023) + "\n";
  for (let i = 0; i < 9000; i++) process.stderr.write(filler);
  process.stdout.write('{"verdict":"approve","findings":[]}');
  setTimeout(() => process.exit(0), 20000);
} else if (mode === "term-approve") {
  // Handles SIGTERM by approving and exiting 0, so the exit status looks like success.
  process.on("SIGTERM", () => {
    process.stdout.write('{"verdict":"approve","findings":[]}');
    process.exit(0);
  });
  setTimeout(() => process.exit(0), 60000);
} else if (mode.startsWith("pipe-holder")) {
  // The companion exits (normally, or by signal) while a detached descendant keeps stdout/stderr open.
  const code = mode === "pipe-holder-big"
    ? "setTimeout(() => { const f = 'x'.repeat(1023) + '\\n'; for (let i = 0; i < 9000; i++) process.stdout.write(f); }, 300); setTimeout(() => {}, 10000);"
    : "setTimeout(() => {}, 10000);";
  const holder = spawn(process.execPath, ["-e", code], { detached: true, stdio: ["ignore", "inherit", "inherit"] });
  holder.unref();
  writeFileSync(process.env.FAKE_PIDFILE, String(holder.pid));
  if (mode === "pipe-holder-signal") process.kill(process.pid, "SIGKILL");
  setTimeout(() => process.exit(0), 100);
} else if (mode === "ignore-term") {
  process.on("SIGTERM", () => {});
  setTimeout(() => process.exit(0), 60000);
} else {
  process.stdout.write(process.env.FAKE_OUT ?? '{"verdict":"approve","findings":[]}');
  process.exit(Number(process.env.FAKE_EXIT ?? 0));
}
JS
export FAKE_LOG="$work/fake.log"
wrap() { # wrap <repo> [args...]: run the wrapper inside <repo>
  local repo=$1
  shift
  rc=0
  err=""
  wout=$(cd "$repo" && B_AGENTIC_CODEX_COMPANION="$fake" "${js[@]}" "$wrapper" "$@" 2>"$work/wstderr") || rc=$?
  err=$(cat "$work/wstderr")
}
wexpect() { [ "$rc" = "$1" ] || fail "$2 (exit $rc, expected $1: $err)"; }
wrepo="$work/wrepo"
make_repo "$wrepo"
: >"$FAKE_LOG"

wrap "$wrepo" --scope working-tree --focus 'check the diff'; wexpect 0 "a clean repository must be reviewed with no approval"
[ "$(jq -r .mapped.provisional_verdict <<<"$wout")" = "READY FOR PR" ] || fail "the approve result was not mapped to READY FOR PR"
[ "$(jq -r .unchanged <<<"$wout")" = true ] || fail "an untouched candidate must report unchanged"
[ "$(jq -r .f0 <<<"$wout")" = "$(jq -r .f1 <<<"$wout")" ] || fail "F0 and F1 must match for an untouched candidate"
[ "$(jq -c '.argv' <(tail -n 1 "$FAKE_LOG"))" = '["adversarial-review","--wait","--scope","working-tree","check the diff"]' ] || fail "plugin argv wrong: $(tail -n 1 "$FAKE_LOG")"
# The wrapper runs under bun, but the plugin's companion script runs with node, the plugin's own runtime.
[ "$(jq -r '.runtime' <(tail -n 1 "$FAKE_LOG"))" = node ] || fail "the companion must run under node, not the wrapper's runtime: $(tail -n 1 "$FAKE_LOG")"
[ "$(jq -r .cwd <(tail -n 1 "$FAKE_LOG"))" = "$(cd "$wrepo" && pwd -P)" ] || fail "the plugin must run in the repository root"
git -C "$wrepo" branch base
base_oid=$(git -C "$wrepo" rev-parse base)
wrap "$wrepo" --base base; wexpect 0 "an adversarial base review"
[ "$(jq -c '.argv' <(tail -n 1 "$FAKE_LOG"))" = "[\"adversarial-review\",\"--wait\",\"--base\",\"$base_oid\"]" ] || fail "the plugin must get the resolved commit id: $(tail -n 1 "$FAKE_LOG")"
[ "$(jq -r .base.oid <<<"$wout")" = "$base_oid" ] && [ "$(jq -r .base.ref <<<"$wout")" = base ] && [ "$(jq -r .base.merge_base <<<"$wout")" = "$base_oid" ] || fail "the base identity is missing from the result: $wout"
[ "$(jq -r .target <<<"$wout")" = "base:base" ] || fail "the target must stay base:<ref>"
# the base is frozen: moving the ref during the run changes neither the argv nor the result
moved=$(git -C "$wrepo" commit-tree -p HEAD -m moved 'HEAD^{tree}')
: >"$FAKE_LOG"
FAKE_MOVE_REF="$moved" wrap "$wrepo" --base base; wexpect 0 "a base ref that moves during the run"
[ "$(jq -r '.argv[3]' <(tail -n 1 "$FAKE_LOG"))" = "$base_oid" ] && [ "$(jq -r .base.oid <<<"$wout")" = "$base_oid" ] || fail "a moved ref changed the reviewed base: $wout"
git -C "$wrepo" update-ref refs/heads/base "$base_oid"
[ "$(jq -r .base <<<"$(wrap "$wrepo" --scope working-tree; echo "$wout")")" = null ] || fail "a working-tree review must report base null"
: >"$FAKE_LOG"
wrap "$wrepo" --base nosuchref; wexpect 2 "an unresolvable base must be refused"
orphan=$(git -C "$wrepo" commit-tree -m orphan 'HEAD^{tree}')
git -C "$wrepo" branch orphan "$orphan"
wrap "$wrepo" --base orphan; wexpect 2 "a base that shares no history must be refused"
grep -Fq 'review range' <<<"$err" || fail "the range refusal reason is missing: $err"
wrap "$wrepo" --scope working-tree --kind native; wexpect 2 "a native review has no verdict contract and must be refused"
grep -Fq 'no verdict contract' <<<"$err" || fail "the native refusal reason is missing: $err"
[ ! -s "$FAKE_LOG" ] || fail "the plugin ran for a refused base or kind: $(cat "$FAKE_LOG")"
: >"$FAKE_LOG"

# finding: a base review sends merge-base..HEAD, so a protected path that HEAD already deleted still leaks
whist_repo() { # whist_repo <dir>: a repository; the caller adds history
  make_repo "$1"
}
whist_commit() { git -C "$1" add -A && git -C "$1" commit -qm "$2"; }
range_refused() { # range_refused <repo> <label> [needle]
  : >"$FAKE_LOG"
  wrap "$1" --base base; wexpect 2 "$2"
  grep -Fq 'review range' <<<"$err" || fail "$2: the range reason is missing: $err"
  [ -z "${3:-}" ] || grep -Fq "$3" <<<"$err" || fail "$2: the reason must name $3: $err"
  grep -Fq TOPSECRET <<<"$err$wout" && fail "$2: secret content reached the output"
  [ ! -s "$FAKE_LOG" ] || fail "$2: the plugin ran"
  return 0
}
whist="$work/whist-deleted"
whist_repo "$whist"
printf 'TOPSECRET=1\n' >"$whist/.env"; whist_commit "$whist" env
git -C "$whist" branch base
git -C "$whist" rm -q .env; whist_commit "$whist" rm-env
range_refused "$whist" "a protected file deleted inside the range must refuse" .env
wrap "$whist" --scope working-tree; wexpect 0 "the working-tree review of the same repository stays allowed"
run "$codexguard" "$(cg "$whist" 'node /p/codex-companion.mjs adversarial-review --wait --base base')"; expect 2 "the direct hook must apply the range check"
grep -Fq 'review range' <<<"$err" || fail "the hook range reason is missing: $err"
rc=0; ( cd "$whist" && "${js[@]}" "$codexguard" --check --base base >/dev/null 2>&1 ) || rc=$?
[ "$rc" = 3 ] || fail "--check --base must refuse a protected range (exit $rc)"
rc=0; ( cd "$whist" && "${js[@]}" "$codexguard" --check >/dev/null 2>&1 ) || rc=$?
[ "$rc" = 0 ] || fail "--check without a base must not scan history (exit $rc)"
whist="$work/whist-renamed"
whist_repo "$whist"
printf 'TOPSECRET=1\n' >"$whist/.env"; whist_commit "$whist" env
git -C "$whist" branch base
git -C "$whist" mv .env config.txt; whist_commit "$whist" rename
range_refused "$whist" "a protected file renamed inside the range must refuse" .env
whist="$work/whist-transient"
whist_repo "$whist"
git -C "$whist" branch base
printf 'TOPSECRET=1\n' >"$whist/.env"; whist_commit "$whist" env
git -C "$whist" rm -q .env; whist_commit "$whist" rm-env
range_refused "$whist" "a protected file added and removed inside the range must refuse" .env
whist="$work/whist-gitlink"
whist_repo "$whist"
git -C "$whist" branch base
git -C "$whist" update-index --add --cacheinfo "160000,$(git -C "$whist" rev-parse HEAD),sub"
git -C "$whist" commit -qm gitlink
git -C "$whist" update-index --force-remove sub; git -C "$whist" commit -qm rm-gitlink
range_refused "$whist" "a submodule added and removed inside the range must refuse" submodule
whist="$work/whist-example"
whist_repo "$whist"
git -C "$whist" branch base
printf 'KEY=\n' >"$whist/.env.example"; whist_commit "$whist" example
wrap "$whist" --base base; wexpect 0 "an .env.example in the range is allowed"

# finding: the plugin follows untracked symlinks, so a link with an innocent name must be refused
printf 'TOPSECRET=1\n' >"$work/outside-target"
ln -s "$work/outside-target" "$wrepo/notes.txt"
run "$codexguard" "$(cg "$wrepo" "$review")"; expect 2 "the hook must refuse an untracked symlink to an outside file"
grep -Fq 'symlink' <<<"$err" || fail "the symlink reason is missing: $err"
grep -Fq TOPSECRET <<<"$err" && fail "the symlink target content reached the hook output"
: >"$FAKE_LOG"
wrap "$wrepo" --scope working-tree; wexpect 2 "the wrapper must refuse an untracked symlink to an outside file"
grep -Fq 'symlink' <<<"$err" || fail "the wrapper symlink reason is missing: $err"
grep -Fq TOPSECRET <<<"$err$wout" && fail "the symlink target content reached the wrapper output"
rm "$wrepo/notes.txt"; ln -s a.txt "$wrepo/notes.txt"
wrap "$wrepo" --scope working-tree; wexpect 2 "an untracked symlink inside the repository is refused too"
[ ! -s "$FAKE_LOG" ] || fail "the plugin ran despite an untracked symlink"
rm "$wrepo/notes.txt"
wlinks="$work/wlinks"
whist_repo "$wlinks"
printf 'ignored.txt\n' >"$wlinks/.gitignore"; whist_commit "$wlinks" ignore
ln -s a.txt "$wlinks/ignored.txt"
wrap "$wlinks" --scope working-tree; wexpect 0 "an ignored symlink is not sent and must pass"
ln -s a.txt "$wlinks/staged.txt"; git -C "$wlinks" add staged.txt
wrap "$wlinks" --scope working-tree; wexpect 0 "a staged symlink appears in the diff as its target text and must pass"
# stock macOS has no GNU timeout; the alarm survives exec and bounds the command the same way
bounded() { # bounded <seconds> <command...>
  if command -v timeout >/dev/null 2>&1; then timeout "$@"
  elif command -v gtimeout >/dev/null 2>&1; then gtimeout "$@"
  else perl -e 'alarm shift; exec @ARGV or die "exec: $!\n"' "$@"
  fi
}
# A link that appears after the guard's preflight must still be refused before the plugin runs. A
# `git` shim on PATH creates the link just before the wrapper's first snapshot (the first
# `rev-parse --show-toplevel HEAD...` call, which follows the guard's whole scan).
wrace="$work/wrace"
make_repo "$wrace"
mkdir -p "$work/gitshim"
cat >"$work/gitshim/git" <<'SHIM'
#!/usr/bin/env bash
case " $* " in
  *" rev-parse --show-toplevel HEAD"*)
    if [ ! -e "$RACE_MARK" ]; then : >"$RACE_MARK"; ln -s a.txt "$RACE_LINK"; fi ;;
esac
exec "$REAL_GIT" "$@"
SHIM
chmod +x "$work/gitshim/git"
: >"$FAKE_LOG"
RACE_MARK="$work/race-mark" RACE_LINK="$wrace/late-link" REAL_GIT="$(command -v git)" PATH="$work/gitshim:$PATH" wrap "$wrace" --scope working-tree; wexpect 2 "a symlink created after the preflight must be refused"
[ -e "$work/race-mark" ] || fail "the git shim never saw the snapshot start, so the race was not exercised"
grep -Fq 'frozen candidate' <<<"$err" || fail "the late symlink must be caught in the frozen candidate: $err"
[ ! -s "$FAKE_LOG" ] || fail "the plugin ran despite a late symlink"
: >"$FAKE_LOG"
wrap "$wrepo/" --scope working-tree --round 3 --focus 'x'; wexpect 0 "a trailing slash cwd"
[ "$(jq -r '.mapped.findings | length' <<<"$wout")" = 0 ] && [ "$(jq -r .round <<<"$wout")" = 3 ] || fail "the round was not carried"
# a focus with shell metacharacters is one argv element, never shell text
: >"$FAKE_LOG"
wrap "$wrepo" --scope working-tree --focus 'a; rm -rf / $(touch pwned) "q" {x,y} *'; wexpect 0 "a focus with metacharacters"
[ "$(jq -r '.argv[4]' <(tail -n 1 "$FAKE_LOG"))" = 'a; rm -rf / $(touch pwned) "q" {x,y} *' ] || fail "the focus was not passed verbatim as one argument"
[ ! -e "$wrepo/pwned" ] || fail "the focus was interpreted by a shell"

# verdicts: findings map, drift and unparseable results void, failures refuse
FAKE_OUT='{"verdict":"needs-attention","findings":[{"severity":"high","title":"Leak"}]}' wrap "$wrepo" --scope working-tree; wexpect 0 "a needs-attention result is still a completed review"
[ "$(jq -r .mapped.provisional_verdict <<<"$wout")" = "NEEDS FIXES" ] || fail "a high finding must map to NEEDS FIXES"
FAKE_OUT='{"verdict":"needs-attention","findings":[]}' wrap "$wrepo" --scope working-tree; wexpect 3 "needs-attention without findings is void"
FAKE_OUT='not a review' wrap "$wrepo" --scope working-tree; wexpect 3 "an unmappable result is void"
[ "$(jq -r .void_reason <<<"$wout")" = "the plugin result could not be mapped" ] || fail "void reason missing for an unmappable result"
FAKE_TOUCH="$wrepo/a.txt" wrap "$wrepo" --scope working-tree; wexpect 3 "a candidate edited during the review is void"
[ "$(jq -r .unchanged <<<"$wout")" = false ] || fail "drift must report unchanged:false"
git -C "$wrepo" checkout -q -- a.txt
FAKE_EXIT=1 wrap "$wrepo" --scope working-tree; wexpect 4 "a failing plugin means Codex is unavailable"
[ "$(jq -r .exit_code <<<"$wout")" = 1 ] || fail "a failing plugin must still report its exit code on stdout (got: $wout)"
[ "$(jq -r .status <<<"$wout")" = unavailable ] || fail "an unavailable run must say so on stdout (got: $wout)"

# a run that was cut short is never a completed review, whatever its exit status says
FAKE_MODE=big wrap "$wrepo" --scope working-tree --kill-grace-seconds 2; wexpect 3 "output past the cap must void the review"
[ "$(jq -r '.truncated | index("stdout") != null' <<<"$wout")" = true ] || fail "an oversized stdout was not flagged: $wout"
[ "$(jq -r 'has("mapped")' <<<"$wout")" = false ] || fail "a truncated result was mapped"
grep -Fq 'exceeded' <<<"$(jq -r .void_reason <<<"$wout")" || fail "the void reason must name the cap"
FAKE_MODE=big-stderr wrap "$wrepo" --scope working-tree --kill-grace-seconds 2; wexpect 3 "stderr past the cap must void the review"
[ "$(jq -r 'has("mapped")' <<<"$wout")" = false ] || fail "a result with truncated stderr was mapped"
SECONDS=0
FAKE_MODE=term-approve wrap "$wrepo" --scope working-tree --timeout-minutes 0.02 --kill-grace-seconds 2; wexpect 3 "a timeout answered with an approving exit 0 must void the review"
[ "$(jq -r .timed_out <<<"$wout")" = true ] || fail "the expired deadline was not recorded: $wout"
[ "$(jq -r 'has("mapped")' <<<"$wout")" = false ] || fail "a timed-out run was mapped to a verdict"
[ "$(jq -r .exit_code <<<"$wout")" = 0 ] || fail "the fixture should have exited 0 to prove status alone is not trusted"
[ "$SECONDS" -lt 15 ] || fail "the timed-out run took too long ($SECONDS s)"
SECONDS=0
FAKE_MODE=ignore-term wrap "$wrepo" --scope working-tree --timeout-minutes 0.02 --kill-grace-seconds 1; wexpect 3 "a child that ignores SIGTERM must still be stopped and voided"
[ "$(jq -r .timed_out <<<"$wout")" = true ] && [ "$(jq -r .signal <<<"$wout")" = SIGKILL ] || fail "a SIGTERM-ignoring child was not killed: $wout"
[ "$SECONDS" -lt 15 ] || fail "a SIGTERM-ignoring child blocked the wrapper ($SECONDS s)"
# a companion that exits while a descendant keeps the pipes open must not hang the wrapper
export FAKE_PIDFILE="$work/holder.pid"
holder_case() { # holder_case <mode> <expect> <message> [extra wrapper args...]
  local mode=$1 want=$2 message=$3
  shift 3
  : >"$FAKE_PIDFILE"
  SECONDS=0
  rc=0
  wout=$(cd "$wrepo" && FAKE_MODE="$mode" B_AGENTIC_CODEX_COMPANION="$fake" bounded 40 "${js[@]}" "$wrapper" --scope working-tree --kill-grace-seconds 1 "$@" 2>"$work/wstderr") || rc=$?
  err=$(cat "$work/wstderr")
  [ -s "$FAKE_PIDFILE" ] && kill -9 "$(cat "$FAKE_PIDFILE")" 2>/dev/null || true
  [ "$rc" = "$want" ] || fail "$message (exit $rc, expected $want after ${SECONDS}s: $err)"
  [ "$SECONDS" -lt 8 ] || fail "$message: took ${SECONDS}s, the wrapper waited for the descendant instead of its own bound"
}
holder_case pipe-holder 3 "an exited companion with a pipe-holding descendant must void at the deadline" --timeout-minutes 0.02
[ "$(jq -r .timed_out <<<"$wout")" = true ] && [ "$(jq -r 'has("mapped")' <<<"$wout")" = false ] || fail "a pipe-held timeout must be recorded and not mapped: $wout"
holder_case pipe-holder-signal 3 "a signal-killed companion with a pipe-holding descendant must void at the deadline" --timeout-minutes 0.02
[ "$(jq -r .timed_out <<<"$wout")" = true ] && [ "$(jq -r .exit_code <<<"$wout")" = null ] || fail "a signal exit with held pipes must be recorded: $wout"
holder_case pipe-holder-big 3 "overflow written by a descendant after the companion exited must void within the bound"
[ "$(jq -r '.truncated | index("stdout") != null' <<<"$wout")" = true ] && [ "$(jq -r 'has("mapped")' <<<"$wout")" = false ] || fail "post-exit overflow must be flagged and not mapped: $wout"
wrap "$wrepo" --scope working-tree --timeout-minutes 1e300; wexpect 2 "an oversized timeout must be refused, not clamped to 1 ms"
wrap "$wrepo" --scope working-tree --kill-grace-seconds 1e300; wexpect 2 "an oversized kill grace must be refused"
wrap "$wrepo" --scope working-tree --timeout-minutes NaN; wexpect 2 "a NaN timeout must be refused"
wrap "$wrepo" --scope working-tree --timeout-minutes 0; wexpect 2 "a zero timeout must be refused"
# an incomplete snapshot after the run voids it; before the run it refuses without calling the plugin
FAKE_CREATE="$wrepo/.env" wrap "$wrepo" --scope working-tree; wexpect 3 "a snapshot that became incomplete during the review must void it"
grep -Fq 'incomplete' <<<"$(jq -r .void_reason <<<"$wout")" || fail "the void reason must say the snapshot was incomplete: $wout"
[ "$(jq -r .f1 <<<"$wout")" = null ] && [ "$(jq -r .unchanged <<<"$wout")" = false ] || fail "an incomplete F1 must be null and not unchanged"
rm -f "$wrepo/.env"
: >"$FAKE_LOG"
wignored="$work/wignored"
make_repo "$wignored"
printf '.env\n' >"$wignored/.gitignore"
git -C "$wignored" add .gitignore && git -C "$wignored" commit -qm ignore-env
printf 'TOPSECRET=1\n' >"$wignored/.env"
wrap "$wignored" --scope working-tree --include-ignored .env; wexpect 2 "an incomplete snapshot before the run must refuse"
grep -Fq 'before the plugin runs' <<<"$err" || fail "the pre-run refusal must say so: $err"
[ ! -s "$FAKE_LOG" ] || fail "the plugin ran despite an incomplete first snapshot"
wrap "$wrepo" --scope working-tree --kill-grace-seconds 0; wexpect 2 "a zero kill grace must be refused"
wrap "$wrepo" --scope working-tree; wexpect 0 "the wrapper still works after the cut-short cases"

wnostore="$work/wnostore"
make_repo "$wnostore"
wrap "$wnostore" --scope working-tree; wexpect 0 "a repository with no approval store must be reviewed"
[ -s "$FAKE_LOG" ] || fail "the plugin did not run for a clean repository"
# refusals: nothing may reach the plugin
: >"$FAKE_LOG"
printf 'TOPSECRET=1\n' >"$wrepo/.env"
wrap "$wrepo" --scope working-tree; wexpect 2 "an untracked .env must block the review"
grep -Fq 'likely-secret' <<<"$err" || fail "secret refusal reason missing: $err"
grep -Fq TOPSECRET <<<"$err$wout" && fail "secret content reached the output"
rm "$wrepo/.env"
mkdir -p "$work/wplain"
wrap "$work/wplain" --scope working-tree; wexpect 2 "a non-repository must be refused"
git init -q "$wrepo/tools"
wrap "$wrepo" --scope working-tree; wexpect 2 "an embedded repository must block the review"
mv "$wrepo/tools" "$work/wtools-moved"
[ ! -s "$FAKE_LOG" ] || fail "the plugin ran despite a refusal: $(cat "$FAKE_LOG")"

# argument validation
wrap "$wrepo"; wexpect 2 "no target must be refused"
wrap "$wrepo" --scope working-tree --base main; wexpect 2 "two targets must be refused"
wrap "$wrepo" --scope auto; wexpect 2 "an unsupported scope must be refused"
wrap "$wrepo" --base --evil; wexpect 2 "a --base value starting with a dash must be refused"
wrap "$wrepo" --base; wexpect 2 "a missing --base value must be refused"
wrap "$wrepo" --scope working-tree --focus '--background'; wexpect 2 "a focus starting with a dash must be refused"
wrap "$wrepo" --scope working-tree --focus ''; wexpect 2 "an empty focus must be refused"
wrap "$wrepo" --scope working-tree --kind native --focus 'x'; wexpect 2 "a native review must be refused whatever the focus"
wrap "$wrepo" --scope working-tree --kind other; wexpect 2 "an unknown kind must be refused"
wrap "$wrepo" --scope working-tree --round 0; wexpect 2 "round 0 must be refused"
wrap "$wrepo" --scope working-tree --bogus; wexpect 2 "an unknown argument must be refused"
rc=0; ( cd "$wrepo" && B_AGENTIC_CODEX_COMPANION="$work/plugin/not-the-script.mjs" "${js[@]}" "$wrapper" --scope working-tree >/dev/null 2>&1 ) || rc=$?
[ "$rc" = 2 ] || fail "a companion override with the wrong name must be refused (exit $rc)"
rc=0; wout=$( cd "$wrepo" && HOME="$work/wempty" B_AGENTIC_CODEX_COMPANION='' "${js[@]}" "$wrapper" --scope working-tree 2>"$work/wstderr" ) || rc=$?
[ "$(jq -r .status <<<"$wout")" = unavailable ] || fail "a missing plugin must say unavailable on stdout (got: $wout)"
[ "$rc" = 4 ] || fail "a missing plugin must report Codex unavailable (exit $rc: $(cat "$work/wstderr"))"
grep -Fq '/plugin install codex@openai-codex' "$work/wstderr" || fail "a missing plugin must be refused with install guidance: $(cat "$work/wstderr")"
[ ! -s "$FAKE_LOG" ] || fail "the plugin ran despite an argument refusal"
# The companion runs with node from PATH, so a machine without node ends the run as an unavailable plugin
# (exit 4, which b-review answers with the b-reviewer fallback); the wrapper itself runs under bun.
mkdir -p "$work/nonodebin"
ln -sf "$(command -v git)" "$work/nonodebin/git"
: >"$FAKE_LOG"
rc=0; wout=$( cd "$wrepo" && PATH="$work/nonodebin" B_AGENTIC_CODEX_COMPANION="$fake" "$(command -v bun)" --no-env-file --config=/dev/null "$wrapper" --scope working-tree 2>"$work/wstderr" ) || rc=$?
[ "$rc" = 4 ] && [ "$(jq -r .status <<<"$wout")" = unavailable ] || fail "a missing node must report Codex unavailable (exit $rc: $wout $(cat "$work/wstderr"))"
[ ! -s "$FAKE_LOG" ] || fail "the plugin ran without node"
# --available probes the plugin only: found -> 0, missing -> 4 with status unavailable, and the plugin never runs
: >"$FAKE_LOG"
rc=0; wout=$( cd "$wrepo" && B_AGENTIC_CODEX_COMPANION="$fake" "${js[@]}" "$wrapper" --available 2>/dev/null ) || rc=$?
[ "$rc" = 0 ] && [ "$(jq -r .status <<<"$wout")" = available ] || fail "--available must report the plugin found (exit $rc: $wout)"
rc=0; wout=$( cd "$wrepo" && HOME="$work/wempty" B_AGENTIC_CODEX_COMPANION='' "${js[@]}" "$wrapper" --available 2>/dev/null ) || rc=$?
[ "$rc" = 4 ] && [ "$(jq -r .status <<<"$wout")" = unavailable ] || fail "--available must report a missing plugin as unavailable (exit $rc: $wout)"
rc=0; ( cd "$wrepo" && B_AGENTIC_CODEX_COMPANION="$work/plugin/not-the-script.mjs" "${js[@]}" "$wrapper" --available >/dev/null 2>&1 ) || rc=$?
[ "$rc" = 2 ] || fail "--available with a broken override must be a refusal, not unavailable (exit $rc)"
[ ! -s "$FAKE_LOG" ] || fail "--available must not run the plugin"
echo "hooks probe passed: review-wrapper"
