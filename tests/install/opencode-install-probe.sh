#!/usr/bin/env bash
# Exercise tooling/install/opencode_install.py (through install.sh --runtime=opencode) in sandbox HOME directories.
# Needs python3, git, node, jq, and bun: no network, credentials, OpenCode, or package manager. Every scenario owns a
# private HOME, and logging shims stand in for opencode, rtk, npm, npx, curl, and wget, so the probe proves what the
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
for tool in opencode rtk npm npx curl wget sudo; do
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

# --- what --runtime=all asks of this installer -----------------------------------------------------------------
home=$(fresh_home all-mode)
mkdir -p "$home/.claude/skills/b-drawio"
printf 'claude copy\n' >"$home/.claude/skills/b-drawio/SKILL.md"
env -u XDG_CONFIG_HOME HOME="$home" PYTHONPATH="$root/tooling/install:$work" SOURCE="$root" python3 -B - <<'PY' || fail "the all-mode interface"
import contextlib
import io
import os
from pathlib import Path

import opencode_install
from lib import expect

source = Path(os.environ["SOURCE"])
home = Path(os.environ["HOME"])


def installer(**flags):
    return opencode_install.Installer(
        source, False, False, [], [], opencode_install.Ui(enabled=False), **flags
    )


one = installer()
for chosen in (False, True):
    one.selection = {key: chosen for key in one.components}
    listed, written = one.payload_relatives(), list(one.payload())
    expect(sorted(listed) == sorted(written), f"payload_relatives differs: {set(listed) ^ set(written)}")

os.environ["XDG_CONFIG_HOME"] = str(home / "other")
deferred = installer(defer_guards=True)
expect(deferred.override_error is not None, "a foreign XDG_CONFIG_HOME must be held, not raised")
del os.environ["XDG_CONFIG_HOME"]

forced = installer()
forced.select_components({}, claude_selection={"excalidraw": True}, claude_removes=frozenset({"b-drawio"}))
expect(forced.selection["excalidraw"], "a component Claude Code selects must be installed")
expect(not forced.selection["drawio"], "a skill this run removes from ~/.claude must not force its component")
forced.select_components({})
expect(forced.selection["drawio"], "a skill that stays under ~/.claude must force its component")

destinations, error, _ = one.cross_runtime_destinations(for_uninstall=False, use_current_selection=True)
labels = {label for label, _ in destinations}
expect(error is None, f"destinations: {error}")
expect(
    {"AGENTS.md", "opencode.json", "b-agentic/auto-mode.json", "the install manifest"} <= labels
    and "plugins/b-agentic/index.ts" in labels,
    f"destinations are incomplete: {sorted(labels)}",
)

one.selection = {key: False for key in one.components}
with contextlib.redirect_stdout(io.StringIO()):
    one.install()
before = sorted((str(path), path.read_bytes()) for path in one.dir.rglob("*") if path.is_file())
prepared = installer().prepare_uninstall()
after = sorted((str(path), path.read_bytes()) for path in one.dir.rglob("*") if path.is_file())
expect(prepared is not None and before == after, "prepare_uninstall must change nothing")
last = installer()
last.apply_uninstall(prepared)
expect(not one.manifest_path.exists(), "apply_uninstall must remove what was prepared")
PY
echo "opencode install probe passed: the all-mode interface"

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

# --- the offers, next steps, and boxes, through a stub terminal ------------------------------------------------
# A PATH that holds only what the installer needs, so nothing on this machine's PATH decides a case.
tools="$work/tools"
mkdir -p "$tools"
for tool in bash sh python3 git bun mkdir chmod; do ln -s "$(command -v "$tool")" "$tools/$tool"; done
cat >"$work/drive.py" <<'PY'
import os
import sys

sys.path.insert(0, os.path.join(os.environ["SOURCE"], "tooling", "install"))
import claude_install_ui
import opencode_install
import vendor_tools


