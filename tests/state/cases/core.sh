# shellcheck shell=bash
# shellcheck disable=SC2154,SC2034,SC2088 # Variables are shared with state-probe.sh and the other files it sources; the quoted tilde is the literal text the CLI prints.
# init, approve, lock, step guards, resume, spec change, bounded rounds, unsafe folders.
# --- init: layout, self-ignoring folder, no tracked change -------------------
ok "$repo" s1 init demo
[ "$(phase "$repo")" = clarify ] || fail "init phase"
[ "$(cat "$repo/.b-agentic/.gitignore")" = '*' ] || fail ".gitignore must be '*'"
[ -z "$(git -C "$repo" status --porcelain)" ] || fail ".b-agentic must not appear in git status"
invalid "$repo" s1 init Bad_Slug

# --- runtime: recorded at init, optional for older runs, never an unknown value ------------
[ "$(jq -r .runtime "$(sfile "$repo")")" = claude ] || fail "init must record runtime claude"
repoRT="$work/repoRT"
make_repo "$repoRT"
ok "$repoRT" s1 init rt
jq 'del(.runtime)' "$(sfile "$repoRT")" >"$tmp" && cp "$tmp" "$(sfile "$repoRT")"
ok "$repoRT" s1 show
[ "$(jq -r .phase <<<"$out")" = clarify ] || fail "a run without runtime must still load: $out"
[ "$(jq -r '.runtime // "absent"' "$(sfile "$repoRT")")" = absent ] || fail "a legacy run must not be given an invented runtime"
[ "$(jq -r .schema "$(sfile "$repoRT")")" = 1 ] || fail "the state schema must stay 1"
# A stored run recorded by the retired OpenCode runtime stays readable (ADR-068).
jq '.runtime = "opencode"' "$(sfile "$repoRT")" >"$tmp" && cp "$tmp" "$(sfile "$repoRT")"
ok "$repoRT" s1 show
[ "$(jq -r .runtime <<<"$out")" = opencode ] || fail "a stored opencode run must stay readable: $out"
jq '.runtime = "vim"' "$(sfile "$repoRT")" >"$tmp" && cp "$tmp" "$(sfile "$repoRT")"
invalid "$repoRT" s1 show
grep -Fq 'invalid state: runtime' "$work/err" || fail "an unknown runtime must be named: $(cat "$work/err")"

# --- started_at: set at init, backfilled while init stays in history, optional if already truncated ------------
[ "$(jq -r '(.started_at | type == "string" and length > 0) and .started_at == .history[0].at' "$(sfile "$repo")")" = true ] \
  || fail "init must record started_at equal to history[0].at"
repoSA="$work/repoSA"
make_repo "$repoSA"
ok "$repoSA" s1 init sa
init_at=$(jq -r '.history[0].at' "$(sfile "$repoSA")")
jq 'del(.started_at)' "$(sfile "$repoSA")" >"$tmp" && cp "$tmp" "$(sfile "$repoSA")"
ok "$repoSA" s1 advance blocked --reason "backfill" --needs "nothing"
[ "$(jq -r .started_at "$(sfile "$repoSA")")" = "$init_at" ] \
  || fail "a write to an untruncated legacy run must backfill started_at from history[0].at"
jq 'del(.started_at) | .history_dropped = 1' "$(sfile "$repoSA")" >"$tmp" && cp "$tmp" "$(sfile "$repoSA")"
ok "$repoSA" s1 show
[ "$(jq -r '.started_at // "absent"' <<<"$out")" = absent ] \
  || fail "a truncated legacy run must load without an invented started_at: $out"
for bad_sa in '5' 'null' '""' '"not-a-date"' '"2026-02-31T00:00:00.000Z"' '"0000-01-01T00:00:00Z"' '"2026-11-26T00:00:00.000000\u0661Z"'; do
  jq ".started_at = $bad_sa" "$(sfile "$repoSA")" >"$tmp" && cp "$tmp" "$(sfile "$repoSA")"
  invalid "$repoSA" s1 show
  grep -Fq 'invalid state: started_at' "$work/err" || fail "an invalid started_at ($bad_sa) must be named: $(cat "$work/err")"
