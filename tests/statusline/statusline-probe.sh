#!/usr/bin/env bash
# Exercise claude/bin/b-statusline.mjs with scripted status JSON.
# Needs only bun and jq: no network, credentials, or Claude Code.
set -euo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
cli="$root/claude/bin/b-statusline.mjs"
# Claude Code runs the status line with bun and the same hardening flags the installer writes (ADR-018).
js=(bun --no-env-file --config=/dev/null)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

fail() {
  echo "statusline probe failed: $*" >&2
  exit 1
}
plain() { sed 's/\x1b\[[0-9;]*m//g'; }

now=$(date +%s)

# Full input: model, effort, context, both limits, and no cache or repo fields.
jq -nc --argjson r $((now + 5000)) --argjson w $((now + 200000)) '{
  model: {display_name: "Opus"}, effort: {level: "high"},
  context_window: {used_percentage: 55.4, context_window_size: 1000000,
    current_usage: {input_tokens: 10, cache_read_input_tokens: 554000}},
  rate_limits: {five_hour: {used_percentage: 12, resets_at: $r}, seven_day: {used_percentage: 85, resets_at: $w}}}' >"$work/full.json"
raw=$("${js[@]}" "$cli" <"$work/full.json")
line=$(plain <<<"$raw")
[ "$line" = "Opus · high   context 55% (554k/1M)   5h 12% · 1h 23m   week 85%/71% · 2d 7h 33m" ] || fail "full line: $line"
grep -Fq $'\033[31m85%' <<<"$raw" || fail "85% must be red"
grep -Fq $'\033[33m55%' <<<"$raw" || fail "55% must be yellow"
grep -Fq $'\033[32m12%' <<<"$raw" || fail "12% must be green"

