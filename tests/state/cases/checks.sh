# shellcheck shell=bash
# shellcheck disable=SC2154,SC2034,SC2088 # Variables are shared with state-probe.sh and the other files it sources; the quoted tilde is the literal text the CLI prints.
# Plan checks, checks run together, and one command at a time per run.
# --- every approved plan check must pass before review, a low-risk exception, or QA ---
repoH="$work/repoH"
make_repo "$repoH"
ok "$repoH" s1 init allchecks
spec_json 1 | br "$repoH" s1 write spec >/dev/null || fail "write spec (repoH)"
plan_json | jq '.checks += ["make lint"]' | br "$repoH" s1 write plan >/dev/null || fail "write plan (repoH)"
ok "$repoH" s1 approve --commit yes --branch-target current
ok "$repoH" s1 advance implement
printf 'h\n' >"$repoH/a.txt"
apply_steps "$repoH"
ok "$repoH" s1 advance verify
ok "$repoH" s1 record check --cmd "make test" --exit 0
before=$(jq -S . "$(sfile "$repoH")")
refused "$repoH" s1 advance review --trigger "workflow policy"
grep -Fq 'make lint' "$work/err" || fail "the missing plan check must be named: $(cat "$work/err")"
refused "$repoH" s1 record review --low-risk "docs-only"
[ "$before" = "$(jq -S . "$(sfile "$repoH")")" ] || fail "a refused step must not change the state"
ok "$repoH" s1 check
[ "$(jq -r '.next | length' <<<"$out")" = 1 ] || fail "verify must owe only the missing check: $out"
[ "$(jq -r '.next[0]' <<<"$out")" = "run \`make lint\`, then b-state record check --cmd 'make lint' --exit <its exit code>" ] \
  || fail "verify must name the missing check command, as it always did: $out"
ok "$repoH" s1 record check --cmd "make lint" --exit 1
refused "$repoH" s1 advance review --trigger "workflow policy" # recorded, but not passing
ok "$repoH" s1 record check --cmd "make lint" --exit 0
ok "$repoH" s1 check
grep -Fq 'classify risk' <<<"$(jq -r '.next[0]' <<<"$out")" || fail "verify with every check passing must owe the risk decision: $out"
ok "$repoH" s1 record review --low-risk "docs-only"
ok "$repoH" s1 check
[ "$(jq -c .next <<<"$out")" = '["b-state advance qa"]' ] || fail "a recorded low-risk exception must owe advance qa: $out"
# QA re-checks the plan checks: a state edited to drop one cannot move on.
jq '.candidate.checks |= map(select(.cmd != "make lint"))' "$(sfile "$repoH")" >"$tmp" && cp "$tmp" "$(sfile "$repoH")"
refused "$repoH" s1 advance qa
grep -Fq 'make lint' "$work/err" || fail "advance qa must name the missing plan check: $(cat "$work/err")"
# A run already past verify with a plan check missing (recorded before this rule, or edited)
# goes back to verify on check, and is told which check it owes; its review obligation stays.
ok "$repoH" s1 record check --cmd "make lint" --exit 0
ok "$repoH" s1 advance review --trigger "workflow policy"
jq '.candidate.checks |= map(select(.cmd != "make lint"))' "$(sfile "$repoH")" >"$tmp" && cp "$tmp" "$(sfile "$repoH")"
ok "$repoH" s1 check
[ "$(phase "$repoH")" = verify ] || fail "a run past verify with a plan check missing must return to verify: $(phase "$repoH")"
[ "$(jq -r '.history[-1] | .op + " " + .detail.reason' "$(sfile "$repoH")")" = "check plan checks incomplete: evidence void" ] \
  || fail "the return to verify must be recorded with its reason"
grep -Fq "record check --cmd 'make test'" <<<"$(jq -r '.next | join("\n")' <<<"$out")" || fail "the voided checks must be owed again: $out"
ok "$repoH" s1 record check --cmd "make test" --exit 0
ok "$repoH" s1 record check --cmd "make lint" --exit 0
ok "$repoH" s1 check
[ "$(jq -c .next <<<"$out")" = "[\"b-state advance review --trigger 'workflow policy'\"]" ] || fail "the review obligation must survive the return to verify: $out"
refused "$repoH" s1 record review --low-risk "docs-only"

