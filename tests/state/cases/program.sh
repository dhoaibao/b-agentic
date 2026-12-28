# shellcheck shell=bash
# shellcheck disable=SC2154,SC2034 # Variables are shared with state-probe.sh and the other files it sources.
# A b-flow program (ADR-048): run 1 is approved by the user, each later run by the finished run before it.
repoP="$work/repoP"
make_repo "$repoP"
main_branch=$(git -C "$repoP" rev-parse --abbrev-ref HEAD)
record=docs/specs/shop.md
state_of() { printf '%s/.b-agentic/runs/%s/state.json' "$repoP" "$1"; }
# prog_spec RUNS TARGET [SCOPE] [JQ-EDIT]: a spec of the program "shop" with the envelope src/**.
prog_spec() {
  CONSENT_TARGET=$2 spec_json 1 | jq --argjson runs "$1" --argjson scope "${3:-[\"src/**\",\"$record\"]}" \
    '.scope_paths = $scope | .program = {id: "shop", runs: $runs, scope_paths: ["src/**"]}' | jq "${4:-.}"
}
prog_plan() { plan_json | jq --arg path "$record" '.steps[0].paths = [$path]'; }
prog_write() { # RUNS TARGET [SCOPE] [JQ-EDIT]
  prog_spec "$@" | br "$repoP" s1 write spec >/dev/null || fail "write program spec"
  prog_plan | br "$repoP" s1 write plan >/dev/null || fail "write program plan"
}
start() {
  ok "$repoP" s1 init "$@"
  run=$(jq -r .run <<<"$out")
}
# finish FILE [NEW-BRANCH]: drive the approved run through its commit to done.
finish() {
  ok "$repoP" s1 advance implement
  mkdir -p "$repoP/$(dirname "$1")"
  printf 'x\n' >"$repoP/$1"
  apply_steps "$repoP"
  ok "$repoP" s1 advance verify
  ok "$repoP" s1 record check --cmd "make test" --exit 0
  ok "$repoP" s1 record review --low-risk "probe"
  ok "$repoP" s1 advance qa
  write_qa "$repoP" 1 "QA PASS" pass
  ok "$repoP" s1 record qa --verdict "QA PASS"
  ok "$repoP" s1 record ac AC-1 pass
  ok "$repoP" s1 advance commit
  [ -z "${2:-}" ] || git -C "$repoP" switch -qc "$2"
  git -C "$repoP" add -A
  git -C "$repoP" commit -qm "$1"
  ok "$repoP" s1 record commit "$(git -C "$repoP" rev-parse HEAD)"
  ok "$repoP" s1 advance 'done'
}

# --- a done run without a program owes nothing and starts no chain --------------------------
start plain
CONSENT_COMMIT=no write_artifacts "$repoP" 1 a.txt
ok "$repoP" s1 approve --commit no --branch-target current
plain=$run
[ "$(jq -r .spec.approved_by "$(state_of "$plain")")" = user ] || fail "an ordinary approval is the user's"
ok "$repoP" s1 advance implement
apply_steps "$repoP"
ok "$repoP" s1 advance verify
ok "$repoP" s1 record check --cmd "make test" --exit 0
ok "$repoP" s1 record review --low-risk "probe"
ok "$repoP" s1 advance qa
write_qa "$repoP" 1 "QA PASS" pass
ok "$repoP" s1 record qa --verdict "QA PASS"
ok "$repoP" s1 record ac AC-1 pass
ok "$repoP" s1 advance 'done'
jq -e 'has("next") | not' <<<"$out" >/dev/null || fail "a run without a program names no next run: $out"
ok "$repoP" s1 check
[ "$(jq -c .next <<<"$out")" = '[]' ] || fail "a done run without a program owes nothing: $out"

# --- run 1: a program needs a full run that commits, and the user approves it ---------------
start scaffold
CONSENT_COMMIT=no prog_write '["auth","billing"]' current
refused "$repoP" s1 approve --commit no --branch-target current
grep -Fq 'a program needs full runs with commit consent' "$work/err" || fail "a program without commit consent: $(cat "$work/err")"
CONSENT_COMMIT=no prog_write '["auth","billing"]' current "[\"$record\"]" '.size = "quick"'
refused "$repoP" s1 approve --commit no --branch-target current --size quick
grep -Fq 'a program needs full runs with commit consent' "$work/err" || fail "a quick program run: $(cat "$work/err")"
prog_write '["auth","billing"]' new:feat/shop
ok "$repoP" s1 approve --commit yes --branch-target new:feat/shop
first=$run
[ "$(jq -r .spec.approved_by "$(state_of "$first")")" = user ] || fail "run 1 is approved by the user"
finish src/base.txt feat/shop
[ "$(jq -r '.next | length' <<<"$out")" = 2 ] || fail "done must name the next run: $out"
ok "$repoP" s1 check
grep -Fq "b-state init auth" <<<"$(jq -r '.next[0]' <<<"$out")" || fail "next must name the next slug: $out"
grep -Fq "b-state approve --program-from $first --commit yes --branch-target current" <<<"$(jq -r '.next[1]' <<<"$out")" \
  || fail "next must name the chain approval: $out"