class StubUi(claude_install_ui.Ui):
    """A terminal whose answers come from YES, CANCEL, and PROCEED, matched against each question."""

    interactive = property(lambda self: True)

    def __init__(self, stream=None, enabled=True):
        super().__init__(stream, enabled=False)
        self.fancy = True

    def checklist(self, title, options, selected):
        return set(selected)

    def confirm(self, question, default=True, **_):
        print(f"ASKED {question}")
        cancel = os.environ.get("CANCEL")
        if cancel and cancel in question:
            raise KeyboardInterrupt
        if question == "Proceed with installation?":
            return os.environ.get("PROCEED", "yes") == "yes"
        return any(word and word in question for word in os.environ.get("YES", "").split(","))

    def box(self, title, lines, *, tone=None):
        print(f"BOX {title}")
        for line in lines:
            print(f"  | {line}")

    def step(self, *args, **kwargs):
        pass


def offer(runtime, ui):
    print(f"OFFER {runtime}")
    return ["planted vendor warning"], set(os.environ.get("INSTALLED", "").split())


mode, args = sys.argv[1], sys.argv[2:]
if mode == "offer":
    warnings, installed = vendor_tools.offer("opencode", StubUi())
    for warning in warnings:
        print(f"WARNING {warning}")
    print("INSTALLED " + " ".join(sorted(installed)))
    raise SystemExit(0)
if mode == "tty":
    opencode_install.Ui = StubUi
    vendor_tools.offer = offer
elif mode == "stop-install":
    # Stops the run after the judge configuration is written and before opencode.json is.
    original = opencode_install.Installer.apply_config

    def apply_config(self, plan, message):
        if message.startswith("permissions"):
            raise OSError("planted stop")
        original(self, plan, message)

    opencode_install.Installer.apply_config = apply_config
elif mode == "stop-after-config":
    # Stops the run once opencode.json is written, before the plugin and the final manifest are.
    original_config = opencode_install.Installer.apply_config

    def stop_after_config(self, plan, message):
        original_config(self, plan, message)
        if message.startswith("permissions"):
            raise OSError("planted stop")

    opencode_install.Installer.apply_config = stop_after_config
elif mode == "stop-uninstall":

    def remove_file(self, path):
        raise OSError("planted stop")

    opencode_install.Installer.remove_file = remove_file
raise SystemExit(opencode_install.main(["--source", os.environ["SOURCE"], *args]))
PY
# drive <home> <mode> [args...]: the installer with the stubs above; extra settings come from the caller's env.
drive() {
  local home=$1
  shift
  rc=0
  out=$(env -u XDG_CONFIG_HOME -u OPENCODE_CONFIG -u OPENCODE_CONFIG_DIR -u OPENCODE_CONFIG_CONTENT \
    HOME="$home" PATH="${TOOL_PATH:-$tools}" SOURCE="${SOURCE:-$root}" \
    "$tools/python3" -I -B "$work/drive.py" "$@" 2>"$work/stderr") || rc=$?
  err=$(cat "$work/stderr")
}
has() { grep -Fq -- "$1" <<<"$out" || fail "$2: expected '$1' in: $out $err"; }
lacks() { if grep -Fq -- "$1" <<<"$out"; then fail "$2: '$1' must not appear: $out"; fi; }

# --- follow-ups: the auto mode rules are executed policy, and an interrupted judge config stays owned ----------
home=$(fresh_home rules)
dir="$home/.config/opencode"
run "$home" -y
expect_ok "install before a rules edit"
printf '{}\n' >"$dir/b-agentic/auto-mode-rules.json"
refused "an edited auto mode rules file" "was edited since install"
run "$home" -y --force
expect_ok "--force over an edited rules file"
grep -rqx '{}' "$dir/b-agentic/backups" || fail "--force must back up the edited rules file"
home=$(fresh_home rules-unmanaged)
mkdir -p "$home/.config/opencode/b-agentic"
printf '{}\n' >"$home/.config/opencode/b-agentic/auto-mode-rules.json"
refused "an unmanaged auto mode rules file" "was not installed by b-agentic"

