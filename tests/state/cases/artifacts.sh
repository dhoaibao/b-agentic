# shellcheck shell=bash
# shellcheck disable=SC2154,SC2034,SC2088 # Variables are shared with state-probe.sh and the other files it sources; the quoted tilde is the literal text the CLI prints.
# State coupled to artifacts, scope re-checks, old runs, consent in the spec and review triggers.
# --- state is coupled to the validated artifacts -----------------------------------
repo18="$work/repo18"
make_repo "$repo18"
ok "$repo18" s1 init coupled
d18=$(dirname "$(sfile "$repo18")")
write_artifacts "$repo18" 1 a.txt
ok "$repo18" s1 approve --commit yes --branch-target current
ok "$repo18" s1 advance implement
printf 'b\n' >"$repo18/a.txt"
apply_steps "$repo18"
printf 'x\n' >"$repo18/extra.txt"                                # after the step: the gate on the way to QA must still catch it
ok "$repo18" s1 advance verify
refused "$repo18" s1 record check --cmd "npm test" --exit 0     # not an approved plan check
grep -Fq 'approved plan checks' "$work/err" || fail "an unapproved check must be named: $(cat "$work/err")"
ok "$repo18" s1 record check --cmd "make test" --exit 0
ok "$repo18" s1 record review --low-risk "docs-only"
refused "$repo18" s1 advance qa                                  # extra.txt is outside the spec scope
grep -Fq 'outside the approved scope' "$work/err" || fail "scope breach must be named: $(cat "$work/err")"
rm "$repo18/extra.txt"
ok "$repo18" s1 record check --cmd "make test" --exit 0
ok "$repo18" s1 record review --low-risk "docs-only"
ok "$repo18" s1 advance qa
ok "$repo18" s1 check
grep -Fq 'for each row, then ~/.claude/b-agentic/bin/b-state record qa --verdict V' <<<"$(jq -r '.next | join("\n")' <<<"$out")" \
  || fail "a QA phase without a fresh qa.md must name the b-state wrapper for the verdict command: $out"
# A hand-edited plan, or a file nobody recorded, stops the run.
printf '\nhand edit\n' >>"$d18/plan.md"
refused "$repo18" s1 record qa --verdict "QA PASS"
refused "$repo18" s1 check
[ "$(phase "$repo18")" = blocked ] || fail "a hand-edited plan must block: $(phase "$repo18")"
repo19="$work/repo19"
make_repo "$repo19"
ok "$repo19" s1 init unknownfile
d19=$(dirname "$(sfile "$repo19")")
write_artifacts "$repo19" 1
ok "$repo19" s1 approve --commit yes --branch-target current
printf 'x\n' >"$d19/notes.md"
refused "$repo19" s1 advance implement
grep -Fq 'unknown file' "$work/err" || fail "an unknown file must be named: $(cat "$work/err")"
rm "$d19/notes.md"
# qa.md must be rewritten in each QA round: an older file cannot be recorded again.
repo20="$work/repo20"
make_repo "$repo20"
ok "$repo20" s1 init staleqa
write_artifacts "$repo20" 1
ok "$repo20" s1 approve --commit yes --branch-target current
ok "$repo20" s1 advance implement
printf 'q\n' >"$repo20/a.txt"
apply_steps "$repo20"
ok "$repo20" s1 advance verify
ok "$repo20" s1 record check --cmd "make test" --exit 0
ok "$repo20" s1 record review --low-risk "docs-only"
ok "$repo20" s1 advance qa
write_qa "$repo20" 1 "QA FAIL" fail
ok "$repo20" s1 record qa --verdict "QA FAIL"
ok "$repo20" s1 advance fix
printf 'q2\n' >"$repo20/a.txt"
ok "$repo20" s1 advance verify
ok "$repo20" s1 record check --cmd "make test" --exit 0
ok "$repo20" s1 record review --low-risk "docs-only"
ok "$repo20" s1 advance qa
refused "$repo20" s1 record qa --verdict "QA FAIL"
grep -Fq 'in this QA phase' "$work/err" || fail "a stale qa.md must be named: $(cat "$work/err")"
grep -Fq '~/.claude/b-agentic/bin/b-run write qa' "$work/err" || fail "a stale qa.md must name the b-run wrapper: $(cat "$work/err")"
write_qa "$repo20" 1 "QA PASS" pass
ok "$repo20" s1 record qa --verdict "QA PASS"