# --- checks a plan lists to run together count only for the candidate they started on ------
par_plan() { plan_json | jq '.checks += ["make lint", "make docs"] | .parallel_checks = ["make lint", "make test"]'; }
started() { jq -r '.next[0]' <<<"$out" | grep -o -- '--from [0-9a-f]\{64\}' | cut -d' ' -f2; }
repoK="$work/repoK"
make_repo "$repoK"
printf 'artifact.out\n' >"$repoK/.gitignore"
git -C "$repoK" add .gitignore
git -C "$repoK" commit -qm "ignore artifact"
ok "$repoK" s1 init together
spec_json 1 | br "$repoK" s1 write spec >/dev/null || fail "write spec (repoK)"
par_plan | br "$repoK" s1 write plan >/dev/null || fail "write plan (repoK)"
ok "$repoK" s1 approve --commit yes --branch-target current
ok "$repoK" s1 advance implement
printf 'p\n' >"$repoK/a.txt"
printf 'built\n' >"$repoK/artifact.out"
apply_steps "$repoK"
ok "$repoK" s1 advance verify
ok "$repoK" s1 check
[ "$(jq -r '.next | length' <<<"$out")" = 2 ] || fail "the listed checks share one line: $out"
grep -Fq "these checks may run at the same time: \`make test\`, \`make lint\`; then for each b-state record check" <<<"$(jq -r '.next[0]' <<<"$out")" \
  || fail "the listed checks must be named together, in plan order: $out"
[ "$(jq -r '.next[1]' <<<"$out")" = "run \`make docs\`, then b-state record check --cmd 'make docs' --exit <its exit code>" ] \
  || fail "a check that is not listed keeps its line: $out"
[ -n "$(started)" ] || fail "the line must carry the fingerprint the checks start on: $out"
# The included artifact is named on the check that runs alone; it is part of the candidate from then on.
ok "$repoK" s1 record check --cmd "make docs" --exit 0 --include-ignored artifact.out
ok "$repoK" s1 check
from=$(started)
[ "$from" = "$(jq -r .candidate.fingerprint "$(sfile "$repoK")")" ] || fail "--from must be the current candidate fingerprint: $out"
before=$(jq -S . "$(sfile "$repoK")")
refused "$repoK" s1 record check --cmd "make test" --exit 0
grep -Fq -- '--from' "$work/err" || fail "a listed check without --from must be told to pass it: $(cat "$work/err")"
invalid "$repoK" s1 record check --cmd "make test" --exit 0 --from nope
invalid "$repoK" s1 record check --cmd "make test" --exit 0 --from "$from" --include-ignored other.out
grep -Fq 'include-ignored' "$work/err" || fail "a changed included set must be named: $(cat "$work/err")"
[ "$before" = "$(jq -S . "$(sfile "$repoK")")" ] || fail "a refused or invalid record must not change the state"
ok "$repoK" s1 record check --cmd "make test" --exit 0 --from "$from" --include-ignored artifact.out
[ "$(jq -c '[.candidate.checks[] | select(.cmd == "make test") | .exit]' "$(sfile "$repoK")")" = '[0]' ] || fail "a check that ran on the current candidate is recorded"
ok "$repoK" s1 check
grep -Fq "may run at the same time: \`make lint\`; then" <<<"$(jq -r '.next[0]' <<<"$out")" || fail "only the listed check still owed is named: $out"
[ "$(jq -r '.next | length' <<<"$out")" = 1 ] || fail "recorded checks are not owed again: $out"
# The candidate moves while a listed check runs: its result belongs to no candidate.
printf 'p2\n' >"$repoK/a.txt"
ok "$repoK" s1 record check --cmd "make lint" --exit 0 --from "$from"
[ "$(jq -c '[.recorded, .attempts, .phase]' <<<"$out")" = '[false,1,"verify"]' ] || fail "a check of a moved candidate must not be recorded: $out"
[ "$(jq -c '[(.candidate.checks | length), .candidate.fingerprint != $f, .attempts.verify]' --arg f "$from" "$(sfile "$repoK")")" = '[0,true,1]' ] \
  || fail "a moved candidate has no results and costs one verify attempt"