home=$(fresh_home interrupted-judges)
dir="$home/.config/opencode"
drive "$home" stop-install -y
[ "$rc" -ne 0 ] || fail "the planted stop must fail the install: $out"
{ [ -f "$dir/b-agentic/auto-mode.json" ] && [ ! -e "$dir/opencode.json" ]; } || fail "the run must stop after the judge config"
run "$home" -y --uninstall
expect_ok "uninstall after a stopped install"
[ ! -e "$dir/b-agentic/auto-mode.json" ] || fail "uninstall must remove the judge config the stopped run wrote"
drive "$home" stop-install -y
run "$home" -y
expect_ok "retry after a stopped install"
check "$dir/b-agentic/install.json" "$dir/b-agentic/auto-mode.json" <<'PY'
import hashlib

from lib import expect, load, sys

digest = hashlib.sha256(open(sys.argv[2], "rb").read()).hexdigest()
expect(load(sys.argv[1])["auto_mode_sha256"] == digest, "the retry must own the judge config the stopped run wrote")
PY
echo "opencode install probe passed: auto mode rules and interrupted judge config"

# --- the subagent depth: set only when the user has none, recorded, and removed only while it is ours -----------
# Every case reports its own failure. The groups share nothing, so they run at the same time.
depth_failed=0
depth_fail() {
  echo "opencode install probe failed: subagent depth: $*" >&2
  depth_failed=1
}
# depth_home <name> [experimental JSON]: a home whose opencode.json holds that value, or no file at all.
depth_home() {
  home=$(fresh_home "depth-$1")
  dir="$home/.config/opencode"
  config="$dir/opencode.json"
  manifest="$dir/b-agentic/install.json"
  if [ $# -gt 1 ]; then
    mkdir -p "$dir"
    printf '{"model":"a/b","experimental":%s}\n' "$2" >"$config"
  fi
}
# depth_is <expected JSON or null> <case>: the whole experimental value, types included.
depth_is() {
  local actual
  actual=$(jq -cS '.experimental' "$config" 2>/dev/null) || actual="no readable config"
  [ "$actual" = "$1" ] || depth_fail "$2: expected experimental $1, got $actual"
}
# depth_owned <expected JSON> <case>: what the manifest records as b-agentic's.
depth_owned() {
  local actual
  actual=$(jq -c '.experimental' "$manifest" 2>/dev/null) || actual="no readable manifest"
  [ "$actual" = "$1" ] || depth_fail "$2: expected the manifest to record $1, got $actual"
}
depth_run() { # CASE [args...]
  local label=$1
  shift
  run "$home" -y "$@"
  expect_ok "subagent depth: $label"
}

depth_installs() {
  depth_home clean
  depth_run "a dry run" --dry-run
  [ -z "$(find "$home" -mindepth 1)" ] || depth_fail "a dry run wrote files"
  depth_run "a clean install"
  depth_is '{"subagent_depth":1}' "a clean install"
  depth_owned '{"subagent_depth":1}' "a clean install"
  depth_run "a second install"
  grep -Fq 'no changes' <<<"$out" || depth_fail "a second install must report no changes: $out"
  depth_run "uninstall after a clean install" --uninstall
  [ ! -e "$config" ] || depth_fail "uninstall must remove the config it created: $(cat "$config")"

  depth_home upgrade
  depth_run "the install to upgrade"
  jq 'del(.experimental)' "$config" >"$work/depth.json" && cp "$work/depth.json" "$config"
  jq 'del(.experimental, .created.experimental)' "$manifest" >"$work/depth.json" && cp "$work/depth.json" "$manifest"
  depth_run "an upgrade"
  depth_is '{"subagent_depth":1}' "an install made before the value existed"
  depth_owned '{"subagent_depth":1}' "an install made before the value existed"

  depth_home linked
  mkdir -p "$dir" "$home/dotfiles"
  printf '{"model":"a/b"}\n' >"$home/dotfiles/opencode.json"
  ln -s "$home/dotfiles/opencode.json" "$config"
  depth_run "a symlinked config"
  [ -L "$config" ] || depth_fail "a symlinked config was replaced"
  depth_is '{"subagent_depth":1}' "a symlinked config"
  depth_run "uninstall from a symlinked config" --uninstall
  depth_is null "uninstall from a symlinked config"
}
depth_user_values() {
  # The user's own value stays through installs, --force, and an uninstall; only another depth warns.
  for value in 3 0 1 true; do
    depth_home "user-$value" "{\"subagent_depth\":$value,\"todo\":true}"
    for flag in "" --force; do
      # shellcheck disable=SC2086 # an empty value is no argument
      depth_run "a user value of $value $flag" $flag
      depth_is "{\"subagent_depth\":$value,\"todo\":true}" "a user value of $value $flag"
      depth_owned '{}' "a user value of $value $flag"
      if [ "$value" = 1 ]; then
        if grep -Fq 'subagent_depth' <<<"$err"; then depth_fail "a user value of 1 must not warn: $err"; fi
      else
        grep -Fq "kept your experimental.subagent_depth $value instead of b-agentic's 1" <<<"$err" || depth_fail "a user value of $value must warn: $err"
      fi
    done
    depth_run "uninstall with a user value of $value" --uninstall
    depth_is "{\"subagent_depth\":$value,\"todo\":true}" "uninstall with a user value of $value"
  done
}
depth_edits() {
  depth_home others '{"todo":true}'
  depth_run "other experimental keys"
  depth_is '{"subagent_depth":1,"todo":true}' "other experimental keys"
  depth_run "uninstall beside other experimental keys" --uninstall
  depth_is '{"todo":true}' "uninstall beside other experimental keys"
  depth_home empty '{}'
  depth_run "an empty experimental object of the user's"
  depth_is '{"subagent_depth":1}' "an empty experimental object of the user's"
  depth_run "uninstall from the user's empty object" --uninstall
  depth_is '{}' "uninstall from the user's empty object"

  depth_home changed
  depth_run "the install before a user change"
  jq '.experimental.subagent_depth = 2' "$config" >"$work/depth.json" && cp "$work/depth.json" "$config"
  depth_run "uninstall after a user change" --uninstall
  depth_is '{"subagent_depth":2}' "uninstall after a user change"
  depth_home changed-sync
  depth_run "the install before a user change and a sync"
  jq '.experimental.subagent_depth = 2' "$config" >"$work/depth.json" && cp "$work/depth.json" "$config"
  depth_run "a sync after a user change"
  depth_is '{"subagent_depth":2}' "a sync after a user change"
  depth_owned '{}' "a sync after a user change"
  jq '.experimental.subagent_depth = 1' "$config" >"$work/depth.json" && cp "$work/depth.json" "$config"
  depth_run "uninstall after the user took the value over" --uninstall
  depth_is '{"subagent_depth":1}' "uninstall after the user took the value over"
  depth_home replaced
  depth_run "the install before the user replaces the object"
  jq '.experimental = {}' "$config" >"$work/depth.json" && cp "$work/depth.json" "$config"
  depth_run "a sync after the user emptied the object"
  depth_run "uninstall after the user emptied the object" --uninstall
  depth_is '{}' "uninstall after the user emptied the object"
}
depth_interrupted() {
  # A run that stopped once opencode.json was written: uninstall removes the value, and a retry owns it.
  depth_home stopped
  drive "$home" stop-after-config -y
  [ "$rc" -ne 0 ] || depth_fail "the planted stop must fail the install: $out"
  depth_is '{"subagent_depth":1}' "an install stopped after opencode.json"
  depth_run "uninstall after a stopped install" --uninstall
  [ ! -e "$config" ] || depth_fail "uninstall must remove what the stopped run wrote: $(cat "$config")"
  drive "$home" stop-after-config -y
  depth_run "a retry after a stopped install"
  depth_owned '{"subagent_depth":1}' "a retry after a stopped install"
  depth_run "uninstall after the retry" --uninstall
  [ ! -e "$config" ] || depth_fail "uninstall after the retry left the config: $(cat "$config")"

  for value in '[]' 'null' '"x"'; do
    depth_home refused "$value"
    snapshot=$(tree "$home")
    run "$home" -y
    { [ "$rc" -ne 0 ] && grep -Fq 'experimental must be an object' <<<"$err"; } || depth_fail "an experimental value of $value must be refused: $err"
    [ "$(tree "$home")" = "$snapshot" ] || depth_fail "a refused experimental value of $value wrote files"
  done
  depth_home manifest-shape
  depth_run "the install before a damaged manifest"
  jq '.experimental = []' "$manifest" >"$work/depth.json" && cp "$work/depth.json" "$manifest"
  run "$home" -y
  { [ "$rc" -ne 0 ] && grep -Fq 'experimental must be an object' <<<"$err"; } || depth_fail "a damaged manifest must be refused: $err"
}
# depth_group <name>: one group in its own $work, where run and drive keep their output files.
depth_group() {
  local work="$work/depth-$1"
  mkdir -p "$work"
  cp "$work/../drive.py" "$work/"
  "depth_$1"
  return "$depth_failed"
}
depth_groups=(installs user_values edits interrupted)
depth_pids=()
for group in "${depth_groups[@]}"; do
  depth_group "$group" >"$work/depth-$group.log" 2>&1 &
  depth_pids+=($!)
done
for index in "${!depth_pids[@]}"; do
  wait "${depth_pids[index]}" || depth_failed=1
  cat "$work/depth-${depth_groups[index]}.log" >&2
done
[ "$depth_failed" -eq 0 ] || exit 1
echo "opencode install probe passed: subagent depth"

offers="$work/offers"
mkdir -p "$offers"
offer_log="$work/offer-calls.log"
for tool in "$tools"/*; do ln -s "$(readlink "$tool")" "$offers/$(basename "$tool")"; done
# The curl shim prints the script the vendor command pipes into a shell; only OpenCode's creates its binary.
cat >"$offers/curl" <<SH
#!/bin/sh
echo "curl \$*" >>"$offer_log"
case "\$*" in
  *opencode.ai*) echo 'mkdir -p "\$HOME/.opencode/bin"; printf "#!/bin/sh\\n" >"\$HOME/.opencode/bin/opencode"; chmod +x "\$HOME/.opencode/bin/opencode"' ;;
esac
SH
chmod +x "$offers/curl"
home=$(fresh_home offer-missing)
: >"$offer_log"
TOOL_PATH="$offers" drive "$home" offer
expect_ok "offer with every tool missing"
[ "$(grep '^ASKED ' <<<"$out")" = "ASKED Install opencode (curl -fsSL https://opencode.ai/v2/install | bash)?
ASKED Install rtk (curl -fsSL https://raw.githubusercontent.com/rtk-ai/rtk/refs/heads/master/install.sh | sh)?
ASKED Install codegraph (curl -fsSL https://raw.githubusercontent.com/colbymchenry/codegraph/main/install.sh | sh)?
ASKED Install herdr-app (curl -fsSL https://releases.herdr.dev/app/install.sh | sh)?" ] || fail "the offers or their order differ: $out"
[ ! -s "$offer_log" ] || fail "a declined offer must run nothing: $(cat "$offer_log")"
YES="Install opencode" TOOL_PATH="$offers" drive "$home" offer
has 'INSTALLED opencode' "an accepted OpenCode install"
has "installed opencode into $home/.opencode/bin, which is not on PATH" "an install off PATH"
[ "$(cat "$offer_log")" = 'curl -fsSL https://opencode.ai/v2/install' ] || fail "only the accepted command may run: $(cat "$offer_log")"
TOOL_PATH="$offers" drive "$home" offer
lacks 'Install opencode' "opencode found in ~/.opencode/bin"

# shellcheck disable=SC2016 # The shim expands these when it runs.
printf '#!/bin/sh\necho "rtk $*" >>"%s"\nexit "${RTK_RC:-0}"\n' "$offer_log" >"$offers/rtk"
printf '#!/bin/sh\n' >"$offers/herdr-app"
chmod +x "$offers/rtk" "$offers/herdr-app"
home=$(fresh_home offer-rtk)
mkdir -p "$home/.config/herdr-app"
: >"$offer_log"
YES="RTK OpenCode plugin" TOOL_PATH="$offers" drive "$home" offer
expect_ok "offer the RTK plugin"
[ "$(grep '^ASKED ' <<<"$out" | sed 's/ (.*//')" = "ASKED Install opencode
ASKED Install codegraph
ASKED Configure RTK OpenCode plugin
ASKED Install or update herdr-mods" ] || fail "the RTK question must sit between the tools and herdr-mods: $out"
has 'ASKED Configure RTK OpenCode plugin (rtk init -g --opencode --hook-only --no-patch)?' "the RTK question"
has 'INSTALLED rtk-opencode-plugin' "an accepted RTK plugin"
[ "$(cat "$offer_log")" = 'rtk init -g --opencode --hook-only --no-patch' ] || fail "the RTK command differs: $(cat "$offer_log")"
RTK_RC=3 YES="RTK OpenCode plugin" TOOL_PATH="$offers" drive "$home" offer
expect_ok "a failing RTK plugin"
has 'WARNING rtk OpenCode plugin init exited with status 3' "a failing RTK plugin"
CANCEL="RTK OpenCode plugin" TOOL_PATH="$offers" drive "$home" offer
expect_ok "a cancelled RTK plugin"
has 'WARNING rtk OpenCode plugin init cancelled' "a cancelled RTK plugin"
mkdir -p "$home/.config/opencode/plugins"
: >"$offer_log"
printf 'mine\n' >"$home/.config/opencode/plugins/rtk.ts"
YES="RTK OpenCode plugin" TOOL_PATH="$offers" drive "$home" offer
lacks 'RTK OpenCode plugin' "a plugin file already there"
ln -sfn "$home/nowhere" "$home/.config/opencode/plugins/rtk.ts"
YES="RTK OpenCode plugin" TOOL_PATH="$offers" drive "$home" offer
lacks 'RTK OpenCode plugin' "a dangling link at the plugin path"
[ ! -s "$offer_log" ] || fail "nothing may run when the plugin path is taken: $(cat "$offer_log")"
echo "opencode install probe passed: vendor offers and the RTK plugin"

home=$(fresh_home boxes)
drive "$home" tty
expect_ok "an interactive install"
# shellcheck disable=SC2016 # The last text is printed with these names unexpanded.
for text in 'BOX Installation Summary' 'AGENTS.md block written' 'opencode.json merged' 'b-agentic/auto-mode.json created' \
  'BOX Installed' 'BOX Warnings' 'BOX Next steps' 'planted vendor warning' 'opencode is not on PATH' \
  'export PATH="$PATH:$HOME/.config/opencode/b-agentic/bin"'; do
  has "$text" "an interactive install"
done
[ "$(grep -c '^OFFER opencode$' <<<"$out")" = 1 ] || fail "an interactive install must offer once: $out"
[ "$(grep -n -m1 'BOX Installation Summary' <<<"$out" | cut -d: -f1)" -lt "$(grep -n -m1 '^OFFER' <<<"$out" | cut -d: -f1)" ] \
  || fail "the offers come after the sync: $out"
INSTALLED=opencode drive "$home" tty
lacks 'opencode is not on PATH' "a warning about a tool the offers installed"
for flag in --dry-run --uninstall; do
  drive "$home" tty "$flag"
  expect_ok "$flag on a terminal"
  lacks 'OFFER' "$flag"
done
home=$(fresh_home declined)
PROCEED=no drive "$home" tty
[ "$rc" -ne 0 ] || fail "a declined install must fail: $out"
lacks 'OFFER' "a declined install"
: >"$calls"
home=$(fresh_home skip-modes)
for flags in "" -y --dry-run --uninstall; do
  # shellcheck disable=SC2086 # an empty value is no argument
  run "$home" $flags
  expect_ok "a non-terminal run with '$flags'"
  if grep -Fq '[y/N]' <<<"$out$err"; then fail "a non-terminal run with '$flags' asked: $out"; fi
done
[ ! -s "$calls" ] || fail "a run without a terminal ran a program: $(cat "$calls")"
home=$(fresh_home next-steps)
drive "$home" plain -y
expect_ok "next steps with no tools"
# shellcheck disable=SC2016 # Printed with these names unexpanded.
has 'export PATH="$PATH:$HOME/.config/opencode/b-agentic/bin"' "the helper PATH line"
has 'Tools not found on PATH (install them to enable the affected workflows): node, rtk, codegraph, bunx' "the missing tools"
has 'Search tools not found on PATH: rg, fd' "the search tools"
TOOL_PATH="$tools:$home/.config/opencode/b-agentic/bin" drive "$home" plain -y
lacks 'export PATH=' "a helper folder already on PATH"
echo "opencode install probe passed: next steps, boxes, and skip modes"

# --- the kit version: counted from git, all four fields or none (ADR-036) ---------------------------------------
# copy_source <dest>: a private copy of the tracked and untracked source tree.
copy_source() {
  mkdir -p "$1"
  (cd "$root" && git ls-files -co --exclude-standard -z | while IFS= read -r -d '' file; do if [[ -e "$file" || -L "$file" ]]; then printf '%s\0' "$file"; fi; done | tar --null -T - -cf -) >"$work/source.tar"
  tar -xf "$work/source.tar" -C "$1"
}
kit_src="$work/kit-src"
kit_git() { git -C "$kit_src" -c user.name=probe -c user.email=probe@example.invalid -c commit.gpgsign=false -c core.hooksPath=/dev/null "$@"; }
kit_commit_change() {
  printf '\n' >>"$kit_src/$1"
  kit_git add -A
  kit_git commit -q -m "change $1"
}
kit_fields() { jq -c '[.kit_seq, .kit_date, .kit_commit, .kit_dirty]' "$kit_manifest"; }
kit_absent() { jq -e '[has("kit_seq", "kit_date", "kit_commit", "kit_dirty")] | any | not' "$kit_manifest" >/dev/null || fail "$1: no kit field may be recorded: $(cat "$kit_manifest")"; }
# kit_run [args...]: install from the private copy.
kit_run() {
  SOURCE="$kit_src" drive "$home" plain "$@"
  expect_ok "install from the git copy"
}
copy_source "$kit_src"
git -C "$kit_src" init -q
kit_git add -A
kit_git commit -q -m base
home=$(fresh_home kit)
dir="$home/.config/opencode"
kit_manifest="$dir/b-agentic/install.json"
kit_run -y --dry-run
[ ! -e "$kit_manifest" ] || fail "a dry run must write no manifest"
kit_run -y
base_fields=$(kit_fields)
jq -e --arg head "$(kit_git rev-parse HEAD)" '.kit_seq == 1 and .kit_commit == $head and .kit_dirty == false and (.kit_date | test("^[0-9]{4}-[0-9]{2}-[0-9]{2}$"))' "$kit_manifest" >/dev/null || fail "the clean copy's version: $base_fields"
for other in REFERENCE.md opencode/plugins/README.md claude/agents/b-worker.md claude/configs/settings.template.json; do
  kit_commit_change "$other"
  kit_run -y
  [ "$(kit_fields)" = "$base_fields" ] || fail "a commit to $other must not change the OpenCode version: $(kit_fields)"
done
kit_commit_change opencode/plugins/b-agentic/index.ts
kit_run -y
jq -e --arg head "$(kit_git rev-parse HEAD)" '.kit_seq == 2 and .kit_commit == $head and .kit_dirty == false' "$kit_manifest" >/dev/null || fail "a plugin commit must count once: $(kit_fields)"
clean_fields=$(kit_fields)
printf 'mine\n' >>"$dir/skills/b-flow/SKILL.md"
kit_run -y
[ "$(kit_fields)" = "$(jq -c '.[3] = true' <<<"$clean_fields")" ] || fail "kept user content must set kit_dirty: $(kit_fields)"
kit_run -y --force
[ "$(kit_fields)" = "$clean_fields" ] || fail "--force restores a clean version: $(kit_fields)"
SOURCE="$kit_src" drive "$home" stop-uninstall -y --uninstall
[ "$rc" -ne 0 ] || fail "the planted stop must fail the uninstall: $out"
kit_absent "an interrupted uninstall"
kit_run -y
rm "$dir/b-agentic/auto-mode.json" "$dir/opencode.json"
SOURCE="$kit_src" drive "$home" stop-install -y
[ "$rc" -ne 0 ] || fail "the planted stop must fail the install: $out"
kit_absent "an interrupted install"
echo "opencode install probe passed: kit version"

echo "opencode install probe passed"