# --- the scope is re-checked on every move toward review, QA, and commit -------------------
repo22="$work/repo22"
make_repo "$repo22"
ok "$repo22" s1 init scopeflow
write_artifacts "$repo22" 1 a.txt
ok "$repo22" s1 approve --commit yes --branch-target current
ok "$repo22" s1 advance implement
printf 'b\n' >"$repo22/a.txt"
apply_steps "$repo22"
ok "$repo22" s1 advance verify
ok "$repo22" s1 record check --cmd "make test" --exit 0
ok "$repo22" s1 advance review --trigger "workflow policy"
printf 'x\n' >"$repo22/extra.txt"                        # an out-of-scope file appears during review
refused "$repo22" s1 record review --verdict "READY FOR PR" --gate reviewer --gate-reason "reviewer gate"
grep -Fq 'current candidate' "$work/err" || fail "a verdict needs fresh checks for the current candidate: $(cat "$work/err")"
rm "$repo22/extra.txt"
keep_report "$repo22"
ok "$repo22" s1 record review --verdict "READY FOR PR" --gate reviewer --gate-reason "reviewer gate"
printf 'x\n' >"$repo22/extra.txt"
refused "$repo22" s1 advance qa
grep -Fq 'outside the approved scope' "$work/err" || fail "review -> qa must re-check the scope: $(cat "$work/err")"
rm "$repo22/extra.txt"
repo23="$work/repo23"
make_repo "$repo23"
ok "$repo23" s1 init scopecommit
write_artifacts "$repo23" 1 a.txt
ok "$repo23" s1 approve --commit yes --branch-target current
ok "$repo23" s1 advance implement
printf 'b\n' >"$repo23/a.txt"
apply_steps "$repo23"
ok "$repo23" s1 advance verify
ok "$repo23" s1 record check --cmd "make test" --exit 0
ok "$repo23" s1 record review --low-risk "docs-only"
ok "$repo23" s1 advance qa
printf 'x\n' >"$repo23/extra.txt"                        # an out-of-scope file appears during QA
write_qa "$repo23" 1 "QA PASS" pass
ok "$repo23" s1 record qa --verdict "QA PASS"
ok "$repo23" s1 record ac AC-1 pass
refused "$repo23" s1 advance commit
grep -Fq 'outside the approved scope' "$work/err" || fail "the commit gate must re-check the scope: $(cat "$work/err")"

# --- a run made before ADR-010 loads, blocks, and can be rebuilt ------------------------------
repo21="$work/repo21"
make_repo "$repo21"
ok "$repo21" s1 init legacy
d21=$(dirname "$(sfile "$repo21")")
write_artifacts "$repo21" 1
ok "$repo21" s1 approve --commit yes --branch-target current
tmp=$(mktemp -p "$work")
jq 'del(.spec.plan_sha256) | del(.qa.artifact_rev) | del(.history) | del(.history_dropped) | del(.steps) | del(.size) | del(.baseline.dirty)' "$(sfile "$repo21")" >"$tmp" && cp "$tmp" "$(sfile "$repo21")"
rm -f "$d21/artifacts.json"
ok "$repo21" s1 show
[ "$(jq -c '[.history, .history_dropped, .steps, .size, .baseline.dirty]' <<<"$out")" = '[[],0,{},"full",{}]' ] \
  || fail "a run made before these fields must load as a full run with empty records"
refused "$repo21" s1 check
[ "$(phase "$repo21")" = blocked ] || fail "a legacy run without recorded artifacts must block: $(phase "$repo21")"
ok "$repo21" s1 unblock clarify --reason "rebuild the artifacts after the upgrade"
write_artifacts "$repo21" 1
ok "$repo21" s1 approve --commit yes --branch-target current
[ "$(phase "$repo21")" = approved ] || fail "a rebuilt legacy run must approve again"

# --- consent lives in the approved spec; approve repeats it and a clean tree is required ---
repoC="$work/repoC"
make_repo "$repoC"
ok "$repoC" s1 init consent
write_artifacts "$repoC" 1
refused "$repoC" s1 approve --commit no --branch-target current
grep -Fq 'differ from the consent' "$work/err" || fail "a commit flag mismatch must be named: $(cat "$work/err")"
# The retired --codex flag is an unknown argument, not a consent choice (ADR-021).
invalid "$repoC" s1 approve --commit yes --branch-target current --codex reviewer
refused "$repoC" s1 approve --commit yes --branch-target new:feat/x
[ "$(phase "$repoC")" = clarify ] || fail "a refused approve must leave the phase"
printf 'x\n' >"$repoC/dirty.txt"
refused "$repoC" s1 approve --commit yes --branch-target current
grep -Fq 'working tree' "$work/err" || fail "a dirty tree must be named: $(cat "$work/err")"
rm "$repoC/dirty.txt"
ok "$repoC" s1 approve --commit yes --branch-target current
grep -Fq 'Commit: yes' "$(dirname "$(sfile "$repoC")")/spec.md" || fail "spec.md must show the consent"
# A state.json whose consent differs from the approved spec blocks the run.
jq '.consent.commit = false' "$(sfile "$repoC")" >"$tmp2" && cp "$tmp2" "$(sfile "$repoC")"
refused "$repoC" s1 check
grep -Fq 'consent differs' <<<"$out" || fail "consent drift must be named: $out"
[ "$(phase "$repoC")" = blocked ] || fail "consent drift must block"

