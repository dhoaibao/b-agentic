#!/usr/bin/env bash
# Exercise claude/bin/b-lim with fake systemctl, systemd-run, getconf, claude, and pi: no systemd, network,
# credentials, or agent is needed, and no limit is set on the machine running it.
set -euo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
cli=${B_LIM_PROBE_CLI:-"$root/claude/bin/b-lim"}
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
log="$work/calls"
out="$work/out"
err="$work/err"
home="$work/home"
bin="$work/bin"
mkdir -p "$home" "$bin"

fail() {
  echo "b-lim probe failed: $*" >&2
  echo "--- calls" >&2
  cat "$log" >&2 || true
  echo "--- stderr" >&2
  cat "$err" >&2 || true
  exit 1
}

# b-lim sees only this folder, so each fake and each real tool it needs is named here.
for tool in grep id; do
  ln -s "$(command -v "$tool")" "$bin/$tool"
done

cat >"$bin/systemctl" <<'EOF'
#!/bin/sh
printf 'systemctl %s\n' "$*" >>"$LOG"
case "$*" in
  "--user show -p Version")
    [ -z "${FAKE_UNREACHABLE:-}" ] || exit 1
    echo Version=259
    ;;
  "show user@"*".service -p DelegateControllers --value") printf '%s\n' "${FAKE_DELEGATED-cpu memory pids}" ;;
  "--user set-property "*) exit "${FAKE_SET_EXIT:-0}" ;;
  *) exit 64 ;;
esac
EOF

cat >"$bin/systemd-run" <<'EOF'
#!/bin/sh
if [ "${1:-}" = --help ]; then
  [ -n "${FAKE_NO_EXPAND:-}" ] || echo "     --expand-environment=BOOL  Control expansion of environment variables"
  exit 0
fi
printf 'systemd-run' >>"$LOG"
for arg; do printf ' <%s>' "$arg" >>"$LOG"; done
printf '\n' >>"$LOG"
while [ "$1" != -- ]; do shift; done
shift
exec "$@"
EOF

cat >"$bin/getconf" <<'EOF'
#!/bin/sh
[ "$*" = _NPROCESSORS_ONLN ] || exit 64
printf '%s\n' "${FAKE_THREADS-8}"
EOF

for agent in claude pi; do
  cat >"$bin/$agent" <<'EOF'
#!/bin/sh
printf '%s' "${0##*/}" >>"$LOG"
for arg; do printf ' [%s]' "$arg" >>"$LOG"; done
printf '\n' >>"$LOG"
exit "${FAKE_AGENT_EXIT:-0}"
EOF
done
chmod +x "$bin/systemctl" "$bin/systemd-run" "$bin/getconf" "$bin/claude" "$bin/pi"

# run [VAR=VALUE...] -- ARGS: one b-lim call in a clean environment; sets `status`.
search_path=$bin
run() {
  local vars=()
  while [ "$1" != -- ]; do
    vars+=("$1")
    shift
  done
  shift
  : >"$log"
  status=0
  env -i PATH="$search_path" HOME="$home" LOG="$log" ${vars[@]+"${vars[@]}"} "$cli" "$@" >"$out" 2>"$err" || status=$?
}

has_call() { grep -Fxq -- "$1" "$log"; }
set_call() { printf 'systemctl --user set-property --runtime blim.slice %s' "$1"; }
defaults='CPUQuota=480% CPUWeight=20 MemoryHigh=40% MemoryMax=50%'
uid=$(id -u)

# AC-1: anything but exactly claude or pi is refused before any program runs.
refused() {
  run -- "$@"
  [ "$status" = 2 ] || fail "'$*' exited $status, not 2"
  grep -q 'only claude or pi' "$err" || fail "'$*' must name claude and pi"
  [ ! -s "$log" ] || fail "'$*' ran something"
}
refused
refused ''
refused bash -c 'git push --force'
refused /usr/bin/claude
refused ./pi
refused help
refused --help
refused claude-x
refused 'claude pi'