# --- every broken link of the chain is refused and writes nothing ---------------------------
chain=(approve --commit yes --branch-target current --program-from)
refuse_chain() { # FROM MESSAGE
  local before
  before=$(jq -S . "$(state_of "$run")")
  refused "$repoP" s1 "${chain[@]}" "$1"
  grep -Fq -- "$2" "$work/err" || fail "chain refusal '$2': $(cat "$work/err")"
  [ "$(jq -S . "$(state_of "$run")")" = "$before" ] || fail "a refused chain approval must write nothing ($2)"
}
start billing
prog_write '[]' current
refuse_chain "$first" 'the next run of the program is auth'
rm -rf "$repoP/.b-agentic/runs/$run"
# A branch b-commit could have named, but started where it lacks the previous commit.
git -C "$repoP" switch -q "$main_branch"
git -C "$repoP" switch -qc feat/shop-1
start auth --replace
prog_write '["billing"]' current
refuse_chain "$first" "HEAD does not contain that run's last commit"
rm -rf "$repoP/.b-agentic/runs/$run"
git -C "$repoP" switch -q feat/shop
git -C "$repoP" branch -qD feat/shop-1
start auth --replace
auth=$run
prog_write '["billing"]' current
refuse_chain 20200101-gone 'does not exist'
refuse_chain "$auth" 'that run is not done'
refuse_chain "$plain" "that run's approved spec has no program"
invalid "$repoP" s1 "${chain[@]}" ../x
for file in spec.md plan.md; do
  cp "$repoP/.b-agentic/runs/$first/$file" "$work/saved"
  printf 'edit\n' >>"$repoP/.b-agentic/runs/$first/$file"
  refuse_chain "$first" "$file changed after approval"
  cp "$work/saved" "$repoP/.b-agentic/runs/$first/$file"
done
prog_write '[]' current
refuse_chain "$first" 'the later runs are not the rest of the approved list'
prog_write '["billing"]' current "[\"src/**\",\"docs/specs/other.md\",\"$record\"]" '.program.id = "other"'
refuse_chain "$first" 'the program id differs'
prog_write '["billing"]' current "" '.scope_paths = ["src/**", "docs/specs/shop.md"] | .program.scope_paths = ["**"]'
refuse_chain "$first" 'the scope envelope differs'
prog_write '["billing"]' current "" 'del(.program)'
refuse_chain "$first" 'this spec has no program'
prog_write '["billing"]' new:feat/other
before=$(jq -S . "$(state_of "$run")")
refused "$repoP" s1 approve --commit yes --branch-target new:feat/other --program-from "$first"
grep -Fq 'consent commit yes on the current branch' "$work/err" || fail "a later run's consent: $(cat "$work/err")"
[ "$(jq -S . "$(state_of "$run")")" = "$before" ] || fail "a refused consent must write nothing"
prog_write '["billing"]' current "[\"src/**\",\"infra/**\",\"$record\"]"
refuse_chain "$first" 'scope outside the program envelope: infra/**'
prog_write '["billing"]' current "[\"src*/**\",\"$record\"]"
refuse_chain "$first" 'scope outside the program envelope: src*/**'
prog_spec '["billing"]' current '["src/**"]' | br "$repoP" s1 write spec >/dev/null || fail "write spec without the document"
prog_plan | jq '.steps[0].paths = ["src/a"]' | br "$repoP" s1 write plan >/dev/null || fail "write plan without the document"
refuse_chain "$first" "the scope must list the program document $record"
prog_write '["billing"]' current
git -C "$repoP" switch -qc elsewhere
refuse_chain "$first" 'the branch differs'
git -C "$repoP" switch -q feat/shop
git -C "$repoP" branch -qD elsewhere

# A later run has no approval round, so nobody would read a covered_by claim.
prog_spec '["billing"]' current "" '.criteria[0].covered_by = "make all"' | br "$repoP" s1 write spec >/dev/null || fail "write a covered later-run spec"
prog_plan | jq '.checks = ["make all"]' | br "$repoP" s1 write plan >/dev/null || fail "write a covered later-run plan"
refuse_chain "$first" 'covered_by'
# The user approves run 1, so the same claim is accepted there.
repoC="$work/repoC"
make_repo "$repoC"
ok "$repoC" s1 init scaffold
prog_spec '["auth"]' current "" '.criteria[0].covered_by = "make all"' | br "$repoC" s1 write spec >/dev/null || fail "write a covered run 1 spec"
prog_plan | jq '.checks = ["make all"]' | br "$repoC" s1 write plan >/dev/null || fail "write a covered run 1 plan"
ok "$repoC" s1 approve --commit yes --branch-target current

# --- the chain approves run 2, and run 2 hands on to run 3 ----------------------------------
prog_write '["billing"]' current "[\"src/auth/**\",\"$record\"]"
ok "$repoP" s1 "${chain[@]}" "$first"
second=$run
[ "$(jq -r .spec.approved_by "$(state_of "$second")")" = "program:$first" ] || fail "run 2 is approved by the chain"
cp "$(state_of "$second")" "$work/saved"
jq '.spec.approved_by = "anyone"' "$work/saved" >"$(state_of "$second")"
invalid "$repoP" s1 show
cp "$work/saved" "$(state_of "$second")"
finish src/auth/login.txt
grep -Fq "b-state init billing" <<<"$(jq -r '.next[0]' <<<"$out")" || fail "run 2 must name run 3: $out"
start billing
prog_write '[]' current
ok "$repoP" s1 "${chain[@]}" "$second"
finish src/billing.txt
jq -e 'has("next") | not' <<<"$out" >/dev/null || fail "the last run names no next run: $out"