# The commit boundaries compare the whole consent without an intervening check: an unapproved
# branch target in state.json cannot be used to record commits or finish the run.
repoB="$work/repoB"
to_commit "$repoB" current
jq '.consent.branch_target = "new:fix/unapproved"' "$(sfile "$repoB")" >"$tmp2" && cp "$tmp2" "$(sfile "$repoB")"
git -C "$repoB" checkout -q -b fix/unapproved
git -C "$repoB" add -A
git -C "$repoB" commit -qm "feat: x"
refused "$repoB" s1 record commit "$(git -C "$repoB" rev-parse HEAD)"
grep -Fq 'consent differs' "$work/err" || fail "record commit must name the consent drift: $(cat "$work/err")"
jq '.consent.branch_target = "current"' "$(sfile "$repoB")" >"$tmp2" && cp "$tmp2" "$(sfile "$repoB")"
git -C "$repoB" checkout -q -
git -C "$repoB" branch -q -D fix/unapproved 2>/dev/null || true
repoD="$work/repoD"
to_commit "$repoD" current
jq '.consent.branch_target = "new:fix/other"' "$(sfile "$repoD")" >"$tmp2" && cp "$tmp2" "$(sfile "$repoD")"
jq '.phase = "qa" | .commit_plan = null' "$(sfile "$repoD")" >"$tmp2" && cp "$tmp2" "$(sfile "$repoD")"
refused "$repoD" s1 advance commit
grep -Fq 'consent differs' "$work/err" || fail "advance commit must compare the whole consent: $(cat "$work/err")"

# A refused check must not adopt a branch on the strength of a forged consent, and restoring the
# consent afterwards must not make that branch count as approved.
repoE="$work/repoE"
to_commit "$repoE" current
home_branch=$(git -C "$repoE" rev-parse --abbrev-ref HEAD)
jq '.consent.branch_target = "new:fix/unapproved"' "$(sfile "$repoE")" >"$tmp2" && cp "$tmp2" "$(sfile "$repoE")"
git -C "$repoE" checkout -q -b fix/unapproved
refused "$repoE" s1 check
[ "$(jq -r .branch "$(sfile "$repoE")")" = "$home_branch" ] || fail "a refused check must keep the run's branch: $(jq -r .branch "$(sfile "$repoE")")"
jq '.consent.branch_target = "current"' "$(sfile "$repoE")" >"$tmp2" && cp "$tmp2" "$(sfile "$repoE")"
ok "$repoE" s1 unblock verify --reason "restored"
refused "$repoE" s1 check
[ "$(jq -r .branch "$(sfile "$repoE")")" = "$home_branch" ] || fail "the unauthorized branch must stay rejected"

# The same with spec.md, its artifact record and the state's consent all rewritten consistently:
# the recorded spec hash still refuses the check, and the branch is still not adopted.
repoG="$work/repoG"
to_commit "$repoG" current
home_branch=$(git -C "$repoG" rev-parse --abbrev-ref HEAD)
jq '.phase = "clarify"' "$(sfile "$repoG")" >"$tmp2" && cp "$tmp2" "$(sfile "$repoG")"
CONSENT_TARGET=new:fix/unapproved write_artifacts "$repoG" 1
jq '.phase = "commit" | .consent.branch_target = "new:fix/unapproved"' "$(sfile "$repoG")" >"$tmp2" && cp "$tmp2" "$(sfile "$repoG")"
git -C "$repoG" checkout -q -b fix/unapproved
refused "$repoG" s1 check
[ "$(jq -r .branch "$(sfile "$repoG")")" = "$home_branch" ] || fail "a refused check must not adopt the branch after a consistent spec rewrite"