done
# Years 0001-0099 are valid ISO timestamps in both JS and Python validators.
jq '.history_dropped = 1 | .started_at = "0099-01-01T00:00:00Z"' "$(sfile "$repoSA")" >"$tmp" && cp "$tmp" "$(sfile "$repoSA")"
ok "$repoSA" s1 show
# Unpaired surrogate and conflicting timestamp vs retained init entry must both be refused.
cp "$(sfile "$repoSA")" "$work/repoSA-clean.json"
python3 -I -B - "$work/repoSA-clean.json" "$(sfile "$repoSA")" <<'PY'
import json, sys

with open(sys.argv[1], "r", encoding="utf-8") as fh:
    data = json.load(fh)
data["history_dropped"] = 0
data["started_at"] = "__SURROGATE__"
with open(sys.argv[2], "w", encoding="utf-8") as fh:
    fh.write(json.dumps(data).replace('"__SURROGATE__"', '"\\ud800"'))
PY
invalid "$repoSA" s1 show
grep -Fq 'invalid state: started_at' "$work/err" || fail "an unpaired surrogate started_at must be named: $(cat "$work/err")"
jq '.history_dropped = 0 | .started_at = "2000-01-01T00:00:00.000Z"' "$work/repoSA-clean.json" >"$tmp" && cp "$tmp" "$(sfile "$repoSA")"
invalid "$repoSA" s1 show
grep -Fq 'invalid state: started_at' "$work/err" || fail "a conflicting started_at must be named: $(cat "$work/err")"

# --- help, command names and the cwd refusal answer before any repository, run, or lock work (ADR-029)
nogit="$work/nogit"
mkdir -p "$nogit"
for help_arg in --help -h help; do
  ok "$nogit" s1 "$help_arg"
  grep -Fq 'Usage: b-state <command>' <<<"$out" || fail "help ($help_arg) must name b-state alone: $out"
  ! grep -Fq 'b-agentic/bin' <<<"$out" || fail "help ($help_arg) must name no wrapper folder: $out"
  grep -Fq 'lock [--takeover] | unlock' <<<"$out" || fail "help ($help_arg) must list every command: $out"
  grep -Fq 'record check --cmd C --exit N [--from FINGERPRINT] [--include-ignored P]...' <<<"$out" || fail "help ($help_arg) must list every record check option: $out"
  grep -Fq 'parallel_checks needs --from' <<<"$out" || fail "help ($help_arg) must say when record check needs --from: $out"
  ! grep -Fq 'worktree add' <<<"$out" || fail "help ($help_arg) must list no worktree command: $out"
done
state_hash() { sha256sum "$(sfile "$repo")" | cut -d' ' -f1; }
before=$(state_hash)
ok "$repo" s1 approve --help
grep -Fq 'Usage:' <<<"$out" || fail "approve --help must print the usage: $out"
[ "$before" = "$(state_hash)" ] || fail "--help must not change the state"
st "$repo" s1 record check --cmd "make test" --exit 0 --include-ignored -h
grep -Fq 'Usage:' <<<"$out" && fail "an option value that looks like -h must not print usage: $out"
[ "$before" = "$(state_hash)" ] || fail "a help-shaped option value must not change the state"
# Help beside a malformed option is still help: the mistake is not answered, the state is not touched.
for help_case in "approve --bogus --help" "approve --bogus -h" "help --bogus"; do
  # shellcheck disable=SC2086 # help_case is a deliberate word list.
  ok "$repo" s1 $help_case
  grep -Fq 'Usage:' <<<"$out" || fail "'$help_case' must print the usage: $out"
