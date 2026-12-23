#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT_DIR"

# How many probes run at the same time. Almost every probe is CPU-bound and the state probe runs two
# shards of its own, so starting them all at once saturates the machine.
probe_jobs=${B_AGENTIC_PROBE_JOBS:-3}
[[ "$probe_jobs" =~ ^[1-9][0-9]*$ ]] || {
  printf 'error: B_AGENTIC_PROBE_JOBS must be a positive integer: %s\n' "$probe_jobs" >&2
  exit 2
}

run_release=0
while [ $# -gt 0 ]; do
  case "$1" in
    --release) run_release=1 ;;
    *)
      printf 'usage: %s [--release]\n' "${BASH_SOURCE[0]}" >&2
      exit 2
      ;;
  esac
  shift
done

# The probes run with bun; the Pi guard cases and the OpenCode guard and auto mode cases run under node.
for tool in bun node; do
  command -v "$tool" >/dev/null 2>&1 || {
    printf 'error: %s is required to run the validation suite\n' "$tool" >&2
    exit 1
  }
done

# Almost every probe runs the run CLI many times: compiled once here, each run loads it instead of compiling its
# source again. The pyc stays in the ignored claude/bin/__pycache__ and is used only while the source matches (ADR-040).
# A failed build must stop the suite: the checks may not load a pyc this run did not build, which no fingerprint covers.
python3 -I -m compileall -q -f --invalidation-mode checked-hash "$ROOT_DIR/claude/bin/b_run_lib.py"

python3 "$ROOT_DIR/tooling/generate/registry_sync.py" --self-test --check
python3 "$ROOT_DIR/tooling/validate/capabilities.py" --self-test
python3 "$ROOT_DIR/tooling/validate/decision_design.py" --self-test
python3 "$ROOT_DIR/tooling/validate/decision_design.py"
python3 "$ROOT_DIR/tooling/validate/prompt_paths.py" --self-test
python3 "$ROOT_DIR/tooling/validate/prompt_paths.py"
python3 "$ROOT_DIR/tooling/validate/shared.py"
python3 "$ROOT_DIR/tooling/validate/behavior.py"
python3 "$ROOT_DIR/tooling/validate/runtime_parity.py"
python3 "$ROOT_DIR/tooling/validate/kit_paths.py"
python3 "$ROOT_DIR/tooling/validate/mcp_policy.py"
python3 "$ROOT_DIR/tooling/validate/mcp_probe.py" --self-test
python3 "$ROOT_DIR/tooling/validate/session_readiness.py" --self-test
python3 "$ROOT_DIR/tooling/validate/browser_evidence.py" --self-test
python3 "$ROOT_DIR/tooling/validate/review_eval.py" --self-test
python3 "$ROOT_DIR/tooling/validate/review_eval.py"

# The probes below share nothing (each makes its own work folder and repositories), so they
# can run at the same time, at most probe_jobs of them. Each one's output is kept in a log and printed in the order started;
# a failed probe's log goes to stderr and the run fails after every probe has finished.
probe_dir=$(mktemp -d)
probe_names=()
probe_pids=()
probe_done=()
probe_starts=()
probe_timer_pid=""
probe_timeout=${B_AGENTIC_PROBE_TIMEOUT:-600}

ci_actions() {
  [ "${GITHUB_ACTIONS:-}" = "true" ]
}

stop_timer() {
  local wait_timer=${1:-1}
  if [ -n "$probe_timer_pid" ]; then
    if command -v pkill >/dev/null 2>&1; then
      pkill -TERM -P "$probe_timer_pid" 2>/dev/null || true
    fi
    kill "$probe_timer_pid" 2>/dev/null || true
    if [ "$wait_timer" -eq 1 ]; then
      wait "$probe_timer_pid" 2>/dev/null || true
    fi
    probe_timer_pid=""
  fi
}

cleanup_probes() {
  stop_timer 0
  rm -rf "$probe_dir"
}

