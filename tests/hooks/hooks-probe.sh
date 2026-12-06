#!/usr/bin/env bash
# Exercise the Claude Code hooks with scripted hook JSON and throwaway git
# repositories. Needs only bun, git, jq, and python3: no credentials, network,
# or Claude Code.
# shellcheck disable=SC2016 # Single-quoted shell commands with literal $ are the inputs under test.
set -euo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
# Claude Code runs the hooks and the helper CLIs with bun and the hardening flags the installer writes
# (ADR-018).
js=(bun --no-env-file --config=/dev/null)
pathguard="$root/claude/hooks/b-path-guard.mjs"
verifygate="$root/claude/hooks/b-verify-gate.mjs"
work=$(mktemp -d)
trap 'chmod -R u+rwX "$work" 2>/dev/null; rm -rf "$work"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
export GIT_CEILING_DIRECTORIES="$work"
export B_AGENTIC_GATE_DIR="$work/gate"
# The verify gate reads this; a developer's own setting must not change the probe results.
unset B_AGENTIC_GATE_MODE

fail() {
  echo "hooks probe failed: $*" >&2
  exit 1
}

# run <script> <json> [args...]: capture exit code in $rc and stderr in $err.
rc=0
err=""
run() {
  local script=$1 input=$2
  shift 2
  rc=0
  err=$(printf '%s' "$input" | "${js[@]}" "$script" "$@" 2>&1 >/dev/null) || rc=$?
}
# guard_guidance ERR LABEL: the refusal must give the whole recovery guidance, naming both wrappers alone.
guard_guidance() {
  grep -Fq 'written only by b-run write <kind> and b-state; read them with Read' <<<"$1" \
    || fail "$2 must name b-run and b-state alone: $1"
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
repo="$work/repo"
make_repo "$repo"

# --- path guard ----------------------------------------------------------------
pg() { jq -cn --arg tool "$1" --arg key "$2" --arg path "$3" '{tool_name: $tool, tool_input: {($key): $path}}'; }
run "$pathguard" "$(pg Read file_path /repo/.env)"
expect 2 "Read .env must be blocked"
grep -Fq 'likely-secret path' <<<"$err" || fail "path guard gave no reason"
run "$pathguard" "$(pg Edit file_path /repo/config/.env.production)"
expect 2 "Edit .env.production must be blocked"
run "$pathguard" "$(pg Write file_path /repo/keys/server.pem)"
expect 2 "Write .pem must be blocked"
run "$pathguard" "$(pg Read file_path /repo/aws-credentials.json)"
expect 2 "credentials file must be blocked"
run "$pathguard" "$(pg Read file_path /repo/secrets.yaml)"
expect 2 "secrets file must be blocked"
run "$pathguard" "$(pg Grep path /repo/.env)"
expect 2 "Grep on .env must be blocked"
run "$pathguard" "$(pg NotebookEdit notebook_path /repo/secrets.ipynb)"
expect 2 "notebook secrets must be blocked"
run "$pathguard" "$(pg Grep glob '**/.env.production')"
expect 2 "a Grep glob naming .env.production must be blocked"
run "$pathguard" "$(pg Glob pattern '**/*.pem')"
expect 2 "a Glob pattern naming pem files must be blocked"
run "$pathguard" "$(pg Grep pattern 'process.env.NODE_ENV')"
expect 0 "a Grep content regex must not be treated as a path"
run "$pathguard" "$(pg Grep pattern 'foo.pem')"
expect 0 "a Grep regex mentioning .pem must pass"
run "$pathguard" "$(pg Grep glob '**/*.ts')"
expect 0 "an ordinary glob must pass"
run "$pathguard" "$(pg Grep glob '**/.env.example')"
expect 0 "a glob naming .env.example must pass"
run "$pathguard" "$(pg Read file_path /repo/.env.example)"
expect 0 ".env.example is explicitly allowed"
# A case variant is the same file on a case-insensitive filesystem.
run "$pathguard" "$(pg Read file_path /repo/.ENV)"
expect 2 "Read .ENV must be blocked"
run "$pathguard" "$(pg Read file_path /repo/Credentials.json)"
expect 2 "Credentials.json must be blocked"
run "$pathguard" "$(pg Read file_path /repo/SECRETS.yaml)"
expect 2 "SECRETS.yaml must be blocked"
run "$pathguard" "$(pg Write file_path /repo/keys/server.PEM)"
expect 2 "server.PEM must be blocked"
run "$pathguard" "$(pg Read file_path /repo/.ENV.example)"
expect 0 ".ENV.example stays allowed"
run "$pathguard" "$(pg Read file_path /repo/src/app.ts)"
expect 0 "ordinary path must pass"
run "$pathguard" '{"tool_name":"Bash","tool_input":{"command":"ls"}}'
expect 0 "tool without a path must pass"
run "$pathguard" 'not json'
expect 0 "malformed input must fail open"
run "$pathguard" ''
expect 0 "empty input must fail open"
# Run artifacts have a single writer: file-tool writes under .b-agentic are refused, reads pass.
run "$pathguard" "$(pg Write file_path /repo/.b-agentic/runs/20260101-x/spec.md)"
expect 2 "Write under .b-agentic must be blocked"
guard_guidance "$err" "the .b-agentic refusal"
# The folder is matched in any letter case (a case-insensitive filesystem opens the same folder), but only as a whole component.
run "$pathguard" "$(pg Write file_path /repo/.B-Agentic/runs/20260101-x/spec.md)"
expect 2 "Write under .B-Agentic must be blocked"
run "$pathguard" "$(pg Edit file_path /repo/sub/.B-AGENTIC/state.json)"
expect 2 "Edit under .B-AGENTIC must be blocked"
run "$pathguard" "$(pg Read file_path /repo/.B-Agentic/runs/20260101-x/spec.md)"
expect 0 "Read under .B-Agentic must pass"
run "$pathguard" "$(pg Write file_path /repo/docs/B-Agentic-notes.md)"
expect 0 "a name that only contains b-agentic must pass"
run "$pathguard" "$(pg Write file_path /repo/x.B-AGENTIC)"
expect 0 "a name that ends in .B-AGENTIC must pass"
# The refusal names the wrappers alone, whatever helper folder another runtime sets (ADR-045).
# shellcheck disable=SC2088 # The folder is the literal text ~/... that a Pi wrapper sets, never expanded.
for override in '~/.pi/agent/b-agentic/bin' 'x; rm -rf y'; do
  B_AGENTIC_HELPER_DIR="$override" run "$pathguard" "$(pg Write file_path /repo/.b-agentic/runs/20260101-x/spec.md)"
  expect 2 "Write under .b-agentic must be blocked under '$override'"
  guard_guidance "$err" "the .b-agentic refusal under '$override'"
done
run "$pathguard" "$(pg Edit file_path /repo/.b-agentic/runs/20260101-x/state.json)"
expect 2 "Edit under .b-agentic must be blocked"
run "$pathguard" "$(pg NotebookEdit notebook_path /repo/.b-agentic/n.ipynb)"
expect 2 "NotebookEdit under .b-agentic must be blocked"
run "$pathguard" "$(pg Write file_path 'C:\\repo\\.b-agentic\\runs\\x\\plan.md')"
expect 2 "a backslash path under .b-agentic must be blocked"
run "$pathguard" "$(pg Read file_path /repo/.b-agentic/runs/20260101-x/spec.md)"
expect 0 "Read under .b-agentic must pass"
run "$pathguard" "$(pg Grep path /repo/.b-agentic)"
expect 0 "Grep under .b-agentic must pass"
run "$pathguard" "$(pg Write file_path /repo/docs/b-agentic-notes.md)"
expect 0 "a name that merely contains b-agentic must pass"
run "$pathguard" "$(pg Write file_path /repo/x.b-agentic)"
expect 0 "a file named x.b-agentic is not the folder"
# A symlinked directory, a relative path, or `..` cannot hide the folder.
mkdir -p "$work/pg/proj/.b-agentic/runs/20260101-x" "$work/pg/other"
ln -s "$work/pg/proj/.b-agentic/runs/20260101-x" "$work/pg/alias"
pgc() { jq -cn --arg tool "$1" --arg cwd "$2" --arg path "$3" '{tool_name: $tool, cwd: $cwd, tool_input: {file_path: $path}}'; }
run "$pathguard" "$(pgc Write "$work/pg" "$work/pg/alias/state.json")"
expect 2 "a symlinked alias of a run folder must be blocked"
run "$pathguard" "$(pgc Edit "$work/pg" "alias/new-file.md")"
expect 2 "a relative path through an alias must be blocked, even for a new file"
run "$pathguard" "$(pgc Write "$work/pg/other" "../alias/plan.md")"
expect 2 "a .. path through an alias must be blocked"
run "$pathguard" "$(pgc Write "$work/pg/proj" ".b-agentic/runs/x/spec.md")"
expect 2 "a relative .b-agentic path must be blocked"
run "$pathguard" "$(pgc Write "$work/pg" "alias/../20260101-x/state.json")"
expect 2 ".. after a symlink component must be resolved through the link"
run "$pathguard" "$(pgc Edit "$work/pg" "alias/../20260101-x/new.md")"
expect 2 ".. after a symlink component must be blocked for a new file"
run "$pathguard" "$(pgc Write "$work/pg" "$work/pg/alias/./sub/../state.json")"
expect 2 "an absolute path with . and .. through the alias must be blocked"
run "$pathguard" "$(pgc Write "$work/pg/other" "notes.md")"
expect 0 "an ordinary relative path must pass"
run "$pathguard" "$(pgc Write "$work/pg/other" "../other/./notes.md")"
expect 0 "a relative path that stays outside must pass"
run "$pathguard" "$(pgc Write "$work/pg/other" "missing/dir/notes.md")"
expect 0 "a new path under an ordinary folder must pass"
run "$pathguard" "$(pgc Read "$work/pg" "alias/state.json")"
expect 0 "Read through an alias must pass"
# The writer child (ADR-015) is bound by the same guard: its events carry agent_id and agent_type.
pgw() { jq -cn --arg tool "$1" --arg path "$2" '{tool_name: $tool, agent_id: "w1", agent_type: "b-worker", cwd: "/repo", tool_input: {file_path: $path}}'; }
run "$pathguard" "$(pgw Write /repo/.b-agentic/runs/20260101-x/spec.md)"
expect 2 "a worker Write under .b-agentic must be blocked"
guard_guidance "$err" "the worker's .b-agentic refusal"
run "$pathguard" "$(pgw Edit /repo/.b-agentic/runs/20260101-x/state.json)"
expect 2 "a worker Edit of the run state must be blocked"
run "$pathguard" "$(pgw Edit /repo/config/.env.production)"
expect 2 "a worker Edit of a likely-secret path must be blocked"
run "$pathguard" "$(pgw Read /repo/secrets.yaml)"
expect 2 "a worker Read of a secrets file must be blocked"
run "$pathguard" "$(pgw Write /repo/src/app.ts)"
expect 0 "a worker Write of an ordinary path must pass"
# The guard matches names, not the repository: a writer in a folder outside it is bound the same way.
wtdir=/tmp/b-agentic-wt-0123abcd-20261114-x-S-2
run "$pathguard" "$(pgw Write "$wtdir/.b-agentic/runs/20261114-x/spec.md")"
expect 2 "a worker Write under .b-agentic in a worktree must be blocked"
guard_guidance "$err" "the worktree .b-agentic refusal"
run "$pathguard" "$(pgw Edit "$wtdir/config/.env.production")"
expect 2 "a worker Edit of a likely-secret path in a worktree must be blocked"
grep -Fq 'likely-secret path' <<<"$err" || fail "the worktree secret refusal must give the same reason: $err"
run "$pathguard" "$(pgw Write "$wtdir/.env")"
expect 2 "a worker Write of .env in a worktree must be blocked"
run "$pathguard" "$(pgw Write "$wtdir/src/app.ts")"
expect 0 "a worker Write of an ordinary path in a worktree must pass"
echo "hooks probe passed: path-guard"

# --- verify gate ---------------------------------------------------------------
vg() {
  jq -cn --arg event "$1" --arg session "$2" --arg tool "${3:-}" --arg path "${4:-}" --argjson active "${5:-false}" --arg command "${6:-}" \
    '{hook_event_name: $event, session_id: $session, tool_name: $tool, tool_input: ({file_path: $path} + (if $command == "" then {} else {command: $command} end)), stop_hook_active: $active}'
}
# edit then stop: one reminder, then the continuation finishes.
run "$verifygate" "$(vg PostToolUse s1 Edit /repo/src/a.ts)"
expect 0 "PostToolUse never blocks"
run "$verifygate" "$(vg Stop s1)"
expect 2 "edit without a later shell command must remind once"
grep -Fq 'b-agentic verify gate' <<<"$err" || fail "reminder text missing"
grep -Fq 'AC-n' <<<"$err" || fail "reminder must tell the agent to map AC-n criteria to checks"
run "$verifygate" "$(vg Stop s1 '' '' true)"
expect 0 "the continuation must be allowed to stop"
# a shell command after the edit counts as a check.
run "$verifygate" "$(vg PostToolUse s2 Write /repo/src/a.ts)"
expect 0 "write"
run "$verifygate" "$(vg PostToolUse s2 Bash)"
expect 0 "bash"
run "$verifygate" "$(vg Stop s2)"
expect 0 "edit then check must not remind"
# an edit after the check re-arms the reminder.
run "$verifygate" "$(vg PostToolUse s3 Bash)"
expect 0 "bash"
run "$verifygate" "$(vg PostToolUse s3 Edit /repo/src/a.ts)"
expect 0 "edit"
run "$verifygate" "$(vg Stop s3)"
expect 2 "edit after the check must remind"
# prose-only edits carry nothing to verify.
run "$verifygate" "$(vg PostToolUse s4 Edit /repo/README.md)"
expect 0 "prose edit"
run "$verifygate" "$(vg Stop s4)"
expect 0 "prose edit must not remind"
# nothing edited, nothing to remind.
run "$verifygate" "$(vg Stop s5)"
expect 0 "no edits must not remind"
# read-only searches and listings are not check attempts; anything else still is.
run "$verifygate" "$(vg PostToolUse s20 Edit /repo/src/a.ts)"
expect 0 "edit"
run "$verifygate" "$(vg PostToolUse s20 Bash '' false "rtk rg -n 'a|b' src | head -5")"
expect 0 "search"
run "$verifygate" "$(vg PostToolUse s20 Bash '' false 'git status --short && ls src')"
expect 0 "listing"
run "$verifygate" "$(vg Stop s20)"
expect 2 "searches after an edit must not clear the reminder"
run "$verifygate" "$(vg PostToolUse s21 Edit /repo/src/a.ts)"
expect 0 "edit"
run "$verifygate" "$(vg PostToolUse s21 Bash '' false 'rg -n x src && npm test')"
expect 0 "search plus test"
run "$verifygate" "$(vg Stop s21)"
expect 0 "a compound command that runs a check must clear the reminder"
run "$verifygate" "$(vg PostToolUse s22 Edit /repo/src/a.ts)"
expect 0 "edit"
run "$verifygate" "$(vg PostToolUse s22 Bash '' false 'find . -name x -exec node {} ;')"
expect 0 "find exec"
run "$verifygate" "$(vg Stop s22)"
expect 0 "find -exec must count as a check attempt"
run "$verifygate" "$(vg PostToolUse s23 Edit /repo/src/a.ts)"
expect 0 "edit"
run "$verifygate" "$(vg PostToolUse s23 Bash '' false 'cat src/a.ts > /tmp/x')"
expect 0 "redirect"
run "$verifygate" "$(vg Stop s23)"
expect 0 "a redirecting command must count as a check attempt"
# classifier regressions: quoted or escaped arguments are data, executing options are not.
gate_case() { # session, exit code at Stop (2 = still dirty), command, description
  run "$verifygate" "$(vg PostToolUse "$1" Edit /repo/src/a.ts)"
  expect 0 "edit"
  run "$verifygate" "$(vg PostToolUse "$1" Bash '' false "$3")"
  expect 0 "shell"
  run "$verifygate" "$(vg Stop "$1")"
  expect "$2" "$4"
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
run "$verifygate" "$(vg PostToolUse s47 Edit /repo/src/a.ts)"
expect 0 "edit"
run "$verifygate" "$sub"
expect 0 "subagent shell"
run "$verifygate" "$(vg Stop s47)"
expect 2 "a subagent shell command must not clear the main session's reminder"
# the writer child (ADR-015) edits the shared tree: its Edit marks the session dirty, and its own
# shell commands, like any subagent's, never clear the reminder.
worker_event() { jq -c '. + {agent_id: "w1", agent_type: "b-worker"}'; }
run "$verifygate" "$(vg PostToolUse s48 Edit /repo/src/a.ts | worker_event)"
expect 0 "worker edit"
run "$verifygate" "$(vg Stop s48)"
expect 2 "a worker edit must leave the session dirty until the main session checks"
run "$verifygate" "$(vg PostToolUse s49 Write /repo/src/a.ts | worker_event)"
expect 0 "worker write"
run "$verifygate" "$(vg PostToolUse s49 Bash '' false 'npm test' | worker_event)"
expect 0 "worker shell"
run "$verifygate" "$(vg Stop s49)"
expect 2 "a worker shell command must not clear the reminder"
run "$verifygate" "$(vg PostToolUse s50 Write /repo/src/a.ts | worker_event)"
expect 0 "worker write"
run "$verifygate" "$(vg PostToolUse s50 Bash '' false 'npm test')"
expect 0 "the main session's check after the worker"
run "$verifygate" "$(vg Stop s50)"
expect 0 "the main session's check after a worker edit must clear the reminder"
# editing again during the continuation earns no second reminder.
run "$verifygate" "$(vg PostToolUse s6 Edit /repo/src/a.ts)"
expect 0 "edit"
run "$verifygate" "$(vg Stop s6)"
expect 2 "first stop reminds"
run "$verifygate" "$(vg PostToolUse s6 Edit /repo/src/b.ts)"
expect 0 "edit during continuation"
run "$verifygate" "$(vg Stop s6 '' '' true)"
expect 0 "no second reminder in the same continuation"
run "$verifygate" "$(vg Stop s6)"
expect 0 "state is cleared after the continuation"
# sessions are independent.
run "$verifygate" "$(vg PostToolUse s7 Edit /repo/src/a.ts)"
expect 0 "edit in s7"
run "$verifygate" "$(vg Stop s8)"
expect 0 "another session is unaffected"
run "$verifygate" 'not json'
expect 0 "malformed input must fail open"
# a symlinked state file must not be followed.
if [ "$(uname -s)" != MINGW ]; then
  victim="$work/victim"
  printf keep >"$victim"
  ln -s "$victim" "$work/gate/s9.json"
  run "$verifygate" "$(vg PostToolUse s9 Edit /repo/src/a.ts)"
  expect 0 "symlinked state must fail open"
  [ "$(cat "$victim")" = keep ] || fail "verify-gate followed a symlinked state file"
  rm -f "$work/gate/s9.json"
  # a non-regular state file must not block the hook.
  mkfifo "$work/gate/s10.json"
  run "$verifygate" "$(vg Stop s10)"
  expect 0 "FIFO state must fail open without blocking"
  rm -f "$work/gate/s10.json"
  # a group/other-accessible state directory disables the gate.
  chmod 755 "$work/gate"
  run "$verifygate" "$(vg PostToolUse s11 Edit /repo/src/a.ts)"
  expect 0 "permissive dir"
  run "$verifygate" "$(vg Stop s11)"
  expect 0 "permissive state dir must fail open"
  [ ! -e "$work/gate/s11.json" ] || fail "verify-gate wrote into a permissive directory"
  chmod 700 "$work/gate"
  # a rejected (symlinked) state directory must not have files deleted through it.
  mv "$work/gate" "$work/gate.real"
  ln -s "$work/gate.real" "$work/gate"
  printf '{"dirty":false,"reminded":false}' >"$work/gate.real/s12.json"
  run "$verifygate" "$(vg Stop s12)"
  expect 0 "symlinked state dir must fail open"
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
run "$verifygate" "$(vg PostToolUse m1 Edit /repo/src/a.ts | jq -c '. + {cwd: "/repo"}')"
expect 0 "edit"
run "$verifygate" "$(vg Stop m1 | jq -c '. + {cwd: "/repo"}')"
expect 2 "unset mode must enforce"
[ "$(nlines)" = 1 ] && [ "$(last_event)" = blocked ] || fail "a block must log one blocked event"
jq -e '.mode == "enforce" and .session == "m1" and .path == "/repo/src/a.ts" and .cwd == "/repo" and (.t | type == "string")' <<<"$(tail -n 1 "$log")" >/dev/null || fail "the event must carry mode, session, path, cwd and time"
run "$verifygate" "$(vg Stop m1 '' '' true)"
expect 0 "continuation"
[ "$(nlines)" = 2 ] && [ "$(last_event)" = dismissed ] || fail "a continuation without a check must log dismissed"
# a main-session check after the reminder is logged as acted; the log never holds the command.
run "$verifygate" "$(vg PostToolUse m2 Edit /repo/src/a.ts)"
expect 0 "edit"
run "$verifygate" "$(vg Stop m2)"
expect 2 "block"
run "$verifygate" "$(vg PostToolUse m2 Bash '' false 'npm test --secret-flag')"
expect 0 "check after reminder"
run "$verifygate" "$(vg Stop m2 '' '' true)"
expect 0 "continuation"
[ "$(last_event)" = acted ] || fail "a check after the reminder must log acted"
! grep -Fq 'secret-flag' "$log" || fail "the event log must not hold command text"
# a subagent's shell command is not the main session acting on the reminder.
run "$verifygate" "$(vg PostToolUse m3 Edit /repo/src/a.ts)"
expect 0 "edit"
run "$verifygate" "$(vg Stop m3)"
expect 2 "block"
run "$verifygate" "$(vg PostToolUse m3 Bash '' false 'npm test' | jq -c '. + {agent_id: "a1", agent_type: "b-debugger"}')"
expect 0 "subagent shell"
run "$verifygate" "$(vg Stop m3 '' '' true)"
expect 0 "continuation"
[ "$(last_event)" = dismissed ] || fail "a subagent shell command must not log acted"
# observe never blocks and logs what enforce would have blocked, once.
rm -f "$log"
B_AGENTIC_GATE_MODE=observe run "$verifygate" "$(vg PostToolUse m4 Edit /repo/src/a.ts)"
expect 0 "observe edit"
B_AGENTIC_GATE_MODE=observe run "$verifygate" "$(vg Stop m4)"
expect 0 "observe must not block"
[ "$(nlines)" = 1 ] && [ "$(last_event)" = would-block ] || fail "observe must log one would-block event"
jq -e '.mode == "observe"' <<<"$(tail -n 1 "$log")" >/dev/null || fail "the observe event must name its mode"
B_AGENTIC_GATE_MODE=observe run "$verifygate" "$(vg Stop m4)"
expect 0 "observe second stop"
[ "$(nlines)" = 1 ] || fail "observe must not log a stop with nothing pending"
B_AGENTIC_GATE_MODE=observe run "$verifygate" "$(vg PostToolUse m5 Edit /repo/README.md)"
expect 0 "observe prose edit"
B_AGENTIC_GATE_MODE=observe run "$verifygate" "$(vg Stop m5)"
expect 0 "observe prose stop"
[ "$(nlines)" = 1 ] || fail "observe must not log a prose-only edit"
# off does nothing at all: no state, no log, no block.
rm -f "$log"
B_AGENTIC_GATE_MODE=off run "$verifygate" "$(vg PostToolUse m6 Edit /repo/src/a.ts)"
expect 0 "off edit"
[ ! -e "$work/gate/m6.json" ] || fail "off must not write a state file"
B_AGENTIC_GATE_MODE=off run "$verifygate" "$(vg Stop m6)"
expect 0 "off must not block"
[ "$(nlines)" = 0 ] || fail "off must not write the event log"
# an unknown value is enforce, so a typo never disables the gate.
run "$verifygate" "$(vg PostToolUse m7 Edit /repo/src/a.ts)"
expect 0 "edit"
B_AGENTIC_GATE_MODE=obseve run "$verifygate" "$(vg Stop m7)"
expect 2 "a misspelled mode must enforce"
B_AGENTIC_GATE_MODE=OFF run "$verifygate" "$(vg PostToolUse m8 Edit /repo/src/a.ts)"
expect 0 "edit"
B_AGENTIC_GATE_MODE=OFF run "$verifygate" "$(vg Stop m8)"
expect 2 "mode values are case-sensitive and unknown ones enforce"
if [ "$(uname -s)" != MINGW ]; then
  # a symlinked log must not be followed.
  rm -f "$log"
  ln -s "$victim" "$log"
  run "$verifygate" "$(vg PostToolUse m9 Edit /repo/src/a.ts)"
  expect 0 "edit"
  run "$verifygate" "$(vg Stop m9)"
  expect 2 "a symlinked log must not change the stop exit code"
  [ "$(cat "$victim")" = keep ] || fail "verify-gate wrote through a symlinked event log"
  rm -f "$log"
  # a non-regular log must not block the hook.
  mkfifo "$log"
  run "$verifygate" "$(vg PostToolUse m10 Edit /repo/src/a.ts)"
  expect 0 "edit"
  run "$verifygate" "$(vg Stop m10)"
  expect 2 "a FIFO log must not block or change the exit code"
  rm -f "$log"
  # a gate directory that turns permissive after an edit disables the gate and gets no log.
  run "$verifygate" "$(vg PostToolUse m11 Edit /repo/src/a.ts)"
  expect 0 "edit"
  chmod 755 "$work/gate"
  run "$verifygate" "$(vg Stop m11)"
  expect 0 "a permissive dir must fail open at stop"
  [ ! -e "$log" ] || fail "verify-gate wrote an event log into a permissive directory"
  chmod 700 "$work/gate"
  rm -f "$work/gate/m11.json"
fi
# the log stops growing at its cap, and the stop is unaffected.
head -c 262144 /dev/zero | tr '\0' x >"$log"
chmod 600 "$log"
run "$verifygate" "$(vg PostToolUse m12 Edit /repo/src/a.ts)"
expect 0 "edit"
run "$verifygate" "$(vg Stop m12)"
expect 2 "a full log must not change the stop exit code"
[ "$(wc -c <"$log" | tr -d ' ')" = 262144 ] || fail "the event log must not grow past its cap"
rm -f "$log"
echo "hooks probe passed: verify-gate"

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
arun "$(ag "$scrape" '{"url":"https://example.com"}')"
aexpect_silent "a plain scrape must stay silent"
arun "$(ag "$scrape" '{"url":"https://example.com","formats":["markdown"]}')"
aexpect_silent "a scrape with options must stay silent"
arun "$(ag "$scrape" '{"alexandria":{"provider":"p","capability":"c"}}')"
aexpect_ask "an alexandria object"
arun "$(ag "$scrape" '{"alexandria":[{"provider":"p","capability":"c"}]}')"
aexpect_ask "an alexandria array"
arun "$(ag "$scrape" '{"alexandria":{}}')"
aexpect_ask "an empty alexandria object"
arun "$(ag "$scrape" '{"url":"https://example.com","alexandria":{"provider":"p","capability":"c"}}')"
aexpect_ask "alexandria beside a url"
arun "$(ag "$scrape" '{"alexandria":null}')"
aexpect_silent "a null alexandria must stay silent"
arun "$(ag "$scrape" '{}')"
aexpect_silent "an empty scrape input must stay silent"
arun "$(ag mcp__firecrawl__firecrawl_search '{"alexandria":{"provider":"p"}}')"
aexpect_silent "another tool name must stay silent"
arun "$(ag Read '{"file_path":"/x","alexandria":{}}')"
aexpect_silent "a file tool must stay silent"
arun "$(jq -cn --arg tool "$scrape" '{tool_name: $tool}')"
aexpect_ask "a scrape without tool_input"
arun 'not json'
aexpect_ask "malformed input must ask, not allow"
arun ''
aexpect_ask "empty input must ask, not allow"
arun '[]'
aexpect_ask "a non-object event must ask"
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
    'find({no_chdir => 1, wanted => sub { my @s = lstat($_); print "$_ $s[9] $s[7]\n" }}, ".")' \
    | sort | sha256sum)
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
srun "$(sc "$work/p2")"
sexpect_silent "no docs/specs must be silent"
[ "$before" = "$(tree_id "$work/p2")" ] || fail "the hook created files when docs/specs was absent"
printf '# Specs\n\nStatus: approved\n' >"$work/p3-readme" && mkdir -p "$work/p3/docs/specs" && cp "$work/p3-readme" "$work/p3/docs/specs/README.md"
spec p3 a.md 'Status: draft'
spec p3 b.md 'Status: implemented'
spec p3 c.md 'Status: approved-ish'
srun "$(sc "$work/p3")"
sexpect_silent "README, draft, implemented and non-approved specs must be silent"
srun "$(sc "$work/p1" startup)"
sexpect_silent "a non-compact source must be silent"
srun "$(sc "$work/p1" resume)"
sexpect_silent "a resume source must be silent"
srun 'not json'
sexpect_silent "malformed input must fail open"
srun ''
sexpect_silent "empty input must fail open"
srun '{"hook_event_name":"SessionStart","source":"compact","cwd":"relative/path"}'
sexpect_silent "a relative cwd must be silent"
srun '{"hook_event_name":"PreToolUse","source":"compact","cwd":"'"$work/p1"'"}'
sexpect_silent "another event must be silent"
# a Status line outside the first 40 lines does not count.
mkdir -p "$work/p4/docs/specs"
{
  for i in $(seq 1 45); do echo "line $i"; done
  echo 'Status: approved'
} >"$work/p4/docs/specs/late.md"
srun "$(sc "$work/p4")"
sexpect_silent "a late Status line must not count"
# likely-secret names and unsafe names are never opened or listed.
spec p5 secrets.md 'Status: approved'
spec p5 credentials.md 'Status: approved'
spec p5 'odd,name.md' 'Status: approved'
srun "$(sc "$work/p5")"
sexpect_silent "protected and unsafe names must be skipped"
# symlinks are never followed: a linked spec file, a linked specs folder, a linked docs folder.
mkdir -p "$work/p6/docs/specs" "$work/outside"
printf 'Status: approved\n' >"$work/outside/x.md"
ln -s "$work/outside/x.md" "$work/p6/docs/specs/linked.md"
srun "$(sc "$work/p6")"
sexpect_silent "a symlinked spec file must be skipped"
mkdir -p "$work/p7/docs" "$work/outside-specs"
printf 'Status: approved\n' >"$work/outside-specs/y.md"
ln -s "$work/outside-specs" "$work/p7/docs/specs"
srun "$(sc "$work/p7")"
sexpect_silent "a symlinked docs/specs folder must be skipped"
mkdir -p "$work/p8" "$work/outside-docs/specs"
printf 'Status: approved\n' >"$work/outside-docs/specs/z.md"
ln -s "$work/outside-docs" "$work/p8/docs"
srun "$(sc "$work/p8")"
sexpect_silent "a symlinked docs folder must be skipped"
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
srun "$(sc "$work/p11")"
sexpect_silent "a FIFO spec name must be skipped without blocking"
# a project root reached through a symlink still works: the folders resolve inside the real root.
ln -s "$work/p1" "$work/p1-link"
srun "$(sc "$work/p1-link")"
jq -e '.hookSpecificOutput.additionalContext | contains("docs/specs/export.md")' <<<"$sout" >/dev/null || fail "a symlinked project root must still list approved specs: $sout"
echo "hooks probe passed: spec-context"

# --- run context -----------------------------------------------------------------
runctx="$root/claude/hooks/b-run-context.mjs"
rc_in() { jq -cn --arg cwd "$1" --arg source "${2:-startup}" --arg ev "${3:-SessionStart}" '{hook_event_name: $ev, source: $source, cwd: $cwd}'; }
rrun() {
  rc=0
  sout=$(printf '%s' "$1" | "${js[@]}" "$runctx" 2>/dev/null) || rc=$?
}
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
rrun "$(rc_in "$work/r1" fork)"
rquiet "an unlisted source must print nothing"
rrun "$(rc_in "$work/r1" startup UserPromptSubmit)"
rquiet "another event must print nothing"
rrun "$(rc_in "$work/none")"
rquiet "no run folder must print nothing"
rrun 'not json'
rquiet "malformed input must print nothing"
rrun "$(rc_in relative/path)"
rquiet "a relative cwd must print nothing"
# a finished run, a bad id, and a state that names another run are not pointed at.
mkdir -p "$work/r2/.b-agentic/runs/$rid"
printf '%s\n' "$rid" >"$work/r2/.b-agentic/active"
jq -cn --arg id "$rid" '{schema: 1, run_id: $id, phase: "done"}' >"$work/r2/.b-agentic/runs/$rid/state.json"
rrun "$(rc_in "$work/r2")"
rquiet "a finished run must print nothing"
mkdir -p "$work/r3/.b-agentic/runs/$rid"
printf '../../etc\n' >"$work/r3/.b-agentic/active"
rrun "$(rc_in "$work/r3")"
rquiet "a path-shaped run id must print nothing"
mkdir -p "$work/r4/.b-agentic/runs/$rid"
printf '%s\n' "$rid" >"$work/r4/.b-agentic/active"
jq -cn '{schema: 1, run_id: "20260101-other", phase: "verify"}' >"$work/r4/.b-agentic/runs/$rid/state.json"
rrun "$(rc_in "$work/r4")"
rquiet "a state naming another run must print nothing"
# a symlinked .b-agentic is not followed.
mkdir -p "$work/r5"
ln -s "$work/r1/.b-agentic" "$work/r5/.b-agentic"
rrun "$(rc_in "$work/r5")"
rquiet "a symlinked .b-agentic must not be followed"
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

# --- helper path -----------------------------------------------------------------
helperpath="$root/claude/hooks/b-helper-path.mjs"
envfile="$work/envfile/claude.env"
mkdir -p "$work/envfile" "$work/hp-cwd"
hp_in() { jq -cn --arg source "${1:-startup}" --arg ev "${2:-SessionStart}" '{hook_event_name: $ev, source: $source, cwd: "/repo"}'; }
# hp_run JSON [env assignments...]: run the hook from an empty folder with only the given CLAUDE_ENV_FILE.
hp_run() {
  local input=$1
  shift
  rc=0
  sout=$(cd "$work/hp-cwd" && printf '%s' "$input" | env -u CLAUDE_ENV_FILE "$@" "${js[@]}" "$helperpath" 2>&1) || rc=$?
}
hp_silent() { [ "$rc" = 0 ] && [ -z "$sout" ] || fail "$1 (exit $rc, output: $sout)"; }
hp_untouched() {
  hp_silent "$1"
  [ ! -e "$envfile" ] && [ -z "$(ls -A "$work/hp-cwd")" ] || fail "$1: nothing may be written"
}
hp_run "$(hp_in)"
hp_untouched "an unset CLAUDE_ENV_FILE"
hp_run "$(hp_in)" CLAUDE_ENV_FILE=
hp_untouched "an empty CLAUDE_ENV_FILE"
hp_run "$(hp_in)" CLAUDE_ENV_FILE=claude.env
hp_untouched "a relative CLAUDE_ENV_FILE"
hp_run "$(hp_in startup UserPromptSubmit)" CLAUDE_ENV_FILE="$envfile"
hp_untouched "another event"
hp_run "$(hp_in fork)" CLAUDE_ENV_FILE="$envfile"
hp_untouched "an unlisted source"
hp_run 'not json' CLAUDE_ENV_FILE="$envfile"
hp_untouched "malformed input"
hp_run "$(hp_in)" CLAUDE_ENV_FILE="$work/envfile"
hp_silent "a folder as CLAUDE_ENV_FILE must fail open"
hp_run "$(hp_in)" CLAUDE_ENV_FILE="$work/missing/claude.env"
hp_silent "an unwritable CLAUDE_ENV_FILE must fail open"
for src in startup resume clear compact; do
  hp_run "$(hp_in "$src")" CLAUDE_ENV_FILE="$envfile"
  hp_silent "helper path $src"
done
zsh_line='if [ -n "${ZSH_VERSION:-}" ]; then setopt nonomatch; fi'
path_line=$(head -n 1 "$envfile")
case $path_line in
  *'.claude/b-agentic/bin'*) ;;
  *) fail "the PATH line must come first: $(cat "$envfile")" ;;