# --- a review trigger is required, and a triggered run cannot skip its re-review ---
repoF="$work/repoF"
make_repo "$repoF"
ok "$repoF" s1 init rereview
write_artifacts "$repoF" 1
ok "$repoF" s1 approve --commit yes --branch-target current
ok "$repoF" s1 advance implement
printf 'f1\n' >"$repoF/a.txt"
apply_steps "$repoF"
ok "$repoF" s1 advance verify
ok "$repoF" s1 record check --cmd "make test" --exit 0
invalid "$repoF" s1 advance review                 # no --trigger
ok "$repoF" s1 advance review --trigger "approval policy"
[ "$(jq -r .review.trigger "$(sfile "$repoF")")" = "approval policy" ] || fail "advance review must record the trigger"
# A verdict that depends on findings needs them written first, so a session lost after the
# verdict can still read what the round found.
followups_json() { jq -n --argjson items "$1" '{items: $items}'; }
r1_note='{"id": "R1-1", "source": "review", "summary": "naming", "disposition": "open"}'
r1_blocker='{"id": "R1-2", "source": "review", "summary": "unchecked path", "disposition": "open", "kind": "blocker", "blocker_class": "unexpected path", "escaped_from": "implement"}'
ok "$repoF" s1 check
grep -Fq 'R1-<n>' <<<"$(jq -r '.next | join("\n")' <<<"$out")" || fail "review must owe the round's findings: $out"
refused "$repoF" s1 record review --verdict "NEEDS FIXES" --gate reviewer --gate-reason "reviewer gate"
grep -Fq 'R1-<n>, kind blocker' "$work/err" || fail "the missing blocker must be named: $(cat "$work/err")"
grep -Fq '~/.claude/b-agentic/bin/b-run write followups' "$work/err" || fail "the missing blocker must name the b-run wrapper: $(cat "$work/err")"
followups_json "[$r1_note]" | br "$repoF" s1 write followups >/dev/null || fail "write followups (note)"
refused "$repoF" s1 record review --verdict "NEEDS FIXES" --gate reviewer --gate-reason "reviewer gate"   # a follow-up is not a blocker
followups_json "[$r1_note, $r1_blocker]" | br "$repoF" s1 write followups >/dev/null || fail "write followups (blocker)"
# The gate that ran is part of the verdict: it is required, and the subagent needs its reason.
invalid "$repoF" s1 record review --verdict "NEEDS FIXES"
invalid "$repoF" s1 record review --verdict "NEEDS FIXES" --gate other
invalid "$repoF" s1 record review --verdict "NEEDS FIXES" --gate reviewer
before_gate=$(snap "$repoF")
invalid "$repoF" s1 record review --verdict "NEEDS FIXES" --gate codex --gate-reason "removed gate"
grep -Fq 'ADR-043' "$work/err" || fail "the removed codex gate must be named: $(cat "$work/err")"
[ "$before_gate" = "$(snap "$repoF")" ] || fail "a refused codex gate must not change the state"
invalid "$repoF" s1 record review --verdict "NEEDS FIXES" --gate reviewer --gate-reason "$(printf 'two\nlines')"
[ "$(jq -r .review.round "$(sfile "$repoF")")" = 0 ] || fail "a refused gate must record nothing"
keep_report "$repoF"
ok "$repoF" s1 record review --verdict "NEEDS FIXES" --gate reviewer --gate-reason "codex unavailable: usage limit"
[ "$(jq -c '.history[-1] | [.op, .detail.verdict, .detail.round, .detail.trigger, .detail.gate, .detail.gate_reason]' "$(sfile "$repoF")")" \
  = '["record review","NEEDS FIXES",1,"approval policy","reviewer","codex unavailable: usage limit"]' ] || fail "the verdict must be recorded with its round, trigger, gate and reason"
[ "$(jq -c '.review | [.gate, .gate_reason]' "$(sfile "$repoF")")" = '["reviewer","codex unavailable: usage limit"]' ] || fail "the review state must name the gate and its reason"
ok "$repoF" s1 check
[ "$(jq -c .next <<<"$out")" = '["~/.claude/b-agentic/bin/b-state advance fix"]' ] || fail "NEEDS FIXES must owe advance fix: $out"
ok "$repoF" s1 advance fix
ok "$repoF" s1 check
[ "$(jq -r '.next[0]' <<<"$out")" = "~/.claude/b-agentic/bin/b-run handoff fix" ] || fail "fix must start from its packet: $out"
grep -Fq 'open blockers' <<<"$(jq -r '.next[1]' <<<"$out")" || fail "fix must owe the open blockers: $out"
grep -Fq 'R1-2' <<<"$(jq -r '.next[1]' <<<"$out")" || fail "fix must name the open blocker: $out"
grep -Fq 'pass the checks related to them' <<<"$(jq -r '.next[1]' <<<"$out")" || fail "fix must owe the related checks before the follow-ups: $out"
grep -Fq 'violated invariant' <<<"$(jq -r '.next[2]' <<<"$out")" || fail "fix follow-ups must name the violated invariant: $out"
grep -Fq 'sweep line for every fixed blocker, with the ways checked in brief' <<<"$(jq -r '.next[2]' <<<"$out")" || fail "fix follow-ups must name the ways in the sweep line: $out"
grep -Fq 'R1-1' <<<"$(jq -r '.next[1]' <<<"$out")" && fail "fix must not list a follow-up as a blocker: $out"
# A fix round corrects findings and owes no plan step: the cursor is kept and verify is open.
refused "$repoF" s1 record step S-1
[ "$(jq -c '.steps | keys' "$(sfile "$repoF")")" = '["S-1"]' ] || fail "the step cursor must survive review and fix"
printf 'f2\n' >"$repoF/a.txt"
ok "$repoF" s1 advance verify
ok "$repoF" s1 record check --cmd "make test" --exit 0
ok "$repoF" s1 check
[ "$(jq -c .next <<<"$out")" = "[\"~/.claude/b-agentic/bin/b-state advance review --trigger 'approval policy'\"]" ] || fail "a triggered run must owe its re-review: $out"
refused "$repoF" s1 record review --low-risk "fixed it"
grep -Fq 'review was already' "$work/err" || fail "the low-risk guard must be named: $(cat "$work/err")"
refused "$repoF" s1 advance qa
ok "$repoF" s1 advance review --trigger "approval policy"
refused "$repoF" s1 record review --verdict "READY WITH FOLLOW-UPS" --gate reviewer --gate-reason "reviewer gate"   # round 2 recorded no finding
grep -Fq 'R2-<n>' "$work/err" || fail "the missing round-2 follow-up must be named: $(cat "$work/err")"
grep -Fq '~/.claude/b-agentic/bin/b-run write followups' "$work/err" || fail "the missing follow-up must name the b-run wrapper: $(cat "$work/err")"
r2_note='{"id": "R2-1", "source": "review", "summary": "docs", "disposition": "open"}'
followups_json "[$r1_note, $r1_blocker, $r2_note]" | br "$repoF" s1 write followups >/dev/null || fail "write followups (round 2)"
keep_report "$repoF"
ok "$repoF" s1 record review --verdict "READY WITH FOLLOW-UPS" --gate reviewer --gate-reason "reviewer gate"
[ "$(jq -c '[.history[] | select(.op == "record review") | .detail.verdict]' "$(sfile "$repoF")")" \
  = '["NEEDS FIXES","READY WITH FOLLOW-UPS"]' ] || fail "earlier review verdicts must stay in history"