# AC-2: defaults, the call order, unchanged arguments, the exit status, silence, and nothing under HOME.
for agent in claude pi; do
  # shellcheck disable=SC2016 # The dollar signs must reach the agent as written.
  run FAKE_AGENT_EXIT=7 -- "$agent" --resume 'two words' '$HOME ${X} a$$b' ''
  [ "$status" = 7 ] || fail "$agent exit status $status, not 7"
  [ ! -s "$err" ] || fail "$agent must print nothing to stderr"
  # shellcheck disable=SC2016
  expected="systemctl --user show -p Version
systemctl show user@$uid.service -p DelegateControllers --value
$(set_call "$defaults")
systemd-run <--user> <--scope> <--quiet> <--expand-environment=no> <--slice=blim.slice> <--> <$agent> <--resume> <two words> <\$HOME \${X} a\$\$b> <>
$agent [--resume] [two words] [\$HOME \${X} a\$\$b] []"
  [ "$(cat "$log")" = "$expected" ] || fail "$agent calls differ"
done
[ -z "$(find "$home" -mindepth 1)" ] || fail "b-lim wrote under HOME"

run -- claude
[ "$status" = 0 ] || fail "claude without arguments: exit status $status"
has_call claude || fail "claude without arguments did not run"
run FAKE_NO_EXPAND=1 -- claude
has_call 'systemd-run <--user> <--scope> <--quiet> <--slice=blim.slice> <--> <claude>' || fail "older systemd-run must not get --expand-environment"
run FAKE_THREADS=4 -- claude
has_call "$(set_call 'CPUQuota=240% CPUWeight=20 MemoryHigh=40% MemoryMax=50%')" || fail "quota follows the thread count"
run FAKE_THREADS=unknown -- claude
has_call "$(set_call 'CPUWeight=20 MemoryHigh=40% MemoryMax=50%')" || fail "unknown thread count"
grep -q 'CPUQuota is not applied' "$err" || fail "unknown thread count must warn"

# AC-3: valid overrides replace their default, anything else is refused before anything runs.
run B_LIM_CPU=200% -- pi
has_call "$(set_call 'CPUQuota=200% CPUWeight=20 MemoryHigh=40% MemoryMax=50%')" || fail "B_LIM_CPU"
run B_LIM_CPU=800% B_LIM_MEM_HIGH=8G B_LIM_MEM_MAX=60% -- claude
has_call "$(set_call 'CPUQuota=800% CPUWeight=20 MemoryHigh=8G MemoryMax=60%')" || fail "all overrides"
run B_LIM_MEM_HIGH=512M B_LIM_MEM_MAX=1T -- claude
has_call "$(set_call 'CPUQuota=480% CPUWeight=20 MemoryHigh=512M MemoryMax=1T')" || fail "memory suffixes"
run B_LIM_CPU= B_LIM_MEM_HIGH= B_LIM_MEM_MAX= -- claude
has_call "$(set_call "$defaults")" || fail "empty overrides mean the default"

invalid() {
  run "$1=$2" -- claude
  [ "$status" = 2 ] || fail "$1=$2 exited $status, not 2"
  grep -q "$1" "$err" || fail "$1=$2 must name the variable"
  [ ! -s "$log" ] || fail "$1=$2 ran something"
}
for value in 50 0% -5% 5.5% % abc 08% 200%% '10% CPUWeight=1' $'10%\nCPUWeight=1' 1234567890% 2G; do
  invalid B_LIM_CPU "$value"
done
for variable in B_LIM_MEM_HIGH B_LIM_MEM_MAX; do
  for value in 8 8g G 0G 101% '8G MemoryMax=1T' $'8G\nMemoryMax=1T' infinity -8G; do
    invalid "$variable" "$value"
  done
done