[ "$(jq -c '.history[-1] | [.op, .detail.cmd, .detail.reason, .detail.exit]' "$(sfile "$repoK")")" = '["record check","make lint","the candidate changed while the check ran",null]' ] \
  || fail "the lost check must be recorded with its reason and no result"
refused "$repoK" s1 advance review --trigger "workflow policy"
# --from is optional for a check that is not listed, with the same meaning.
ok "$repoK" s1 record check --cmd "make docs" --exit 0 --from "$from"
[ "$(jq -c '[.recorded, .attempts]' <<<"$out")" = '[false,2]' ] || fail "an unlisted check with a stale --from is not recorded either: $out"
ok "$repoK" s1 record check --cmd "make lint" --exit 0 --from "$from"
[ "$(jq -c '[.recorded, .phase]' <<<"$out")" = '[false,"blocked"]' ] || fail "the third lost check must block the run: $out"
[ "$(jq -c '[(.candidate.checks | length), .blocked.reason]' "$(sfile "$repoK")")" = '[0,"3 failed verify attempts"]' ] \
  || fail "the block must name the verify limit and leave no result"
# A quick run has no approval round, so nobody would have accepted the list.
repoKQ="$work/repoKQ"
make_repo "$repoKQ"
ok "$repoKQ" s1 init quicktogether
CONSENT_COMMIT=no spec_json 1 a.txt | jq '.size = "quick"' | br "$repoKQ" s1 write spec >/dev/null || fail "write quick spec (repoKQ)"
par_plan | br "$repoKQ" s1 write plan >/dev/null || fail "write plan (repoKQ)"
refused "$repoKQ" s1 approve --commit no --branch-target current --size quick
grep -Fq 'parallel checks' "$work/err" || fail "a quick run with parallel checks must be refused by name: $(cat "$work/err")"

# --- a review may start beside the last check (ADR-073), with the gates unchanged --------
# The reviewer is briefed in verify and returns before anything is recorded.
early_run() { # REPO: a full run in verify whose one plan check has no result yet; sets $from.
  make_repo "$1"
  ok "$1" s1 init early
  spec_json 1 | br "$1" s1 write spec >/dev/null || fail "write spec ($1)"
  plan_json | br "$1" s1 write plan >/dev/null || fail "write plan ($1)"
  ok "$1" s1 approve --commit yes --branch-target current
  ok "$1" s1 advance implement
  printf 'e\n' >"$1/a.txt"
  apply_steps "$1"
  ok "$1" s1 advance verify
  ok "$1" s1 check
  # The state has no fingerprint before the first result: it comes from the freeze the review takes anyway.
  from=$(cd "$1" && node "$root/claude/bin/b-candidate-snapshot.mjs" --fingerprint)
  grep -Fxq "No passing result yet: \`make test\`" <<<"$(br "$1" s1 handoff review)" || fail "the early packet must name the pending check ($1)"
}
repoE="$work/repoE"
early_run "$repoE"
refused "$repoE" s1 advance review --trigger "workflow policy"
ok "$repoE" s1 record check --cmd "make test" --exit 0 --from "$from"
ok "$repoE" s1 advance review --trigger "workflow policy"
keep_report "$repoE"
ok "$repoE" s1 record review --verdict "READY FOR PR" --gate reviewer --gate-reason "reviewer gate only" --trigger "workflow policy"
ok "$repoE" s1 advance qa
# The check fails: the run stays in verify, so no report or verdict can be recorded.
repoF="$work/repoF"
early_run "$repoF"
ok "$repoF" s1 record check --cmd "make test" --exit 1 --from "$from"
refused "$repoF" s1 advance review --trigger "workflow policy"
refused "$repoF" s1 record review --verdict "READY FOR PR" --gate reviewer --gate-reason "reviewer gate only" --trigger "workflow policy"
[ "$(jq -c '[.phase, .attempts.verify]' "$(sfile "$repoF")")" = '["verify",1]' ] || fail "a failed early check must cost one verify attempt in verify"
# The blockers fixed from the discarded report are recorded as follow-ups, and the run reaches a new review.
jq -n '{items: [{id: "F-1", source: "review", kind: "blocker", summary: "s", disposition: "fixed", reason: "r", sweep: "w",
  blocker_class: "correctness regression", escaped_from: "implement"}]}' | br "$repoF" s1 write followups >/dev/null || fail "write followups (repoF)"
