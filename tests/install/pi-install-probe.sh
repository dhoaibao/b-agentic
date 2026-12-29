#!/usr/bin/env bash
# Exercise tooling/install/pi_install.py (through install.sh --runtime=pi) in sandbox HOME directories. Needs
# python3, git, node, and jq: no network, credentials, Pi, or package manager. Every scenario owns a private HOME
# and logging shims stand in for npm, npx, pnpm, yarn, curl, wget, and pi, so the probe proves what the installer
# runs. Nothing outside the throwaway work directory is read or written.
set -euo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
# A developer's Herdr settings must not reach the Herdr prompts under test (ADR-051).
unset HERDR_APP_HOME HERDR_MODS_REF HERDR_MODS_SRC
work=$(mktemp -d)
trap 'chmod -R u+rwX "$work" 2>/dev/null; rm -rf "$work"' EXIT

fail() {
  echo "pi install probe failed: $*" >&2
  exit 1
}
for tool in jq node git python3; do command -v "$tool" >/dev/null 2>&1 || fail "this probe needs $tool on PATH"; done

# Logging shims: every call is appended to $calls, so a package manager or download shows up as a failure.
shims="$work/shims"
calls="$work/calls.log"
mkdir -p "$shims"
: >"$calls"
for tool in npm npx pnpm yarn curl wget; do
  printf '#!/bin/sh\necho "%s $*" >>"%s"\nexit 0\n' "$tool" "$calls" >"$shims/$tool"
