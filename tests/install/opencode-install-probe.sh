#!/usr/bin/env bash
# Exercise tooling/install/opencode_install.py (through install.sh --runtime=opencode) in sandbox HOME directories.
# Needs python3, git, node, jq, and bun: no network, credentials, OpenCode, or package manager. Every scenario owns a
# private HOME, and logging shims stand in for opencode, npm, npx, curl, and wget, so the probe proves what the
# installer runs. Nothing outside the throwaway work directory is read or written.
set -euo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
work=$(mktemp -d)
work=$(cd "$work" && pwd -P)
trap 'chmod -R u+rwX "$work" 2>/dev/null; rm -rf "$work"' EXIT

fail() {
  echo "opencode install probe failed: $*" >&2
  exit 1
}
for tool in jq node git python3 bun; do command -v "$tool" >/dev/null 2>&1 || fail "this probe needs $tool on PATH"; done

shims="$work/shims"
calls="$work/calls.log"
mkdir -p "$shims"
: >"$calls"
for tool in opencode npm npx curl wget sudo; do
  printf '#!/bin/sh\necho "%s $*" >>"%s"\nexit 0\n' "$tool" "$calls" >"$shims/$tool"
done
chmod +x "$shims"/*

out="" err="" rc=0
# run <home> [args...]: install.sh --runtime=opencode with the shims first on PATH; stdout to $out, stderr to $err.
run() {
  local home=$1
  shift
  rc=0
  out=$(env -u XDG_CONFIG_HOME -u OPENCODE_CONFIG -u OPENCODE_CONFIG_DIR -u OPENCODE_CONFIG_CONTENT \
    HOME="$home" PATH="$shims:$PATH" ${XDG:+XDG_CONFIG_HOME="$XDG"} \
    bash "$root/install.sh" --runtime=opencode "$@" 2>"$work/stderr") || rc=$?
  err=$(cat "$work/stderr")
}
expect_ok() { [ "$rc" -eq 0 ] || fail "$1: exit $rc: $err $out"; }
expect_refused() {
  [ "$rc" -ne 0 ] || fail "$1 must be refused: $out"
  grep -Fq -- "$2" <<<"$err" || fail "$1: the refusal must say '$2': $err"
}
# tree <dir>: sorted `sha256 path` list of files and symlinks, backups excluded.
tree() {
  # shellcheck disable=SC2016 # The inner script runs in sh and expands its own variables.
  (cd "$1" && find . \( -type f -o -type l \) -not -path '*/b-agentic/backups/*' -print0 \
    | sort -z | xargs -0 -r sh -c 'for f; do if [ -L "$f" ]; then printf "link %s -> %s\n" "$f" "$(readlink "$f")"; else printf "%s  %s\n" "$(sha256sum "$f" | cut -d" " -f1)" "$f"; fi; done' _)
}
fresh_home() {
  mkdir -p "$work/$1"
  printf '%s' "$work/$1"
}

mkdir -p "$work/rendered"
python3 -I -B "$root/tooling/generate/registry_sync.py" --render opencode --out "$work/rendered/opencode" >/dev/null \
  || fail "the OpenCode render failed"
rendered="$work/rendered/opencode/config/opencode.json"

# check <script> <args...>: assertions in Python; `verdict` is the last matching permission rule, as OpenCode applies it.
cat >"$work/lib.py" <<'PY'
import fnmatch
import json
import sys


def load(path):
    with open(path, encoding="utf-8") as handle:
        return json.load(handle)


def verdict(config, action, resource="*"):
    result = None
    for rule in config["permissions"]:
        if fnmatch.fnmatchcase(action, rule["action"]) and fnmatch.fnmatchcase(resource, rule.get("resource", "*")):
            result = rule["effect"]
    return result


def key(rule):
    return json.dumps(rule, sort_keys=True)


def expect(condition, message):
    if not condition:
        sys.exit(f"opencode install probe failed: {message}")
PY
check() { PYTHONPATH="$work" python3 -B - "$@"; }

# --- a fresh install writes only ~/.config/opencode, and a second run changes nothing ------------------------
home=$(fresh_home fresh)
dir="$home/.config/opencode"
mkdir -p "$home/.claude" "$home/.pi/agent"
printf '{"model":"opus"}\n' >"$home/.claude/settings.json"
printf '{"mcpServers":{}}\n' >"$home/.claude.json"
printf 'pi\n' >"$home/.pi/agent/AGENTS.md"
outside() { tree "$home" | grep -v ' \./\.config/opencode/'; }
before=$(outside)
run "$home" -y
expect_ok "fresh install"
[ "$(outside)" = "$before" ] || fail "the install changed files outside ~/.config/opencode"
for file in AGENTS.md opencode.json b-agentic/install.json b-agentic/auto-mode.json b-agentic/auto-mode-rules.json \
  b-agentic/bin/b-run b-agentic/bin/b-state b-agentic/bin/b-snapshot b-agentic/bin/b-protected.mjs \
  b-agentic/hooks/b-path-guard.mjs b-agentic/references/capabilities.yaml plugins/b-agentic/index.ts \
  plugins/b-agentic/plugin-guard.mjs agents/b-worker.md skills/b-flow/SKILL.md commands/b-flow.md; do
  [ -f "$dir/$file" ] || fail "the install is missing $file"
done
[ ! -e "$dir/skills/b-datagrip" ] || fail "an unselected optional component was installed"
[ "$(python3 -I -B -c 'import os, sys; print(format(os.stat(sys.argv[1]).st_mode & 0o777, "o"))' "$dir/b-agentic/bin/b-run")" = 700 ] || fail "the wrappers must be executable by the owner only"
(cd "$home" && HOME="$home" "$dir/b-agentic/bin/b-run" schema spec >/dev/null) || fail "the installed b-run does not run"
node --input-type=module -e '
  const { DEFAULT_JUDGES } = await import(process.argv[1]);
  const { readFileSync } = await import("node:fs");
  const installed = JSON.parse(readFileSync(process.argv[2], "utf8"));
  if (JSON.stringify(installed) !== JSON.stringify(DEFAULT_JUDGES)) process.exit(1);
' "$root/opencode/plugins/b-agentic/plugin-auto-mode.mjs" "$dir/b-agentic/auto-mode.json" \
  || fail "auto-mode.json must hold the plugin's default judges"
installed=$(tree "$home")
run "$home" -y
expect_ok "second install"
grep -Fq 'no changes' <<<"$out" || fail "the second run must report no changes: $out"
[ "$(tree "$home")" = "$installed" ] || fail "the second run changed files"
run "$home" -y --uninstall
expect_ok "uninstall"
[ "$(outside)" = "$before" ] || fail "uninstall changed files outside ~/.config/opencode"
[ -z "$(tree "$dir")" ] || fail "uninstall left files: $(tree "$dir")"
[ ! -s "$calls" ] || fail "the installer ran a program it must not: $(cat "$calls")"
echo "opencode install probe passed: fresh, idempotent, uninstall"

# --- the user's rules, policies, servers, and keys ------------------------------------------------------------
home=$(fresh_home merge)
dir="$home/.config/opencode"
mkdir -p "$dir"
cat >"$dir/opencode.json" <<'JSON'
{
  "model": "mine/model",
  "providers": {"mine": {"settings": {"apiKey": "fixture"}}},
  "permissions": [
    {"action": "*", "resource": "*", "effect": "allow"},
    {"action": "shell", "resource": "git push *", "effect": "allow"},
    {"action": "read", "resource": "*", "effect": "deny"},
    {"action": "webfetch", "resource": "*", "effect": "allow"},
    {"action": "mine_tool", "resource": "*", "effect": "allow"}
  ],
  "policies": [{"action": "tool.use", "resource": "shell:mine *", "effect": "deny"}],
  "mcp": {"servers": {
    "mine": {"type": "remote", "url": "https://example.invalid"},
    "context7": {"type": "remote", "url": "https://example.invalid/mine"}
  }}
}
JSON
cp "$dir/opencode.json" "$work/merge-original.json"
run "$home" -y
expect_ok "merge"
grep -Fq "kept your existing MCP server 'context7'" <<<"$err" || fail "a differing user server must be reported: $err"
grep -Fq 'allow-everything' <<<"$err" || fail "the overridden catch-all allow must be reported: $err"
check "$dir/opencode.json" "$rendered" "$work/merge-original.json" <<'PY'
from lib import expect, key, load, sys, verdict

merged, managed, user = (load(path) for path in sys.argv[1:4])
expect(verdict(merged, "shell", "git push origin main") == "ask", "a managed ask must beat a user allow")
expect(verdict(merged, "read", "a.txt") == "deny", "a user deny must stay deny")
expect(verdict(merged, "webfetch", "https://x") == "allow", "a user allow must work where nothing managed asks")
expect(verdict(merged, "mine_tool") == "allow", "a user allow of the user's own tool must work")
expect(verdict(merged, "shell", "frobnicate") == "ask", "the managed catch-all ask must beat the user's catch-all allow")
installed = {key(rule) for rule in merged["permissions"]}
for rule in managed["permissions"]:
    if key(rule) not in installed:  # an optional component that is not selected gets no allow rule
        expect(rule["effect"] == "allow", f"a managed rule is missing: {rule}")
        continue
    action = rule["action"].replace("*", "x")
    resource = rule.get("resource", "*").replace("*", "x")
    if action == "read":
        continue
    expect(verdict(merged, action, resource) == verdict(managed, action, resource), f"managed rule changed: {rule}")
expect(merged["policies"][0] == user["policies"][0], "the user's policies must come first")
expect(merged["policies"][1:] == managed["policies"], "the managed policies must follow")
servers = merged["mcp"]["servers"]
expect(servers["mine"] == user["mcp"]["servers"]["mine"], "a user server changed")
expect(servers["context7"] == user["mcp"]["servers"]["context7"], "a differing user server was replaced")
expect(servers["codegraph"]["codemode"] is False, "a managed server is missing")
expect(merged["model"] == user["model"] and merged["providers"] == user["providers"], "user keys changed")
PY
jq '.permissions += [{"action":"shell","resource":"touch *","effect":"allow"},
  {"action":"shell","resource":"git push --force *","effect":"deny"}]' "$dir/opencode.json" >"$work/edited.json"
cp "$work/edited.json" "$dir/opencode.json"
run "$home" -y
expect_ok "re-sync after a user edit"
check "$dir/opencode.json" <<'PY'
from lib import expect, load, sys, verdict

merged = load(sys.argv[1])
expect(verdict(merged, "shell", "touch a") == "allow", "a rule the user added must work")
expect(verdict(merged, "shell", "git push --force x") == "deny", "a deny the user added must work")
expect(verdict(merged, "shell", "git push origin main") == "ask", "the managed ask must still hold")
PY
run "$home" -y
grep -Fq 'no changes' <<<"$out" || fail "a re-sync with nothing new must report no changes: $out"
run "$home" -y --uninstall
expect_ok "uninstall after a merge"
check "$dir/opencode.json" "$work/edited.json" "$rendered" "$work/merge-original.json" <<'PY'
from lib import expect, key, load, sys

left, _, _, user = (load(path) for path in sys.argv[1:5])
added = [
    {"action": "shell", "resource": "touch *", "effect": "allow"},
    {"action": "shell", "resource": "git push --force *", "effect": "deny"},
]
expect(sorted(map(key, left["permissions"])) == sorted(map(key, user["permissions"] + added)),
       f"uninstall must leave exactly the user's rules: {left['permissions']}")
expect(left["policies"] == user["policies"], "uninstall must leave exactly the user's policies")
expect(left["mcp"] == user["mcp"], "uninstall must leave exactly the user's servers")
expect(left["model"] == user["model"] and left["providers"] == user["providers"], "user keys changed")
PY
[ ! -e "$dir/AGENTS.md" ] || fail "uninstall must remove the AGENTS.md it created"
echo "opencode install probe passed: merge, edit, re-sync, uninstall"

# --- optional components ---------------------------------------------------------------------------------------
home=$(fresh_home optional)
dir="$home/.config/opencode"
run "$home" -y --with=drawio,excalidraw
expect_ok "--with"
{ [ -f "$dir/skills/b-drawio/SKILL.md" ] && [ -f "$dir/commands/b-drawio.md" ]; } || fail "--with must add the skill and command"
[ "$(jq '.mcp.servers | has("drawio")' "$dir/opencode.json")" = true ] || fail "--with must add the server"
run "$home" -y --without=drawio
expect_ok "--without"
{ [ ! -e "$dir/skills/b-drawio" ] && [ ! -e "$dir/commands/b-drawio.md" ]; } || fail "--without must remove the skill and command"
[ "$(jq '.mcp.servers | has("drawio")' "$dir/opencode.json")" = false ] || fail "--without must remove the server"
[ "$(jq '[.permissions[] | select(.effect == "allow" and (.action | startswith("drawio_")))] | length' "$dir/opencode.json")" = 0 ] \
  || fail "--without must remove the component's allow rules"
[ -f "$dir/skills/b-excalidraw/SKILL.md" ] || fail "a recorded choice must be kept"
mkdir -p "$home/.claude/skills/b-drawio"
printf 'claude copy\n' >"$home/.claude/skills/b-drawio/SKILL.md"
run "$home" -y --without=drawio
expect_ok "a skill Claude Code holds"
[ -f "$dir/skills/b-drawio/SKILL.md" ] || fail "a skill under ~/.claude/skills must stay installed for OpenCode"
grep -Fq "optional component 'drawio'" <<<"$err" || fail "the forced component must be reported: $err"
echo "opencode install probe passed: optional components"

# --- refusals happen before any write --------------------------------------------------------------------------
# refused <name> <message>: the HOME tree must be the same after the refused run.
refused() {
  local snapshot
  snapshot=$(tree "$home")
  run "$home" -y
  expect_refused "$1" "$2"
  [ "$(tree "$home")" = "$snapshot" ] || fail "$1 wrote files"
}
home=$(fresh_home comment)
mkdir -p "$home/.config/opencode"
printf '{\n  // mine\n  "model": "a/b"\n}\n' >"$home/.config/opencode/opencode.json"
refused "a commented opencode.json" "Comments and trailing commas are not supported"
home=$(fresh_home jsonc)
mkdir -p "$home/.config/opencode"
printf '{}\n' >"$home/.config/opencode/opencode.jsonc"
refused "an opencode.jsonc" "merging beside it is not supported"
home=$(fresh_home legacy)
mkdir -p "$home/.config/opencode"
printf '{"permission":{"bash":"ask"}}\n' >"$home/.config/opencode/opencode.json"
refused "a legacy permission key" "legacy"
home=$(fresh_home schema1)
mkdir -p "$home/.config/opencode/b-agentic"
printf '{"schema":1,"target":"opencode"}\n' >"$home/.config/opencode/b-agentic/install.json"
refused "a schema-1 manifest" "f80281b7"
home=$(fresh_home link-folder)
mkdir -p "$home/.config/opencode" "$home/elsewhere"
ln -s "$home/elsewhere" "$home/.config/opencode/skills"
refused "a symlinked managed folder" "is a symlink"
home=$(fresh_home link-manifest)
mkdir -p "$home/.config/opencode/b-agentic"
printf '{}\n' >"$home/manifest.json"
ln -s "$home/manifest.json" "$home/.config/opencode/b-agentic/install.json"
refused "a symlinked manifest" "must be a regular file"
home=$(fresh_home xdg)
XDG="$home/other" refused "a relocated XDG_CONFIG_HOME" "XDG_CONFIG_HOME"
echo "opencode install probe passed: refusals"

home=$(fresh_home dotfiles)
dir="$home/.config/opencode"
mkdir -p "$dir" "$home/dotfiles"
printf '{"model":"a/b"}\n' >"$home/dotfiles/opencode.json"
printf 'mine\n' >"$home/dotfiles/AGENTS.md"
ln -s "$home/dotfiles/opencode.json" "$dir/opencode.json"
ln -s "$home/dotfiles/AGENTS.md" "$dir/AGENTS.md"
run "$home" -y
expect_ok "symlinked config files"
{ [ -L "$dir/opencode.json" ] && [ -L "$dir/AGENTS.md" ]; } || fail "a symlinked config file was replaced"
{ [ "$(jq -r .model "$home/dotfiles/opencode.json")" = a/b ] && [ "$(jq '.permissions | length > 0' "$home/dotfiles/opencode.json")" = true ]; } || fail "the symlinked opencode.json was not written through"
{ grep -Fq 'b-agentic:start' "$home/dotfiles/AGENTS.md" && grep -Fq mine "$home/dotfiles/AGENTS.md"; } || fail "the symlinked AGENTS.md was not written through"
echo "opencode install probe passed: symlinked config files"

# --- edited files, --force, and what survives uninstall --------------------------------------------------------
home=$(fresh_home edited)
dir="$home/.config/opencode"
run "$home" -y
expect_ok "install before edits"
{ grep -Fq 'can remove the plugin' <<<"$out" && grep -Fq 'sudo' <<<"$out" && grep -Fq 'as a package' <<<"$out"; } || fail "the output must name the plugin limit, the sudo lock, and its hazard: $out"
printf 'edited\n' >>"$dir/skills/b-flow/SKILL.md"
printf '{"judge":null}\n' >"$dir/b-agentic/auto-mode.json"
run "$home" -y
expect_ok "re-sync over an edited file"
grep -Fq 'pass --force to replace it' <<<"$err" || fail "an edited file must be reported: $err"
grep -q '^edited$' "$dir/skills/b-flow/SKILL.md" || fail "an edited file was replaced without --force"
run "$home" -y --force
expect_ok "--force"
grep -q '^edited$' "$dir/skills/b-flow/SKILL.md" && fail "--force must replace the edited file"
grep -rqx 'edited' "$dir/b-agentic/backups" || fail "--force must back up the edited file"
[ "$(cat "$dir/b-agentic/auto-mode.json")" = '{"judge":null}' ] || fail "auto-mode.json must never be overwritten"
printf '{}\n' >"$dir/b-agentic/run-stats.jsonl"
run "$home" -y --uninstall
expect_ok "uninstall with user files"
{ [ -f "$dir/b-agentic/auto-mode.json" ] && [ -f "$dir/b-agentic/run-stats.jsonl" ]; } || fail "uninstall must keep an edited judge config and the run stats"
{ [ ! -e "$dir/plugins" ] && [ ! -e "$dir/skills" ]; } || fail "uninstall left managed files"
[ -z "$(find "$home" -type f -not -path "$dir/*")" ] || fail "files were written outside ~/.config/opencode"
[ ! -s "$calls" ] || fail "the installer ran a program it must not: $(cat "$calls")"
echo "opencode install probe passed: edited files, --force, uninstall"

echo "opencode install probe passed"