[ "$(jq -c '.history[-1].detail | [.gate, .gate_reason]' "$(sfile "$repoF")")" = '["reviewer","reviewer gate"]' ] || fail "history must keep the gate and its reason"
# A run reviewed by the removed codex gate, which stored no reason, stays readable.
jq '.review.gate = "codex" | .review.gate_reason = ""' "$(sfile "$repoF")" >"$tmp2" && cp "$tmp2" "$(sfile "$repoF")"
ok "$repoF" s1 check
ok "$repoF" s1 show
[ "$(jq -c '.review | [.gate, .gate_reason]' <<<"$out")" = '["codex",""]' ] || fail "a legacy codex review must load: $out"
ok "$repoF" s1 advance qa
# A session that has never seen the run can tell what QA still owes.
ok "$repoF" s1 check
grep -Fq 'handoff qa' <<<"$(jq -r '.next[0]' <<<"$out")" || fail "QA without a fresh qa.md must owe it: $out"
write_qa "$repoF" 1 "QA PASS" pass
ok "$repoF" cold check --takeover
[ "$(jq -c .next <<<"$out")" = '["~/.claude/b-agentic/bin/b-state record ac AC-1 pass","~/.claude/b-agentic/bin/b-state record qa --verdict \"QA PASS\""]' ] \
  || fail "a cold session must be told the QA records still owed: $out"
ok "$repoF" cold record ac AC-1 pass
ok "$repoF" cold check
[ "$(jq -c .next <<<"$out")" = '["~/.claude/b-agentic/bin/b-state record qa --verdict \"QA PASS\""]' ] || fail "only the QA verdict is still owed: $out"
ok "$repoF" cold record qa --verdict "QA PASS"
ok "$repoF" cold check
[ "$(jq -c .next <<<"$out")" = '["~/.claude/b-agentic/bin/b-state advance commit"]' ] || fail "a recorded QA PASS must owe advance commit: $out"
jq -e '[.history[].detail | keys[]] | unique - ["ac","cmd","exit","fingerprint","gate","gate_reason","needs","outside","paths","reason","round","sha","spec","status","step","tree","trigger","verdict"] == []' \
  "$(sfile "$repoF")" >/dev/null || fail "history details must hold only the allowed facts"


# --- a review gate is recorded with the verdict, voided with the evidence, and optional in older runs ---
repoGate="$work/repoGate"
make_repo "$repoGate"
ok "$repoGate" s1 init gate
write_artifacts "$repoGate" 1
ok "$repoGate" s1 approve --commit yes --branch-target current
ok "$repoGate" s1 advance implement
printf 'g1\n' >"$repoGate/a.txt"
apply_steps "$repoGate"
ok "$repoGate" s1 advance verify
ok "$repoGate" s1 record check --cmd "make test" --exit 0
# A low-risk exception runs no review, so it names no gate.
invalid "$repoGate" s1 record review --low-risk "docs-only" --gate reviewer
invalid "$repoGate" s1 record review --low-risk "docs-only" --gate-reason "x"
ok "$repoGate" s1 advance review --trigger "approval policy"
keep_report "$repoGate"
ok "$repoGate" s1 record review --verdict "READY FOR PR" --gate reviewer --gate-reason "wrapper exit 4"
[ "$(jq -c '.review | [.gate, .gate_reason]' "$(sfile "$repoGate")")" = '["reviewer","wrapper exit 4"]' ] || fail "the gate and reason must be recorded"
# Changing the tree voids the evidence, and the gate goes with the verdict it belonged to.
printf 'g2\n' >>"$repoGate/a.txt"
ok "$repoGate" s1 check
[ "$(jq -c '.review | [.verdict, .gate, .gate_reason]' "$(sfile "$repoGate")")" = '["","",""]' ] || fail "a voided review must clear its gate: $(jq -c .review "$(sfile "$repoGate")")"
# A run made before ADR-021 has no gate on its review and may carry the retired codex consent.
jq 'del(.review.gate, .review.gate_reason) | .consent.codex = "reviewer"' "$(sfile "$repoGate")" >"$tmp2" && cp "$tmp2" "$(sfile "$repoGate")"
ok "$repoGate" s1 check
ok "$repoGate" s1 show
[ "$(jq -c '.review | [.gate, .gate_reason]' <<<"$out")" = '["",""]' ] || fail "a legacy review must load with no gate: $out"
jq '.consent.codex = "always"' "$(sfile "$repoGate")" >"$tmp2" && cp "$tmp2" "$(sfile "$repoGate")"
invalid "$repoGate" s1 check   # a codex consent outside the old vocabulary is invalid state