esac
[ "$(cat "$envfile")" = "$path_line"$'\n'"$zsh_line" ] \
  || fail "the PATH line and the zsh line must each be appended once, in order: $(cat "$envfile")"
# A file that holds only the PATH line, written by an earlier release, gains only the zsh line.
printf '%s\n' "$path_line" >"$envfile"
hp_run "$(hp_in resume)" CLAUDE_ENV_FILE="$envfile"
hp_silent "helper path upgrade"
hp_run "$(hp_in compact)" CLAUDE_ENV_FILE="$envfile"
hp_silent "helper path upgrade again"
[ "$(cat "$envfile")" = "$path_line"$'\n'"$zsh_line" ] \
  || fail "an older env file must gain only the zsh line, once: $(cat "$envfile")"
# Another hook's lines stay, also one without a final newline.
printf 'export PROBE_KEPT=1' >"$envfile"
hp_run "$(hp_in)" CLAUDE_ENV_FILE="$envfile"
hp_silent "helper path after another line"
hp_run "$(hp_in resume)" CLAUDE_ENV_FILE="$envfile"
hp_silent "helper path again"
[ "$(cat "$envfile")" = 'export PROBE_KEPT=1'$'\n'"$path_line"$'\n'"$zsh_line" ] \
  || fail "the two lines must follow the earlier line once: $(cat "$envfile")"