printf 'e3\n' >"$repoF/a.txt"
ok "$repoF" s1 record check --cmd "make test" --exit 0
ok "$repoF" s1 advance review --trigger "workflow policy"
keep_report "$repoF"
ok "$repoF" s1 record review --verdict "READY FOR PR" --gate reviewer --gate-reason "reviewer gate only" --trigger "workflow policy"
ok "$repoF" s1 advance qa
# A failure with nothing to fix: the full check passes on the same candidate, and the round keeps both reports (ADR-080).
repoF2="$work/repoF2"
early_run "$repoF2"
ok "$repoF2" s1 record check --cmd "make test" --exit 1 --from "$from"
refused "$repoF2" s1 advance review --trigger "workflow policy"
ok "$repoF2" s1 record check --cmd "make test" --exit 0 --from "$from"
ok "$repoF2" s1 advance review --trigger "workflow policy"
keep_report "$repoF2"
keep_report "$repoF2"
ok "$repoF2" s1 record review --verdict "READY FOR PR" --gate reviewer --gate-reason "reviewer gate only" --trigger "workflow policy"
ok "$repoF2" s1 advance qa
# The candidate moved while the check and the reviewer ran: nothing is recorded for either.
repoG="$work/repoG"
early_run "$repoG"
printf 'e2\n' >"$repoG/a.txt"
ok "$repoG" s1 record check --cmd "make test" --exit 0 --from "$from"
[ "$(jq -r .recorded <<<"$out")" = false ] || fail "an early check of a moved candidate must not be recorded: $out"
refused "$repoG" s1 advance review --trigger "workflow policy"

# --- a ready verdict needs every plan check, even for a run already in review -------------
repoI="$work/repoI"
early_run "$repoI"
ok "$repoI" s1 record check --cmd "make test" --exit 0
ok "$repoI" s1 advance review --trigger "workflow policy"
keep_report "$repoI"
jq '.candidate.checks = []' "$(sfile "$repoI")" >"$tmp" && cp "$tmp" "$(sfile "$repoI")"
for verdict in "READY FOR PR" "READY WITH FOLLOW-UPS"; do
  refused "$repoI" s1 record review --verdict "$verdict" --gate reviewer --gate-reason "reviewer gate only"
  grep -Fq 'make test' "$work/err" || fail "$verdict must name the missing check: $(cat "$work/err")"
done
refused "$repoI" s1 advance qa

# --- a check run before verify counts when the tree is still the one it started on ---------
reuse_run() { # REPO: a run in implement whose plan check starts after the last edit; sets $from.
  make_repo "$1"
  ok "$1" s1 init reuse
  write_artifacts "$1" 1
  ok "$1" s1 approve --commit yes --branch-target current
  ok "$1" s1 advance implement
  printf 'r\n' >"$1/a.txt"
  from=$(fingerprint_of "$1")
  apply_steps "$1"
  ok "$1" s1 advance verify
}
repoJ="$work/repoJ"
reuse_run "$repoJ"
ok "$repoJ" s1 record check --cmd "make test" --exit 0 --from "$from"
[ "$(jq -c .candidate.checks "$(sfile "$repoJ")")" = '[{"cmd":"make test","exit":0}]' ] || fail "a check started in implement must be recorded: $out"
repoJ2="$work/repoJ2"
reuse_run "$repoJ2"
printf 'edited\n' >"$repoJ2/a.txt"
ok "$repoJ2" s1 record check --cmd "make test" --exit 0 --from "$from"
[ "$(jq -r .recorded <<<"$out")" = false ] || fail "a check started before an edit must not be recorded: $out"