done
[ "$before" = "$(state_hash)" ] || fail "help beside a malformed option must not change the state"
# The valueless option must come last, so these run without the owner the helpers append.
raw() {
  rc=0
  out=$(cd "$repo" && "${js[@]}" "$cli" "$@" 2>"$work/err") || rc=$?
}
raw approve --help --owner
[ "$rc" -eq 0 ] || fail "help beside a valueless option must print the usage: rc=$rc $(cat "$work/err")"
grep -Fq 'Usage:' <<<"$out" || fail "help beside a valueless option must print the usage: rc=$rc $(cat "$work/err")"
[ "$before" = "$(state_hash)" ] || fail "help beside a valueless option must not change the state"
raw record step S-1 --by
[ "$rc" -eq 2 ] || fail "a valueless option without help must still be a usage error: rc=$rc $(cat "$work/err")"
grep -Fq -- '--by needs a value' "$work/err" || fail "a valueless option without help must still be a usage error: rc=$rc $(cat "$work/err")"
invalid "$repo" s1 approve --bogus
grep -Fq 'unknown argument: --bogus' "$work/err" || fail "a malformed option without help must still be a usage error: $(cat "$work/err")"
# A deleted current folder is read only when the repository is needed: help and the command name answer as elsewhere.
gone="$work/gone"
vanished() { # ARGS...: run b-state from a folder removed after the shell entered it.
  mkdir -p "$gone"
  rc=0
  out=$(cd "$gone" && rmdir "$gone" && "${js[@]}" "$cli" "$@" 2>"$work/err") || rc=$?
}
vanished --help
[ "$rc" -eq 0 ] || fail "help from a deleted folder must print the usage: rc=$rc $out $(cat "$work/err")"
grep -Fq 'Usage:' <<<"$out" || fail "help from a deleted folder must print the usage: rc=$rc $out $(cat "$work/err")"
vanished frobnicate
[ "$rc" -eq 2 ] || fail "an unknown command from a deleted folder must be a usage error: rc=$rc $(cat "$work/err")"
grep -Fq 'unknown command: frobnicate' "$work/err" || fail "an unknown command from a deleted folder must be a usage error: rc=$rc $(cat "$work/err")"
vanished show
[ "$rc" -eq 3 ] || fail "show from a deleted folder must be refused (exit 3): rc=$rc $(cat "$work/err")"
grep -Fq 'not inside a git worktree (cwd: unavailable); run it from inside the repository' "$work/err" || fail "the deleted-folder refusal must name the fix: $(cat "$work/err")"
invalid "$repo" s2 status # s1 holds the lock: the name is still judged first
grep -Fq 'unknown command: status; commands: init, show, approve' "$work/err" || fail "unknown command must list the commands: $(cat "$work/err")"
invalid "$repo" s1
grep -Fq 'missing command; commands: init, show' "$work/err" || fail "missing command must list the commands: $(cat "$work/err")"
# The retired parallel-step command is an unknown command like any other (ADR-042).
for action in add collect remove; do
  invalid "$repo" s1 worktree "$action" S-1
  grep -Eq 'unknown command: worktree; commands: .*unlock; --help' "$work/err" || fail "worktree $action must be an unknown command: $(cat "$work/err")"
done
invalid "$nogit" s1 status # outside git it is a usage error too, not a refusal
[ ! -e "$(dirname "$(sfile "$repo")")/mutex" ] || fail "an unknown command must leave no mutex"
[ "$before" = "$(state_hash)" ] || fail "an unknown command must not change the state"
refused "$nogit" s1 show
grep -Fq 'not inside a git worktree (cwd: ' "$work/err" || fail "the cwd refusal must name the folder: $(cat "$work/err")"
grep -Fq 'run it from inside the repository' "$work/err" || fail "the cwd refusal must say how to fix it: $(cat "$work/err")"