# The third NEEDS FIXES in a row blocks the run; its history entry keeps both the block reason and
# the gate reason.
repoThird="$work/repoThird"
make_repo "$repoThird"
ok "$repoThird" s1 init third
write_artifacts "$repoThird" 1
ok "$repoThird" s1 approve --commit yes --branch-target current
ok "$repoThird" s1 advance implement
printf 't1\n' >"$repoThird/a.txt"
apply_steps "$repoThird"
ok "$repoThird" s1 advance verify
ok "$repoThird" s1 record check --cmd "make test" --exit 0
ok "$repoThird" s1 advance review --trigger "approval policy"
followups_json '[{"id": "R1-1", "source": "review", "summary": "x", "disposition": "open", "kind": "blocker", "blocker_class": "unexpected path", "escaped_from": "unknown"}]' | br "$repoThird" s1 write followups >/dev/null || fail "write followups (third)"
jq '.attempts.review_needs_fixes = 2' "$(sfile "$repoThird")" >"$tmp2" && cp "$tmp2" "$(sfile "$repoThird")"
keep_report "$repoThird"
ok "$repoThird" s1 record review --verdict "NEEDS FIXES" --gate reviewer --gate-reason "codex unavailable: usage limit"
[ "$(phase "$repoThird")" = blocked ] || fail "the third NEEDS FIXES must block"
jq -e '.history[-1].detail | (.gate == "reviewer") and (.gate_reason == "codex unavailable: usage limit") and (.reason | contains("consecutive NEEDS FIXES"))' \
  "$(sfile "$repoThird")" >/dev/null || fail "a blocking verdict must keep its gate reason beside the block reason: $(jq -c '.history[-1]' "$(sfile "$repoThird")")"

# --- the evidence of each review round: reports, snapshot refs and voids (ADR-044) --------------
repoEv="$work/repoEv"
make_repo "$repoEv"
ok "$repoEv" s1 init evidence
write_artifacts "$repoEv" 1
ok "$repoEv" s1 approve --commit yes --branch-target current
ok "$repoEv" s1 advance implement
printf 'e1\n' >"$repoEv/a.txt"
apply_steps "$repoEv"
ok "$repoEv" s1 advance verify
ok "$repoEv" s1 record check --cmd "make test" --exit 0
evdir=$(dirname "$(sfile "$repoEv")")
folder() { find "$evdir" -type f ! -name mutex -exec sha256sum {} + | sort; }
# report_rc REPO OWNER: write the report on stdin; prints the exit status.
report_rc() { local r=0; br "$1" "$2" write review >/dev/null 2>"$work/err" || r=$?; echo "$r"; }
before=$(folder)
[ "$(printf 'x\n' | report_rc "$repoEv" s1)" = 3 ] || fail "a report outside phase review must be refused"
[ "$before" = "$(folder)" ] || fail "a refused report must change nothing"
ok "$repoEv" s1 advance review --trigger "approval policy"
before=$(folder)
[ "$(printf '' | report_rc "$repoEv" s1)" = 2 ] || fail "an empty report is invalid"
[ "$(printf ' \n\n' | report_rc "$repoEv" s1)" = 2 ] || fail "a blank report is invalid"
[ "$(printf 'a\r\n' | report_rc "$repoEv" s1)" = 2 ] || fail "a control character is invalid"
[ "$(printf 'a\033[31m\n' | report_rc "$repoEv" s1)" = 2 ] || fail "an escape sequence is invalid"
[ "$(printf '\377\n' | report_rc "$repoEv" s1)" = 2 ] || fail "a report that is not UTF-8 is invalid"
[ "$(head -c 262145 /dev/zero | tr '\0' a | report_rc "$repoEv" s1)" = 2 ] || fail "an oversized report is invalid"
[ "$(printf 'x\n' | report_rc "$repoEv" s2)" = 3 ] || fail "a report needs the run lock"
[ "$before" = "$(folder)" ] || fail "a refused report must change nothing"
# A verdict is refused until the report is kept.
state_before=$(snap "$repoEv")
refused "$repoEv" s1 record review --verdict "READY FOR PR" --gate reviewer --gate-reason "reviewer gate"
grep -Fq 'b-run write review' "$work/err" || fail "the refusal must name the command: $(cat "$work/err")"
[ "$state_before" = "$(snap "$repoEv")" ] || fail "a refused verdict must leave the state"
# Kept byte for byte, markup and surrounding blank lines included.
printf '\n  <b>R1-1</b> finding\ttab, naïve\n\nVerdict: READY FOR PR\n\n' >"$work/report.md"
[ "$(report_rc "$repoEv" s1 <"$work/report.md")" = 0 ] || fail "write review: $(cat "$work/err")"
cmp -s "$work/report.md" "$evdir/review-1.md" || fail "the report must be kept byte for byte"
[ "$(jq -c '.reviews[0] | [.n, .round, .final, .bytes, .sha256, .fingerprint]' "$evdir/artifacts.json")" \
  = "[1,1,\"READY FOR PR\",$(wc -c <"$work/report.md" | tr -d ' '),\"$(sha256sum "$work/report.md" | cut -d' ' -f1)\",\"$(jq -r .candidate.fingerprint "$(sfile "$repoEv")")\"]" ] \
  || fail "the report's facts must be recorded: $(jq -c .reviews "$evdir/artifacts.json")"