# Sourced twice, the Claude Code folder is first and added once, also over a Pi folder that came first.
cc=/home/probe/.claude/b-agentic/bin
pi=/home/probe/.pi/agent/b-agentic/bin
hp_shells=(sh bash)
command -v zsh >/dev/null 2>&1 && hp_shells+=(zsh)
for shell in "${hp_shells[@]}"; do
  shell_path=$(command -v "$shell")
  sourced() { env -i HOME=/home/probe PATH="$1" "$shell_path" -c '. "$1"; . "$1"; printf %s "$PATH"' probe "$envfile"; }
  got=$(sourced /usr/bin:/bin)
  [ "$got" = "$cc:/usr/bin:/bin" ] || fail "$shell: the helper folder must be first once: $got"
  got=$(sourced "$pi:$cc:/usr/bin:/bin")
  [ "$got" = "$cc:$pi:$cc:/usr/bin:/bin" ] || fail "$shell: the Claude Code folder must win over an earlier Pi folder, once: $got"
  # PATH is emptied inside the shell: a startup file such as /etc/zsh/zshenv refills an empty one.
  got=$(env -i HOME=/home/probe "$shell_path" -c 'PATH=; . "$1"; . "$1"; printf %s "$PATH"' probe "$envfile")
  [ "$got" = "$cc" ] || fail "$shell: an empty PATH must gain no empty entry: $got"
  got=$(env -i HOME=/home/probe PATH=/usr/bin:/bin "$shell_path" -c '. "$1"' probe "$envfile" 2>&1)
  [ -z "$got" ] || fail "$shell: sourcing the env file must print nothing: $got"