# --- NEEDS FIXES can be recorded with the last check stopped (ADR-074) --------------------
# stop_run REPO: verify with `make lint` passed and `make test` still running; sets $from.
stop_run() {
  make_repo "$1"
  ok "$1" s1 init stop
  spec_json 1 | br "$1" s1 write spec >/dev/null || fail "write spec ($1)"
  plan_json | jq '.checks += ["make lint"]' | br "$1" s1 write plan >/dev/null || fail "write plan ($1)"
  ok "$1" s1 approve --commit yes --branch-target current
  ok "$1" s1 advance implement
  printf 's\n' >"$1/a.txt"
  apply_steps "$1"
  ok "$1" s1 advance verify
  ok "$1" s1 record check --cmd "make lint" --exit 0
  from=$(fingerprint_of "$1")
}
stopped=(advance review --trigger "workflow policy" --stopped-check "make test" --from)
needs_fixes=(record review --verdict "NEEDS FIXES" --gate reviewer --gate-reason "reviewer gate only")
repoS="$work/repoS"
stop_run "$repoS"
ok "$repoS" s1 "${stopped[@]}" "$from"
[ "$(jq -c '[.phase, .review.stopped_check]' "$(sfile "$repoS")")" = '["review","make test"]' ] || fail "the stopped check must be recorded: $out"
keep_report "$repoS" "NEEDS FIXES"
blocker_followup "$repoS"
ok "$repoS" s1 "${needs_fixes[@]}"
[ "$(jq -c '[.review.verdict, .review.round, .attempts.review_needs_fixes, [.candidate.checks[].cmd], .attempts.verify]' "$(sfile "$repoS")")" \
  = '["NEEDS FIXES",1,1,["make lint"],0]' ] || fail "the round counts and the stopped check has no result: $(jq -c . "$(sfile "$repoS")")"
ok "$repoS" s1 check
[ "$(phase "$repoS")" = review ] || fail "a recorded NEEDS FIXES must stay in review: $out"
[ "$(jq -c .next <<<"$out")" = '["b-state advance fix"]' ] || fail "NEEDS FIXES must owe the fix: $out"
ok "$repoS" s1 advance fix
printf 's2\n' >"$repoS/a.txt"
ok "$repoS" s1 advance verify
ok "$repoS" s1 check
for cmd in "make test" "make lint"; do
  grep -Fq "record check --cmd '$cmd'" <<<"$(jq -r '.next | join("\n")' <<<"$out")" || fail "the next verify must owe $cmd: $out"
done
# The third such round in a row blocks like any other.
repoS3="$work/repoS3"
stop_run "$repoS3"
jq '.attempts.review_needs_fixes = 2' "$(sfile "$repoS3")" >"$tmp" && cp "$tmp" "$(sfile "$repoS3")"
ok "$repoS3" s1 "${stopped[@]}" "$from"
keep_report "$repoS3" "NEEDS FIXES"
blocker_followup "$repoS3"
ok "$repoS3" s1 "${needs_fixes[@]}"
[ "$(jq -c '[.phase, .blocked.reason]' "$(sfile "$repoS3")")" = '["blocked","3 consecutive NEEDS FIXES rounds"]' ] || fail "the third round must block: $out"
# A plan whose only check was stopped still binds the review to the candidate.
repoS1="$work/repoS1"
early_run "$repoS1"
ok "$repoS1" s1 "${stopped[@]}" "$from"
[ "$(jq -r .candidate.fingerprint "$(sfile "$repoS1")")" = "$from" ] || fail "the stopped check's fingerprint is the candidate"
keep_report "$repoS1" "NEEDS FIXES"
blocker_followup "$repoS1"
ok "$repoS1" s1 "${needs_fixes[@]}"

