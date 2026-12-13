# shellcheck shell=bash
# shellcheck disable=SC2154,SC2034,SC2088,SC2030,SC2031 # Variables are shared with state-probe.sh and the other files it sources; the quoted tilde is the literal text the CLI compares.
# The helpers on OpenCode: the recorded runtime, its own run-stats store, and the opencode/bin wrappers.
oc_dir='~/.config/opencode/b-agentic/bin'
# Every install home exists, so a store written under any of them would show up.
homes=("$HOME/.claude/b-agentic" "$HOME/.pi/agent/b-agentic" "$HOME/.config/opencode/b-agentic")
mkdir -p "${homes[@]}"

# --- a whole run records runtime opencode and writes its own run stats -------
repoOC="$work/repoOC"
B_AGENTIC_HELPER_DIR="$oc_dir" to_commit "$repoOC" current
[ "$(jq -r .runtime "$(sfile "$repoOC")")" = opencode ] || fail "init under the OpenCode folder must record runtime opencode"
git -C "$repoOC" add f.txt
git -C "$repoOC" commit -qm feature
B_AGENTIC_HELPER_DIR="$oc_dir" ok "$repoOC" s1 record commit "$(git -C "$repoOC" rev-parse HEAD)"
B_AGENTIC_HELPER_DIR="$oc_dir" ok "$repoOC" s1 advance "done"
[ "$(jq -r .run_stats <<<"$out")" = "written" ] || fail "a finished OpenCode run must write its run stats: $out"
B_AGENTIC_HELPER_DIR="$oc_dir" ok "$repoOC" s1 show
recorded=$(cd "$repoOC" && B_AGENTIC_HELPER_DIR="$oc_dir" python3 -I -B "$run_cli" stats --record) || fail "stats --record on OpenCode must succeed"
[ "$(jq -c '[.appended, .already]' <<<"$recorded")" = '[0,1]' ] || fail "stats --record on OpenCode must find the line stored: $recorded"
[ "$(wc -l <"${homes[2]}/run-stats.jsonl")" -eq 1 ] && [ "$(jq -r .runtime "${homes[2]}/run-stats.jsonl")" = opencode ] \
  || fail "the OpenCode store must hold the run's line"
[ -z "$(find "${homes[0]}" "${homes[1]}" -type f)" ] || fail "OpenCode must write nothing to another runtime's store"
reported=$(cd "$repoOC" && B_AGENTIC_HELPER_DIR="$oc_dir" python3 -I -B "$run_cli" stats) || fail "stats on OpenCode must succeed"
grep -Fq 'opencode' <<<"$reported" || fail "the stats report must list the OpenCode store: $reported"
recorded=$(cd "$repoOC" && python3 -I -B "$run_cli" stats --record) || fail "stats --record on Claude Code must succeed"
[ "$(jq -c '.appended, .skipped["other-runtime"]' <<<"$recorded")" = $'0\n1' ] || fail "Claude Code must leave an OpenCode run to its own store: $recorded"

# --- the wrappers, laid out as an install would lay them out ------------------
install_dir="$work/install"
mkdir -p "$install_dir/bin" "$install_dir/references"
cp "$root"/claude/bin/*.mjs "$root"/claude/bin/*.py "$install_dir/bin/"
cp "$root"/opencode/bin/* "$install_dir/bin/"
cp "$root"/references/*.yaml "$install_dir/references/"
for helper in b-state b-run b-snapshot; do
  [ -x "$root/opencode/bin/$helper" ] || fail "opencode/bin/$helper must be executable"
done
repoW="$work/repoW"
make_repo "$repoW"
# wrapper NAME ARGS...: run an installed wrapper in repoW with every runtime's session id set.
wrapper() {
  local name=$1
  shift
  (cd "$repoW" && env -u B_AGENTIC_HELPER_DIR CLAUDE_CODE_SESSION_ID=claude-9 PI_SESSION_ID=pi-9 OPENCODE_SESSION_ID=oc-9 "$install_dir/bin/$name" "$@")
}
grep -Fq '(default: OPENCODE_SESSION_ID)' <<<"$(wrapper b-run --help)" || fail "the b-run wrapper must run on OpenCode"
wrapper b-state init wrapped >/dev/null || fail "the b-state wrapper must init a run"
[ "$(jq -r .runtime "$(sfile "$repoW")")" = opencode ] || fail "the b-state wrapper must run on OpenCode"
[ "$(jq -r .owner "$(dirname "$(sfile "$repoW")")/lock")" = oc-9 ] || fail "the b-state wrapper must own the lock as the OpenCode session"
[[ "$(wrapper b-snapshot | jq -r .fingerprint)" =~ ^[0-9a-f]{64}$ ]] || fail "the b-snapshot wrapper must print a fingerprint"