[ "$(printf 'Review void: moved\n' | report_rc "$repoEv" s1)" = 0 ] || fail "a void report is kept"
[ "$(printf 'Verdict: MAYBE\n' | report_rc "$repoEv" s1)" = 0 ] || fail "a report without a verdict line is kept"
[ "$(jq -c '[.reviews[].final]' "$evdir/artifacts.json")" = '["READY FOR PR","void","none"]' ] || fail "the last-line kinds: $(jq -c .reviews "$evdir/artifacts.json")"
# A ref that cannot be written refuses the verdict and leaves the state.
real_root=$(cd "$repoEv" && pwd -P)
ns=refs/b-agentic/reviews/$(printf 'b-agentic-review-ref:v1\0%s' "$real_root" | sha256sum | cut -c1-16)
git -C "$repoEv" update-ref "$ns" "$(git -C "$repoEv" rev-parse 'HEAD^{tree}')"
state_before=$(snap "$repoEv")
refused "$repoEv" s1 record review --verdict "READY FOR PR" --gate reviewer --gate-reason "reviewer gate"
grep -Fq 'review snapshot' "$work/err" || fail "the ref failure must be named: $(cat "$work/err")"
[ "$state_before" = "$(snap "$repoEv")" ] || fail "a failed ref write must leave the state"
git -C "$repoEv" update-ref -d "$ns"
# The repository's hooks do not run for the ref.
printf '#!/bin/sh\ntouch "%s/hook-ran"\n' "$work" >"$repoEv/.git/hooks/reference-transaction"
chmod +x "$repoEv/.git/hooks/reference-transaction"
ok "$repoEv" s1 record review --verdict "READY FOR PR" --gate reviewer --gate-reason "reviewer gate"
[ ! -e "$work/hook-ran" ] || fail "a reference-transaction hook ran for the review ref"
rm "$repoEv/.git/hooks/reference-transaction"
key=$(jq -r .review.ref_key "$(sfile "$repoEv")")
tree1=$(jq -r '.review.trees["1"]' "$(sfile "$repoEv")")
ref1="$ns/$(basename "$evdir")-$key/r1"
[ "$(git -C "$repoEv" rev-parse "$ref1")" = "$tree1" ] || fail "the ref must hold the recorded tree: $(git -C "$repoEv" for-each-ref refs/b-agentic)"
[ "$(git -C "$repoEv" cat-file -p "$tree1:a.txt")" = e1 ] || fail "the tree must be the reviewed candidate"
[ "$(jq -r '.history[-1].detail.tree' "$(sfile "$repoEv")")" = "$tree1" ] || fail "history must carry the tree"
[ "$(printf 'x\n' | report_rc "$repoEv" s1)" = 3 ] || fail "no report is written after the verdict"
# A void after a verdict, then one before it, are both counted; the round does not move.
attempts=$(jq -c .attempts "$(sfile "$repoEv")")
printf 'e2\n' >"$repoEv/a.txt"
old=$(jq -r .candidate.fingerprint "$(sfile "$repoEv")")
ok "$repoEv" s1 check
[ "$(jq -c '[.review.voids, .review.round, .phase]' "$(sfile "$repoEv")")" = '[1,1,"verify"]' ] || fail "a void after the verdict: $(jq -c .review "$(sfile "$repoEv")")"
[ "$(jq -c '.history[-1].detail | [.round, .verdict, .fingerprint]' "$(sfile "$repoEv")")" = "[1,\"READY FOR PR\",\"$old\"]" ] || fail "the void entry: $(jq -c '.history[-1]' "$(sfile "$repoEv")")"
ok "$repoEv" s1 record check --cmd "make test" --exit 0
ok "$repoEv" s1 advance review --trigger "approval policy"
printf 'e3\n' >"$repoEv/a.txt"
old=$(jq -r .candidate.fingerprint "$(sfile "$repoEv")")
ok "$repoEv" s1 check
[ "$(jq -c '[.review.voids, .review.round]' "$(sfile "$repoEv")")" = '[2,1]' ] || fail "a void before the verdict: $(jq -c .review "$(sfile "$repoEv")")"
[ "$(jq -c '.history[-1].detail | [.round, has("verdict"), .fingerprint]' "$(sfile "$repoEv")")" = "[2,false,\"$old\"]" ] || fail "the unrecorded round entry: $(jq -c '.history[-1]' "$(sfile "$repoEv")")"
[ "$attempts" = "$(jq -c .attempts "$(sfile "$repoEv")")" ] || fail "a void must not move the attempts"
# gc run from a linked worktree keeps the reviewed tree, and log does not show it.
git -C "$repoEv" worktree add -q --detach "$work/linked-ev" HEAD
git -C "$work/linked-ev" gc -q --prune=now
git -C "$repoEv" cat-file -e "$tree1^{tree}" || fail "gc from a linked worktree dropped the reviewed tree"
git -C "$repoEv" fsck --no-progress >/dev/null 2>"$work/fsck.err" || fail "fsck after gc: $(cat "$work/fsck.err")"
if git -C "$repoEv" log --all --format=%T | grep -Fq "$tree1"; then fail "log --all must list no review tree"; fi
git -C "$repoEv" worktree remove --force "$work/linked-ev"
# A kept report that was edited, or a report nobody recorded, invalidates the run.
cp "$evdir/review-1.md" "$work/report.keep"
printf 'more\n' >>"$evdir/review-1.md"
if br "$repoEv" s1 validate >"$work/validate.json" 2>/dev/null; then fail "an edited report must be invalid"; fi
grep -Fq 'review-1.md differs' "$work/validate.json" || fail "the edit must be named: $(cat "$work/validate.json")"
cp "$work/report.keep" "$evdir/review-1.md"
printf 'x\n' >"$evdir/review-9.md"
if br "$repoEv" s1 validate >"$work/validate.json" 2>/dev/null; then fail "an unrecorded report must be invalid"; fi
grep -Fq 'review-9.md is not a kept report' "$work/validate.json" || fail "the stray report must be named: $(cat "$work/validate.json")"
rm "$evdir/review-9.md"
br "$repoEv" s1 validate >/dev/null || fail "the restored run must validate"
# A run made before these fields loads with no snapshots and no voids.
jq 'del(.review.trees, .review.ref_key, .review.voids)' "$(sfile "$repoEv")" >"$tmp2" && cp "$tmp2" "$(sfile "$repoEv")"
ok "$repoEv" s1 show
[ "$(jq -c '.review | [.trees, .ref_key, .voids]' <<<"$out")" = '[{},"",0]' ] || fail "legacy review defaults: $out"