# A MemoryHigh above MemoryMax is set as asked, with a warning; a percentage and a size are not compared.
memory() { # HIGH MAX: one launch with these overrides, empty meaning the default.
  run "B_LIM_MEM_HIGH=$1" "B_LIM_MEM_MAX=$2" -- claude
  [ "$status" = 0 ] || fail "high=$1 max=$2: exit status $status"
  has_call "$(set_call "CPUQuota=480% CPUWeight=20 MemoryHigh=${1:-40%} MemoryMax=${2:-50%}")" || fail "high=$1 max=$2: values must be set"
  has_call claude || fail "high=$1 max=$2: claude must run"
}
for pair in ',30%' '60%,' '20G,10G' '2048M,1G' '1T,1023G' '1025K,1M'; do
  memory "${pair%,*}" "${pair#*,}"
  grep -q "MemoryHigh=.* is above MemoryMax=" "$err" || fail "$pair must warn"
done
memory '' 30%
grep -Fq 'MemoryHigh=40% is above MemoryMax=30%' "$err" || fail "the warning must name both values"
for pair in ',' '50%,50%' '30%,60%' '1G,2048M' '1024K,1M' '8G,' ',10G' '90%,1G'; do
  memory "${pair%,*}" "${pair#*,}"
  [ ! -s "$err" ] || fail "$pair must not warn"
done
run FAKE_DELEGATED='cpu pids' B_LIM_MEM_MAX=30% -- claude
! grep -q 'is above' "$err" || fail "an undelegated memory controller gets no comparison warning"

# AC-4: without a usable user manager the agent still runs, outside any scope, and says so.
unlimited() {
  [ "$status" = 5 ] || fail "$1: exit status $status, not 5"
  has_call 'claude [-p] [two words]' || fail "$1: claude must run with its arguments"
  grep -q 'claude runs with no resource limits' "$err" || fail "$1: missing warning"
  ! grep -q '^systemd-run' "$log" || fail "$1: no scope may be started"
}
for missing in systemctl systemd-run; do
  search_path="$work/without-$missing"
  mkdir -p "$search_path"
  cp -P "$bin"/* "$search_path/"
  rm "$search_path/$missing"
  run FAKE_AGENT_EXIT=5 -- claude -p 'two words'
  unlimited "no $missing"
done
search_path=$bin
run FAKE_AGENT_EXIT=5 FAKE_UNREACHABLE=1 -- claude -p 'two words'
unlimited "unreachable manager"
run FAKE_AGENT_EXIT=5 FAKE_SET_EXIT=1 -- claude -p 'two words'
unlimited "set-property failure"

# AC-5: a controller that is not delegated is named and left out; the agent still starts in the slice.
scoped() {
  grep -q '^systemd-run .*<--slice=blim.slice> <--> <pi>' "$log" || fail "$1: pi must start in the slice"
  has_call pi || fail "$1: pi must run"
}
run FAKE_DELEGATED='memory pids' -- pi
scoped "no cpu"
has_call "$(set_call 'MemoryHigh=40% MemoryMax=50%')" || fail "no cpu: memory only"
grep -q 'CPUQuota and CPUWeight are not applied' "$err" || fail "no cpu: warning"
! grep -q 'MemoryHigh' "$err" || fail "no cpu: memory still applies"
run FAKE_DELEGATED='cpu pids' -- pi
scoped "no memory"
has_call "$(set_call 'CPUQuota=480% CPUWeight=20')" || fail "no memory: cpu only"
grep -q 'MemoryHigh and MemoryMax are not applied' "$err" || fail "no memory: warning"
! grep -q 'CPUQuota' "$err" || fail "no memory: cpu still applies"
run FAKE_DELEGATED='cpuset pids' -- pi
scoped "neither"
! grep -q 'set-property' "$log" || fail "neither: nothing to set"
grep -q 'CPUQuota and CPUWeight are not applied' "$err" || fail "neither: cpuset is not cpu"
grep -q 'MemoryHigh and MemoryMax are not applied' "$err" || fail "neither: memory warning"

echo "b-lim probe passed"