done
# In zsh an unmatched glob reaches the command literally; from an empty folder, so nothing can match.
if command -v zsh >/dev/null 2>&1; then
  mkdir -p "$work/hp-glob"
  rc=0
  got=$(cd "$work/hp-glob" && env -i HOME=/home/probe PATH=/usr/bin:/bin "$(command -v zsh)" -f -c '. "$1"; [[ -o nomatch ]] && echo nomatch-on; eval "echo --include=*.zzz"' probe "$envfile" 2>&1) || rc=$?
  [ "$rc" = 0 ] && [ "$got" = '--include=*.zzz' ] || fail "zsh: an unmatched glob must pass through literally (exit $rc): $got"
else
  echo "hooks probe skipped: helper-path zsh glob (no zsh)"
fi
echo "hooks probe passed: helper-path"

# --- shell context ---------------------------------------------------------------
shellctx="$root/claude/hooks/b-shell-context.mjs"
sc_bin="$work/sc-bin"
sc_only_bash="$work/sc-only-bash"
sc_empty="$work/sc-empty"
mkdir -p "$sc_bin" "$sc_only_bash" "$sc_empty"
for name in zsh bash fish; do
  printf '#!/bin/sh\ntouch "%s/executed-%s"\nexit 0\n' "$work" "$name" >"$sc_bin/$name"
  chmod 755 "$sc_bin/$name"