# --- approve needs valid, recorded artifacts; consent and branch target are validated
refused "$repo" s1 approve --commit yes --branch-target current
grep -Fq 'b-run write spec and b-run write plan' "$work/err" \
  || fail "the approve refusal must name the b-run write command of each missing kind: $(cat "$work/err")"
run_dir=$(dirname "$(sfile "$repo")")
printf '# Spec\nhand written, no criteria\n' >"$run_dir/spec.md"
refused "$repo" s1 approve --commit yes --branch-target current # unrecorded file
rm -f "$run_dir/spec.md"
ok "$repo" s1 check
grep -Fq 'write spec' <<<"$(jq -r '.next[0]' <<<"$out")" || fail "clarify must owe the spec first: $out"
write_artifacts "$repo" 2
ok "$repo" s1 check
grep -Fq 'approve --commit yes --branch-target current' <<<"$(jq -r '.next[-1]' <<<"$out")" \
  || fail "clarify must name the approval the spec records: $out"
invalid "$repo" s1 approve --commit yes --branch-target "bad target"
ok "$repo" s1 approve --commit yes --branch-target current
[ "$(phase "$repo")" = approved ] || fail "approve phase"
ok "$repo" s1 check
[ "$(jq -c .next <<<"$out")" = '["b-state advance implement"]' ] || fail "approved must owe advance implement: $out"
B_AGENTIC_HELPER_DIR='~/.pi/agent/b-agentic/bin' ok "$repo" s1 check
[ "$(jq -c .next <<<"$out")" = '["b-state advance implement"]' ] || fail "the helper folder override must not reach the next line: $out"
B_AGENTIC_HELPER_DIR='x; rm -rf y' ok "$repo" s1 check
[ "$(jq -c .next <<<"$out")" = '["b-state advance implement"]' ] || fail "an unsafe helper folder override must not change the next line: $out"
[ "$(jq -c '[.history[].op]' "$(sfile "$repo")")" = '["init","approve"]' ] || fail "every write must add one history entry"
[ "$(jq -r '.history[1] | .from + ">" + .to + " " + (.detail.spec | length | tostring)' "$(sfile "$repo")")" = "clarify>approved 64" ] \
  || fail "the approval entry must carry the phases and the spec hash"
[ "$(jq -r '.ac | keys | join(",")' "$(sfile "$repo")")" = "AC-1,AC-2" ] || fail "AC ids"
[ "$(jq -r '.spec.plan_sha256 | length' "$(sfile "$repo")")" = 64 ] || fail "the plan hash must be recorded at approval"
# A history entry written for a parallel step before ADR-042 still loads.
cp "$(sfile "$repo")" "$work/repo-state-before-flag.json"
jq '.history[1].detail.worktree = true' "$work/repo-state-before-flag.json" >"$(sfile "$repo")"
ok "$repo" s1 show
[ "$(jq -r '.history[1].detail.worktree' <<<"$out")" = true ] || fail "an old worktree flag must stay in the history: $out"
ok "$repo" s1 check
cp "$work/repo-state-before-flag.json" "$(sfile "$repo")"

# --- another session cannot write while the lock is held ----------------------
refused "$repo" s2 advance implement
ok "$repo" s2 check --takeover
ok "$repo" s2 lock --takeover
refused "$repo" s1 advance implement
ok "$repo" s1 lock --takeover