# Repo and branch, session cost, and cache hit ratio. The branch is read from .git/HEAD,
# including a worktree's `.git` file and a detached HEAD.
mkdir -p "$work/repo/.git" "$work/repo/sub" "$work/wt-gitdir" "$work/wt" "$work/detached/.git"
printf 'ref: refs/heads/feat/x\n' >"$work/repo/.git/HEAD"
printf 'ref: refs/heads/wt-branch\n' >"$work/wt-gitdir/HEAD"
printf 'gitdir: %s\n' "$work/wt-gitdir" >"$work/wt/.git"
printf '0123456789abcdef0123456789abcdef01234567\n' >"$work/detached/.git/HEAD"
meta() { jq -c --arg d "$1" '.workspace = {current_dir: $d, repo: {name: "demo"}} | .cost = {total_cost_usd: 1.183}
  | .prompt_cache = {expires_at: 1, hit_ratio: 0.9006}' "$work/full.json" | "${js[@]}" "$cli" | plain; }
raw=$(meta "$work/repo/sub")
[ "$raw" = "Opus · high   demo@feat/x   context 55% (554k/1M)   \$1.18   cache 90% hit   5h 12% · 1h 23m   week 85%/71% · 2d 7h 33m" ] || fail "meta line: $raw"
grep -Fq 'demo@wt-branch' <<<"$(meta "$work/wt")" || fail "worktree branch"
grep -Fq 'demo@0123456 ' <<<"$(meta "$work/detached")" || fail "detached HEAD short sha"
grep -Fq 'demo ' <<<"$(meta "$work/none")" || fail "repo name without a repository"

# The cache segment shows only the hit ratio, never an expiry countdown, and only when reported.
raw=$(jq -c --argjson e $((now + 600)) '.prompt_cache = {expires_at: $e, hit_ratio: 0.5}' "$work/full.json" | "${js[@]}" "$cli" | plain)
grep -Fq 'cache 50% hit' <<<"$raw" || fail "hit ratio not shown: $raw"
# A high hit ratio is good, so the colours run the other way from the usage percents.
hit_raw() { jq -c --argjson h "$1" '.prompt_cache = {hit_ratio: $h}' "$work/full.json" | "${js[@]}" "$cli"; }
grep -Fq $'\033[32m90%' <<<"$(hit_raw 0.9)" || fail "90% hit must be green"
grep -Fq $'\033[33m60%' <<<"$(hit_raw 0.6)" || fail "60% hit must be yellow"
grep -Fq $'\033[31m20%' <<<"$(hit_raw 0.2)" || fail "20% hit must be red"
grep -Eq 'exp\.|cache [0-9]+m' <<<"$raw" && fail "cache expiry must not be shown: $raw"
raw=$(jq -c '.prompt_cache = {expires_at: null}' "$work/full.json" | "${js[@]}" "$cli" | plain)
grep -Fq 'cache' <<<"$raw" && fail "no hit ratio must show no cache segment: $raw"

# Weekly day budget: floor(day * 100 / 7), a day being 24 hours from seven days before the reset.
# Both edges of every day, then clamping outside the window and no budget without a finite reset.
[ "$("${js[@]}" -e 'import { weekBudget } from "'"$cli"'"; const reset = 7 * 86400;
const days = [0, 1, 2, 3, 4, 5, 6].flatMap((d) => [weekBudget(reset, d * 86400), weekBudget(reset, d * 86400 + 86399)]);
const rest = [weekBudget(reset, -86400), weekBudget(reset, reset + 100), weekBudget(null, 0), weekBudget(undefined, 0), weekBudget("604800", 0)];
console.log(JSON.stringify([days, rest]))')" = '[[14,14,28,28,42,42,57,57,71,71,85,85,100,100],[14,100,null,null,null]]' ] || fail "weekly day budget values"
raw=$(jq -c --argjson w $((now + 6 * 86400 + 43200)) '.rate_limits.seven_day = {used_percentage: 10, resets_at: $w}' "$work/full.json" | "${js[@]}" "$cli" | plain)
grep -Fq 'week 10%/14% · 6d' <<<"$raw" || fail "day 1 budget: $raw"
raw=$(jq -c '.rate_limits.seven_day = {used_percentage: 10}' "$work/full.json" | "${js[@]}" "$cli" | plain)
grep -Eq 'week 10%$' <<<"$raw" || fail "no reset time must show no budget: $raw"
# The weekly percent turns red once it exceeds the budget (71% at this reset), on top of the fixed
# thresholds; an equal rounded value, a missing reset, and the 5h limit keep those thresholds.
limit_raw() { jq -c --argjson f "$1" --argjson s "$2" --argjson w $((now + 200000)) '.rate_limits = {
  five_hour: {used_percentage: $f}, seven_day: ({resets_at: $w} + $s)}' "$work/full.json" | "${js[@]}" "$cli"; }
grep -Fq $'\033[31m72%' <<<"$(limit_raw 12 '{"used_percentage": 72}')" || fail "weekly over budget must be red"
grep -Fq $'\033[33m71%' <<<"$(limit_raw 12 '{"used_percentage": 71}')" || fail "weekly at budget must stay yellow"
grep -Fq $'\033[33m71%' <<<"$(limit_raw 12 '{"used_percentage": 71.4}')" || fail "weekly rounding to the budget must stay yellow"
grep -Fq $'\033[33m72%' <<<"$(limit_raw 12 '{"used_percentage": 72, "resets_at": null}')" || fail "weekly without a reset must keep the thresholds"
grep -Fq $'\033[31m15%' <<<"$(limit_raw 12 "{\"used_percentage\": 15, \"resets_at\": $((now + 6 * 86400 + 43200))}")" || fail "day 1 over budget must be red"
grep -Fq $'\033[32m45%' <<<"$(limit_raw 45 '{"used_percentage": 10}')" || fail "the 5h limit has no budget colour"

# A recorded b-flow run changes nothing on the line, at any context size: there is no compaction hint.
mkdir -p "$work/run/.b-agentic/runs/20261118-r1" "$work/bare"
printf '20261118-r1\n' >"$work/run/.b-agentic/active"
printf '{"owner":"sess-1"}\n' >"$work/run/.b-agentic/runs/20261118-r1/lock"
in_dir() { # project name, used percent
  jq -c --arg d "$work/$1" --argjson p "$2" '.workspace = {current_dir: $d} | .session_id = "sess-1"
    | .context_window.used_percentage = $p' "$work/full.json" | "${js[@]}" "$cli" | plain | sed -E 's/[0-9]+[dhm]( [0-9]+[hm])*/T/g'
}
for phase in approved implement "done"; do
  printf '{"run_id":"20261118-r1","phase":"%s"}\n' "$phase" >"$work/run/.b-agentic/runs/20261118-r1/state.json"
  for percent in 40 90; do
    [ "$(in_dir run "$percent")" = "$(in_dir bare "$percent")" ] || fail "a $phase run at $percent% must not change the line: $(in_dir run "$percent")"
  done
done

# Every copy of the run id pattern must stay equal to the state helper's.
[ "$("${js[@]}" -e 'import { readFileSync } from "node:fs"; import { RUN_ID as core } from "'"$root"'/claude/bin/b-state-core.mjs";
const hook = readFileSync("'"$root"'/claude/hooks/b-run-context.mjs", "utf8").match(/const RUN_ID = \/(.+)\/;/)?.[1];
const py = readFileSync("'"$root"'/claude/bin/b_run_lib.py", "utf8").match(/^RUN_ID = re\.compile\(r"(.+)"\)$/m)?.[1];
console.log([hook, py].every((source) => source === core.source))')" = true ] || fail "every RUN_ID copy must equal the b-state run id pattern"

# Missing fields and invalid input never crash or print noise.
[ -z "$(printf '{}' | "${js[@]}" "$cli" | plain | tr -d '\n')" ] || fail "empty input must print an empty line"
[ "$(printf '{"model":{"display_name":"Sonnet"}}' | "${js[@]}" "$cli" | plain)" = "Sonnet" ] || fail "model only"
[ -z "$(printf 'not json' | "${js[@]}" "$cli")" ] || fail "invalid input must print nothing"

# Non-blocking stdin that is late still gets the same line; stdin that is never
# written ends silently at the deadline, without spinning.
python3 -I - "$work/full.json" "${js[@]}" "$cli" <<'PY' || fail "the status line must read non-blocking stdin under a deadline"
import os, pathlib, re, resource, subprocess, sys, time

payload, argv = pathlib.Path(sys.argv[1]).read_bytes(), sys.argv[2:]


def start():
    read_end, write_end = os.pipe()
    os.set_blocking(read_end, False)
    line = subprocess.Popen(argv, stdin=read_end, stdout=subprocess.PIPE)
    os.close(read_end)
    return line, write_end


def cpu():
    usage = resource.getrusage(resource.RUSAGE_CHILDREN)
    return usage.ru_utime + usage.ru_stime


# The time to reset counts down between runs, so it is masked before comparing.
def stable(out):
    return re.sub(rb"\d+[dhm]( \d+[hm])?", b"T", out)


expected = subprocess.run(argv, input=payload, stdout=subprocess.PIPE, check=True).stdout
before = cpu()
line, write_end = start()
time.sleep(0.5)
os.write(write_end, payload)
os.close(write_end)
out, _ = line.communicate(timeout=15)
spent = cpu() - before
if line.returncode != 0 or not out.strip() or stable(out) != stable(expected) or spent >= 0.8:
    sys.exit(f"late: exit {line.returncode}, cpu {spent:.2f}s, stdout {out!r}")

before = cpu()
began = time.monotonic()
line, write_end = start()
out, _ = line.communicate(timeout=15)
waited = time.monotonic() - began
os.close(write_end)
spent = cpu() - before
if line.returncode != 0 or out or not 4 <= waited < 12 or spent >= 0.8:
    sys.exit(f"never written: exit {line.returncode}, after {waited:.1f}s, cpu {spent:.2f}s, stdout {out!r}")
PY

# A reader that closed the pipe before the line is written gets a silent success. The read end is closed
# before the run starts, so the write always fails.
python3 -I - "$work/full.json" "${js[@]}" "$cli" <<'PY' || fail "a closed reader must end the status line quietly"
import os, pathlib, subprocess, sys

payload, argv = pathlib.Path(sys.argv[1]).read_bytes(), sys.argv[2:]
read_end, write_end = os.pipe()
os.close(read_end)
run = subprocess.run(argv, input=payload, stdout=write_end, stderr=subprocess.PIPE, timeout=15)
os.close(write_end)
if run.returncode != 0 or run.stderr:
    sys.exit(f"exit {run.returncode}, stderr {run.stderr!r}")
PY

# A reader never writes: the run leaves the work directory unchanged.
before=$(find "$work" -type f | sort | xargs sha256sum)
"${js[@]}" "$cli" <"$work/full.json" >/dev/null
[ "$before" = "$(find "$work" -type f | sort | xargs sha256sum)" ] || fail "the status line wrote a file"
echo "statusline probe passed"