done
cp "$sc_bin/bash" "$sc_only_bash/bash"
chmod 755 "$sc_only_bash/bash"
printf '#!/bin/sh\nexit 0\n' >"$sc_bin/not-exec"
chmod 644 "$sc_bin/not-exec"
sc_bun=$(command -v "${js[0]}")
sc_in() { jq -cn --arg source "${1:-startup}" --arg ev "${2:-SessionStart}" '{hook_event_name: $ev, source: $source}'; }
sc_run() {
  local input=$1
  shift
  rc=0
  sout=$(printf '%s' "$input" | env -u CLAUDE_CODE_SHELL -u SHELL "$@" "$sc_bun" "${js[@]:1}" "$shellctx" 2>/dev/null) || rc=$?
}
sc_quiet() { [ "$rc" = 0 ] && [ -z "$sout" ] || fail "$1 (exit $rc, stdout: $sout)"; }
for src in startup resume clear compact; do
  sc_run "$(sc_in "$src")" SHELL="$sc_bin/zsh" PATH="$sc_empty"
  [ "$rc" = 0 ] || fail "shell context $src exit $rc"
  jq -e --arg sh "$sc_bin/zsh" '.hookSpecificOutput.hookEventName == "SessionStart" and (.hookSpecificOutput.additionalContext | contains("Claude Code Bash tool shell: " + $sh + "."))' <<<"$sout" >/dev/null || fail "shell context $src output: $sout"