# --- AC-1: step guards -------------------------------------------------------
refused "$repo" s1 advance review # not reachable from approved
ok "$repo" s1 advance implement
printf 'b\n' >"$repo/a.txt"
refused "$repo" s1 advance qa # not reachable from implement
apply_steps "$repo"
ok "$repo" s1 advance verify
refused "$repo" s1 advance review # no passing checks yet
ok "$repo" s1 record check --cmd "make test" --exit 0
ok "$repo" s1 advance review --trigger "workflow policy"
keep_report "$repo"
ok "$repo" s1 record review --verdict "READY FOR PR" --gate reviewer --gate-reason "reviewer gate" --trigger "workflow policy"
ok "$repo" s1 advance qa
refused "$repo" s1 advance commit                # no QA verdict yet
refused "$repo" s1 record qa --verdict "QA PASS" # qa.md is not written yet
jq -n '{rows: [{ac: "AC-1", evidence: "automated", command: "make test", result: "pass"},
  {ac: "AC-2", evidence: "automated", command: "make test", result: "waived", waived_by: "user"}],
  regression_scope: "all", not_covered: [], verdict: "QA PASS"}' | br "$repo" s1 write qa >/dev/null || fail "write qa"
refused "$repo" s1 record qa --verdict "QA FAIL" # differs from qa.md
ok "$repo" s1 record qa --verdict "QA PASS"
refused "$repo" s1 advance commit      # criteria not passed yet
refused "$repo" s1 record ac AC-1 fail # differs from qa.md
ok "$repo" s1 record ac AC-1 pass
ok "$repo" s1 record ac AC-2 waived
refused "$repo" s1 advance "done" # commit consent was given: the run ends through commit
grep -Fq 'through commit' "$work/err" || fail "a run with commit consent must not end at QA: $(cat "$work/err")"

# A QA PASS for another candidate does not allow the commit; state is unchanged.
printf 'c\n' >"$repo/a.txt"
before=$(jq -S 'del(.updated_at)' "$(sfile "$repo")")
refused "$repo" s1 advance commit
[ "$before" = "$(jq -S 'del(.updated_at)' "$(sfile "$repo")")" ] || fail "refused advance must not change state"
printf 'b\n' >"$repo/a.txt"

# Without recorded consent the commit is refused even with passing evidence.
repo2="$work/repo2"
make_repo "$repo2"
ok "$repo2" s1 init nocommit
CONSENT_COMMIT=no write_artifacts "$repo2" 1
ok "$repo2" s1 approve --commit no --branch-target current
ok "$repo2" s1 advance implement
printf 'b\n' >"$repo2/a.txt"
apply_steps "$repo2"
ok "$repo2" s1 advance verify
ok "$repo2" s1 record check --cmd "make test" --exit 0
ok "$repo2" s1 record review --low-risk "docs-only change, no trigger"
ok "$repo2" s1 advance qa
write_qa "$repo2" 1 "QA PASS" pass
ok "$repo2" s1 record qa --verdict "QA PASS"
ok "$repo2" s1 record ac AC-1 pass
refused "$repo2" s1 advance commit
grep -Fq 'consent' "$work/err" || fail "refusal must name the missing consent: $(cat "$work/err")"
# The spec's consent decides: a state.json edited to say yes cannot pass the gate.
tmp2=$(mktemp -p "$work")
jq '.consent.commit = true' "$(sfile "$repo2")" >"$tmp2" && cp "$tmp2" "$(sfile "$repo2")"
refused "$repo2" s1 advance commit
grep -Fq 'approved spec' "$work/err" || fail "the gate must name the approved spec: $(cat "$work/err")"

# --- AC-2: a changed tree voids the evidence on resume ------------------------
printf 'changed while stopped\n' >"$repo/a.txt"
ok "$repo" s1 check
[ "$(jq -r .ok <<<"$out")" = true ] || fail "check ok after void"
[ "$(phase "$repo")" = verify ] || fail "resume must return to verify: $(phase "$repo")"
[ "$(jq -r '.review.verdict + .qa.verdict' "$(sfile "$repo")")" = "" ] || fail "verdicts must be voided"
[ "$(jq -r '.ac["AC-1"].status' "$(sfile "$repo")")" = pending ] || fail "AC status must be reset"
grep -Fq 'void' <<<"$out" || fail "check must say the evidence is void"