# Whether the probe at this index recorded its exit status, which is the last thing it does.
probe_ended() {
  [ -e "$probe_dir/${probe_names[$1]}.status" ]
}

# The tracked pid is the subshell that records the status, so the probe's own children are a level below.
signal_probe() {
  local signal=$1 pid=$2 child
  if command -v pkill >/dev/null 2>&1; then
    for child in $(pgrep -P "$pid"); do
      pkill "-$signal" -P "$child" 2>/dev/null || true
    done
    pkill "-$signal" -P "$pid" 2>/dev/null || true
  fi
  kill "-$signal" "$pid" 2>/dev/null || true
}

abort_probes() {
  local reason=$1 index pid elapsed
  trap - USR1 INT TERM
  stop_timer 0
  for index in "${!probe_names[@]}"; do
    [ "${probe_done[index]:-0}" -eq 0 ] || continue
    pid=${probe_pids[index]}
    # An ended probe's pid may already name another process.
    if ! probe_ended "$index"; then
      signal_probe TERM "$pid"
      sleep 0.2
      signal_probe KILL "$pid"
      wait "$pid" 2>/dev/null || true
    fi
    elapsed=$((SECONDS - probe_starts[index]))
    if ci_actions; then
      printf '::error::probe unfinished (%s): %s (%ss)\n' "$reason" "${probe_names[index]}" "$elapsed" >&2
      printf '::group::probe unfinished (%s): %s (%ss)\n' "$reason" "${probe_names[index]}" "$elapsed" >&2
    else
      printf -- '--- probe unfinished (%s): %s (%ss)\n' "$reason" "${probe_names[index]}" "$elapsed" >&2
    fi
    cat "$probe_dir/${probe_names[index]}.log" >&2 || true
    if ci_actions; then
      printf '::endgroup::\n' >&2
    fi
    probe_done[index]=1
  done
}

trap cleanup_probes EXIT
trap 'abort_probes "interrupted (SIGINT)"; exit 130' INT
trap 'abort_probes "terminated (SIGTERM)"; exit 143' TERM
trap 'abort_probes "timed out after ${probe_timeout}s"; exit 124' USR1

# The time limit covers the whole probe phase, so it starts before the first probe: starting a probe
# can wait for a slot, and a hung probe must not make that wait endless.
start_timer() {
  if [ "$probe_timeout" -gt 0 ] 2>/dev/null; then
    (
      exec >/dev/null 2>&1
      sleep "$probe_timeout"
      kill -USR1 "$$" 2>/dev/null || true
    ) &
    probe_timer_pid=$!
  fi
}