done
cat >"$shims/pi" <<EOF
#!/bin/sh
echo "pi \$* offline=\${PI_OFFLINE:-}" >>"$calls"
[ "\$1" = "--version" ] || exit 2
# FAKE_PI_TOUCH stands in for an editor or Pi saving a file while the version probe runs.
if [ -n "\${FAKE_PI_TOUCH:-}" ]; then mkdir -p "\$(dirname "\$FAKE_PI_TOUCH")"; printf '{"edited_during_probe":true}\\n' >"\$FAKE_PI_TOUCH"; fi
echo "\${FAKE_PI_VERSION:-1.6.0}"
EOF
chmod +x "$shims"/*

# A PATH without any pi: the shims' directory is left out and the system directories hold none.
nopi="$work/nopi"
mkdir -p "$nopi"
for tool in python3 git; do ln -s "$(command -v "$tool")" "$nopi/$tool"; done
PATH="$nopi:/usr/bin:/bin" command -v pi >/dev/null 2>&1 && fail "a pi is installed in /usr/bin or /bin, so the missing-pi case cannot run"

out="" err="" rc=0
# run <home> [args...]: install.sh --runtime=pi with the shims first on PATH; stdout to $out, stderr to $err.
run() {
  local home=$1
  shift
  rc=0
  out=$(env -u PI_CODING_AGENT_DIR HOME="$home" PATH="$shims:$PATH" bash "$root/install.sh" --runtime=pi "$@" 2>"$work/stderr") || rc=$?
  err=$(cat "$work/stderr")
}
expect_ok() { [ "$rc" -eq 0 ] || fail "$1: exit $rc: $err $out"; }
expect_refused() { [ "$rc" -ne 0 ] || fail "$1 must be refused: $out"; }
# tree <dir>: sorted `sha256  relative-path` list of files and symlinks, backups excluded.
tree() {
  # shellcheck disable=SC2016 # The inner script runs in sh and expands its own variables.
  (cd "$1" && find . \( -type f -o -type l \) -not -path '*/b-agentic/backups/*' -print0 \
    | sort -z | xargs -0 -r sh -c 'for f; do if [ -L "$f" ]; then printf "link %s -> %s\n" "$f" "$(readlink "$f")"; else printf "%s  %s\n" "$(sha256sum "$f" | cut -d" " -f1)" "$f"; fi; done' _)
}
# canonical_tree <dir>: like tree, but JSON files are compared by content and key order (rule order decides a verdict),
# since a merge rewrites their formatting.
canonical_tree() {
  local file
  (cd "$1" && find . -type f -not -path '*/b-agentic/backups/*' | sort | while IFS= read -r file; do
    case "$file" in
      *.json) printf '%s  %s\n' "$(jq -c . "$file")" "$file" ;;
      *) printf '%s  %s\n' "$(sha256sum "$file" | cut -d' ' -f1)" "$file" ;;
    esac
  done)
}
files_under() { (cd "$1" && find . -type f -not -path '*/b-agentic/backups/*' | sed 's|^\./||' | sort); }
fresh_home() {
  mkdir -p "$work/$1"
  printf '%s' "$work/$1"
}
# verdict <section> <candidate>: the last matching rule wins, like the permission system's own evaluation.
verdict() {
  python3 - "$perm" "$1" "$2" <<'PY'
import fnmatch
import json
import sys

rules = json.load(open(sys.argv[1]))["permission"][sys.argv[2]]
result = None
for pattern, value in rules.items():
    if fnmatch.fnmatchcase(sys.argv[3], pattern):
        result = value
print(result)
PY
}

# --- a repository-only skill is not installed, and an upgrade removes it (ADR-075) --------------
home=$(fresh_home repository-skill)
agent="$home/.pi/agent"
run "$home" -y
expect_ok "install without the repository-only skill"
{ [ ! -e "$agent/skills/b-agentic-audit" ] && [ ! -e "$agent/prompts/b-agentic-audit.md" ]; } \
  || fail "the repository-only b-agentic-audit must not be installed"
if grep -rlF 'b-agentic-audit' "$agent" >"$work/named"; then fail "installed files name b-agentic-audit: $(cat "$work/named")"; fi
# The previous release installed and recorded the skill and its prompt.
mkdir -p "$agent/skills/b-agentic-audit"
for file in skills/b-agentic-audit/SKILL.md prompts/b-agentic-audit.md; do
  printf 'previous release %s\n' "$file" >"$agent/$file"
  digest=$(sha256sum "$agent/$file" | cut -d' ' -f1)
  jq --arg f "$file" --arg d "$digest" '.files[$f] = $d' "$agent/b-agentic/install.json" >"$work/m.json" \
    && mv "$work/m.json" "$agent/b-agentic/install.json"
done
run "$home" -y
expect_ok "upgrade over the repository-only skill"
{ [ ! -e "$agent/skills/b-agentic-audit" ] && [ ! -e "$agent/prompts/b-agentic-audit.md" ]; } \
  || fail "the unmodified b-agentic-audit copy was not removed"
[ "$(jq -r '[.files | keys[] | select(test("b-agentic-audit"))] | length' "$agent/b-agentic/install.json")" = 0 ] \
  || fail "the manifest still records b-agentic-audit"

# --- the expected file list, from the source of truth -------------------------------------------
mkdir -p "$work/rendered"
python3 -I -B "$root/tooling/generate/registry_sync.py" --render pi --out "$work/rendered/pi" >/dev/null || fail "the Pi render failed"
expected="$work/expected.txt"
{
  jq -r '.skills[].name | "skills/\(.)/SKILL.md", "prompts/\(.).md"' "$root/skills/registry.yaml"
  (cd "$work/rendered/pi" && find agents -type f)
  printf '%s\n' AGENTS.md settings.json mcp.json extensions/pi-permission-system/config.json \
    extensions/pi-permission-classifier/config.json extensions/subagent/config.json themes/dracula.json \
    extensions/b-agentic/index.ts extensions/b-agentic/guard.mjs \
    b-agentic/install.json b-agentic/bin/b-run b-agentic/bin/b-snapshot b-agentic/bin/b-state \
    b-agentic/hooks/b-path-guard.mjs b-agentic/hooks/b-verify-gate.mjs b-agentic/hooks/b-spec-context.mjs \
    b-agentic/hooks/b-run-context.mjs b-agentic/hooks/b-alexandria-guard.mjs b-agentic/hooks/b-codegraph-session.mjs \
    b-agentic/references/capabilities.yaml b-agentic/references/mcp_operations.yaml b-agentic/references/artifacts.yaml
  (cd "$root/claude/bin" && find . -maxdepth 1 -type f | sed 's|^\./|b-agentic/bin/|') \
    | grep -E '/(b-state(-[a-z]+)?\.mjs|b-candidate-snapshot\.mjs|b-protected\.mjs|b_run(_lib)?\.py|b_codegraph_worker\.py)$'
  # The run CLI's bytecode is built at install for the installing Python (ADR-040), so no source file names it.
  printf 'b-agentic/bin/__pycache__/b_run_lib.%s.pyc\n' "$(python3 -I -c 'import sys; print(sys.implementation.cache_tag)')"

} | sort >"$expected"

# --- a fresh install writes exactly the expected files, and a second run writes nothing ----------
home=$(fresh_home fresh)
agent="$home/.pi/agent"
run "$home" -y
expect_ok "fresh install"
[ "$(files_under "$agent")" = "$(cat "$expected")" ] || fail "the installed files differ from the expected list: $(diff <(files_under "$agent") "$expected" | head)"
[ -z "$(find "$home" -mindepth 1 -maxdepth 1 -not -name .pi)" ] || fail "an install wrote outside ~/.pi: $(ls -A "$home")"
[ ! -e "$home/.claude" ] && [ ! -e "$home/.claude.json" ] || fail "a Pi install touched the Claude Code files"
[ ! -e "$agent/b-agentic/hooks/b-shell-context.mjs" ] || fail "Pi must not copy the Claude-only b-shell-context.mjs hook"
# shellcheck disable=SC2016 # The printed line holds the variables as written.
pi_path_line='export PATH="$PATH:$HOME/.pi/agent/b-agentic/bin"'
[ "$(grep -c 'export PATH=' <<<"$out")" = 1 ] || fail "the next steps must give one helper PATH line: $out"
grep -Fq "$pi_path_line" <<<"$out" || fail "the PATH line must name the Pi helper folder: $out"
for wrapper in b-run b-snapshot b-state; do
  mode=$(python3 -c 'import os, sys; print(oct(os.stat(sys.argv[1]).st_mode & 0o777)[2:])' "$agent/b-agentic/bin/$wrapper")
  [ "$mode" = 700 ] || fail "$wrapper must be owner-executable (got $mode)"
done
[ -f "$agent/agents/b-worker.md" ] || fail "Pi must install b-worker.md"
cli_pyc="b-agentic/bin/__pycache__/b_run_lib.$(python3 -I -c 'import sys; print(sys.implementation.cache_tag)').pyc"
[ "$(jq -r --arg f "$cli_pyc" '.files[$f] // ""' "$agent/b-agentic/install.json")" = "$(sha256sum "$agent/$cli_pyc" | cut -d' ' -f1)" ] \
  || fail "install.json must record the CLI bytecode"
grep -q '^# code object from .*__pycache__/b_run_lib.*\.pyc' <<<"$(HOME="$home" python3 -I -B -v "$agent/b-agentic/bin/b_run.py" schema spec 2>&1 >/dev/null)" \
  || fail "the installed CLI must load its installed bytecode"
while IFS=$'\t' read -r agent_name agent_model agent_thinking; do
  agent_file="$agent/agents/$agent_name.md"
  [ -f "$agent_file" ] || fail "missing installed Pi agent: $agent_file"
  frontmatter=$(awk 'NR==1{next} /^---$/{exit} {print}' "$agent_file")
  grep -Fxq "model: $agent_model" <<<"$frontmatter" || fail "$agent_name missing model: $agent_model"
  [ -z "$agent_thinking" ] || grep -Fxq "thinking: $agent_thinking" <<<"$frontmatter" \
    || fail "$agent_name missing thinking: $agent_thinking"
done < <(jq -r '(.runtimes.pi.agents + .runtimes.pi.workers) | to_entries[] | [.key, .value.model, (.value.thinking // "")] | @tsv' "$root/references/runtimes.yaml")
before=$(tree "$home")
run "$home" -y
expect_ok "second install"
[ "$before" = "$(tree "$home")" ] || fail "a second install changed files"
! grep -q 'written' <<<"$out" || fail "a second install must write nothing: $out"
grep -Fq 'unchanged' <<<"$out" || fail "a second install must report unchanged files: $out"
[ "$(jq -c '.packages' "$agent/settings.json")" = '["npm:pi-permission-classifier","npm:@gotgenes/pi-permission-system","npm:pi-subagents","npm:@juicesharp/rpiv-ask-user-question"]' ] \
  || fail "the packages must be the unpinned names with the classifier first: $(jq -c .packages "$agent/settings.json")"
[ "$(jq -c '.defaultTools' "$agent/settings.json")" = '["+grep","+find","+ls"]' ] || fail "defaultTools must add the search tools"
[ "$(jq -r '.theme' "$agent/settings.json")" = dracula ] || fail "fresh install must set theme dracula: $(jq -c . "$agent/settings.json")"
cmp -s "$root/pi/themes/dracula.json" "$agent/themes/dracula.json" || fail "installed themes/dracula.json must match pi/themes/dracula.json byte for byte"
[ "$(jq -c '.' "$agent/extensions/subagent/config.json")" = '{"inlineToolDisplay":"summary","asyncWidget":false,"fleetView":false}' ] \
  || fail "fresh install must write the subagent config: $(cat "$agent/extensions/subagent/config.json")"
jq -e '.permission.skill == "allow" and .permission.subagent == "allow" and .permission.subagent_launch == "allow" and (.permission | has("codemode")) and .permission.bash["git reset --hard"] == "deny" and .permission.bash["sudo"] == "deny" and .permission.path["*.env"] == "deny" and (has("yoloMode") | not)' \
  "$agent/extensions/pi-permission-system/config.json" >/dev/null || fail "the permission config lacks a required rule or still sets yoloMode"
# subagent_tools <permission config>: every subagent and question tool rule, whatever its verdict.
subagent_tools() {
  jq -c '.permission | with_entries(select(.key | test("^(subagent|bg_wait|contact_supervisor|ask_user_question)")))' -S "$1"
}
# The tools that start, change, answer or stop a child have no rule, so the permission system asks for them.
[ "$(subagent_tools "$agent/extensions/pi-permission-system/config.json")" = '{"ask_user_question":"allow","subagent":"allow","subagent_agents":"allow","subagent_launch":"allow","subagent_status":"allow","subagent_wait":"allow"}' ] \
  || fail "the allowed subagent tools must be exactly the launch, read and wait tools: $(subagent_tools "$agent/extensions/pi-permission-system/config.json")"
jq -e '[.permission[]? | select(.[0] == "@top")] | length == 0' "$agent/b-agentic/install.json" >/dev/null \
  || fail "a fresh install must not record an @top permission entry"
jq -e '[.mcpServers[].exposure] | all(. == "direct")' "$agent/mcp.json" >/dev/null || fail "every MCP server must carry exposure direct"
# The classifier judges asks only when the chain names it and its own config exists; neither enables itself.
[ "$(jq -c '.authorizerChain' "$agent/extensions/pi-permission-system/config.json")" = '["permission-judge"]' ] \
  || fail "the permission config must name the classifier link in authorizerChain"
[ "$(cat "$agent/extensions/pi-permission-classifier/config.json")" = '{}' ] || fail "the classifier config must be an empty object"
! grep -Eq 'npm:[^"]*@[0-9]' "$agent/settings.json" || fail "nothing may be pinned in settings.json"
[ "$(grep -c . "$calls")" -ge 1 ] || fail "the installer never ran pi --version"
! grep -v '^pi --version offline=1$' "$calls" | grep -q . || fail "only 'pi --version' may run, with PI_OFFLINE=1: $(cat "$calls")"
[ -z "$err" ] || fail "a clean install with Pi 1.6.0 must print no warning: $err"

# --- an upgrade retires the removed b-lim launcher (ADR-053) that an earlier install recorded ------
home=$(fresh_home blim-retire)
agent="$home/.pi/agent"
run "$home" -y
expect_ok "install before the b-lim removal"
printf 'previous release b-lim\n' >"$agent/b-agentic/bin/b-lim"
digest=$(sha256sum "$agent/b-agentic/bin/b-lim" | cut -d' ' -f1)
jq --arg d "$digest" '.files["b-agentic/bin/b-lim"] = $d' "$agent/b-agentic/install.json" >"$work/m.json" \
  && mv "$work/m.json" "$agent/b-agentic/install.json"
run "$home" -y
expect_ok "upgrade that removes b-lim"
[ ! -e "$agent/b-agentic/bin/b-lim" ] || fail "the upgrade left b-agentic/bin/b-lim"
[ "$(jq -r '.files["b-agentic/bin/b-lim"] == null' "$agent/b-agentic/install.json")" = true ] || fail "the manifest still records b-lim"

# --- an upgrade retires the removed datagrip, tablepro, excalidraw (ADR-069), and drawio (ADR-070) components ---
removed_components='datagrip tablepro excalidraw drawio'
# seed_removed <home>: the state a release that still shipped them left behind, all of them recorded as selected.
# Sets agent, perm, and manifest; the DataGrip entry was always the user's.
seed_removed() {
  local id file digest
  agent="$1/.pi/agent"
  perm="$agent/extensions/pi-permission-system/config.json"
  manifest="$agent/b-agentic/install.json"
  run "$1" -y
  expect_ok "install before the components were removed"
  for id in $removed_components; do
    mkdir -p "$agent/skills/b-$id"
    for file in "skills/b-$id/SKILL.md" "prompts/b-$id.md"; do
      printf 'previous release %s\n' "$file" >"$agent/$file"
      digest=$(sha256sum "$agent/$file" | cut -d' ' -f1)
      jq --arg f "$file" --arg d "$digest" '.files[$f] = $d' "$manifest" >"$work/m.json" && mv "$work/m.json" "$manifest"
    done
    jq --arg i "$id" '
      .optional_components[$i] = true
      | .permission += [["mcp", "mcp__\($i)__old_read", "allow"], ["mcp", "mcp__\($i)__old_write", "ask"]]
      | if $i == "datagrip" then . else .mcp.servers[$i] = {"type":"http","url":"https://example.invalid/\($i)"} end' \
      "$manifest" >"$work/m.json" && mv "$work/m.json" "$manifest"
    jq --arg i "$id" '.permission.mcp += {"mcp__\($i)__old_read": "allow", "mcp__\($i)__old_write": "ask", "mcp__\($i)__mine": "deny"}' \
      "$perm" >"$work/p.json" && mv "$work/p.json" "$perm"
    jq --arg i "$id" '.mcpServers[$i] = (if $i == "datagrip" then {"command":"my-datagrip"} else {"type":"http","url":"https://example.invalid/\($i)"} end)' \
      "$agent/mcp.json" >"$work/c.json" && mv "$work/c.json" "$agent/mcp.json"
  done
}
home=$(fresh_home removed-components)
seed_removed "$home"
run "$home" -y
expect_ok "upgrade over the removed components"
for id in $removed_components; do
  { [ ! -e "$agent/skills/b-$id" ] && [ ! -e "$agent/prompts/b-$id.md" ]; } || fail "the unmodified removed skill or prompt b-$id was kept"
  if grep -Fq "\`b-$id\`" "$agent/AGENTS.md"; then fail "the kernel still routes to the removed b-$id"; fi
  [ "$(jq -c --arg p "mcp__${id}__" '[.permission.mcp | to_entries[] | select(.key | startswith($p)) | .key]' "$perm")" = "[\"mcp__${id}__mine\"]" ] \
    || fail "only the user's own $id rule may stay: $(jq -c '.permission.mcp' "$perm")"
done
[ "$(jq -c '[.mcpServers | has("tablepro"), has("excalidraw"), has("drawio")]' "$agent/mcp.json")" = '[false,false,false]' ] || fail "the recorded unmodified servers must be removed"
[ "$(jq -c '.mcpServers.datagrip' "$agent/mcp.json")" = '{"command":"my-datagrip"}' ] || fail "the user's datagrip entry changed"
[ "$(jq -c '.optional_components | keys' "$manifest")" = '["notion","playwright-ext"]' ] || fail "the manifest must list only the shipped components"
if jq -c '[.files, .mcp, .permission]' "$manifest" | grep -Eq 'datagrip|tablepro|excalidraw|drawio'; then fail "the manifest still records a removed component"; fi
for tool in mcp__datagrip__execute_sql_query mcp__drawio__get_page; do
  [ "$(verdict mcp "$tool")" = ask ] || fail "a kept server's tools must fall back to the mcp ask catch-all: $tool"
done
before=$(tree "$home")
run "$home" -y
expect_ok "re-run after the components were removed"
[ "$before" = "$(tree "$home")" ] || fail "a re-run after the removal changed files"
for id in excalidraw drawio; do
  for flag in --with --without; do
    run "$home" -y "$flag=$id"
    expect_refused "$flag=$id"
    grep -Fq "unknown optional component '$id' for $flag; valid ids: notion, playwright-ext" <<<"$err" || fail "$flag=$id must name the valid ids: $err"
  done
done
[ "$before" = "$(tree "$home")" ] || fail "a refused component flag changed files"
# An edited skill and prompt are kept with a warning, an edited server entry is kept; all are the user's now.
home=$(fresh_home removed-components-edited)
seed_removed "$home"
printf 'mine\n' >>"$agent/skills/b-drawio/SKILL.md"
printf 'mine\n' >>"$agent/prompts/b-drawio.md"
jq '.mcpServers.drawio.mine = true' "$agent/mcp.json" >"$work/c.json" && mv "$work/c.json" "$agent/mcp.json"
run "$home" -y
expect_ok "upgrade over an edited removed component"
for file in skills/b-drawio/SKILL.md prompts/b-drawio.md; do
  [ "$(cat "$agent/$file")" = "previous release $file"$'\n'mine ] || fail "an edited removed file must be kept unchanged: $file"
  grep -F 'modified since install' <<<"$err" | grep -Fq "$file" || fail "no warning for the kept edited $file: $err"
done
[ "$(jq -c '.mcpServers.drawio' "$agent/mcp.json")" = '{"type":"http","url":"https://example.invalid/drawio","mine":true}' ] || fail "an edited removed server must be kept unchanged"
if grep -Fq "\`b-drawio\`" "$agent/AGENTS.md"; then fail "the routing line must go even when the skill is kept"; fi
[ "$(jq -c '[.permission.mcp | to_entries[] | select(.key | startswith("mcp__drawio__")) | .key]' "$perm")" = '["mcp__drawio__mine"]' ] || fail "the managed rules must go even when the entry is kept: $(jq -c '.permission.mcp' "$perm")"
# An install that left drawio out recorded only its ask rules: they go, and a rule of the user's stays.
home=$(fresh_home removed-component-unselected)
agent="$home/.pi/agent"
perm="$agent/extensions/pi-permission-system/config.json"
manifest="$agent/b-agentic/install.json"
run "$home" -y
expect_ok "install before drawio was removed"
jq '.optional_components.drawio = false | .permission += [["mcp", "mcp__drawio__old_write", "ask"]]' "$manifest" >"$work/m.json" && mv "$work/m.json" "$manifest"
jq '.permission.mcp += {"mcp__drawio__old_write": "ask", "mcp__drawio__mine": "deny"}' "$perm" >"$work/p.json" && mv "$work/p.json" "$perm"
run "$home" -y
expect_ok "upgrade over an unselected drawio"
[ "$(jq -c '[.permission.mcp | to_entries[] | select(.key | startswith("mcp__drawio__")) | .key]' "$perm")" = '["mcp__drawio__mine"]' ] || fail "only the user's own drawio rule may stay: $(jq -c '.permission.mcp' "$perm")"
[ "$(jq -c '.optional_components' "$manifest")" = '{"notion":false,"playwright-ext":false}' ] || fail "the manifest must drop the unselected drawio"

# --- an upgrade retires the removed shadcn MCP server (ADR-077) ----------------------------------
shadcn_entry='{"type":"stdio","command":"bunx","args":["shadcn@latest","mcp"],"exposure":"direct"}'
shadcn_allow='["mcp__shadcn__get_project_registries","mcp__shadcn__list_items_in_registries","mcp__shadcn__search_items_in_registries","mcp__shadcn__get_item_examples_from_registries","mcp__shadcn__view_items_in_registries","mcp__shadcn__get_add_command_for_items","mcp__shadcn__get_audit_checklist"]'
# seed_shadcn <home>: the state a release that still shipped the server left behind, plus one rule of the user's.
# Sets agent, perm, and manifest.
seed_shadcn() {
  agent="$1/.pi/agent"
  perm="$agent/extensions/pi-permission-system/config.json"
  manifest="$agent/b-agentic/install.json"
  run "$1" -y
  expect_ok "install before shadcn was removed"
  jq --argjson e "$shadcn_entry" --argjson allow "$shadcn_allow" \
    '.mcp.servers.shadcn = $e | .permission += [$allow[] | ["mcp", ., "allow"]]' \
    "$manifest" >"$work/m.json" && mv "$work/m.json" "$manifest"
  jq --argjson allow "$shadcn_allow" '.permission.mcp += ($allow | map({(.): "allow"}) | add) + {"mcp__shadcn__mine": "deny"}' \
    "$perm" >"$work/p.json" && mv "$work/p.json" "$perm"
  jq --argjson e "$shadcn_entry" '.mcpServers.shadcn = $e' "$agent/mcp.json" >"$work/c.json" && mv "$work/c.json" "$agent/mcp.json"
}
shadcn_rules() { jq -c '[.permission.mcp | to_entries[] | select(.key | startswith("mcp__shadcn__")) | .key]' "$perm"; }
home=$(fresh_home removed-shadcn)
seed_shadcn "$home"
run "$home" -y
expect_ok "upgrade over the removed shadcn server"
[ "$(jq -r '.mcpServers | has("shadcn")' "$agent/mcp.json")" = false ] || fail "the recorded shadcn server was not removed"
[ "$(shadcn_rules)" = '["mcp__shadcn__mine"]' ] || fail "only the user's own shadcn rule may stay: $(shadcn_rules)"
if jq -c '[.mcp, .permission]' "$manifest" | grep -Fq shadcn; then fail "the manifest still records shadcn"; fi
before=$(tree "$home")
run "$home" -y
expect_ok "re-run after shadcn was removed"
[ "$before" = "$(tree "$home")" ] || fail "a re-run after the shadcn removal changed files"
# An edited entry is the user's: it stays unchanged without a warning, and its tools ask again.
home=$(fresh_home removed-shadcn-edited)
seed_shadcn "$home"
jq '.mcpServers.shadcn.args += ["--mine"]' "$agent/mcp.json" >"$work/c.json" && mv "$work/c.json" "$agent/mcp.json"
run "$home" -y
expect_ok "upgrade over an edited shadcn server"
[ "$(jq -c '.mcpServers.shadcn.args' "$agent/mcp.json")" = '["shadcn@latest","mcp","--mine"]' ] || fail "an edited shadcn server must be kept unchanged"
if grep -Fq shadcn <<<"$err"; then fail "an edited shadcn server must be kept without a warning: $err"; fi
[ "$(shadcn_rules)" = '["mcp__shadcn__mine"]' ] || fail "the managed shadcn rules must go even when the entry is kept: $(shadcn_rules)"
[ "$(verdict mcp mcp__shadcn__view_items_in_registries)" = ask ] || fail "a kept shadcn server's tools must fall back to the mcp ask catch-all"

# --- an upgrade retires the rules of the tools pi-subagents 0.91.0 removed, but only recorded ones ------
home=$(fresh_home subagent-tools-retire)
agent="$home/.pi/agent"
perm="$agent/extensions/pi-permission-system/config.json"
run "$home" -y
expect_ok "install before the subagent tool change"
jq '.permission += {"subagents_enable": "allow", "bg_wait": "allow"}' "$perm" >"$work/p.json" && mv "$work/p.json" "$perm"
jq '.permission = ([.permission[] | select(.[0] != "subagents_enable" and .[0] != "bg_wait")] + [["subagents_enable", null, "allow"], ["bg_wait", null, "allow"]])' \
  "$agent/b-agentic/install.json" >"$work/m.json" && mv "$work/m.json" "$agent/b-agentic/install.json"
run "$home" -y
expect_ok "upgrade that retires the removed subagent tools"
jq -e '.permission | (has("subagents_enable") or has("bg_wait")) | not' "$perm" >/dev/null \
  || fail "the upgrade must remove the recorded rules of removed tools: $(subagent_tools "$perm")"
jq -e '[.permission[] | select(.[0] == "subagents_enable" or .[0] == "bg_wait")] | length == 0' "$agent/b-agentic/install.json" >/dev/null \
  || fail "the manifest still records the rules of removed tools"
home=$(fresh_home subagent-tools-user)
perm="$home/.pi/agent/extensions/pi-permission-system/config.json"
mkdir -p "$(dirname "$perm")"
printf '%s\n' '{"permission":{"bg_wait":"allow"}}' >"$perm"
for pass in first second; do
  run "$home" -y
  expect_ok "$pass install over a user's bg_wait rule"
  [ "$(jq -r '.permission.bg_wait' "$perm")" = allow ] || fail "the $pass install removed a bg_wait rule the user wrote"
done
jq -e '[.permission[] | select(.[0] == "bg_wait")] | length == 0' "$home/.pi/agent/b-agentic/install.json" >/dev/null \
  || fail "the manifest must not record a bg_wait rule the user wrote"

# --- RTK is no longer managed (ADR-076): recorded rules are retired, a leftover hook only warns --------
home=$(fresh_home rtk-removed)
agent="$home/.pi/agent"
perm="$agent/extensions/pi-permission-system/config.json"
run "$home" -y
expect_ok "install before the RTK retirement"
# Simulate the previous release: recorded rtk rules, plus the user's own rtk rule and RTK extension.
jq '.permission.bash += {"rtk git push *": "ask", "rtk git pull *": "deny", "rtk gain": "allow"}' "$perm" >"$work/p.json" && mv "$work/p.json" "$perm"
jq '.permission += [["bash", "rtk git push *", "ask"], ["bash", "rtk git pull *", "deny"]]' \
  "$agent/b-agentic/install.json" >"$work/m.json" && mv "$work/m.json" "$agent/b-agentic/install.json"
printf '// user hook\n' >"$agent/extensions/rtk.ts"
for mode in --dry-run -y; do
  run "$home" -y "$mode"
  expect_ok "sync $mode over an install with an RTK hook"
  [ "$(grep -c 'rtk init -g --agent pi --uninstall' <<<"$err" || true)" = 1 ] || fail "sync $mode must warn once about the RTK hook: $err"
done
[ "$(jq -c '[.permission.bash | keys[] | select(startswith("rtk "))]' "$perm")" = '["rtk gain"]' ] || fail "only the user's rtk rule may stay: $(jq -c '.permission.bash' "$perm")"
[ "$(cat "$agent/extensions/rtk.ts")" = '// user hook' ] || fail "the user's RTK extension must stay as it is"
echo "install probe passed: rtk-removed"

# --- the other runtime's helper folder on PATH is enough: both hold the same names ----------------
home=$(fresh_home path-hint)
rc=0
out=$(env -u PI_CODING_AGENT_DIR HOME="$home" PATH="$shims:$PATH:$home/.claude/b-agentic/bin" bash "$root/install.sh" --runtime=pi -y 2>"$work/stderr") || rc=$?
err=$(cat "$work/stderr")
expect_ok "install with the Claude Code helper folder on PATH"
! grep -q 'export PATH=' <<<"$out" || fail "no PATH line while a helper folder is on PATH: $out"

# --- a dry run changes nothing ---------------------------------------------------------------------
home=$(fresh_home dry)
run "$home" -y --dry-run
expect_ok "dry run"
[ -z "$(find "$home" -mindepth 1)" ] || fail "a dry run wrote files: $(find "$home" -mindepth 1 | head -3)"

# --- Pi versions: below the floor and missing warn, never fail ---------------------------------------
home=$(fresh_home old)
rc=0
out=$(env -u PI_CODING_AGENT_DIR HOME="$home" FAKE_PI_VERSION=1.5.0 PATH="$shims:$PATH" bash "$root/install.sh" --runtime=pi -y 2>"$work/stderr") || rc=$?
err=$(cat "$work/stderr")
expect_ok "install with an old pi"
grep -Fq 'below the 1.6.0 floor' <<<"$err" || fail "an old pi must warn about the floor: $err"
home=$(fresh_home missing)
rc=0
out=$(env -u PI_CODING_AGENT_DIR HOME="$home" PATH="$nopi:/usr/bin:/bin" bash "$root/install.sh" --runtime=pi -y 2>"$work/stderr") || rc=$?
err=$(cat "$work/stderr")
expect_ok "install without pi"
grep -Fq 'pi is not on PATH' <<<"$err" || fail "a missing pi must warn: $err"
grep -Fq 'interactive runs offer its curl installer' <<<"$err" || fail "the missing-pi warning must reflect opt-in interactive install: $err"
! grep -Eq '^(npm|npx|pnpm|yarn|curl|wget) ' "$calls" || fail "a package manager or download ran: $(cat "$calls")"

# --- user files survive; conflicting rules are kept with a warning --------------------------------------
home=$(fresh_home seeded)
agent="$home/.pi/agent"
mkdir -p "$agent/extensions/pi-permission-system" "$agent/skills/mine"
printf '# mine\n' >"$agent/skills/mine/SKILL.md"
printf '%s\n' '{"theme":"dark","packages":["npm:pi-subagents@0.88.0","npm:@gotgenes/pi-permission-system","npm:pi-antigravity"],"defaultTools":["read","bash"]}' >"$agent/settings.json"
printf '%s\n' '{"authorizerChain":["my-link"],"permission":{"read":"deny","bash":{"*":"ask","ls":"allow"},"skill":"ask"},"custom":1}' >"$agent/extensions/pi-permission-system/config.json"
mkdir -p "$agent/extensions/pi-permission-classifier"
printf '%s\n' '{"mode":"quick"}' >"$agent/extensions/pi-permission-classifier/config.json"
printf '%s\n' '{"mcpServers":{"codegraph":{"command":"x"},"mine":{"command":"y"}},"other":1}' >"$agent/mcp.json"
printf '# my agents\n' >"$agent/AGENTS.md"
seeded_before=$(canonical_tree "$home")
run "$home" -y
expect_ok "install over user files"
[ "$(jq -c '.packages' "$agent/settings.json")" = '["npm:pi-subagents@0.88.0","npm:pi-permission-classifier","npm:@gotgenes/pi-permission-system","npm:pi-antigravity","npm:@juicesharp/rpiv-ask-user-question"]' ] \
  || fail "user packages must stay, with the classifier right before the permission system and subagents not duplicated: $(jq -c .packages "$agent/settings.json")"
[ "$(jq -r '.theme' "$agent/settings.json")" = dark ] || fail "a user setting was dropped"
[ "$(jq -c '.defaultTools' "$agent/settings.json")" = '["read","bash"]' ] || fail "a user's plain defaultTools list must be kept"
grep -Fq 'kept your defaultTools' <<<"$err" || fail "a kept plain defaultTools list must warn: $err"
perm="$agent/extensions/pi-permission-system/config.json"
[ "$(jq -r '.custom' "$perm")" = 1 ] && [ "$(jq -r '.permission.read' "$perm")" = deny ] && [ "$(jq -r '.permission.skill' "$perm")" = ask ] \
  && [ "$(jq -r '.permission.bash["*"]' "$perm")" = ask ] && [ "$(jq -r '.permission.bash.ls' "$perm")" = allow ] \
  || fail "a user permission rule was replaced: $(cat "$perm")"
grep -Fq 'kept your skill rule' <<<"$err" || fail "a conflicting user rule must warn: $err"
[ "$(jq -c '.authorizerChain' "$perm")" = '["my-link","permission-judge"]' ] \
  || fail "the user's authorizerChain links must stay in order with the classifier link appended: $(jq -c .authorizerChain "$perm")"
[ "$(cat "$agent/extensions/pi-permission-classifier/config.json")" = '{"mode":"quick"}' ] || fail "the user's classifier config was replaced"
[ "$(verdict bash 'sudo ls')" = deny ] || fail "the managed deny must still decide 'sudo ls' beside the user's catch-all: $(verdict bash 'sudo ls')"
[ "$(jq -r '.permission.mcp["mcp__codegraph__codegraph_explore"] // "none"' "$perm")" = allow ] || fail "an edited shipped MCP server must keep its managed allow rule"
[ "$(jq -c '.mcpServers.codegraph' "$agent/mcp.json")" = '{"command":"x"}' ] && [ "$(jq -r '.mcpServers.mine.command' "$agent/mcp.json")" = y ] && [ "$(jq -r '.other' "$agent/mcp.json")" = 1 ] \
  || fail "a user MCP server or key was replaced"
grep -Fq 'kept your existing MCP server' <<<"$err" || fail "a differing user MCP server must warn: $err"
! grep -Fq 'no automatic approval' <<<"$err" || fail "differing server warning must not claim no automatic approval: $err"
[ "$(head -1 "$agent/AGENTS.md")" = '# my agents' ] || fail "the user's AGENTS.md text must stay first"
grep -Fq '<!-- b-agentic:start -->' "$agent/AGENTS.md" || fail "the kernel block must follow the user's AGENTS.md text"
[ "$(cat "$agent/skills/mine/SKILL.md")" = '# mine' ] || fail "a user skill changed"
seeded_after=$(tree "$home")
run "$home" -y
expect_ok "second install over user files"
[ "$seeded_after" = "$(tree "$home")" ] || fail "a second install over user files changed them"
# A managed file the user edited is kept with a warning, and --force replaces it after a backup.
printf 'edited\n' >>"$agent/skills/b-plan/SKILL.md"
run "$home" -y
expect_ok "install over an edited skill"
grep -Fq 'edited' "$agent/skills/b-plan/SKILL.md" || fail "an edited managed file must be kept"
grep -Fq 'modified since install' <<<"$err" || fail "an edited managed file must warn: $err"
run "$home" -y --force
expect_ok "forced install"
! grep -Fq 'edited' "$agent/skills/b-plan/SKILL.md" || fail "--force must replace an edited managed file"
[ "$(cat "$agent/extensions/pi-permission-classifier/config.json")" = '{"mode":"quick"}' ] || fail "--force must not replace the user's classifier config"
find "$agent/b-agentic/backups" -type f -name '*b-plan__SKILL.md' | grep -q . || fail "--force must back the edited file up"
# An uninstall restores exactly what the user had.
run "$home" -y --uninstall
expect_ok "uninstall over user files"
[ "$seeded_before" = "$(canonical_tree "$home")" ] || fail "uninstall did not restore the user's files: $(diff <(printf '%s\n' "$seeded_before") <(canonical_tree "$home") | head)"

# --- a fresh uninstall leaves no managed file -------------------------------------------------------------
home=$(fresh_home gone)
run "$home" -y
expect_ok "install before uninstall"
run "$home" -y --uninstall
expect_ok "uninstall"
[ ! -e "$home/.pi/agent/agents/b-worker.md" ] || fail "uninstall must remove b-worker.md"
[ -z "$(files_under "$home/.pi")" ] || fail "uninstall left files: $(files_under "$home/.pi" | head -3)"
[ ! -e "$home/.pi/agent/b-agentic/bin" ] || fail "uninstall left the helper folder"

# --- a modified CLI bytecode is refused like every file the installed commands run (ADR-040) --------------
home=$(fresh_home cli-bytecode)
run "$home" -y
expect_ok "bytecode install"
bytecode="$home/.pi/agent/$cli_pyc"
printf 'x' >>"$bytecode"
cp "$bytecode" "$work/pyc.edited"
run "$home" -y
expect_refused "install over a modified pyc"
grep -Fq "$cli_pyc" <<<"$err" || fail "the refusal must name the pyc: $err"
cmp -s "$bytecode" "$work/pyc.edited" || fail "a refused install must leave the pyc as it was"
run "$home" -y --force
expect_ok "forced install over a modified pyc"
! cmp -s "$bytecode" "$work/pyc.edited" || fail "--force must replace a modified pyc"
run "$home" -y --uninstall
expect_ok "uninstall after the bytecode case"
[ ! -e "$home/.pi/agent/b-agentic/bin" ] || fail "uninstall left the helper folder"

# --- theme & subagent config ownership, warnings, --force, uninstall, and invalid JSON refusal ---------
# AC-3: user-changed theme survives uninstall; AC-5: user-changed owned subagent key survives uninstall.
home=$(fresh_home ownededit)
agent="$home/.pi/agent"
run "$home" -y
expect_ok "install before editing theme and subagent key"
jq '.theme = "light"' "$agent/settings.json" >"$work/s.json" && mv "$work/s.json" "$agent/settings.json"
jq '.asyncWidget = true' "$agent/extensions/subagent/config.json" >"$work/sub.json" && mv "$work/sub.json" "$agent/extensions/subagent/config.json"
run "$home" -y --uninstall
expect_ok "uninstall after editing owned theme and subagent key"
[ "$(jq -r '.theme' "$agent/settings.json")" = light ] || fail "uninstall must keep user-edited theme: $(cat "$agent/settings.json")"
[ "$(jq -c '.' "$agent/extensions/subagent/config.json")" = '{"asyncWidget":true}' ] \
  || fail "uninstall must keep user-edited subagent key and drop unchanged owned keys: $(cat "$agent/extensions/subagent/config.json")"

# AC-4: seeded subagent config with differing value + user key preserves both, warns, and uninstall restores it.
home=$(fresh_home subagentseeded)
agent="$home/.pi/agent"
mkdir -p "$agent/extensions/subagent"
printf '%s\n' '{"asyncWidget":true,"mine":1}' >"$agent/extensions/subagent/config.json"
run "$home" -y
expect_ok "install over seeded subagent config"
grep -Fq "kept your subagent setting 'asyncWidget'" <<<"$err" || fail "differing subagent key must warn: $err"
[ "$(jq -c '{asyncWidget,mine,inlineToolDisplay,fleetView}' "$agent/extensions/subagent/config.json")" = '{"asyncWidget":true,"mine":1,"inlineToolDisplay":"summary","fleetView":false}' ] \
  || fail "subagent config merge failed: $(cat "$agent/extensions/subagent/config.json")"
run "$home" -y --uninstall
expect_ok "uninstall over seeded subagent config"
[ "$(jq -c '.' "$agent/extensions/subagent/config.json")" = '{"asyncWidget":true,"mine":1}' ] \
  || fail "uninstall must restore seeded subagent config: $(cat "$agent/extensions/subagent/config.json")"

# Pre-existing identical subagent config is unrecorded and stays on uninstall.
home=$(fresh_home subagentsame)
agent="$home/.pi/agent"
mkdir -p "$agent/extensions/subagent"
printf '%s\n' '{"inlineToolDisplay":"summary","asyncWidget":false,"fleetView":false}' >"$agent/extensions/subagent/config.json"
run "$home" -y
expect_ok "install over identical subagent config"
run "$home" -y --uninstall
expect_ok "uninstall over pre-existing identical subagent config"
[ "$(jq -c '.' "$agent/extensions/subagent/config.json")" = '{"inlineToolDisplay":"summary","asyncWidget":false,"fleetView":false}' ] \
  || fail "pre-existing identical subagent config must remain unowned and stay on uninstall"

# AC-6: unowned themes/dracula.json is kept with warning, left on uninstall, and replaced only by --force after backup.
home=$(fresh_home themecustom)
agent="$home/.pi/agent"
mkdir -p "$agent/themes"
printf '{"name":"custom"}\n' >"$agent/themes/dracula.json"
run "$home" -y
expect_ok "install over unowned themes/dracula.json"
grep -Fq 'not installed by b-agentic' <<<"$err" || fail "unowned theme file must warn: $err"
[ "$(cat "$agent/themes/dracula.json")" = '{"name":"custom"}' ] || fail "unowned theme file must be kept"
run "$home" -y --uninstall
expect_ok "uninstall with unowned themes/dracula.json"
[ "$(cat "$agent/themes/dracula.json")" = '{"name":"custom"}' ] || fail "uninstall must keep unowned theme file"
run "$home" -y
expect_ok "reinstall over unowned themes/dracula.json"
run "$home" -y --force
expect_ok "forced install over unowned themes/dracula.json"
cmp -s "$root/pi/themes/dracula.json" "$agent/themes/dracula.json" || fail "--force must replace unowned theme file"
find "$agent/b-agentic/backups" -type f -name '*themes__dracula.json' | grep -q . || fail "--force must back up unowned theme file"

# AC-7: invalid JSON or non-object extensions/subagent/config.json is refused before any writes.
for bad_subagent in '{invalid' '[]'; do
  home=$(fresh_home "badsub_${#bad_subagent}")
  agent="$home/.pi/agent"
  mkdir -p "$agent/extensions/subagent"
  printf '%s\n' "$bad_subagent" >"$agent/extensions/subagent/config.json"
  before=$(tree "$home")
  run "$home" -y
  expect_refused "bad subagent config $bad_subagent"
  [ "$before" = "$(tree "$home")" ] || fail "refused install for bad subagent config wrote files"
done

# --- the classifier config belongs to the user once /permission-model has rewritten it --------------------
home=$(fresh_home classifier)
agent="$home/.pi/agent"
classifier_config="$agent/extensions/pi-permission-classifier/config.json"
perm="$agent/extensions/pi-permission-system/config.json"
run "$home" -y
expect_ok "install before the classifier config is edited"
printf '%s\n' '{"mode":"quick"}' >"$classifier_config"
run "$home" -y --uninstall
expect_ok "uninstall with an edited classifier config"
[ "$(cat "$classifier_config")" = '{"mode":"quick"}' ] || fail "an uninstall must keep an edited classifier config"
grep -Fq 'modified since install' <<<"$err" || fail "keeping an edited classifier config must warn: $err"
[ ! -e "$perm" ] || fail "uninstall must remove the classifier link and the permission config it created: $(cat "$perm")"
# A reinstall, even with --force, neither replaces the edited file nor takes it over: a later uninstall leaves it alone.
home=$(fresh_home classifierforced)
agent="$home/.pi/agent"
classifier_config="$agent/extensions/pi-permission-classifier/config.json"
run "$home" -y
expect_ok "install before a forced reinstall"
printf '%s\n' '{"mode":"quick"}' >"$classifier_config"
run "$home" -y --force
expect_ok "forced install over an edited classifier config"
[ "$(cat "$classifier_config")" = '{"mode":"quick"}' ] || fail "an install must never replace an edited classifier config"
run "$home" -y --uninstall
expect_ok "uninstall after a forced install"
[ "$(cat "$classifier_config")" = '{"mode":"quick"}' ] || fail "an edited classifier config must survive a forced install and an uninstall"
# A link or config the user removed after install comes back on the next install, like a rule or a package.
home=$(fresh_home restored)
agent="$home/.pi/agent"
classifier_config="$agent/extensions/pi-permission-classifier/config.json"
perm="$agent/extensions/pi-permission-system/config.json"
run "$home" -y
expect_ok "install before the classifier is switched off"
jq '.authorizerChain = []' "$perm" >"$work/perm.json" && mv "$work/perm.json" "$perm"
rm "$classifier_config"
run "$home" -y
expect_ok "install after the classifier was switched off"
[ "$(jq -c '.authorizerChain' "$perm")" = '["permission-judge"]' ] || fail "a removed classifier link must come back"
[ "$(cat "$classifier_config")" = '{}' ] || fail "a deleted classifier config must be created again"
# A `{}` the user wrote before any install is theirs: it is left alone and survives an uninstall.
home=$(fresh_home userempty)
agent="$home/.pi/agent"
classifier_config="$agent/extensions/pi-permission-classifier/config.json"
mkdir -p "$(dirname "$classifier_config")"
printf '{}\n' >"$classifier_config"
run "$home" -y
expect_ok "install beside a user's empty classifier config"
run "$home" -y --uninstall
expect_ok "uninstall beside a user's empty classifier config"
[ -f "$classifier_config" ] || fail "a classifier config the installer did not create must survive an uninstall"
# Any version spec on the permission system or the classifier (an exact pin, a range, a tag) gets neither the chain nor
# the file: Pi may load a version that rejects the key or knows only the old link name, and the installer cannot tell.
for pin in 'npm:@gotgenes/pi-permission-system@20.8.0' 'npm:@gotgenes/pi-permission-system@v20.8.0' \
  'npm:@gotgenes/pi-permission-system@~20.8.0' 'npm:@gotgenes/pi-permission-system@<20.9.0' \
  'npm:@gotgenes/pi-permission-system@^20.8.0' 'npm:@gotgenes/pi-permission-system@20.9.0' \
  'npm:pi-permission-classifier@0.5.2' 'npm:pi-permission-classifier@^0.5.2' 'npm:pi-permission-classifier@latest'; do
  home=$(fresh_home "pinned-${pin#npm:}")
  agent="$home/.pi/agent"
  mkdir -p "$agent"
  printf '{"packages":["%s"]}\n' "$pin" >"$agent/settings.json"
  run "$home" -y
  expect_ok "install beside $pin"
  grep -Fq 'left authorizerChain and the classifier config alone' <<<"$err" || fail "a version spec ($pin) must warn that the classifier is left alone: $err"
  [ "$(jq -c '.authorizerChain // "none"' "$agent/extensions/pi-permission-system/config.json")" = '"none"' ] \
    || fail "no chain may be written beside $pin"
  [ ! -e "$agent/extensions/pi-permission-classifier/config.json" ] || fail "no classifier config may be written beside $pin"
  [ "$(jq -c --arg pin "$pin" '[.packages[] | select(. == $pin)] | length' "$agent/settings.json")" = 1 ] || fail "the user's pin $pin must be kept"
done
# A chain recorded by an earlier install is retired when a version spec appears, so the older package never sees it.
home=$(fresh_home pinretire)
agent="$home/.pi/agent"
run "$home" -y
expect_ok "install before a version spec appears"
jq '.packages |= map(if . == "npm:@gotgenes/pi-permission-system" then "npm:@gotgenes/pi-permission-system@20.8.0" else . end)' \
  "$agent/settings.json" >"$work/settings.json" && mv "$work/settings.json" "$agent/settings.json"
run "$home" -y
expect_ok "install after a version spec appeared"
[ "$(jq -c '.authorizerChain // "none"' "$agent/extensions/pi-permission-system/config.json")" = '"none"' ] || fail "a version spec must retire the chain"
# A chain the user left empty stays an empty array through an install and an uninstall: it blocks inherited links.
home=$(fresh_home emptychain)
agent="$home/.pi/agent"
mkdir -p "$agent/extensions/pi-permission-system"
printf '%s\n' '{"authorizerChain":[]}' >"$agent/extensions/pi-permission-system/config.json"
run "$home" -y
expect_ok "install over an empty authorizerChain"
[ "$(jq -c '.authorizerChain' "$agent/extensions/pi-permission-system/config.json")" = '["permission-judge"]' ] || fail "the link must be appended to an empty chain"
run "$home" -y --uninstall
expect_ok "uninstall over an empty authorizerChain"
[ "$(jq -c '.authorizerChain' "$agent/extensions/pi-permission-system/config.json")" = '[]' ] || fail "the user's empty authorizerChain must survive an uninstall"
# A chain retired under an older pin is no longer b-agentic's field: an empty array the user writes afterwards is theirs.
home=$(fresh_home retiredchain)
agent="$home/.pi/agent"
perm="$agent/extensions/pi-permission-system/config.json"
run "$home" -y
expect_ok "install before a pin retires the chain"
jq '.packages |= map(if . == "npm:@gotgenes/pi-permission-system" then "npm:@gotgenes/pi-permission-system@20.8.0" else . end)' \
  "$agent/settings.json" >"$work/settings.json" && mv "$work/settings.json" "$agent/settings.json"
run "$home" -y
expect_ok "install after the user pinned an older permission system"
[ "$(jq -c '.authorizerChain // "none"' "$perm")" = '"none"' ] || fail "an older pin must retire the chain"
jq '.packages |= map(sub("@20.8.0$"; ""))' "$agent/settings.json" >"$work/settings.json" && mv "$work/settings.json" "$agent/settings.json"
jq '.authorizerChain = []' "$perm" >"$work/perm.json" && mv "$work/perm.json" "$perm"
run "$home" -y
expect_ok "install after the pin was lifted over the user's empty chain"
run "$home" -y --uninstall
expect_ok "uninstall after the chain was retired and recreated"
[ "$(jq -c '.authorizerChain' "$perm")" = '[]' ] || fail "an empty chain the user wrote after a retirement must survive an uninstall"
# A classifier config replaced by a link is never b-agentic's: install keeps it, uninstall leaves the target alone.
home=$(fresh_home linkedclassifier)
agent="$home/.pi/agent"
classifier_config="$agent/extensions/pi-permission-classifier/config.json"
run "$home" -y
expect_ok "install before the classifier config becomes a link"
printf '{}\n' >"$work/dotfiles-classifier.json"
rm "$classifier_config" && ln -s "$work/dotfiles-classifier.json" "$classifier_config"
run "$home" -y
expect_ok "install beside a linked classifier config"
run "$home" -y --uninstall
expect_ok "uninstall beside a linked classifier config"
[ -f "$work/dotfiles-classifier.json" ] || fail "a linked classifier config's target must survive an uninstall"

# --- refusals happen before any write -------------------------------------------------------------------
home=$(fresh_home refused)
mkdir -p "$home/.pi/agent"
printf 'claude context\n' >"$home/.pi/agent/CLAUDE.md"
before=$(tree "$home")
run "$home" -y
expect_refused "an agent-folder CLAUDE.md"
grep -Fq 'CLAUDE.md' <<<"$err" || fail "the CLAUDE.md refusal must name the file: $err"
[ "$before" = "$(tree "$home")" ] || fail "a refused install wrote files"
rm "$home/.pi/agent/CLAUDE.md"
printf '{not json' >"$home/.pi/agent/settings.json"
before=$(tree "$home")
run "$home" -y
expect_refused "an invalid settings.json"
[ "$before" = "$(tree "$home")" ] || fail "an install refused for invalid settings.json wrote files"
rm "$home/.pi/agent/settings.json"
mkdir -p "$home/.pi/agent/extensions/pi-permission-system"
printf '%s\n' '{"authorizerChain":"permission-judge"}' >"$home/.pi/agent/extensions/pi-permission-system/config.json"
before=$(tree "$home")
run "$home" -y
expect_refused "an authorizerChain that is not an array"
grep -Fq 'authorizerChain must be an array' <<<"$err" || fail "the refusal must name authorizerChain: $err"
[ "$before" = "$(tree "$home")" ] || fail "an install refused for a bad authorizerChain wrote files"
printf '%s\n' '{"authorizerChain":null}' >"$home/.pi/agent/extensions/pi-permission-system/config.json"
before=$(tree "$home")
run "$home" -y
expect_refused "a null authorizerChain"
[ "$before" = "$(tree "$home")" ] || fail "an install refused for a null authorizerChain wrote files"
jq -n '{authorizerChain: [range(1000) | "link-\(.)"]}' >"$home/.pi/agent/extensions/pi-permission-system/config.json"
before=$(tree "$home")
run "$home" -y
expect_refused "an authorizerChain at the entry limit"
grep -Fq 'at most 1000' <<<"$err" || fail "the refusal must name the entry limit: $err"
[ "$before" = "$(tree "$home")" ] || fail "an install refused for a full authorizerChain wrote files"
rm -r "$home/.pi/agent/extensions"
rc=0
out=$(env HOME="$home" PI_CODING_AGENT_DIR="$work/elsewhere" PATH="$shims:$PATH" bash "$root/install.sh" --runtime=pi -y 2>"$work/stderr") || rc=$?
err=$(cat "$work/stderr")
expect_refused "another PI_CODING_AGENT_DIR"
run "$home" -y --statusline-only
expect_refused "--statusline-only with --runtime=pi"
run "$home" -y --uninstall --with=notion
expect_refused "--with together with --uninstall"
rc=0
out=$(env HOME="$home" bash "$root/install.sh" --runtime=nonsense 2>"$work/stderr") || rc=$?
err=$(cat "$work/stderr")
expect_refused "--runtime=nonsense"
grep -Fq 'only claude, pi, and all' <<<"$err" || fail "the refusal must name the supported runtimes: $err"
[ -z "$(find "$home" -mindepth 1 -not -path "$home/.pi" -not -path "$home/.pi/agent")" ] || fail "a refused run left files: $(find "$home" -mindepth 1 | head)"

# --- optional components follow --with and --without --------------------------------------------------------
home=$(fresh_home optional)
agent="$home/.pi/agent"
run "$home" -y
expect_ok "install without optional components"
[ "$(jq -r '.mcpServers | has("notion")' "$agent/mcp.json")" = false ] || fail "notion must be off by default"
run "$home" -y --with=notion
expect_ok "install with notion"
[ "$(jq -r '.mcpServers | has("notion")' "$agent/mcp.json")" = true ] || fail "--with=notion must add the MCP server"
run "$home" -y
expect_ok "rerun keeps the recorded choice"
[ "$(jq -r '.mcpServers | has("notion")' "$agent/mcp.json")" = true ] || fail "a rerun must keep the recorded optional component"
run "$home" -y --without=notion
expect_ok "install without notion"
[ "$(jq -r '.mcpServers | has("notion")' "$agent/mcp.json")" = false ] || fail "--without=notion must remove the MCP server"

# --- a managed catch-all never overrides a rule the user wrote ------------------------------------------------
home=$(fresh_home precedence)
agent="$home/.pi/agent"
mkdir -p "$agent/extensions/pi-permission-system"
printf '%s\n' '{"permission":{"bash":{"ls*":"deny"},"path":{"*.log":"deny"},"mcp":{"mcp__mine__tool":"deny","mcp__codegraph__*":"deny"}}}' >"$agent/extensions/pi-permission-system/config.json"
run "$home" -y
expect_ok "install over user deny rules"
perm="$agent/extensions/pi-permission-system/config.json"
for section in bash path mcp; do
  [ "$(jq -r --arg s "$section" '.permission[$s] | keys_unsorted[0]' "$perm")" = '*' ] || fail "the managed catch-all of $section must come first, before user rules: $(jq -c --arg s "$section" '.permission[$s] | keys_unsorted[0:3]' "$perm")"
done
[ "$(jq -r '.permission.bash["ls*"]' "$perm")" = deny ] && [ "$(jq -r '.permission.path["*.log"]' "$perm")" = deny ] && [ "$(jq -r '.permission.mcp.mcp__mine__tool' "$perm")" = deny ] || fail "a user deny was lost"
[ "$(verdict bash 'ls -la')" = deny ] || fail "a user bash deny must still decide 'ls -la': $(verdict bash 'ls -la')"
[ "$(verdict path 'app/debug.log')" = deny ] || fail "a user path deny must still decide a log file"
[ "$(verdict mcp mcp__codegraph__codegraph_explore)" = deny ] || fail "a user MCP deny must still decide a tool the installer also lists: $(verdict mcp mcp__codegraph__codegraph_explore)"
[ "$(verdict bash 'git status')" = allow ] && [ "$(verdict bash 'sudo ls')" = deny ] || fail "the managed bash rules must still decide commands the user did not mention"
before=$(tree "$home")
run "$home" -y
expect_ok "second install over user deny rules"
[ "$before" = "$(tree "$home")" ] || fail "a second install over user deny rules changed files"

# --- a file saved while the version probe runs is merged, not overwritten ---------------------------------------
home=$(fresh_home probe-edit)
agent="$home/.pi/agent"
rc=0
out=$(env -u PI_CODING_AGENT_DIR HOME="$home" FAKE_PI_TOUCH="$agent/settings.json" PATH="$shims:$PATH" bash "$root/install.sh" --runtime=pi -y 2>"$work/stderr") || rc=$?
err=$(cat "$work/stderr")
expect_ok "install while settings.json is saved during the version probe"
[ "$(jq -r '.edited_during_probe' "$agent/settings.json")" = true ] && [ "$(jq '.packages | length' "$agent/settings.json")" -eq 4 ] || fail "a settings.json saved during the version probe was overwritten: $(cat "$agent/settings.json")"

# --- a reversed classifier and permission system order is repaired ----------------------------------------------
home=$(fresh_home reversed)
agent="$home/.pi/agent"
mkdir -p "$agent"
printf '%s\n' '{"packages":["npm:@gotgenes/pi-permission-system","npm:pi-permission-classifier@0.6.1"]}' >"$agent/settings.json"
run "$home" -y
expect_ok "install over a reversed package order"
[ "$(jq -c '.packages[0:2]' "$agent/settings.json")" = '["npm:pi-permission-classifier@0.6.1","npm:@gotgenes/pi-permission-system"]' ] || fail "the classifier must load first and keep its pin: $(jq -c .packages "$agent/settings.json")"
before=$(tree "$home")
run "$home" -y
expect_ok "second install over a repaired package order"
[ "$before" = "$(tree "$home")" ] || fail "a second install changed the repaired package order"

# --- a helper, hook, or extension file b-agentic does not own is never run through new wrappers -------------------
home=$(fresh_home stale)
agent="$home/.pi/agent"
mkdir -p "$agent/b-agentic/bin"
printf 'old helper\n' >"$agent/b-agentic/bin/b_run.py"
before=$(tree "$home")
run "$home" -y
expect_refused "an unowned helper in the way"
grep -Fq 'b_run.py' <<<"$err" || fail "the refusal must name the helper: $err"
[ "$before" = "$(tree "$home")" ] || fail "an install refused for a stale helper wrote files"
run "$home" -y --force
expect_ok "forced install over an unowned helper"
! grep -Fq 'old helper' "$agent/b-agentic/bin/b_run.py" || fail "--force must replace the unowned helper"
printf '// edited\n' >>"$agent/b-agentic/hooks/b-path-guard.mjs"
before=$(tree "$home")
run "$home" -y
expect_refused "an edited hook"
grep -Fq 'edited since install' <<<"$err" || fail "the edited-hook refusal must say it was edited: $err"
[ "$before" = "$(tree "$home")" ] || fail "an install refused for an edited hook wrote files"
run "$home" -y --uninstall
expect_ok "uninstall with an edited hook"
grep -Fq 'kept' <<<"$err" || fail "uninstall must keep the edited hook with a warning: $err"

# --- a user catch-all never cancels the managed denies and asks ------------------------------------------------------------
home=$(fresh_home catchall)
agent="$home/.pi/agent"
mkdir -p "$agent/extensions/pi-permission-system"
perm="$agent/extensions/pi-permission-system/config.json"
# The first seed is the shipped catch-all itself (no conflict, so no warning); the second is the package README's quick start.
for seed in '{"permission":{"bash":{"*":"allow"},"mcp":{"*":"allow"},"path":{"*":"allow"}}}' \
  '{"permission":{"path":{"*":"allow","*.env":"deny"},"bash":{"*":"ask","git status":"allow"},"mcp":{"*":"ask"}}}'; do
  printf '%s\n' "$seed" >"$perm"
  run "$home" -y
  expect_ok "install over a user catch-all $seed"
  [ "$(verdict bash 'sudo ls')" = deny ] || fail "a user bash catch-all must not cancel the sudo deny: $(verdict bash 'sudo ls') ($seed)"
  [ "$(verdict bash 'git reset --hard')" = deny ] || fail "a user bash catch-all must not cancel the reset deny ($seed)"
  [ "$(verdict path 'certs/server.pem')" = deny ] && [ "$(verdict path 'app/secrets.yaml')" = deny ] || fail "a user path catch-all must not cancel the protected path denies ($seed)"
  [ "$(verdict mcp mcp__firecrawl__firecrawl_crawl)" = ask ] || fail "a user mcp catch-all must not cancel a managed ask ($seed)"
  [ "$(verdict bash 'git status')" != deny ] || fail "a user's specific bash rule must stay effective ($seed)"
  run "$home" -y --uninstall
  expect_ok "uninstall over a user catch-all"
done
# A stricter user catch-all is a floor: managed allows and asks that are looser than it are not installed.
printf '%s\n' '{"permission":{"bash":{"*":"deny","git status":"allow"},"mcp":{"*":"deny"},"path":{"*":"deny"}}}' >"$perm"
run "$home" -y
expect_ok "install over a deny catch-all"
grep -Fq 'is stricter than b-agentic' <<<"$err" || fail "a stricter user catch-all must be reported: $err"
[ "$(verdict mcp mcp__playwright__browser_click)" = deny ] && [ "$(verdict mcp mcp__codegraph__codegraph_explore)" = deny ] || fail "a user mcp deny catch-all must not be loosened by managed allows"
[ "$(verdict bash 'gh pr create')" = deny ] && [ "$(verdict bash 'git push origin feature')" = deny ] && [ "$(verdict bash 'sudo ls')" = deny ] || fail "a user bash deny catch-all must not be loosened by managed asks"
[ "$(verdict path 'a/.env.example')" = deny ] && [ "$(verdict path 'a/server.pem')" = deny ] || fail "a user path deny catch-all must not be loosened by managed allows"
[ "$(verdict bash 'git status')" = allow ] || fail "a specific user allow must stay effective under the user's own catch-all"
before=$(tree "$home")
run "$home" -y
expect_ok "second install over a deny catch-all"
[ "$before" = "$(tree "$home")" ] || fail "a second install over a deny catch-all changed files"
run "$home" -y --uninstall
expect_ok "uninstall over a deny catch-all"
[ "$(jq -cS . "$perm")" = '{"permission":{"bash":{"*":"deny","git status":"allow"},"mcp":{"*":"deny"},"path":{"*":"deny"}}}' ] || fail "uninstall must restore the user's deny catch-all config: $(cat "$perm")"
# A user catch-all that is not their first rule keeps its place: rules written before it stay shadowed by it.
printf '%s\n' '{"permission":{"bash":{"git push *":"allow","*":"ask"},"path":{"*":"ask"}}}' >"$perm"
before_perm=$(jq -c . "$perm")
run "$home" -y
expect_ok "install over a catch-all that is not first"
[ "$(verdict bash 'git push origin x')" = ask ] || fail "a user rule written before their catch-all must stay shadowed by it: $(verdict bash 'git push origin x')"
[ "$(verdict bash 'sudo ls')" = deny ] || fail "the managed deny must still decide after a user catch-all that is not first"
[ "$(verdict path 'a/.env.example')" != allow ] || fail "an ask path catch-all must drop the managed path allow"
[ "$(verdict path 'a/notes.txt')" = ask ] || fail "an ask path catch-all must decide an ordinary file: $(verdict path 'a/notes.txt')"
before=$(tree "$home")
run "$home" -y
expect_ok "second install over a catch-all that is not first"
[ "$before" = "$(tree "$home")" ] || fail "a second install over a catch-all that is not first changed files"
run "$home" -y --uninstall
expect_ok "uninstall over a catch-all that is not first"
[ "$(jq -c . "$perm")" = "$before_perm" ] || fail "uninstall must restore the user's rules in their own order: $(jq -c . "$perm")"
# A catch-all the user edits after installing is a floor on the next run, and setting it back restores the managed rules.
printf '%s\n' '{}' >"$perm"
run "$home" -y
expect_ok "install over an empty permission config"
jq '.permission.bash["*"] = "deny"' "$perm" >"$work/perm.json" && mv "$work/perm.json" "$perm"
run "$home" -y
expect_ok "reinstall after the user tightened the managed catch-all"
[ "$(verdict bash 'gh pr create')" = deny ] || fail "a managed catch-all the user tightened must become a floor"
jq '.permission.bash["*"] = "allow"' "$perm" >"$work/perm.json" && mv "$work/perm.json" "$perm"
run "$home" -y
expect_ok "reinstall after the user restored the shipped catch-all"
[ "$(verdict bash 'gh pr create')" = ask ] || fail "the managed asks must return once the catch-all is the shipped one again"
run "$home" -y --uninstall
expect_ok "uninstall after the catch-all edits"
# An object where a verdict belongs is refused with a clear message before any write.
printf '%s\n' '{"permission":{"bash":{"*":{"deny":true}}}}' >"$perm"
before=$(tree "$home")
run "$home" -y
expect_refused "a catch-all that is not a verdict"
grep -Fq 'must be allow, ask, or deny' <<<"$err" || fail "the refusal must say what a catch-all may be: $err"
[ "$before" = "$(tree "$home")" ] || fail "an install refused for a bad catch-all wrote files"
# A single-value section is refused with the form to write, before any write.
printf '%s\n' '{"permission":{"bash":"ask"}}' >"$perm"
before=$(tree "$home")
run "$home" -y
expect_refused "a permission section written as a single value"
grep -Fq '{"*": "ask"}' <<<"$err" || fail "the refusal must show the object form to write: $err"
[ "$before" = "$(tree "$home")" ] || fail "an install refused for a single-value section wrote files"

# --- an explicit empty defaultTools list and a disabled permission extension are the user's to resolve ------------
home=$(fresh_home emptytools)
agent="$home/.pi/agent"
mkdir -p "$agent"
printf '%s\n' '{"defaultTools":[]}' >"$agent/settings.json"
run "$home" -y
expect_ok "install over an empty defaultTools list"
[ "$(jq -c '.defaultTools' "$agent/settings.json")" = '[]' ] || fail "an explicit empty defaultTools list must stay empty: $(jq -c .defaultTools "$agent/settings.json")"
grep -Fq 'kept your defaultTools' <<<"$err" || fail "a kept empty defaultTools list must warn: $err"
home=$(fresh_home disabled)
agent="$home/.pi/agent"
mkdir -p "$agent"
printf '%s\n' '{"packages":[{"source":"npm:@gotgenes/pi-permission-system","extensions":[]}]}' >"$agent/settings.json"
before=$(tree "$home")
run "$home" -y
expect_refused "a permission system package with its extensions disabled"
grep -Fq 'filters the extensions' <<<"$err" || fail "the refusal must name the package filter: $err"
[ "$before" = "$(tree "$home")" ] || fail "an install refused for a disabled permission extension wrote files"

for filtered in '{"source":"npm:@gotgenes/pi-permission-system","autoload":false}' '{"source":"npm:@gotgenes/pi-permission-system","extensions":["!extensions/main.ts"]}'; do
  printf '{"packages":[%s]}\n' "$filtered" >"$agent/settings.json"
  before=$(tree "$home")
  run "$home" -y
  expect_refused "a filtered permission system package $filtered"
  [ "$before" = "$(tree "$home")" ] || fail "an install refused for a filtered permission extension wrote files"
done

# --- a reinstall restores a removed managed catch-all in front of the managed denies ------------------------------
home=$(fresh_home reorder)
agent="$home/.pi/agent"
run "$home" -y
expect_ok "install before removing a catch-all"
perm="$agent/extensions/pi-permission-system/config.json"
jq 'del(.permission.bash["*"], .permission.path["*"], .permission.mcp["*"])' "$perm" >"$work/perm.json" && mv "$work/perm.json" "$perm"
run "$home" -y
expect_ok "reinstall after removing the catch-alls"
for section in bash path mcp; do
  [ "$(jq -r --arg s "$section" '.permission[$s] | keys_unsorted[0]' "$perm")" = '*' ] || fail "a restored catch-all of $section must go first"
done
[ "$(verdict bash 'git pull')" = deny ] || fail "the managed git pull deny must decide after a catch-all is restored: $(verdict bash 'git pull')"

# --- uninstall through a config symlink never prunes folders outside the agent directory --------------------------
home=$(fresh_home linked)
agent="$home/.pi/agent"
mkdir -p "$agent" "$work/external/deep"
ln -s "$work/external/deep/settings-target.json" "$agent/settings.json"
run "$home" -y
expect_ok "install through a dangling settings.json link"
[ -f "$work/external/deep/settings-target.json" ] || fail "the install must write through the user's link"
run "$home" -y --uninstall
expect_ok "uninstall through a dangling settings.json link"
[ -d "$work/external/deep" ] || fail "uninstall pruned a folder outside the agent directory"

# --- a failed policy write leaves settings.json unpublished -------------------------------------------------------
home=$(fresh_home policyfail)
agent="$home/.pi/agent"
mkdir -p "$agent/extensions/pi-permission-system"
chmod 555 "$agent/extensions/pi-permission-system"
run "$home" -y
expect_refused "an install whose permission config cannot be written"
[ ! -e "$agent/settings.json" ] || fail "settings.json was published although the permission config could not be written"
chmod 755 "$agent/extensions/pi-permission-system"
run "$home" -y
expect_ok "a retry after the permission config became writable"
[ -f "$agent/settings.json" ] && [ -f "$agent/extensions/pi-permission-system/config.json" ] || fail "the retry must complete the install"

# --- a config link into Pi's own state is refused before any read or write --------------------------------------------
home=$(fresh_home authlink)
agent="$home/.pi/agent"
mkdir -p "$agent"
printf '{"synthetic":"credential"}\n' >"$agent/auth.json"
ln -s auth.json "$agent/AGENTS.md"
before=$(tree "$home")
run "$home" -y
expect_refused "an AGENTS.md link to auth.json"
[ "$before" = "$(tree "$home")" ] || fail "an install refused for an auth.json link changed files"
[ ! -e "$agent/b-agentic/backups" ] || fail "the refused install backed Pi's own state up"
rm "$agent/AGENTS.md"
mkdir -p "$work/dotfiles"
printf '{"synthetic":"credential"}\n' >"$work/dotfiles/auth.json"
ln -s "$work/dotfiles/auth.json" "$agent/settings.json"
run "$home" -y
expect_refused "a settings.json link to a file named auth.json outside the agent directory"
[ "$(cat "$work/dotfiles/auth.json")" = '{"synthetic":"credential"}' ] || fail "the linked auth.json changed"

# --- edited optional server keeps allow when selected, loses allow when deselected -----------------------------------------
home=$(fresh_home notion_edit)
agent="$home/.pi/agent"
run "$home" -y --with=notion
expect_ok "install with notion"
perm="$agent/extensions/pi-permission-system/config.json"
[ "$(jq '[.permission.mcp // {} | to_entries[] | select(.key | startswith("mcp__notion__")) | select(.value == "allow")] | length' "$perm")" -ge 1 ] \
  || fail "notion allow rules must exist when selected"
jq '.mcpServers.notion = {"command":"my-notion"}' "$agent/mcp.json" >"$work/mcp.json.tmp" && mv "$work/mcp.json.tmp" "$agent/mcp.json"
run "$home" -y
expect_ok "re-install with edited notion"
[ "$(jq -c '.mcpServers.notion' "$agent/mcp.json")" = '{"command":"my-notion"}' ] || fail "edited notion entry must be kept"
[ "$(jq '[.permission.mcp // {} | to_entries[] | select(.key | startswith("mcp__notion__")) | select(.value == "allow")] | length' "$perm")" -ge 1 ] \
  || fail "edited notion must keep allow rules while selected"
run "$home" -y --without=notion
expect_ok "deselect edited notion"
[ "$(jq -c '.mcpServers.notion' "$agent/mcp.json")" = '{"command":"my-notion"}' ] || fail "edited notion entry must stay kept when deselected"
[ "$(jq '[.permission.mcp // {} | to_entries[] | select(.key | startswith("mcp__notion__")) | select(.value == "allow")] | length' "$perm")" -eq 0 ] \
  || fail "deselected notion must have no allow rules"

# --- Playwright extension: the entry and its approvals exist only while the component is selected ------------------------
home=$(fresh_home playwright_ext_select)
agent="$home/.pi/agent"
perm="$agent/extensions/pi-permission-system/config.json"
ext_rules() { jq -c --arg v "$1" '[.permission.mcp // {} | to_entries[] | select((.key | startswith("mcp__playwright_ext__")) and .value == $v) | .key | sub("^mcp__playwright_ext__"; "")] | sort' "$perm"; }
ext_policy() { jq -c --arg v "$1" '[.classes as $c | .servers.playwright_ext.tools | to_entries[] | select($c[.value].native_permission == $v) | .key] | sort' "$root/references/mcp_operations.yaml"; }
run "$home" -y
expect_ok "default install without playwright-ext"
[ "$(jq -r '.mcpServers | has("playwright_ext")' "$agent/mcp.json")" = false ] || fail "playwright_ext must not be installed by default"
[ "$(ext_rules allow)" = '[]' ] || fail "a default install must allow no playwright_ext tool"
run "$home" -y --with=playwright-ext
expect_ok "select playwright-ext"
[ "$(jq -cS '.mcpServers.playwright_ext' "$agent/mcp.json")" = "$(jq -cS '.mcpServers.playwright_ext + {exposure: "direct"}' "$root/claude/configs/mcp.base.json")" ] \
  || fail "the Pi playwright_ext entry must be the template entry with direct exposure"
[ "$(ext_rules allow)" = "$(ext_policy allow)" ] || fail "exactly the playwright_ext tools the policy allows may be allowed: $(ext_rules allow)"
[ "$(ext_rules ask)" = "$(ext_policy ask)" ] || fail "every other playwright_ext tool must ask: $(ext_rules ask)"
[ "$(jq -r '.permission.mcp.mcp__playwright_ext__browser_start_video' "$perm")" = allow ] || fail "the Pi video tools must be allowed when selected"
for tool in browser_run_code_unsafe browser_file_upload browser_drop browser_start_tracing; do
  [ "$(jq -r --arg t "mcp__playwright_ext__$tool" '.permission.mcp[$t]' "$perm")" = ask ] || fail "playwright_ext $tool must ask"
done
run "$home" -y --without=playwright-ext
expect_ok "deselect playwright-ext"
[ "$(jq -r '.mcpServers | has("playwright_ext")' "$agent/mcp.json")" = false ] || fail "deselecting must remove the managed playwright_ext entry"
[ "$(jq -r '.mcpServers | has("playwright")' "$agent/mcp.json")" = true ] || fail "deselecting playwright-ext must keep playwright"
[ "$(ext_rules allow)" = '[]' ] || fail "a deselected playwright_ext must have no allow rules"

# --- a user's own server of an unselected component gets no automatic approvals -------------------------------------------
home=$(fresh_home notion_user)
agent="$home/.pi/agent"
mkdir -p "$agent"
printf '%s\n' '{"mcpServers":{"notion":{"command":"my-notion"}}}' >"$agent/mcp.json"
run "$home" -y
expect_ok "install over a user-managed endpoint"
perm="$agent/extensions/pi-permission-system/config.json"
[ "$(jq '[.permission.mcp | to_entries[] | select((.key | startswith("mcp__notion__")) and .value == "allow")] | length' "$perm")" = 0 ] || fail "a user-managed endpoint must get no automatic approvals"
[ "$(verdict mcp mcp__notion__notion_search)" = ask ] || fail "a user-managed endpoint's reads must ask"
[ "$(jq -r '.permission.mcp["mcp__codegraph__codegraph_explore"]' "$perm")" = allow ] || fail "an installed server must keep its automatic approval"
[ "$(jq -c '.mcpServers.notion' "$agent/mcp.json")" = '{"command":"my-notion"}' ] || fail "the user's endpoint changed"

# --- legacy owned yoloMode retires on upgrade and uninstall; unowned yoloMode survives both -------------------------------
home=$(fresh_home yolo_upgrade)
agent="$home/.pi/agent"
perm="$agent/extensions/pi-permission-system/config.json"
manifest="$agent/b-agentic/install.json"
run "$home" -y
expect_ok "install before legacy yoloMode upgrade"
jq '.yoloMode = false' "$perm" >"$work/perm.json" && mv "$work/perm.json" "$perm"
jq '.permission += [["@top", null, false]]' "$manifest" >"$work/manifest.json" && mv "$work/manifest.json" "$manifest"
run "$home" -y
expect_ok "upgrade retiring legacy owned yoloMode"
jq -e 'has("yoloMode") | not' "$perm" >/dev/null || fail "upgrade must retire owned yoloMode: $(cat "$perm")"
jq -e '[.permission[]? | select(.[0] == "@top")] | length == 0' "$manifest" >/dev/null \
  || fail "upgrade must drop @top ownership after retiring yoloMode"

home=$(fresh_home yolo_unowned)
agent="$home/.pi/agent"
perm="$agent/extensions/pi-permission-system/config.json"
mkdir -p "$agent/extensions/pi-permission-system"
printf '%s\n' '{"yoloMode":true}' >"$perm"
run "$home" -y
expect_ok "install over user-owned yoloMode"
[ "$(jq -r '.yoloMode' "$perm")" = true ] || fail "unowned yoloMode must survive install: $(cat "$perm")"
jq -e '[.permission[]? | select(.[0] == "@top")] | length == 0' "$agent/b-agentic/install.json" >/dev/null \
  || fail "unowned yoloMode must not be recorded in install.json"
run "$home" -y --uninstall
expect_ok "uninstall preserving user-owned yoloMode"
[ "$(jq -r '.yoloMode' "$perm")" = true ] || fail "unowned yoloMode must survive uninstall: $(cat "$perm")"

home=$(fresh_home yolo_uninstall)
agent="$home/.pi/agent"
perm="$agent/extensions/pi-permission-system/config.json"
manifest="$agent/b-agentic/install.json"
run "$home" -y
expect_ok "install before legacy yoloMode uninstall"
jq '.yoloMode = false | .custom = 1' "$perm" >"$work/perm.json" && mv "$work/perm.json" "$perm"
jq '.permission += [["@top", null, false]]' "$manifest" >"$work/manifest.json" && mv "$work/manifest.json" "$manifest"
run "$home" -y --uninstall
expect_ok "uninstall with legacy owned yoloMode"
jq -e '(has("yoloMode") | not) and .custom == 1' "$perm" >/dev/null \
  || fail "uninstall must remove legacy owned yoloMode while keeping user keys: $(cat "$perm")"

# User-modified numeric 0/0.0 must never match owned boolean false during upgrade or direct uninstall.
for num in 0 0.0; do
  for field in permission pending; do
    home=$(fresh_home "yolo_numeric_${field}_${num}")
    agent="$home/.pi/agent"
    perm="$agent/extensions/pi-permission-system/config.json"
    manifest="$agent/b-agentic/install.json"
    run "$home" -y
    expect_ok "install before numeric $num ($field) upgrade"
    jq --argjson v "$num" '.yoloMode = $v' "$perm" >"$work/perm.json" && mv "$work/perm.json" "$perm"
    if [ "$field" = permission ]; then
      jq '.permission += [["@top", null, false]]' "$manifest" >"$work/manifest.json" && mv "$work/manifest.json" "$manifest"
    else
      jq '.pending.permission += [["@top", null, false]]' "$manifest" >"$work/manifest.json" && mv "$work/manifest.json" "$manifest"
    fi
    run "$home" -y
    expect_ok "upgrade keeping user numeric yoloMode $num ($field)"
    jq -e --argjson v "$num" 'has("yoloMode") and (.yoloMode | type == "number") and .yoloMode == $v' "$perm" >/dev/null \
      || fail "upgrade deleted numeric yoloMode $num ($field): $(cat "$perm")"
    run "$home" -y --uninstall
    expect_ok "uninstall keeping user numeric yoloMode $num ($field)"
    jq -e --argjson v "$num" 'has("yoloMode") and (.yoloMode | type == "number") and .yoloMode == $v' "$perm" >/dev/null \
      || fail "uninstall after upgrade deleted numeric yoloMode $num ($field): $(cat "$perm")"
  done
  home=$(fresh_home "yolo_numeric_direct_uninstall_${num}")
  agent="$home/.pi/agent"
  perm="$agent/extensions/pi-permission-system/config.json"
  manifest="$agent/b-agentic/install.json"
  run "$home" -y
  expect_ok "install before numeric $num direct uninstall"
  jq --argjson v "$num" '.yoloMode = $v' "$perm" >"$work/perm.json" && mv "$work/perm.json" "$perm"
  jq '.permission += [["@top", null, false]]' "$manifest" >"$work/manifest.json" && mv "$work/manifest.json" "$manifest"
  run "$home" -y --uninstall
  expect_ok "direct uninstall keeping user numeric yoloMode $num"
  jq -e --argjson v "$num" 'has("yoloMode") and (.yoloMode | type == "number") and .yoloMode == $v' "$perm" >/dev/null \
    || fail "direct uninstall deleted numeric yoloMode $num: $(cat "$perm")"
done

# --- the Pi install never reaches the network for its source or follows an agent root into ~/.claude ---------------
gitshim="$work/gitshim"
mkdir -p "$gitshim"
printf '#!/bin/sh\necho "git $*" >>"%s"\nexit 1\n' "$calls" >"$gitshim/git"
chmod +x "$gitshim/git"
home=$(fresh_home nonet)
: >"$calls"
for flag in --update --ref=main; do
  rc=0
  out=$(env -u PI_CODING_AGENT_DIR HOME="$home" PATH="$gitshim:$PATH" bash "$root/install.sh" --runtime=pi -y "$flag" 2>"$work/stderr") || rc=$?
  expect_refused "--runtime=pi $flag"
done
rc=0
out=$(env -u PI_CODING_AGENT_DIR HOME="$home" B_AGENTIC_DIR="$work/clone" PATH="$gitshim:$PATH" bash -s -- --runtime=pi -y <"$root/install.sh" 2>"$work/stderr") || rc=$?
err=$(cat "$work/stderr")
expect_refused "a piped --runtime=pi install"
grep -Fq 'never clones' <<<"$err" || fail "a piped Pi install must refuse to clone: $err"
[ ! -s "$calls" ] && [ ! -e "$work/clone" ] || fail "a refused Pi bootstrap reached git: $(cat "$calls")"
[ -z "$(find "$home" -mindepth 1)" ] || fail "a refused Pi bootstrap wrote files"
home=$(fresh_home rooted)
mkdir -p "$home/.claude" "$home/.pi"
ln -s "$home/.claude" "$home/.pi/agent"
before=$(tree "$home")
run "$home" -y
expect_refused "an agent root that resolves into ~/.claude"
[ "$before" = "$(tree "$home")" ] || fail "an install through a link into ~/.claude wrote files"

# --- the wrappers name the Pi folder and take the Pi session as the lock owner ---------------------------------
home=$(fresh_home wrappers)
agent="$home/.pi/agent"
run "$home" -y
expect_ok "install for the wrapper check"
repo="$work/repo"
mkdir -p "$repo"
git -C "$repo" init -q .
git -C "$repo" config user.email probe@example.invalid
git -C "$repo" config user.name probe
printf 'a\n' >"$repo/a.txt"
git -C "$repo" add .
git -C "$repo" commit -qm init
wrap() { env HOME="$home" PI_SESSION_ID=pi-probe-1 CLAUDE_CODE_SESSION_ID=claude-probe-1 PATH="$PATH" "$agent/b-agentic/bin/$1" "${@:2}"; }
[ "$(wrap b-state help | head -1)" = 'Usage: b-state <command> [args] [--run ID] [--owner NAME]' ] || fail "b-state usage must name b-state alone: $(wrap b-state help | head -1)"
# The Pi wrapper still selects the Pi runtime, which the help shows through the session variable.
wrap b-run help | grep -Fq '(default: PI_SESSION_ID)' || fail "b-run help through the Pi wrapper must name PI_SESSION_ID"
[ -n "$(cd "$repo" && wrap b-snapshot --fingerprint)" ] || fail "the b-snapshot wrapper must print a fingerprint in a repository"
(cd "$repo" && wrap b-state init pi-wrapper-check >/dev/null) || fail "b-state init through the wrapper failed"
lock=$(find "$repo/.b-agentic" -name lock | head -1)
[ -n "$lock" ] && [ "$(jq -r .owner "$lock")" = pi-probe-1 ] || fail "the lock owner must be the PI_SESSION_ID value: $(cat "$lock" 2>/dev/null)"

# --- terminal UI: header, checklist, summary, and confirm on a pty, reading answers from /dev/tty ------
cat >"$work/pty-run.py" <<'PY'
import os, pty, select, signal, subprocess, sys, time

home, *answers = sys.argv[1:]
env = {k: v for k, v in os.environ.items() if k not in {"NO_COLOR", "PI_CODING_AGENT_DIR", "B_AGENTIC_CLAUDE_DIR"}}
env.update(HOME=home, TERM="xterm-256color")
pid, fd = pty.fork()
if pid == 0:
    keep = {
        k: os.environ[k]
        for k in (
            "PROBE_ROOT",
            "PROBE_CMD",
            "PROBE_CURL_LOG",
            "PROBE_BIN_TARGET",
            "PROBE_TRACE_LOG",
            "PROBE_PI_BAD_UTF8",
        )
        if k in os.environ
    }
    os.execvpe("bash", ["bash", "-c", os.environ["PROBE_CMD"]], {**env, **keep})
os.set_blocking(fd, False)
fd_open = True


def close_fd() -> None:
    global fd_open
    if fd_open:
        try:
            os.close(fd)
        except OSError:
            pass
        fd_open = False


def drain_fd() -> bytes:
    out = bytearray()
    while fd_open and len(out) < 65536:
        try:
            chunk = os.read(fd, 4096)
        except BlockingIOError:
            break
        except OSError:
            close_fd()
            break
        if not chunk:
            close_fd()
            break
        out.extend(chunk)
    return bytes(out)


buf, start, last, since = b"", time.time(), time.time(), b""
while fd_open and time.time() - last < 20 and time.time() - start < 45:
    ready, _, _ = select.select([fd], [], [], 0.3)
    if ready:
        chunk = drain_fd()
        if chunk:
            buf, since, last = buf + chunk, since + chunk, time.time()
    elif answers and time.time() - last > 0.5 and (b"[Y/n]" in since or b"[y/N]" in since or b"Enter confirms" in since):
        answer = answers.pop(0)
        if answer.startswith("!"):
            subprocess.run(answer[1:], shell=True, env=env, check=True, timeout=15)
            last = time.time()
        else:
            os.write(fd, (answer + "\n").encode())
            last, since = time.time(), b""
    elif not answers and time.time() - last > 3:
        break
deadline = time.time() + 15
child_status = None
while child_status is None:
    if fd_open:
        extra = drain_fd()
        if extra:
            buf += extra
    waited_pid, status = os.waitpid(pid, os.WNOHANG)
    if waited_pid != 0:
        child_status = status
        break
    if time.time() > deadline:
        close_fd()
        try:
            os.killpg(pid, signal.SIGKILL)
        except OSError:
            try:
                os.kill(pid, signal.SIGKILL)
            except OSError:
                pass
        os.waitpid(pid, 0)
        sys.stderr.write("pty harness: the command was still running after its answers and was killed; output so far:\n")
        sys.stderr.write(buf.decode(errors="replace") + "\n")
        sys.exit(1)
    time.sleep(0.1)
if fd_open:
    buf += drain_fd()
    close_fd()
sys.stdout.write(buf.decode(errors="replace"))
sys.exit(os.waitstatus_to_exitcode(child_status))
PY
tui_shims="$work/tui-shims"
mkdir -p "$tui_shims"
ln -sf "$shims/pi" "$tui_shims/pi"
for tool in codegraph herdr-app; do
  printf '#!/bin/sh\nexit 0\n' >"$tui_shims/$tool"
done
chmod +x "$tui_shims"/*

# shellcheck disable=SC2016 # expanded by the child shell, which gets PROBE_ROOT in its environment
piped_install='echo ignored | bash "$PROBE_ROOT/install.sh" --runtime=pi'
tui_run() {
  local home=$1 command=$2
  shift 2
  PATH="$tui_shims:$PATH" PROBE_ROOT="$root" PROBE_CMD="$command" python3 "$work/pty-run.py" "$home" "$@" || fail "pty harness failed"
}
tui_run_path() {
  local home=$1 path=$2 command=$3
  shift 3
  PATH="$path" PROBE_ROOT="$root" PROBE_CMD="$command" python3 "$work/pty-run.py" "$home" "$@" || fail "pty harness failed"
}
tui_run_refused() {
  local home=$1 command=$2
  shift 2
  local pty_rc=0
  PATH="$tui_shims:$PATH" PROBE_ROOT="$root" PROBE_CMD="$command" python3 "$work/pty-run.py" "$home" "$@" || pty_rc=$?
  [ "$pty_rc" -ne 0 ] || fail "expected pty command to fail: $command"
}
pty_fail_rc=0
PROBE_ROOT="$root" PROBE_CMD='printf "Installed\n"; exit 7' python3 "$work/pty-run.py" "$work" >/dev/null || pty_fail_rc=$?
[ "$pty_fail_rc" -eq 7 ] || fail "pty harness must propagate nonzero child status (got $pty_fail_rc)"
home=$(fresh_home tui)
tui_out=$(tui_run_refused "$home" "$piped_install" "" n)
grep -Fq 'Installation Summary' <<<"$tui_out" || fail "TUI summary box missing: $tui_out"
grep -Fq '┌' <<<"$tui_out" || fail "TUI header missing: $tui_out"
if grep -Fq '█' <<<"$tui_out"; then fail "the block-letter logo must not be drawn: $tui_out"; fi
grep -Fq 'Proceed with installation?' <<<"$tui_out" || fail "TUI confirm missing: $tui_out"
[ -z "$(find "$home" -mindepth 1)" ] || fail "declining the confirm must write nothing under HOME"
tui_out=$(tui_run "$home" "$piped_install" "" y)
grep -Fq 'Installed' <<<"$tui_out" || fail "TUI installed box missing: $tui_out"
grep -Fq 'Next steps' <<<"$tui_out" || fail "TUI next steps box missing: $tui_out"
grep -Fq "$pi_path_line" <<<"$tui_out" || fail "the TUI next steps box must hold the PATH line unbroken: $tui_out"
[ -f "$home/.pi/agent/b-agentic/install.json" ] || fail "accepting the confirm must install"
for mode in --dry-run --yes --uninstall; do
  tui_out=$(tui_run "$home" "$piped_install $mode")
  if grep -Fq '┌' <<<"$tui_out" || grep -Fq 'Installation Summary' <<<"$tui_out"; then fail "$mode must keep plain output: $tui_out"; fi
  grep -Fq 'b-agentic ' <<<"$tui_out" || fail "$mode printed no summary: $tui_out"
done
home=$(fresh_home tui-alias)
# shellcheck disable=SC2016 # expanded by the harness shell, whose HOME is the sandbox
alias_cmd='!mkdir -p "$HOME/.pi/agent" "$HOME/dot" && ln -s "$HOME/dot/shared.json" "$HOME/.pi/agent/settings.json" && ln -s "$HOME/dot/shared.json" "$HOME/.pi/agent/mcp.json"'
tui_out=$(tui_run_refused "$home" "$piped_install" "" "$alias_cmd" y)
grep -Fq 'resolve to the same file' <<<"$tui_out" || fail "an alias created during the confirm must be refused: $tui_out"
[ ! -e "$home/.pi/agent/b-agentic/install.json" ] && [ ! -e "$home/.pi/agent/skills" ] && [ ! -e "$home/dot/shared.json" ] \
  || fail "a refused alias must leave ~/.pi/agent and external targets untouched"
home=$(fresh_home tui-checkbox)
tui_out=$(tui_run "$home" "$piped_install" " " y)
grep -Fq 'Enter confirms' <<<"$tui_out" || fail "the checkbox list must be shown: $tui_out"
grep -Fq '[ ] Playwright extension' <<<"$tui_out" || fail "unselected components must show an empty box: $tui_out"
[ "$(jq -r '.mcpServers | has("notion")' "$home/.pi/agent/mcp.json")" = true ] || fail "the toggled component must be installed"
[ "$(jq -r '.mcpServers | has("playwright_ext")' "$home/.pi/agent/mcp.json")" = false ] \
  || fail "an untouched component must stay absent"
tui_out=$(tui_run "$home" "$piped_install" "" y)
[ "$(jq -r '.mcpServers | has("notion")' "$home/.pi/agent/mcp.json")" = true ] || fail "Enter on a re-sync must keep the installed component"
tui_out=$(tui_run "$home" "$piped_install" " " y)
[ "$(jq -r '.mcpServers | has("notion")' "$home/.pi/agent/mcp.json")" = false ] || fail "unchecking an installed component must remove it"
tui_out=$(tui_run "$home" "$piped_install --with=playwright-ext" y)
if grep -Fq 'Enter confirms' <<<"$tui_out"; then fail "--with must skip the checkbox: $tui_out"; fi
[ "$(jq -r '.mcpServers | has("playwright_ext")' "$home/.pi/agent/mcp.json")" = true ] || fail "--with must install the component"
echo "install probe passed: tui"

# --- opt-in vendor tool prompts (AC-4, AC-6) ---------------------------------------------------------
novendor="$work/novendor-bin"
mkdir -p "$novendor"
for util in bash sh env python3 git node jq cat echo mkdir rm mv cp ln chmod touch tr head cut grep find sort xargs sha256sum dirname basename readlink mktemp sed awk wc ls test '['; do
  resolved=$(command -v "$util" 2>/dev/null || true)
  if [ -n "$resolved" ] && [ -x "$resolved" ]; then
    ln -sf "$resolved" "$novendor/$util"
  fi
done
for forbidden in pi codegraph herdr-app curl; do
  if PATH="$novendor" command -v "$forbidden" >/dev/null 2>&1; then
    fail "novendor PATH must not contain $forbidden"
  fi
done

curl_bin="$work/curl-bin"
mkdir -p "$curl_bin"
cat >"$curl_bin/curl" <<'SH'
#!/bin/sh
echo "curl $*" >>"$PROBE_CURL_LOG"
if [ -n "${PROBE_TRACE_LOG:-}" ]; then
  echo "curl $*" >>"$PROBE_TRACE_LOG"
fi
url=""
for arg in "$@"; do
  case "$arg" in http://*|https://*) url="$arg" ;; esac
done
case "$url" in
  https://pi.dev/install.sh)
    printf '#!/bin/sh\nmkdir -p "%s"\ncat >"%s/pi" <<'"'"'PI'"'"'\n#!/bin/sh\nif [ -n "${PROBE_PI_BAD_UTF8:-}" ]; then\n  printf "\\377\\376\\375\\n"\n  exit 0\nfi\necho 1.6.0\nPI\nchmod +x "%s/pi"\n' \
      "$PROBE_BIN_TARGET" "$PROBE_BIN_TARGET" "$PROBE_BIN_TARGET"
    ;;
  https://raw.githubusercontent.com/colbymchenry/codegraph/*)
    # Into ~/.local/bin, as its installer does, so the off-PATH warning has a tool to name.
    printf '#!/bin/sh\nmkdir -p "$HOME/.local/bin"\nprintf "#!/bin/sh\\nexit 0\\n" >"$HOME/.local/bin/codegraph"\nchmod +x "$HOME/.local/bin/codegraph"\n'
    ;;
  https://releases.herdr.dev/app/install.sh)
    printf '#!/bin/sh\nmkdir -p "%s"\nprintf "#!/bin/sh\\nexit 0\\n" >"%s/herdr-app"\nchmod +x "%s/herdr-app"\n' \
      "$PROBE_BIN_TARGET" "$PROBE_BIN_TARGET" "$PROBE_BIN_TARGET"
    ;;
  https://raw.githubusercontent.com/dhoaibao/herdr-mods/*)
    printf 'exit 0\n'
    ;;
  *)
    printf 'exit 99\n'
    ;;
esac
SH
chmod +x "$curl_bin/curl"

# prove_curl_log <curl> <log>: prove the stub records a call, so a later empty-log assertion means "never called"
# and not "the stub could not write its log". Clears the log afterwards.
prove_curl_log() {
  local stub=$1 log=$2 rc=0
  PROBE_CURL_LOG="$log" "$stub" https://example.invalid/curl-log-wiring >/dev/null 2>&1 || rc=$?
  [ "$rc" -eq 0 ] || fail "the curl stub failed on a wiring probe (rc $rc)"
  grep -Fxq 'curl https://example.invalid/curl-log-wiring' "$log" || fail "the curl stub must record calls into $log"
  : >"$log"
}

# AC-4: Pi interactive install with pi, codegraph missing -> manifest exists before first vendor prompt -> accept all.
home=$(fresh_home vendor-pi-accept)
# Herdr config home present: the accept-all case also offers herdr-mods (ADR-051).
mkdir -p "$home/.config/herdr-app"
vbin="$work/vbin-pi"
curl_log="$work/curl-pi-accept.log"
trace_log="$work/trace-pi-accept.log"
: >"$curl_log"
: >"$trace_log"
# shellcheck disable=SC2016
manifest_check='!test -f "$HOME/.pi/agent/b-agentic/install.json"'
tui_out=$(PROBE_CURL_LOG="$curl_log" PROBE_BIN_TARGET="$vbin" PROBE_TRACE_LOG="$trace_log" \
  tui_run_path "$home" "$curl_bin:$vbin:$novendor" "$piped_install" "" y "$manifest_check" y y y y)
expected_trace=$(
  cat <<'TRACE'
curl -fsSL https://pi.dev/install.sh
curl -fsSL https://raw.githubusercontent.com/colbymchenry/codegraph/main/install.sh
curl -fsSL https://releases.herdr.dev/app/install.sh
curl -fsSL https://raw.githubusercontent.com/dhoaibao/herdr-mods/main/install.sh
TRACE
)
[ "$(cat "$trace_log")" = "$expected_trace" ] || fail "AC-4 ordered trace mismatch: $(cat "$trace_log")"
if grep -Eq 'Install rtk|RTK [A-Za-z ]*hook \(' <<<"$tui_out"; then fail "AC-4 no question may name rtk: $tui_out"; fi
if grep -Fq 'pi is not on PATH' <<<"$tui_out"; then fail "AC-4 stale missing-pi warning must be dropped once pi is installed: $tui_out"; fi
grep -Fq '.local/bin' <<<"$tui_out" || fail "AC-4 must warn to add ~/.local/bin to PATH: $tui_out"
[ -x "$vbin/pi" ] && [ -x "$home/.local/bin/codegraph" ] && [ -x "$vbin/herdr-app" ] || fail "AC-4 stubs were not installed"

# rtk's own Pi hook files are the user's: install, re-sync, and uninstall leave them alone, and nothing is asked.
home=$(fresh_home vendor-pi-hook-kept)
mkdir -p "$home/.pi/agent/extensions"
printf '// user hook\n' >"$home/.pi/agent/extensions/rtk.ts"
printf '{"user":true}\n' >"$home/.pi/agent/extensions/.rtk-agents"
cp "$home/.pi/agent/extensions/rtk.ts" "$work/rtk.ts.orig"
cp "$home/.pi/agent/extensions/.rtk-agents" "$work/rtk-agents.orig"
hook_files_kept() {
  if ! cmp -s "$work/rtk.ts.orig" "$home/.pi/agent/extensions/rtk.ts" || ! cmp -s "$work/rtk-agents.orig" "$home/.pi/agent/extensions/.rtk-agents"; then
    fail "$1 changed the user's rtk hook files"
  fi
}
for step in install re-sync; do
  run "$home" -y
  expect_ok "$step with rtk hook files"
  hook_files_kept "$step"
  if grep -Fq 'rtk' <<<"$(jq -r '.files | keys[]' "$home/.pi/agent/b-agentic/install.json")"; then fail "$step must not record the rtk hook files"; fi
done
tui_out=$(tui_run "$home" "$piped_install" "" y)
if grep -Eq 'RTK [A-Za-z ]*hook \(' <<<"$tui_out"; then fail "no RTK hook may be offered: $tui_out"; fi
hook_files_kept "an interactive run"
run "$home" -y --uninstall
expect_ok "uninstall with rtk hook files"
hook_files_kept uninstall

# AC-6: -y, --dry-run, --uninstall on terminal + non-terminal stdout -> no vendor prompt or curl; install skip modes warn pi is not on PATH.
home=$(fresh_home vendor-pi-modes)
curl_log="$work/curl-pi-modes.log"
prove_curl_log "$curl_bin/curl" "$curl_log"
for mode in -y --dry-run --uninstall; do
  tui_out=$(PROBE_CURL_LOG="$curl_log" tui_run_path "$home" "$curl_bin:$novendor" "$piped_install $mode")
  if grep -Fq '[y/N]' <<<"$tui_out"; then fail "AC-6 $mode must not show vendor prompts: $tui_out"; fi
  if [ "$mode" != --uninstall ]; then
    grep -Fq 'pi is not on PATH' <<<"$tui_out" || fail "AC-6 $mode must warn pi is not on PATH: $tui_out"
  fi
done
[ ! -s "$curl_log" ] || fail "AC-6 excluded modes must not call curl: $(cat "$curl_log")"
rc=0
env -u PI_CODING_AGENT_DIR PROBE_CURL_LOG="$curl_log" HOME="$home" PATH="$curl_bin:$novendor" bash "$root/install.sh" --runtime=pi >"$work/pi-nontty.out" 2>"$work/pi-nontty.err" || rc=$?
[ "$rc" -eq 0 ] || fail "AC-6 non-tty install failed: $(cat "$work/pi-nontty.err")"
[ ! -s "$curl_log" ] || fail "AC-6 non-tty must not call curl: $(cat "$curl_log")"
grep -Fq 'pi is not on PATH' "$work/pi-nontty.err" || fail "AC-6 non-tty must still warn pi is not on PATH: $(cat "$work/pi-nontty.err")"

# R2-3 regression: invalid UTF-8 from refreshed pi --version stays non-blocking and manifest stays intact.
home=$(fresh_home vendor-pi-utf8)
vbin="$work/vbin-pi-utf8"
curl_log="$work/curl-pi-utf8.log"
: >"$curl_log"
tui_out=$(PROBE_CURL_LOG="$curl_log" PROBE_BIN_TARGET="$vbin" PROBE_PI_BAD_UTF8=1 \
  tui_run_path "$home" "$curl_bin:$vbin:$novendor" "$piped_install" "" y y n n)
[ -f "$home/.pi/agent/b-agentic/install.json" ] || fail "R2-3 pi utf8 manifest missing"
grep -Fq 'printed no version' <<<"$tui_out" || fail "R2-3 pi utf8 warning missing: $tui_out"

# R2-3 regression: KeyboardInterrupt during post-install pi_version_warning refresh is caught in pi_install.main.
home=$(fresh_home vendor-pi-sigint)
vbin="$work/vbin-pi-sigint"
mkdir -p "$vbin"
printf '#!/bin/sh\necho 1.6.0\n' >"$vbin/pi"
printf '#!/bin/sh\nexit 0\n' >"$vbin/codegraph"
chmod +x "$vbin"/*
pi_sigint_rc=0
pi_sigint_out=$(
  PYTHONPATH="$root/tooling/install" HOME="$home" PATH="$vbin:$novendor" python3 - "$root" "$home" 2>&1 <<'PY'
import sys
from unittest.mock import patch
import pi_install
from claude_install_ui import Ui
root_dir, home_dir = sys.argv[1], sys.argv[2]
class FakeUi(Ui):
    def __init__(self):
        super().__init__(enabled=False)
    @property
    def interactive(self):
        return True
    def confirm(self, q, default=False, *, say_answer=True):
        return True
    def step(self, t, d=None, *, bold=False, done=False):
        pass
calls = {"n": 0}
def fake_warn(path=None):
    calls["n"] += 1
    if calls["n"] == 2:
        raise KeyboardInterrupt
    return "pi is not on PATH; mock"
with patch("pi_install.Ui", return_value=FakeUi()), \
     patch("pi_install.pi_version_warning", side_effect=fake_warn), \
     patch("pi_install.vendor_tools.offer", return_value=([], {"pi"})), \
     patch("pi_install.vendor_tools.find_tool", return_value="/mock/pi"):
    rc = pi_install.main(["--source", root_dir])
assert rc == 0, rc
PY
) || pi_sigint_rc=$?
[ "$pi_sigint_rc" -eq 0 ] || fail "R2-3 pi_install.main aborted on KeyboardInterrupt: $pi_sigint_out"
[ -f "$home/.pi/agent/b-agentic/install.json" ] || fail "R2-3 pi sigint manifest missing"
grep -Fq 'pi version check cancelled' <<<"$pi_sigint_out" || fail "R2-3 pi sigint warning missing: $pi_sigint_out"
echo "install probe passed: vendor tools"

# --- the kit version: counted per runtime from git, all four fields or none (ADR-036) ----------------
# copy_source <dest>: a private copy of the tracked and untracked source tree.
# Through a file, not a pipe: a reading tar can close a pipe at the end-of-archive marker while the
# writing tar is still padding it, which can fail the writer with "Write error" on macOS.
copy_source() {
  mkdir -p "$1"
  (cd "$root" && git ls-files -co --exclude-standard -z | while IFS= read -r -d '' file; do if [[ -e "$file" || -L "$file" ]]; then printf '%s\0' "$file"; fi; done | tar --null -T - -cf -) >"$work/source.tar"
  tar -xf "$work/source.tar" -C "$1"
}
# run_from <home> <source> [args...]: like run, installing from another source tree.
run_from() {
  local home=$1 source=$2
  shift 2
  rc=0
  out=$(env -u PI_CODING_AGENT_DIR HOME="$home" PATH="$shims:$PATH" bash "$source/install.sh" --runtime=pi "$@" 2>"$work/stderr") || rc=$?
  err=$(cat "$work/stderr")
}
kit_git() { git -C "$kit_src" -c user.name=probe -c user.email=probe@example.invalid -c commit.gpgsign=false -c core.hooksPath=/dev/null "$@"; }
kit_commit_change() {
  printf '\n' >>"$kit_src/$1"
  kit_git add -A
  kit_git commit -q -m "change $1"
}
kit_fields() { jq -c '[.kit_seq, .kit_date, .kit_commit, .kit_dirty]' "$kit_manifest"; }
kit_absent() { jq -e '[has("kit_seq", "kit_date", "kit_commit", "kit_dirty")] | any | not' "$kit_manifest" >/dev/null || fail "$1: no kit field may be recorded: $(cat "$kit_manifest")"; }
kit_src="$work/kit-src"
copy_source "$kit_src"
git -C "$kit_src" init -q
kit_git add -A
kit_git commit -q -m base
home=$(fresh_home kit)
kit_manifest="$home/.pi/agent/b-agentic/install.json"
run_from "$home" "$kit_src" -y
expect_ok "install from a clean git copy"
base_fields=$(kit_fields)
jq -e --arg head "$(kit_git rev-parse HEAD)" '.kit_seq == 1 and .kit_commit == $head and .kit_dirty == false and (.kit_date | test("^[0-9]{4}-[0-9]{2}-[0-9]{2}$"))' "$kit_manifest" >/dev/null || fail "the clean copy's version: $base_fields"
for other in REFERENCE.md claude/configs/settings.template.json claude/agents/b-worker.md pi/README.md; do
  kit_commit_change "$other"
  run_from "$home" "$kit_src" -y
  expect_ok "install after a commit to $other"
  [ "$(kit_fields)" = "$base_fields" ] || fail "a commit to $other must not change the Pi version: $(kit_fields)"
done
for own in pi/extensions/b-agentic/guard.mjs references/runtimes.yaml; do
  previous=$(jq .kit_seq "$kit_manifest")
  kit_commit_change "$own"
  run_from "$home" "$kit_src" -y
  expect_ok "install after a commit to $own"
  jq -e --arg head "$(kit_git rev-parse HEAD)" --argjson seq "$((previous + 1))" '.kit_seq == $seq and .kit_commit == $head and .kit_dirty == false' "$kit_manifest" >/dev/null || fail "a commit to $own must count once: $(kit_fields)"
done
clean_fields=$(kit_fields)
printf '\n' >>"$kit_src/pi/extensions/b-agentic/guard.mjs"
run_from "$home" "$kit_src" -y
expect_ok "install with an uncommitted runtime change"
[ "$(kit_fields)" = "$(jq -c '.[3] = true' <<<"$clean_fields")" ] || fail "an uncommitted runtime change sets only kit_dirty: $(kit_fields)"
kit_git checkout -q -- pi/extensions/b-agentic/guard.mjs
printf '\n' >>"$kit_src/REFERENCE.md"
run_from "$home" "$kit_src" -y
expect_ok "install with an uncommitted document change"
[ "$(kit_fields)" = "$clean_fields" ] || fail "an uncommitted document change keeps the version clean: $(kit_fields)"
kit_git checkout -q -- REFERENCE.md
echo "install probe passed: kit-version"

# Kept user content: the version is recorded, but never as clean.
home=$(fresh_home kit-kept-file)
kit_manifest="$home/.pi/agent/b-agentic/install.json"
run_from "$home" "$kit_src" -y
expect_ok "install before editing a managed file"
printf 'mine\n' >>"$home/.pi/agent/skills/b-plan/SKILL.md"
run_from "$home" "$kit_src" -y
expect_ok "install over an edited managed file"
[ "$(kit_fields)" = "$(jq -c '.[3] = true' <<<"$clean_fields")" ] || fail "a kept file records a dirty version: $(kit_fields)"
home=$(fresh_home kit-kept-block)
kit_manifest="$home/.pi/agent/b-agentic/install.json"
run_from "$home" "$kit_src" -y
expect_ok "install before editing the kernel block"
sed 's/<!-- b-agentic:start -->/<!-- b-agentic:start -->\
mine/' "$home/.pi/agent/AGENTS.md" >"$work/kit-agents.md" && cp "$work/kit-agents.md" "$home/.pi/agent/AGENTS.md"
run_from "$home" "$kit_src" -y
expect_ok "install over an edited kernel block"
[ "$(kit_fields)" = "$(jq -c '.[3] = true' <<<"$clean_fields")" ] || fail "a kept kernel block records a dirty version: $(kit_fields)"
home=$(fresh_home kit-retired-link)
kit_manifest="$home/.pi/agent/b-agentic/install.json"
run_from "$home" "$kit_src" -y
expect_ok "install before leaving a retired link"
printf 'mine\n' >"$home/mine"
mkdir -p "$home/.pi/agent/skills/b-gone"
ln -s "$home/mine" "$home/.pi/agent/skills/b-gone/SKILL.md"
jq '.files["skills/b-gone/SKILL.md"] = ("0" * 64)' "$kit_manifest" >"$work/m.json" && mv "$work/m.json" "$kit_manifest"
run_from "$home" "$kit_src" -y
expect_ok "upgrade over a retired link"
[ "$(kit_fields)" = "$(jq -c '.[3] = true' <<<"$clean_fields")" ] || fail "a retired file left as a link records a dirty version: $(kit_fields)"
echo "install probe passed: kit-version-kept"

# A source that changes while an install runs gives no version: the installed files may come from either state.
# The version probe of the fake pi runs after the installer first read the source.
home=$(fresh_home kit-source-change)
kit_manifest="$home/.pi/agent/b-agentic/install.json"
export FAKE_PI_TOUCH="$kit_src/pi/extensions/b-agentic/probe-note.json"
run_from "$home" "$kit_src" -y
expect_ok "install while the source changes"
unset FAKE_PI_TOUCH
[ -f "$kit_src/pi/extensions/b-agentic/probe-note.json" ] || fail "the version probe did not change the source"
kit_absent "an install during which the source changed"
rm "$kit_src/pi/extensions/b-agentic/probe-note.json"
run_from "$home" "$kit_src" -y
expect_ok "install after the source is stable again"
[ "$(kit_fields)" = "$clean_fields" ] || fail "a stable source records its version again: $(kit_fields)"
echo "install probe passed: kit-version-source-change"

# No version: nothing is guessed.
git clone -q --depth 1 "file://$kit_src" "$work/kit-shallow"
copy_source "$work/kit-plain"
for source in kit-shallow kit-plain; do
  home=$(fresh_home "$source-home")
  kit_manifest="$home/.pi/agent/b-agentic/install.json"
  run_from "$home" "$work/$source" -y
  expect_ok "install from $source"
  kit_absent "$source"
done
home=$(fresh_home kit-modes)
kit_manifest="$home/.pi/agent/b-agentic/install.json"
run_from "$home" "$kit_src" -y
expect_ok "install before the dry run"
before=$(tree "$home")
kit_commit_change pi/extensions/b-agentic/guard.mjs
run_from "$home" "$kit_src" --dry-run
expect_ok "dry run"
[ "$before" = "$(tree "$home")" ] || fail "a dry run must change no file"
run_from "$home" "$kit_src" -y --uninstall
expect_ok "uninstall"
[ ! -e "$kit_manifest" ] || fail "an uninstall leaves no manifest"
echo "install probe passed: kit-version-absent"

if [ "$(id -u)" = 0 ]; then
  echo "install probe skipped: kit-version-interrupted (root ignores directory modes)"
else
  for mode in update uninstall; do
    home=$(fresh_home "kit-interrupted-$mode")
    kit_manifest="$home/.pi/agent/b-agentic/install.json"
    run_from "$home" "$kit_src" -y
    expect_ok "install before the interrupted $mode"
    jq -e 'has("kit_commit")' "$kit_manifest" >/dev/null || fail "the version before the interrupted $mode"
    chmod u-w "$home/.pi/agent/skills/b-plan"
    if [ "$mode" = update ]; then
      # The Pi render drops trailing blank lines, so this change adds text to the installed skill.
      printf '\nKit probe line.\n' >>"$kit_src/skills/b-plan/prompt.md"
      kit_commit_change skills/b-plan/prompt.md
      run_from "$home" "$kit_src" -y
    else
      run_from "$home" "$kit_src" -y --uninstall
    fi
    chmod u+w "$home/.pi/agent/skills/b-plan"
    expect_refused "the interrupted $mode"
    [ -f "$kit_manifest" ] || fail "an interrupted $mode keeps its manifest"
    kit_absent "an interrupted $mode"
  done
  echo "install probe passed: kit-version-interrupted"
fi

# --- a recorded bare bunx entry moves to @latest; an unrecorded one is the user's ---------------
home=$(fresh_home bunx-latest)
agent="$home/.pi/agent"
run "$home"
expect_ok "install before the bunx upgrade"
jq '.mcpServers.firecrawl.args = ["firecrawl-mcp"] | .mcpServers.playwright.args[0] = "@playwright/mcp"' "$agent/mcp.json" >"$work/old.json" && mv "$work/old.json" "$agent/mcp.json"
jq '.mcp.servers.firecrawl.args = ["firecrawl-mcp"] | del(.mcp.servers.playwright)' "$agent/b-agentic/install.json" >"$work/manifest.json" && mv "$work/manifest.json" "$agent/b-agentic/install.json"
run "$home"
expect_ok "upgrade a bare bunx entry"
[ "$(jq -r '.mcpServers.firecrawl.args[0]' "$agent/mcp.json")" = firecrawl-mcp@latest ] || fail "the recorded bare bunx entry was not upgraded"
grep -Fq "kept your existing MCP server 'firecrawl'" <<<"$out $err" && fail "a recorded bare bunx entry was treated as the user's: $err"
[ "$(jq -r '.mcpServers.playwright.args[0]' "$agent/mcp.json")" = @playwright/mcp ] || fail "an unrecorded bare bunx entry was overwritten"
grep -Fq "kept your existing MCP server 'playwright'" <<<"$out $err" || fail "no warning for the unrecorded bare bunx entry: $err"
run "$home" --uninstall
expect_ok "uninstall after the bunx upgrade"
[ "$(jq -r '.mcpServers | keys | join(",")' "$agent/mcp.json")" = playwright ] || fail "uninstall must remove only the recorded bunx entry"

echo "pi install probe passed"