# --- spec change after approval blocks the run --------------------------------
printf '\n- AC-3: sneaked in\n' >>"$run_dir/spec.md"
refused "$repo" s1 advance review
refused "$repo" s1 check
[ "$(jq -r .ok <<<"$out")" = false ] || fail "spec change must not be ok"
[ "$(phase "$repo")" = blocked ] || fail "spec change must block"
grep -Fq 'ask the user: spec or plan changed' <<<"$(jq -r '.next[0]' <<<"$out")" || fail "a blocked run must owe the user decision: $out"
[ "$(jq -r '.history[-1] | .op + " " + .to + " " + .detail.reason' "$(sfile "$repo")")" = "check blocked spec or plan changed after approval" ] \
  || fail "a block found by check must be recorded with its reason"
entries=$(jq '.history | length' "$(sfile "$repo")")
refused "$repo" s1 check
[ "$(jq '.history | length' "$(sfile "$repo")")" = "$entries" ] || fail "re-checking a run blocked for the same reason must not add history"
refused "$repo" s1 unblock verify --reason "keep going" # spec still differs
ok "$repo" s1 unblock clarify --reason "re-approve"
[ "$(phase "$repo")" = clarify ] || fail "unblock to clarify"

# --- bounded rounds: the third failure blocks --------------------------------
repo3="$work/repo3"
make_repo "$repo3"
ok "$repo3" s1 init rounds
write_artifacts "$repo3" 1
ok "$repo3" s1 approve --commit yes --branch-target current
ok "$repo3" s1 advance implement
printf 'x\n' >"$repo3/a.txt"
apply_steps "$repo3"
ok "$repo3" s1 advance verify
ok "$repo3" s1 record check --cmd "make test" --exit 1
ok "$repo3" s1 record check --cmd "make test" --exit 1
[ "$(phase "$repo3")" = verify ] || fail "two failures must not block"
ok "$repo3" s1 record check --cmd "make test" --exit 1
[ "$(phase "$repo3")" = blocked ] || fail "third failure must block"
[ "$(jq -r .attempts.verify "$(sfile "$repo3")")" = 3 ] || fail "attempt counter"
[ "$(jq -c '.history[-1] | [.op, .from, .to, .detail.cmd, .detail.exit, .detail.reason]' "$(sfile "$repo3")")" \
  = '["record check","verify","blocked","make test",1,"3 failed verify attempts"]' ] || fail "the blocking check must be recorded with its reason"
# The unblock reason is kept: it is the only record of what the user decided.
ok "$repo3" s1 unblock verify --reason "user accepted the flaky test"
[ "$(jq -c '.history[-1] | [.op, .from, .to, .detail.reason]' "$(sfile "$repo3")")" \
  = '["unblock","blocked","verify","user accepted the flaky test"]' ] || fail "the unblock reason must be kept in history"

# --- a check that could not run (exit 126/127) has its own bound --------------
repo3n="$work/repo3n"
make_repo "$repo3n"
ok "$repo3n" s1 init notrun
write_artifacts "$repo3n" 1
ok "$repo3n" s1 approve --commit yes --branch-target current
ok "$repo3n" s1 advance implement
printf 'n\n' >"$repo3n/a.txt"
apply_steps "$repo3n"
ok "$repo3n" s1 advance verify
ok "$repo3n" s1 record check --cmd "make test" --exit 127
[ "$(jq -c '[.phase, .attempts.verify, .attempts.verify_not_run, .candidate.checks]' "$(sfile "$repo3n")")" \
  = '["verify",0,1,[{"cmd":"make test","exit":127}]]' ] || fail "exit 127 must be recorded and counted apart from failed checks"