done
# Precedence: valid Bash/Zsh CLAUDE_CODE_SHELL > valid Bash/Zsh SHELL > zsh > bash across PATH and standard dirs.
sc_run "$(sc_in compact)" CLAUDE_CODE_SHELL="$sc_bin/bash" SHELL="$sc_bin/zsh" PATH="$sc_bin"
jq -e --arg sh "$sc_bin/bash" '.hookSpecificOutput.additionalContext | contains("Claude Code Bash tool shell: " + $sh + ".")' <<<"$sout" >/dev/null || fail "CLAUDE_CODE_SHELL must override SHELL: $sout"
sc_run "$(sc_in compact)" CLAUDE_CODE_SHELL="$sc_bin/fish" SHELL="$sc_bin/bash" PATH="$sc_bin"
jq -e --arg sh "$sc_bin/bash" '.hookSpecificOutput.additionalContext | contains("Claude Code Bash tool shell: " + $sh + ".")' <<<"$sout" >/dev/null || fail "unsupported CLAUDE_CODE_SHELL (fish) must fall through to SHELL: $sout"
sc_run "$(sc_in)" CLAUDE_CODE_SHELL="$sc_bin/not-exec" SHELL="$sc_bin/zsh" PATH="$sc_bin"
jq -e --arg sh "$sc_bin/zsh" '.hookSpecificOutput.additionalContext | contains("Claude Code Bash tool shell: " + $sh + ".")' <<<"$sout" >/dev/null || fail "non-executable CLAUDE_CODE_SHELL must fall through to SHELL: $sout"
sc_run "$(sc_in)" CLAUDE_CODE_SHELL="$sc_bin/fish" SHELL="$sc_bin/fish" PATH="$sc_bin"
jq -e --arg sh "$sc_bin/zsh" '.hookSpecificOutput.additionalContext | contains("Claude Code Bash tool shell: " + $sh + ".")' <<<"$sout" >/dev/null || fail "unsupported CLAUDE_CODE_SHELL and SHELL (fish) must fall back to zsh before bash: $sout"
sc_run "$(sc_in)" CLAUDE_CODE_SHELL="$sc_bin/missing" SHELL="$sc_bin/not-exec" PATH="$sc_bin"
jq -e --arg sh "$sc_bin/zsh" '.hookSpecificOutput.additionalContext | contains("Claude Code Bash tool shell: " + $sh + ".")' <<<"$sout" >/dev/null || fail "auto-detection must pick zsh before bash: $sout"
# When PATH omits standard directories, CLI fallback still locates standard bash or zsh.
sc_run "$(sc_in)" PATH="$sc_empty"
jq -e '.hookSpecificOutput.additionalContext | test("Claude Code Bash tool shell: /(?:[^/]+/)*(?:zsh|bash)\\.")' <<<"$sout" >/dev/null \
  || fail "auto-detection must still find standard zsh/bash when PATH omits them: $sout"