# --- prune removes this worktree's snapshot refs with their runs, and orphans -------------------
repoPrune="$work/repoPrune"
make_repo "$repoPrune"
prune_root=$(cd "$repoPrune" && pwd -P)
pns=refs/b-agentic/reviews/$(printf 'b-agentic-review-ref:v1\0%s' "$prune_root" | sha256sum | cut -c1-16)
other=refs/b-agentic/reviews/0123456789abcdef
ptree=$(git -C "$repoPrune" rev-parse 'HEAD^{tree}')
k=00000000000000aa
mkdir -p "$repoPrune/.b-agentic/runs/20200101-old" "$repoPrune/.b-agentic/runs/20200102-open"
printf '{"run_id":"20200101-old","phase":"done","updated_at":"2020-01-01T00:00:00Z"}\n' >"$repoPrune/.b-agentic/runs/20200101-old/state.json"
printf 'a report\n' >"$repoPrune/.b-agentic/runs/20200101-old/review-1.md"
printf '{"run_id":"20200102-open","phase":"verify","updated_at":"2020-01-02T00:00:00Z"}\n' >"$repoPrune/.b-agentic/runs/20200102-open/state.json"
for ref in "$pns/20200101-old-$k/r1" "$pns/20200101-old-$k/r2" "$pns/20200102-open-$k/r1" "$pns/20200103-gone-$k/r1" "$other/20200101-old-$k/r1"; do
  git -C "$repoPrune" update-ref "$ref" "$ptree"
done
review_refs() { git -C "$repoPrune" for-each-ref --format='%(refname)' refs/b-agentic | sort; }
all_refs=$(review_refs)
for command in runs prune; do
  out=$(br "$repoPrune" s1 "$command") || fail "$command"
  [ "$(jq -c .review_refs <<<"$out")" = '{"eligible":2,"orphan":1,"other_worktrees":1}' ] || fail "$command must count the refs: $out"
  [ "$all_refs" = "$(review_refs)" ] || fail "$command without --apply must delete nothing"
done
bytes=$(find "$repoPrune/.b-agentic/runs" -type f -exec cat {} + | wc -c | tr -d ' ')
[ "$(jq .bytes <<<"$out")" = "$bytes" ] || fail "report bytes are counted: $out"
out=$(br "$repoPrune" s1 prune --apply) || fail "prune --apply: $out"
[ "$(jq .review_refs.deleted <<<"$out")" = 3 ] || fail "prune --apply must delete the eligible and orphan refs: $out"
[ ! -e "$repoPrune/.b-agentic/runs/20200101-old" ] || fail "a run holding reports must be removed whole"
[ "$(review_refs)" = "$(printf '%s\n' "$other/20200101-old-$k/r1" "$pns/20200102-open-$k/r1" | sort)" ] || fail "unfinished and other-worktree refs stay: $(review_refs)"
rm -r "$repoPrune/.b-agentic"
out=$(br "$repoPrune" s1 prune --apply) || fail "prune without a run folder: $out"
[ "$(review_refs)" = "$other/20200101-old-$k/r1" ] || fail "an orphan goes when no run folder is left: $(review_refs)"