# Polled because macOS bash 3.2 has no `wait -n`.
wait_for_slot() {
  local index running
  while :; do
    running=0
    for ((index = 0; index < ${#probe_pids[@]}; index++)); do
      if ! probe_ended "$index" && kill -0 "${probe_pids[index]}" 2>/dev/null; then running=$((running + 1)); fi
    done
    [ "$running" -ge "$probe_jobs" ] || return 0
    sleep 0.2
  done
}

# The state probe is CPU-bound (about 105 s alone). The
# install probes are long step-by-step scripts with short hang limits (100-150 s alone) and were
# starved at low priority on CI runners, so all of these run at normal priority and only the short
# probes yield.
start_probe() { # NAME COMMAND...
  local name=$1 low_priority cmd
  shift
  wait_for_slot
  case "$name" in
    state | claude-install | pi-install | all-install) low_priority=0 ;;
    *) low_priority=1 ;;
  esac
  cmd=("$@")
  if [ "$low_priority" = 1 ] && command -v nice >/dev/null 2>&1; then
    cmd=(nice -n 10 "$@")
  fi
  # The status goes to a file because bash forgets a finished job's status once this shell forks a
  # child that reuses its pid, and macOS wraps pids at 99999: wait then fails a probe that passed.
  (
    status=0
    "${cmd[@]}" || status=$?
    printf '%s\n' "$status" >"$probe_dir/$name.status"
  ) >"$probe_dir/$name.log" 2>&1 &
  probe_pids+=($!)
  probe_names+=("$name")
  probe_done+=(0)
  probe_starts+=("$SECONDS")
}
finish_probes() {
  local failed=() index elapsed status
  for index in "${!probe_names[@]}"; do
    # Only blocks until the probe ends: its result is the status file's, and none means it failed.
    wait "${probe_pids[index]}" 2>/dev/null || true
    status=""
    read -r status 2>/dev/null <"$probe_dir/${probe_names[index]}.status" || true
    if [ "$status" = 0 ]; then
      elapsed=$((SECONDS - probe_starts[index]))
      if ci_actions; then
        printf '::group::probe: %s (%ss)\n' "${probe_names[index]}" "$elapsed"
      fi
      cat "$probe_dir/${probe_names[index]}.log"
      if ci_actions; then
        printf '::endgroup::\n'
      fi
    else
      elapsed=$((SECONDS - probe_starts[index]))
      failed+=("${probe_names[index]}")
      if ci_actions; then
        printf '::error::probe failed: %s (%ss)\n' "${probe_names[index]}" "$elapsed" >&2
        printf '::group::probe failed: %s (%ss)\n' "${probe_names[index]}" "$elapsed" >&2
      else
        printf -- '--- probe failed: %s (%ss)\n' "${probe_names[index]}" "$elapsed" >&2
      fi
      cat "$probe_dir/${probe_names[index]}.log" >&2
      if ci_actions; then
        printf '::endgroup::\n' >&2
      fi
    fi
    probe_done[index]=1
  done
  stop_timer
  probe_names=()
  probe_pids=()
  probe_done=()
  probe_starts=()
  if [ "${#failed[@]}" -gt 0 ]; then
    printf 'validation failed: %s\n' "${failed[*]}" >&2
    exit 1
  fi
}

# Claude Code runs everything below with bun (ADR-018). The longest probes start first, so that none
# of them is left to run alone at the end.
start_timer
if [ "$run_release" -eq 1 ]; then
  start_probe all-install bash "$ROOT_DIR/tests/install/all-install-probe.sh"
  start_probe claude-install bash "$ROOT_DIR/tests/install/claude-install-probe.sh"
fi
start_probe state bash "$ROOT_DIR/tests/state/state-probe.sh"
if [ "$run_release" -eq 1 ]; then
  start_probe pi-install bash "$ROOT_DIR/tests/install/pi-install-probe.sh"
  start_probe opencode-install bash "$ROOT_DIR/tests/install/opencode-install-probe.sh"
fi
start_probe hooks bash "$ROOT_DIR/tests/hooks/hooks-probe.sh"
start_probe artifacts bash "$ROOT_DIR/tests/artifacts/artifact-probe.sh"
start_probe snapshot bash "$ROOT_DIR/tests/snapshot/cli-probe.sh"
start_probe statusline bash "$ROOT_DIR/tests/statusline/statusline-probe.sh"
start_probe pi-guard-cases node "$ROOT_DIR/tests/pi/guard-cases.mjs"
start_probe pi-guard bash "$ROOT_DIR/tests/pi/guard-probe.sh"
start_probe opencode-guard-cases node "$ROOT_DIR/tests/opencode/guard-cases.mjs"
start_probe opencode-auto-mode-cases node "$ROOT_DIR/tests/opencode/auto-mode-cases.mjs"
start_probe opencode-guard bash "$ROOT_DIR/tests/opencode/plugin-probe.sh"

if [ "$run_release" -eq 1 ]; then
  if command -v rtk >/dev/null 2>&1; then
    start_probe session-readiness python3 "$ROOT_DIR/tooling/validate/session_readiness.py"
  else
    printf '%s\n' 'RTK policy compatibility skipped: rtk is not installed.'
  fi
fi
finish_probes