# Only the one pending check can be stopped, and only NEEDS FIXES follows it.
repoT1="$work/repoT1"
stop_run "$repoT1"
before=$(snap "$repoT1")
refused "$repoT1" s1 advance review --trigger "workflow policy" --stopped-check "make docs" --from "$from"
refused "$repoT1" s1 advance review --trigger "workflow policy" --stopped-check "make lint" --from "$from" # it has a result
refused "$repoT1" s1 advance review --trigger "workflow policy" --stopped-check "make test"
invalid "$repoT1" s1 "${stopped[@]}" nope
refused "$repoT1" s1 "${stopped[@]}" "$(printf '0%.0s' {1..64})"
[ "$before" = "$(snap "$repoT1")" ] || fail "a refused stop must not change the state"
ok "$repoT1" s1 record check --cmd "make test" --exit 1
before=$(snap "$repoT1")
refused "$repoT1" s1 "${stopped[@]}" "$from" # a failed check is not a stopped one
[ "$before" = "$(snap "$repoT1")" ] || fail "a failed check must not be stopped"
repoT2="$work/repoT2"
stop_run "$repoT2"
jq '.candidate.checks = []' "$(sfile "$repoT2")" >"$tmp" && cp "$tmp" "$(sfile "$repoT2")"
refused "$repoT2" s1 "${stopped[@]}" "$from" # two checks have no pass
repoT3="$work/repoT3"
stop_run "$repoT3"
ok "$repoT3" s1 "${stopped[@]}" "$from"
keep_report "$repoT3" "NEEDS FIXES"
blocker_followup "$repoT3"
before=$(snap "$repoT3")
for verdict in "READY FOR PR" "READY WITH FOLLOW-UPS"; do
  refused "$repoT3" s1 record review --verdict "$verdict" --gate reviewer --gate-reason "reviewer gate only"
done
refused "$repoT3" s1 advance qa
[ "$before" = "$(snap "$repoT3")" ] || fail "a ready verdict after a stopped check must not change the state"

# A session lost before the verdict: only a kept NEEDS FIXES report holds the run in review.
repoU="$work/repoU"
stop_run "$repoU"
ok "$repoU" s1 "${stopped[@]}" "$from"
ok "$repoU" s1 check
[ "$(jq -c '[.phase, .review.stopped_check]' "$(sfile "$repoU")")" = '["verify",""]' ] || fail "with no report the run returns to verify: $out"
ok "$repoU" s1 record check --cmd "make lint" --exit 0
ok "$repoU" s1 "${stopped[@]}" "$from"
keep_report "$repoU" # a ready report cannot use a stopped check
ok "$repoU" s1 check
[ "$(phase "$repoU")" = verify ] || fail "a ready report must send the run back to verify: $out"
ok "$repoU" s1 record check --cmd "make lint" --exit 0
ok "$repoU" s1 "${stopped[@]}" "$from"
keep_report "$repoU" "NEEDS FIXES"
ok "$repoU" s1 check
[ "$(phase "$repoU")" = review ] || fail "a kept NEEDS FIXES report must keep the run in review: $out"
jq -e '.next | (any(contains("write followups")) and any(contains("record review --verdict \"NEEDS FIXES\"")))' <<<"$out" >/dev/null \
  || fail "next must lead to the NEEDS FIXES verdict: $out"
jq -e '.next | (any(contains("run b-review")) | not)' <<<"$out" >/dev/null || fail "a kept report must not ask for another review: $out"

# --- one command at a time per run; a dead holder is never recovered automatically
repo13="$work/repo13"
make_repo "$repo13"
ok "$repo13" s1 init mutex
d13=$(dirname "$(sfile "$repo13")")
printf '{"pid":%s,"token":"live"}\n' "$$" >"$d13/mutex" # this shell is alive
refused "$repo13" s1 lock --takeover
grep -Fq 'another b-state command' "$work/err" || fail "a live holder must be named: $(cat "$work/err")"
printf '{"pid":2147483646,"token":"dead"}\n' >"$d13/mutex" # a holder that is gone
refused "$repo13" s1 lock --takeover
grep -Fq 'delete' "$work/err" || fail "a dead holder must say how to clear it by hand: $(cat "$work/err")"
invalid "$repo13" s1 clear-mutex # no recovery command exists: it is an unknown command, and the dead holder stays
rm -f "$d13/mutex"
ok "$repo13" s1 lock --takeover
[ ! -e "$d13/mutex" ] || fail "the mutex must be released"
# Concurrent commands: exactly one wins the mutex, the other is refused, nothing is left behind.
repo13b="$work/repo13b"
make_repo "$repo13b"
ok "$repo13b" s1 init race
(
  cd "$repo13b" && for _ in 1 2 3 4 5 6; do "${js[@]}" "$cli" lock --owner s1 >/dev/null 2>&1 & done
  wait
) || true
[ ! -e "$(dirname "$(sfile "$repo13b")")/mutex" ] || fail "no mutex may remain after concurrent commands"
ok "$repo13b" s1 show