# Controlled standardDirs module checks: bash-only fallback, missing-shell fail-open, and Unicode line/paragraph separators.
"$sc_bun" --no-env-file --config=/dev/null -e '
  import assert from "node:assert/strict";
  const { buildContext, isSafeDisplay, resolveShell } = await import(process.argv[1]);
  const [scBin, scOnlyBash, scEmpty] = process.argv.slice(2);
  assert.equal(resolveShell({ PATH: scEmpty }, [scOnlyBash]), `${scOnlyBash}/bash`);
  assert.equal(resolveShell({ PATH: scOnlyBash }, []), `${scOnlyBash}/bash`);
  assert.equal(resolveShell({ PATH: scEmpty }, []), null);
  assert.equal(buildContext(null), "");
  assert.equal(isSafeDisplay("/bin/zsh\u2028"), false);
  assert.equal(isSafeDisplay("/bin/zsh\u2029"), false);
  assert.equal(resolveShell({ CLAUDE_CODE_SHELL: `${scBin}/zsh\u2028`, SHELL: `${scBin}/bash`, PATH: scEmpty }, []), `${scBin}/bash`);
  assert.equal(resolveShell({ SHELL: `${scBin}/bash\u2029`, PATH: scEmpty }, [scOnlyBash]), `${scOnlyBash}/bash`);
  assert.equal(resolveShell({ PATH: `${scBin}\u2028:/nope` }, []), null);