[ "$(jq -c '[.attempts, .not_run]' <<<"$out")" = '[0,1]' ] || fail "record check must report both counters: $out"
ok "$repo3n" s1 check
grep -Fq 'make test' <<<"$(jq -r '.next | join("\n")' <<<"$out")" || fail "a check that could not run must still be owed: $out"
refused "$repo3n" s1 record review --low-risk "docs-only"
refused "$repo3n" s1 advance review --trigger "workflow policy"
ok "$repo3n" s1 record check --cmd "make test" --exit 1
ok "$repo3n" s1 record check --cmd "make test" --exit 126
[ "$(jq -c '[.phase, .attempts.verify, .attempts.verify_not_run]' "$(sfile "$repo3n")")" = '["verify",1,2]' ] \
  || fail "exit 1 and exit 126 must count apart"
ok "$repo3n" s1 record check --cmd "make test" --exit 127
[ "$(jq -c '[.phase, .blocked.reason, .blocked.needs, .attempts.verify]' "$(sfile "$repo3n")")" \
  = '["blocked","3 checks could not run (exit 126/127)","user decision",1]' ] || fail "the third check that could not run must block"
[ "$(jq -c '.history[-1] | [.op, .from, .to, .detail.cmd, .detail.exit, .detail.reason]' "$(sfile "$repo3n")")" \
  = '["record check","verify","blocked","make test",127,"3 checks could not run (exit 126/127)"]' ] \
  || fail "the blocking check that could not run must be recorded with its reason"
ok "$repo3n" s1 unblock verify --reason "user fixed the command"
[ "$(jq -c '[.attempts.verify, .attempts.verify_not_run]' "$(sfile "$repo3n")")" = '[0,0]' ] \
  || fail "unblock verify must reset both verify counters"
# A state written before the counter existed loads with it at 0; a wrong type is invalid.
jq 'del(.attempts.verify_not_run)' "$(sfile "$repo3n")" >"$tmp" && cp "$tmp" "$(sfile "$repo3n")"
ok "$repo3n" s1 show
[ "$(jq -r .attempts.verify_not_run <<<"$out")" = 0 ] || fail "a state without verify_not_run must load as 0: $out"
jq '.attempts.verify_not_run = "1"' "$(sfile "$repo3n")" >"$tmp" && cp "$tmp" "$(sfile "$repo3n")"
invalid "$repo3n" s1 show

# --- invalid state and unsafe folders fail closed -----------------------------
repo4="$work/repo4"
make_repo "$repo4"
ok "$repo4" s1 init broken
printf '{"schema":1,"phase":"nonsense"}\n' >"$(sfile "$repo4")"
invalid "$repo4" s1 show
printf 'not json\n' >"$(sfile "$repo4")"
invalid "$repo4" s1 show

repo5="$work/repo5"
make_repo "$repo5"
mkdir -p "$work/elsewhere/runs"
ln -s "$work/elsewhere" "$repo5/.b-agentic"
refused "$repo5" s1 init linked

# --- init hint: more than 40 run folders suggest `b_run.py prune`, count only, nothing is deleted ---
hintrepo="$work/hint-few"
make_repo "$hintrepo"
ok "$hintrepo" s1 init seed
for i in $(seq 1 38); do mkdir "$hintrepo/.b-agentic/runs/20260101-old-$i"; done
ok "$hintrepo" s1 init second --replace # 39 earlier folders and the new run: 40
[ "$(jq 'has("hint")' <<<"$out")" = false ] || fail "40 run folders must not carry a hint: $out"
hintrepo="$work/hint-many"
make_repo "$hintrepo"
ok "$hintrepo" s1 init seed
for i in $(seq 1 39); do mkdir "$hintrepo/.b-agentic/runs/20260101-old-$i"; done
ok "$hintrepo" s1 init second --replace # 40 earlier folders and the new run: 41
grep -Fq 'b-run prune' <<<"$(jq -r '.hint // ""' <<<"$out")" || fail "41 run folders must carry a prune hint: $out"
[ "$(find "$hintrepo/.b-agentic/runs" -mindepth 1 -maxdepth 1 | wc -l | tr -d ' ')" = 41 ] || fail "init must delete no run folder"