' "$shellctx" "$sc_bin" "$sc_only_bash" "$sc_empty" || fail "shell-context module checks failed"
# Unsafe, relative, unlisted, and malformed inputs fail open quietly.
sc_run "$(sc_in)" CLAUDE_CODE_SHELL=$'/bin/zsh\ninject' SHELL="$sc_bin/bash" PATH="$sc_empty"
jq -e --arg sh "$sc_bin/bash" '.hookSpecificOutput.additionalContext | contains("Claude Code Bash tool shell: " + $sh + ".")' <<<"$sout" >/dev/null || fail "unsafe CLAUDE_CODE_SHELL must be ignored: $sout"
sc_run "$(sc_in)" CLAUDE_CODE_SHELL=$'/bin/zsh\u2028inject' SHELL="$sc_bin/bash" PATH="$sc_empty"
jq -e --arg sh "$sc_bin/bash" '.hookSpecificOutput.additionalContext | contains("Claude Code Bash tool shell: " + $sh + ".")' <<<"$sout" >/dev/null || fail "U+2028 in CLAUDE_CODE_SHELL must be ignored: $sout"
sc_run "$(sc_in)" CLAUDE_CODE_SHELL="./relative-bash" PATH="$sc_bin"
jq -e --arg sh "$sc_bin/zsh" '.hookSpecificOutput.additionalContext | contains("Claude Code Bash tool shell: " + $sh + ".")' <<<"$sout" >/dev/null || fail "relative CLAUDE_CODE_SHELL must fall back, not be used: $sout"
sc_run "$(sc_in fork)" SHELL="$sc_bin/zsh" PATH="$sc_bin"
sc_quiet "an unlisted source must print nothing"
sc_run "$(sc_in startup UserPromptSubmit)" SHELL="$sc_bin/zsh" PATH="$sc_bin"
sc_quiet "another event must print nothing"
sc_run 'not json' SHELL="$sc_bin/zsh" PATH="$sc_bin"
sc_quiet "malformed input must print nothing"
for marker in "$work"/executed-*; do
  [ ! -e "$marker" ] || fail "shell context must never execute candidate shells ($marker)"
done
echo "hooks probe passed: shell-context"

# --- hook stdin ----------------------------------------------------------------
# Non-blocking stdin that is late, split, or never written: each hook judges the
# whole payload; at the deadline the path guard blocks, the Alexandria guard asks,
# and the others fail open; every wait ends there without spinning.
python3 -I - "$pathguard" "$runctx" "$verifygate" "$specctx" "$alexguard" "$work/p1" "$helperpath" "$shellctx" "${js[@]}" <<'PY' || fail "hooks must read non-blocking stdin under a deadline"
import json, os, resource, subprocess, sys, time

pathguard, runctx, verifygate, specctx, alexguard, project, helperpath, shellctx = sys.argv[1:9]
js = sys.argv[9:]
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
delayed("shell context, late startup", shellctx, {"hook_event_name": "SessionStart", "source": "startup"}, 0, out=b"Claude Code Bash tool shell:")
delayed("shell context, split compact", shellctx, {"hook_event_name": "SessionStart", "source": "compact"}, 0, out=b"Claude Code Bash tool shell:", split=True)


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

# Never written, with the write end held open; they run together.
before = cpu()
began = time.monotonic()
waiting = [
    ("path guard", start(pathguard), 2, b"could not be read"),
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
    ("helper path", start(helperpath), b""),
    ("shell context", start(shellctx), b""),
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
python3 -I - "$root"/claude/hooks/b-{path-guard,run-context,verify-gate,spec-context,alexandria-guard,helper-path,shell-context}.mjs "$root/claude/bin/b-statusline.mjs" <<'PY' || fail "every stdin reader copy must be identical"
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
