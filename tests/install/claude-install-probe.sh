#!/usr/bin/env bash
# Exercise tooling/install/claude_install.py (through install.sh) in sandbox HOME
# directories. Needs only python3, git, and jq: no network, credentials, or Claude
# Code. Every scenario owns a private HOME, so nothing outside the
# throwaway work directory is read or written.
set -euo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
# A developer's Herdr settings must not reach the Herdr prompts under test (ADR-051).
unset HERDR_APP_HOME HERDR_MODS_REF HERDR_MODS_SRC
work=$(mktemp -d)
trap 'chmod -R u+rwX "$work" 2>/dev/null; rm -rf "$work"' EXIT

fail() {
  echo "install probe failed: $*" >&2
  exit 1
}

# The managed hooks and status line run with Bun (ADR-018), so the installer needs a real bun on PATH.
command -v bun >/dev/null 2>&1 || fail "this probe needs bun on PATH (the installer refuses without it)"

# fresh_home <name>: a sandbox HOME with a frozen Pi tree that must never change.
fresh_home() {
  local home="$work/$1"
  mkdir -p "$home/.pi/agent/skills/b-plan"
  printf 'frozen pi skill\n' >"$home/.pi/agent/skills/b-plan/SKILL.md"
  printf '{"pi":true}\n' >"$home/.pi/agent/settings.json"
  printf '%s' "$home"
}
# tree <dir> [exclude-backups]: sorted `sha256  relative-path` list, symlinks included.
tree() {
  # shellcheck disable=SC2016 # The inner script runs in sh and expands its own variables.
  (cd "$1" && find . \( -type f -o -type l \) -not -path './.claude/b-agentic/backups/*' -print0 \
    | sort -z | xargs -0 -r sh -c 'for f; do if [ -L "$f" ]; then printf "link %s -> %s\n" "$f" "$(readlink "$f")"; else printf "%s  %s\n" "$(sha256sum "$f" | cut -d" " -f1)" "$f"; fi; done' _)
}
# run <home> [args...]: stdout to $out, stderr to $err, exit code to $rc.
out="" err="" rc=0
run() {
  local home=$1
  shift
  rc=0
  out=$(env -u CLAUDE_CONFIG_DIR -u B_AGENTIC_CLAUDE_DIR -u B_AGENTIC_CLICKUP_MCP HOME="$home" bash "$root/install.sh" "$@" 2>"$work/stderr") || rc=$?
  err=$(cat "$work/stderr")
}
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
  out=$(env -u CLAUDE_CONFIG_DIR -u B_AGENTIC_CLAUDE_DIR -u B_AGENTIC_CLICKUP_MCP HOME="$home" bash "$source/install.sh" "$@" 2>"$work/stderr") || rc=$?
  err=$(cat "$work/stderr")
}
# runenv <home> <NAME=value> [args...]: like run, with one extra environment assignment.
runenv() {
  local home=$1 assignment=$2
  shift 2
  rc=0
  out=$(env -u CLAUDE_CONFIG_DIR -u B_AGENTIC_CLAUDE_DIR -u B_AGENTIC_CLICKUP_MCP HOME="$home" "$assignment" bash "$root/install.sh" "$@" 2>"$work/stderr") || rc=$?
  err=$(cat "$work/stderr")
}
expect_ok() { [ "$rc" = 0 ] || fail "$1 (exit $rc: $err $out)"; }
expect_refused() { [ "$rc" = 1 ] || fail "$1 (exit $rc, expected 1: $err $out)"; }

pi_before=""
# Optional components are never part of a default install: skills and servers they own are excluded.
skills_expected=$(jq -r '(.skills | length) - ([.optional_components[].skills[]] | length)' "$root/skills/registry.yaml")

# --- fresh install -------------------------------------------------------------
home=$(fresh_home fresh)
pi_before=$(tree "$home/.pi")
run "$home"
expect_ok "fresh install"
claude="$home/.claude"
[ "$(find "$claude/skills" -name SKILL.md | wc -l | tr -d ' ')" = "$skills_expected" ] || fail "skill count"
[ "$(find "$claude/agents" -name 'b-*.md' | wc -l | tr -d ' ')" = 6 ] || fail "agent count (five specialists and the b-worker writer)"
[ -f "$claude/agents/b-reviewer.md" ] || fail "the b-reviewer specialist must be installed"
[ -f "$claude/agents/b-worker.md" ] || fail "the b-worker writer profile must be installed"
cmp -s "$root/claude/agents/b-worker.md" "$claude/agents/b-worker.md" || fail "the installed b-worker profile differs from the source"
for file in bin/b-state bin/b-run bin/b-snapshot bin/b-candidate-snapshot.mjs bin/b-protected.mjs bin/b-statusline.mjs bin/b-state.mjs bin/b_run.py bin/b_run_lib.py bin/b_codegraph_worker.py references/artifacts.yaml hooks/b-run-context.mjs hooks/b-path-guard.mjs hooks/b-alexandria-guard.mjs hooks/b-verify-gate.mjs hooks/b-spec-context.mjs hooks/b-helper-path.mjs hooks/b-shell-context.mjs hooks/b-codegraph-session.mjs references/kernel.template.md references/mcp_operations.yaml references/capabilities.yaml; do
  [ -f "$claude/b-agentic/$file" ] || fail "missing b-agentic/$file"
done
for module in "$root"/claude/bin/b-state-*.mjs; do
  [ -f "$claude/b-agentic/bin/$(basename "$module")" ] || fail "missing b-agentic/bin/$(basename "$module")"
done
cmp -s "$root/skills/b-plan/SKILL.md" "$claude/skills/b-plan/SKILL.md" || fail "skill content differs from source"
# The run CLI's bytecode (ADR-040): installed for this Python, recorded as ours, and what the installed CLI loads.
cli_pyc="b-agentic/bin/__pycache__/b_run_lib.$(python3 -I -c 'import sys; print(sys.implementation.cache_tag)').pyc"
[ -f "$claude/$cli_pyc" ] || fail "missing $cli_pyc"
[ "$(jq -r --arg f "$cli_pyc" '.files[$f] // ""' "$claude/b-agentic/install.json")" = "$(sha256sum "$claude/$cli_pyc" | cut -d' ' -f1)" ] \
  || fail "install.json must record the CLI bytecode"
grep -q '^# code object from .*__pycache__/b_run_lib.*\.pyc' <<<"$(HOME="$home" python3 -I -B -v "$claude/b-agentic/bin/b_run.py" schema spec 2>&1 >/dev/null)" \
  || fail "the installed CLI must load its installed bytecode"
grep -Fq '<!-- b-agentic:start -->' "$claude/CLAUDE.md" || fail "kernel block missing"
grep -Fq 'Claude Code Workflow Kernel' "$claude/CLAUDE.md" || fail "kernel text missing"
[ "$(jq -r '.permissions.deny | index("Bash(git pull *)") != null' "$claude/settings.json")" = true ] || fail "deny rule missing"
[ "$(jq -r '.permissions.deny | index("Bash(git push *)") == null' "$claude/settings.json")" = true ] || fail "plain git push must not be denied"
[ "$(jq -r '.permissions.ask | index("Bash(git push *)") != null' "$claude/settings.json")" = true ] || fail "git push ask rule missing"
[ "$(jq -r '.permissions.ask | index("Bash(gh pr create *)") != null' "$claude/settings.json")" = true ] || fail "gh pr create ask rule missing"
[ "$(jq -r '.permissions.deny | index("Bash(git push * --force*)") != null' "$claude/settings.json")" = true ] || fail "force push deny rule missing"
[ "$(jq -r '.permissions.deny | index("Bash(gh pr merge *)") != null' "$claude/settings.json")" = true ] || fail "gh pr merge deny rule missing"
[ "$(jq -r '.permissions.allow | index("mcp__codegraph__codegraph_explore") != null' "$claude/settings.json")" = true ] || fail "allow rule missing"
[ "$(jq -r '.hooks.Stop | length' "$claude/settings.json")" = 1 ] || fail "Stop hook missing"
[ "$(jq -r '.hooks.PreToolUse | length' "$claude/settings.json")" = 2 ] || fail "PreToolUse hooks missing"
# One group per matcher: the installer puts the run context and helper path hooks in the same group.
[ "$(jq -r '.hooks.SessionStart | length' "$claude/settings.json")" = 2 ] || fail "SessionStart hooks missing"
jq -e '[.hooks.SessionStart[].hooks[].command | select(test("^/[^ ]*bun --no-env-file --config=/dev/null \"\\$HOME/[.]claude/b-agentic/hooks/b-helper-path[.]mjs\"$"))] | length == 1' "$claude/settings.json" >/dev/null \
  || fail "the helper path hook must run the long form with an absolute bun"
[ "$(jq -r '[.hooks.SessionStart[] | select(.hooks[].command | contains("b-helper-path.mjs")) | .matcher] | .[0]' "$claude/settings.json")" = 'startup|resume|clear|compact' ] || fail "the helper path hook matcher"
[ "$(jq -r '[.hooks.SessionStart[].hooks[] | select(.command | contains("b-helper-path.mjs"))] | length' "$claude/settings.json")" = 1 ] || fail "the helper path hook must run exactly once"
[ "$(jq -r '[.hooks.SessionStart[] | select(.hooks[].command | contains("b-spec-context.mjs")) | .matcher] | .[0]' "$claude/settings.json")" = compact ] || fail "the spec context hook must match only compact"
[ "$(jq -r '[.hooks.SessionStart[] | select(.hooks[].command | contains("b-run-context.mjs")) | .matcher] | .[0]' "$claude/settings.json")" = 'startup|resume|clear|compact' ] || fail "the run context hook matcher"
[ "$(jq -r '[.hooks.SessionStart[].hooks[] | select(.command | contains("b-run-context.mjs"))] | length' "$claude/settings.json")" = 1 ] || fail "the run context hook must run exactly once"
[ "$(jq -r '[.hooks.SessionStart[].hooks[] | select(.command | contains("b-spec-context.mjs"))] | length' "$claude/settings.json")" = 1 ] || fail "the spec context hook must run exactly once"
jq -e '[.hooks.SessionStart[].hooks[].command | select(test("^/[^ ]*bun --no-env-file --config=/dev/null \"\\$HOME/[.]claude/b-agentic/hooks/b-shell-context[.]mjs\"$"))] | length == 1' "$claude/settings.json" >/dev/null \
  || fail "the shell context hook must run the long form with an absolute bun"
[ "$(jq -r '[.hooks.SessionStart[] | select(.hooks[].command | contains("b-shell-context.mjs")) | .matcher] | .[0]' "$claude/settings.json")" = 'startup|resume|clear|compact' ] || fail "the shell context hook matcher"
[ "$(jq -r '[.hooks.SessionStart[].hooks[] | select(.command | contains("b-shell-context.mjs"))] | length' "$claude/settings.json")" = 1 ] || fail "the shell context hook must run exactly once"
jq -e '[.hooks.SessionStart[].hooks[].command | select(test("^/[^ ]*bun --no-env-file --config=/dev/null \"\\$HOME/[.]claude/b-agentic/hooks/b-codegraph-session[.]mjs\"$"))] | length == 1' "$claude/settings.json" >/dev/null \
  || fail "the codegraph session hook must run the long form with an absolute bun"
[ "$(jq -r '[.hooks.SessionStart[] | select(.hooks[].command | contains("b-codegraph-session.mjs")) | .matcher] | .[0]' "$claude/settings.json")" = 'startup|resume|clear|compact' ] || fail "the codegraph session hook matcher"
[ "$(jq -r '[.hooks.SessionStart[].hooks[] | select(.command | contains("b-codegraph-session.mjs"))] | length' "$claude/settings.json")" = 1 ] || fail "the codegraph session hook must run exactly once"
[ "$(jq -r '[.hooks.SessionStart[].hooks[] | select(.onFailure != null)] | length' "$claude/settings.json")" = 0 ] || fail "the spec context hook must fail open (no onFailure)"
[ "$(jq -r '.statusLine.command | contains("b-agentic/bin/b-statusline.mjs")' "$claude/settings.json")" = true ] || fail "status line missing"
[ "$(jq -r '[.hooks.PreToolUse[] | select(.matcher == "mcp__firecrawl__firecrawl_scrape") | .hooks[] | select(.command | contains("b-alexandria-guard.mjs")) | select(.onFailure == "block")] | length' "$claude/settings.json")" = 1 ] || fail "the scrape alexandria guard must run exactly once and fail closed"
[ "$(jq -r '.mcpServers | keys | length' "$home/.claude.json")" = 6 ] || fail "base MCP servers: $(jq -c '.mcpServers | keys' "$home/.claude.json")"
for server in drawio notion playwright_ext; do
  [ "$(jq -r --arg s "$server" '.mcpServers | has($s)' "$home/.claude.json")" = false ] || fail "optional MCP server $server must not be installed by default"
done
if jq -e '[.permissions.allow[]] | map(select(test("^mcp__(drawio|notion|playwright_ext)__"))) | length > 0' "$claude/settings.json" >/dev/null; then fail "optional component allow rules must not be installed by default"; fi
[ "$(jq -r '.permissions.ask | index("mcp__drawio__open_drawio_xml") != null' "$claude/settings.json")" = true ] || fail "ask rules of optional servers must stay so a configured server still prompts"
[ "$(jq -r '.permissions.ask | index("mcp__notion__notion-calendar-list-events") != null' "$claude/settings.json")" = true ] || fail "notion ask rules must stay so a configured server still prompts"
[ "$(jq -c '[.permissions.ask[] | select(startswith("Skill("))] | sort' "$claude/settings.json")" = "$(jq -c '[.servers | keys[] | "Skill(mcp__\(.)__*)"] | sort' "$root/references/mcp_operations.yaml")" ] \
  || fail "a default install must ask for the skills of every managed MCP server: $(jq -c '[.permissions.ask[] | select(startswith("Skill("))]' "$claude/settings.json")"
[ ! -e "$claude/skills/b-drawio" ] || fail "the optional b-drawio skill must not be installed by default"
if grep -Fq "\`b-drawio\`" "$claude/CLAUDE.md"; then fail "the kernel must not route to the uninstalled b-drawio"; fi
[ "$(jq -c .optional_components "$claude/b-agentic/install.json")" = '{"drawio":false,"notion":false,"playwright-ext":false}' ] || fail "default selection must be recorded as all off"
[ "$(jq -r '.mcpServers | has("clickup")' "$home/.claude.json")" = false ] || fail "ClickUp must not be installed"
[ "$(jq -r .target "$claude/b-agentic/install.json")" = claude ] || fail "manifest target"
if grep -Fiq 'codex' <<<"$out"; then fail "the next steps must not name Codex: $out"; fi
[ "$pi_before" = "$(tree "$home/.pi")" ] || fail "install changed the Pi tree"
echo "install probe passed: fresh"

# --- idempotent re-run ------------------------------------------------------------
before=$(tree "$home")
run "$home"
expect_ok "second install"
[ "$before" = "$(tree "$home")" ] || fail "a re-run changed files"
grep -Fq 'no changes' <<<"$out" || grep -Fq 'unchanged' <<<"$out" || fail "re-run should report nothing to do: $out"
run "$home" --dry-run
expect_ok "dry-run"
grep -Fq '[dry-run]' <<<"$out" || fail "dry-run label missing"
[ "$before" = "$(tree "$home")" ] || fail "dry-run changed files"
echo "install probe passed: idempotent"

# --- uninstall restores a pristine home -----------------------------------------
run "$home" --uninstall
expect_ok "uninstall"
[ ! -e "$claude/skills" ] || fail "skills left after uninstall: $(ls "$claude/skills")"
[ ! -e "$claude/CLAUDE.md" ] || fail "created CLAUDE.md must be removed"
[ ! -e "$claude/b-agentic/install.json" ] || fail "manifest left"
[ ! -e "$claude/b-agentic/bin" ] || fail "uninstall left the helper folder: $(find "$claude/b-agentic/bin" | head -3)"
[ "$(jq -c . "$claude/settings.json")" = '{}' ] || fail "settings entries left: $(cat "$claude/settings.json")"
[ "$(jq -c . "$home/.claude.json")" = '{}' ] || fail "MCP servers left: $(cat "$home/.claude.json")"
[ "$pi_before" = "$(tree "$home/.pi")" ] || fail "uninstall changed the Pi tree"
run "$home" --uninstall
expect_ok "second uninstall"
grep -Fq 'nothing to uninstall' <<<"$out" || fail "second uninstall should be a no-op"
echo "install probe passed: uninstall"

# --- the next steps give the helper PATH line only while no helper folder is on PATH -------
home=$(fresh_home path-hint)
path_hints() { grep -c 'export PATH=' <<<"$out" || true; }
no_path_hint() { [ "$(path_hints)" = 0 ] || fail "$1 must not print the PATH line: $out"; }
run "$home" -y --dry-run
expect_ok "path hint dry-run"
no_path_hint "a dry run"
# The rg/fd hint in the next steps, with a scripted `which` so the host's own tools do not matter.
PYTHONPATH="$root/tooling/install" python3 - <<'PY' || fail "search tool hint"
import io
from contextlib import redirect_stdout
from types import SimpleNamespace
from unittest.mock import patch

import claude_install

APT = "sudo apt install ripgrep fd-find"


def lines(*present):
    with patch.object(claude_install.shutil, "which", lambda name: f"/bin/{name}" if name in present else None):
        return claude_install.search_tool_lines()


assert lines("apt-get") == [f"  Search tools not found on PATH: rg, fd. Install them with: {APT}"], lines("apt-get")
assert lines("apt-get", "rg") == [f"  Search tools not found on PATH: fd. Install them with: {APT}"]
assert lines("apt-get", "fd") == [f"  Search tools not found on PATH: rg. Install them with: {APT}"]
assert lines("apt-get", "rg", "fd") == [] and lines("apt-get", "rg", "fdfind") == []
assert lines("fd") == ["  Search tools not found on PATH: rg (install ripgrep and fd with your system package manager)"]


def steps(statusline_only):
    installer = SimpleNamespace(statusline_only=statusline_only, components={})
    with patch.object(claude_install.shutil, "which", lambda name: None):
        return "\n".join(claude_install.Installer.next_steps(installer))


assert "Search tools not found on PATH: rg, fd" in steps(False), steps(False)
assert "Search tools not found" not in steps(True), steps(True)


def reported(operation, dry_run=False):
    installer = SimpleNamespace(
        ui=SimpleNamespace(fancy=False),
        messages=[],
        warnings=[],
        counts={},
        claude_dir="claude-dir",
        statusline_only=False,
        components={},
        dry_run=dry_run,
    )
    installer.next_steps = lambda: claude_install.Installer.next_steps(installer)
    out = io.StringIO()
    with patch.object(claude_install.shutil, "which", lambda name: None), redirect_stdout(out):
        claude_install.Installer.report(installer, operation)
    return out.getvalue()


# The install report is the control: the same call prints the hint, so its absence below means something.
assert "Search tools not found" in reported("install"), reported("install")
assert "Search tools not found" not in reported("uninstall"), reported("uninstall")
assert "Search tools not found" not in reported("install", dry_run=True), reported("install", dry_run=True)
PY
run "$home" -y --statusline-only
expect_ok "path hint status line only"
no_path_hint "--statusline-only"
run "$home" -y
expect_ok "path hint install"
# shellcheck disable=SC2016 # The printed line holds the variables as written.
claude_line='export PATH="$PATH:$HOME/.claude/b-agentic/bin"'
[ "$(path_hints)" = 1 ] || fail "the PATH line must print once: $out"
grep -Fq "$claude_line" <<<"$out" || fail "the PATH line must name the Claude Code helper folder: $out"
grep -Fq 'To type b-run, b-state, and b-snapshot' <<<"$out" || fail "the PATH step must name the helpers: $out"
for startup in .bashrc .zshrc .profile .bash_profile; do
  [ ! -e "$home/$startup" ] || fail "install wrote $startup"
done
ln -s "$home/.claude/b-agentic/bin" "$work/linked-helpers"
for folder in "$home/.claude/b-agentic/bin" "$home/.pi/agent/b-agentic/bin" "$work/linked-helpers"; do
  runenv "$home" "PATH=$PATH:$folder" -y
  expect_ok "install with $folder on PATH"
  no_path_hint "$folder on PATH"
done
run "$home" -y --uninstall
expect_ok "path hint uninstall"
no_path_hint "--uninstall"
echo "install probe passed: path-hint"

# --- the run CLI's bytecode follows the managed-file rules (ADR-040) ---------------------
home=$(fresh_home cli-bytecode)
run "$home"
expect_ok "bytecode install"
bytecode="$home/.claude/$cli_pyc"
manifest="$home/.claude/b-agentic/install.json"
# A pyc left by the Python an earlier install ran with is retired like any file this source no longer ships.
old_pyc="b-agentic/bin/__pycache__/b_run_lib.cpython-00.pyc"
printf 'old bytecode\n' >"$home/.claude/$old_pyc"
jq --arg f "$old_pyc" --arg digest "$(sha256sum "$home/.claude/$old_pyc" | cut -d' ' -f1)" '.files[$f] = $digest' "$manifest" >"$work/manifest.next"
cp "$work/manifest.next" "$manifest"
run "$home"
expect_ok "install after a Python change"
[ ! -e "$home/.claude/$old_pyc" ] || fail "the other Python's pyc must be retired"
[ -f "$bytecode" ] || fail "the current pyc must stay"
printf 'x' >>"$bytecode"
cp "$bytecode" "$work/pyc.edited"
run "$home"
expect_ok "install over a modified pyc"
cmp -s "$bytecode" "$work/pyc.edited" || fail "a modified pyc must be kept"
grep -Fq "$cli_pyc (modified since install)" <<<"$err" || fail "a modified pyc must warn: $err"
run "$home" --force
expect_ok "forced install over a modified pyc"
! cmp -s "$bytecode" "$work/pyc.edited" || fail "--force must replace a modified pyc"
run "$home" --uninstall
expect_ok "uninstall after the bytecode cases"
[ ! -e "$home/.claude/b-agentic/bin" ] || fail "uninstall left the helper folder"
echo "install probe passed: cli bytecode"

# --- user-owned content survives install and uninstall -----------------------------
home=$(fresh_home owned)
claude="$home/.claude"
mkdir -p "$claude/skills/synced/mine" "$claude/agents" "$claude/hooks"
printf 'user skill\n' >"$claude/skills/synced/mine/SKILL.md"
printf 'user agent\n' >"$claude/agents/mine.md"
printf '# My notes\n' >"$claude/CLAUDE.md"
cat >"$claude/settings.json" <<'JSON'
{
  "theme": "dark",
  "statusLine": {
    "type": "command",
    "command": "echo user-status"
  },
  "permissions": {
    "allow": [
      "Bash(ls *)"
    ],
    "ask": [
      "Skill(mcp__notion__*)"
    ],
    "deny": [
      "Bash(curl *)"
    ]
  },
  "hooks": {
    "PreToolUse": [
      {
        "matcher": "Read|Edit|Write|NotebookEdit|Grep|Glob",
        "hooks": [
          {
            "type": "command",
            "command": "echo user-hook"
          }
        ]
      }
    ]
  }
}
JSON
cat >"$home/.claude.json" <<'JSON'
{
  "numStartups": 7,
  "mcpServers": {
    "mine": {
      "type": "stdio",
      "command": "mine",
      "args": []
    }
  }
}
JSON
before=$(tree "$home")
run "$home"
expect_ok "install over user content"
[ "$(jq -r .theme "$claude/settings.json")" = dark ] || fail "user key lost"
[ "$(jq -r '.permissions.allow | index("Bash(ls *)") != null' "$claude/settings.json")" = true ] || fail "user allow rule lost"
[ "$(jq -r '.permissions.deny | index("Bash(curl *)") != null' "$claude/settings.json")" = true ] || fail "user deny rule lost"
# The uninstall below must keep this rule, which the user had first, and remove the other skill rules.
[ "$(jq -r '[.permissions.ask[] | select(. == "Skill(mcp__notion__*)")] | length' "$claude/settings.json")" = 1 ] || fail "a skill rule the user had must stay single"
[ "$(jq -r '.permissions.ask | index("Skill(mcp__context7__*)") != null' "$claude/settings.json")" = true ] || fail "the managed skill rules must join the user's"
[ "$(jq -r '[.hooks.PreToolUse[] | select(.matcher == "Read|Edit|Write|NotebookEdit|Grep|Glob") | .hooks[].command] | index("echo user-hook") != null' "$claude/settings.json")" = true ] || fail "user hook lost"
[ "$(jq -r '[.hooks.PreToolUse[] | select(.matcher == "Read|Edit|Write|NotebookEdit|Grep|Glob") | .hooks[].command] | length' "$claude/settings.json")" = 2 ] || fail "managed hook not appended to the user's matching group"
[ "$(jq -r .statusLine.command "$claude/settings.json")" = "echo user-status" ] || fail "a user-owned status line was replaced"
grep -Fq 'already sets a status line' <<<"$err" || fail "a kept user status line should be reported: $err"
[ "$(jq -r .numStartups "$home/.claude.json")" = 7 ] || fail "user key lost in .claude.json"
[ "$(jq -r '.mcpServers | has("mine")' "$home/.claude.json")" = true ] || fail "user MCP server lost"
grep -Fq '# My notes' "$claude/CLAUDE.md" || fail "user CLAUDE.md text lost"
[ -f "$claude/skills/synced/mine/SKILL.md" ] || fail "user skill lost"
[ -f "$claude/agents/mine.md" ] || fail "user agent lost"
ls "$claude/b-agentic/backups"/*/* >/dev/null 2>&1 || fail "no backups of the modified user files"
run "$home" --uninstall
expect_ok "uninstall over user content"
[ "$before" = "$(tree "$home")" ] || fail "uninstall did not restore user content byte for byte: $(diff <(printf '%s\n' "$before") <(tree "$home"))"
echo "install probe passed: user-content"

# --- modified, unmanaged, and symlinked files -----------------------------------------
home=$(fresh_home guarded)
claude="$home/.claude"
mkdir -p "$claude/skills/b-plan" "$claude/skills/b-debug"
printf 'someone elses b-plan\n' >"$claude/skills/b-plan/SKILL.md"
ln -s "$work/outside-target" "$claude/skills/b-debug/SKILL.md"
printf 'outside\n' >"$work/outside-target"
run "$home"
expect_ok "install beside conflicting files"
[ "$(cat "$claude/skills/b-plan/SKILL.md")" = 'someone elses b-plan' ] || fail "unmanaged file was overwritten"
grep -Fq 'not installed by b-agentic' <<<"$err" || fail "no warning for the unmanaged file"
[ -L "$claude/skills/b-debug/SKILL.md" ] || fail "symlink replaced"
[ "$(cat "$work/outside-target")" = outside ] || fail "wrote through a symlink"
grep -Fq 'symlink' <<<"$err" || fail "no warning for the symlink"
run "$home" --force
expect_ok "forced install"
cmp -s "$root/skills/b-plan/SKILL.md" "$claude/skills/b-plan/SKILL.md" || fail "--force did not replace the unmanaged file"
[ -L "$claude/skills/b-debug/SKILL.md" ] || fail "--force must not replace a symlink"
find "$claude/b-agentic/backups" -type f | grep -q 'b-plan' || fail "--force made no backup"
# A managed file edited by the user is kept on sync and on uninstall.
printf 'edited\n' >>"$claude/skills/b-research/SKILL.md"
run "$home"
expect_ok "sync with an edited managed file"
grep -Fq 'modified since install' <<<"$err" || fail "no warning for the edited file"
grep -Fq 'edited' "$claude/skills/b-research/SKILL.md" || fail "edited file was overwritten"
run "$home" --uninstall
expect_ok "uninstall with an edited managed file"
[ -f "$claude/skills/b-research/SKILL.md" ] || fail "edited file removed by uninstall"
echo "install probe passed: guarded-files"

# --- refusals leave the home untouched ---------------------------------------------------
home=$(fresh_home refusals)
pi_before=$(tree "$home/.pi")
runenv "$home" "CLAUDE_CONFIG_DIR=$home/.pi/agent"
expect_refused "installing into the Pi directory"
grep -Fq 'not supported' <<<"$err" || fail "custom directory refusal reason missing: $err"
[ "$pi_before" = "$(tree "$home/.pi")" ] || fail "Pi tree changed by a refused install"
mkdir -p "$home/.config/opencode"
printf '{"opencode":true}\n' >"$home/.config/opencode/opencode.json"
oc_before=$(tree "$home/.config")
runenv "$home" "CLAUDE_CONFIG_DIR=$home/.config/opencode"
expect_refused "installing into the OpenCode directory"
[ "$oc_before" = "$(tree "$home/.config")" ] || fail "OpenCode tree changed by a refused install"
run "$home" --claude-dir="$home/x"
expect_refused "the removed --claude-dir flag"
mkdir -p "$home/.claude"
printf '{broken' >"$home/.claude/settings.json"
before=$(tree "$home")
run "$home"
expect_refused "invalid settings.json"
grep -Fq 'settings.json is not valid JSON' <<<"$err" || fail "invalid JSON reason missing: $err"
[ "$before" = "$(tree "$home")" ] || fail "an invalid settings.json left a partial install"
printf '{}\n' >"$home/.claude/settings.json"
printf '[1]' >"$home/.claude.json"
run "$home"
expect_refused "non-object .claude.json"
run "$home" --bogus
expect_refused "unknown argument"
run "$home" --with-clickup
expect_refused "retired --with-clickup flag"
run "$home" --without-clickup
expect_refused "retired --without-clickup flag"
echo "install probe passed: refusals"

# --- retired managed server -----------------------------------------------------
home=$(fresh_home retired-clickup)
claude="$home/.claude"
run "$home"
expect_ok "install before retirement"
jq '.mcpServers.clickup = {"type":"stdio","command":"legacy","args":[]}' "$home/.claude.json" >"$work/legacy.json" && mv "$work/legacy.json" "$home/.claude.json"
jq '.mcp.servers.clickup = {"type":"stdio","command":"legacy","args":[]}' "$claude/b-agentic/install.json" >"$work/manifest.json" && mv "$work/manifest.json" "$claude/b-agentic/install.json"
run "$home"
expect_ok "retire managed ClickUp"
[ "$(jq -r '.mcpServers | has("clickup")' "$home/.claude.json")" = false ] || fail "owned ClickUp server not removed"
jq '.mcpServers.clickup = {"type":"stdio","command":"user","args":[]}' "$home/.claude.json" >"$work/user.json" && mv "$work/user.json" "$home/.claude.json"
jq '.mcp.servers.clickup = {"type":"stdio","command":"legacy","args":[]}' "$claude/b-agentic/install.json" >"$work/manifest.json" && mv "$work/manifest.json" "$claude/b-agentic/install.json"
run "$home"
expect_ok "keep user ClickUp"
[ "$(jq -r '.mcpServers.clickup.command' "$home/.claude.json")" = user ] || fail "user-modified ClickUp server removed"
# A user-edited server of the same name is kept, with a warning.
jq '.mcpServers.context7.url = "https://example.invalid/mcp"' "$home/.claude.json" >"$work/edited.json" && mv "$work/edited.json" "$home/.claude.json"
run "$home"
expect_ok "sync with an edited server"
[ "$(jq -r '.mcpServers.context7.url' "$home/.claude.json")" = "https://example.invalid/mcp" ] || fail "user-edited MCP server overwritten"
grep -Fq "kept your existing MCP server 'context7'" <<<"$err" || fail "no warning for the edited server"
run "$home" --uninstall
expect_ok "uninstall with an edited server"
[ "$(jq -r '.mcpServers | keys | join(",")' "$home/.claude.json")" = clickup,context7 ] || fail "uninstall must keep user-owned servers"
echo "install probe passed: retired server"

# --- a recorded bare bunx entry moves to @latest; an unrecorded one is the user's ---------------
home=$(fresh_home bunx-latest)
claude="$home/.claude"
run "$home"
expect_ok "install before the bunx upgrade"
jq '.mcpServers.firecrawl.args = ["firecrawl-mcp"] | .mcpServers.playwright.args[0] = "@playwright/mcp"' "$home/.claude.json" >"$work/old.json" && mv "$work/old.json" "$home/.claude.json"
jq '.mcp.servers.firecrawl.args = ["firecrawl-mcp"] | del(.mcp.servers.playwright)' "$claude/b-agentic/install.json" >"$work/manifest.json" && mv "$work/manifest.json" "$claude/b-agentic/install.json"
run "$home"
expect_ok "upgrade a bare bunx entry"
[ "$(jq -r '.mcpServers.firecrawl.args[0]' "$home/.claude.json")" = firecrawl-mcp@latest ] || fail "the recorded bare bunx entry was not upgraded"
grep -Fq "kept your existing MCP server 'firecrawl'" <<<"$err" && fail "a recorded bare bunx entry was treated as the user's: $err"
[ "$(jq -r '.mcpServers.playwright.args[0]' "$home/.claude.json")" = @playwright/mcp ] || fail "an unrecorded bare bunx entry was overwritten"
grep -Fq "kept your existing MCP server 'playwright'" <<<"$err" || fail "no warning for the unrecorded bare bunx entry"
run "$home" --uninstall
expect_ok "uninstall after the bunx upgrade"
[ "$(jq -r '.mcpServers | keys | join(",")' "$home/.claude.json")" = playwright ] || fail "uninstall must remove only the recorded bunx entry"
echo "install probe passed: bunx latest upgrade"

# --- only the default ~/.claude directory is supported ------------------------------------
home=$(fresh_home custom)
runenv "$home" "CLAUDE_CONFIG_DIR=$work/custom-config"
expect_refused "custom CLAUDE_CONFIG_DIR"
grep -Fq 'not supported' <<<"$err" || fail "custom directory refusal reason missing: $err"
[ ! -e "$work/custom-config" ] && [ ! -e "$home/.claude" ] && [ ! -e "$home/.claude.json" ] || fail "a refused custom directory wrote files"
runenv "$home" "CLAUDE_CONFIG_DIR=$home/.claude"
expect_ok "CLAUDE_CONFIG_DIR equal to the default"
[ -f "$home/.claude/skills/b-plan/SKILL.md" ] || fail "default directory install failed"
echo "install probe passed: default-dir-only"

# --- hook identity: matcher, fields, and ownership -----------------------------------------------
home=$(fresh_home hooks)
claude="$home/.claude"
run "$home"
expect_ok "install for hook identity"
jq '(.hooks.PreToolUse[] | select(.matcher == "Read|Edit|Write|NotebookEdit|Grep|Glob")) |= (.matcher = "Read" | .hooks[0].timeout = 5)' "$claude/settings.json" >"$work/moved.json" && mv "$work/moved.json" "$claude/settings.json"
run "$home"
expect_ok "reinstall after the user moved a hook"
grep -Fq 'different matcher or fields' <<<"$err" || fail "no warning for a moved safety hook: $err"
[ "$(jq -r '[.. | objects | select(.command? != null and (.command | contains("b-path-guard.mjs")))] | length' "$claude/settings.json")" = 1 ] || fail "a moved hook was duplicated"
run "$home" --uninstall
expect_ok "uninstall with a moved hook"
[ "$(jq -r '[.. | objects | select(.command? != null and (.command | contains("b-path-guard.mjs")))] | length' "$claude/settings.json")" = 1 ] || fail "uninstall removed a user-modified hook"

home=$(fresh_home identical-hook)
claude="$home/.claude"
mkdir -p "$claude"
cat >"$claude/settings.json" <<'JSON'
{
  "hooks": {
    "Stop": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "BUNPATH --no-env-file --config=/dev/null \"$HOME/.claude/b-agentic/hooks/b-verify-gate.mjs\""
          }
        ]
      }
    ]
  }
}
JSON
# Portable: BSD sed takes a different -i argument, so write a copy and move it over.
sed "s|BUNPATH|$(command -v bun)|" "$claude/settings.json" >"$work/settings.bun" && mv "$work/settings.bun" "$claude/settings.json"
run "$home"
expect_ok "install beside an identical user hook"
[ "$(jq -r '.hooks.Stop | length' "$claude/settings.json")" = 1 ] || fail "an identical user hook was duplicated"
run "$home"
expect_ok "second install beside an identical user hook"
run "$home" --uninstall
expect_ok "uninstall beside an identical user hook"
[ "$(jq -r '.hooks.Stop | length' "$claude/settings.json")" = 1 ] || fail "uninstall removed an identical user-owned hook"
echo "install probe passed: hook-identity"

# --- byte equality is not ownership ------------------------------------------------------------------
home=$(fresh_home identical-file)
claude="$home/.claude"
mkdir -p "$claude/agents"
cp "$root/claude/agents/b-planner.md" "$claude/agents/b-planner.md"
run "$home"
expect_ok "install beside an identical file"
run "$home"
expect_ok "second install beside an identical file"
[ "$(jq -r '.files | has("agents/b-planner.md")' "$claude/b-agentic/install.json")" = false ] || fail "an identical unmanaged file was recorded as owned"
run "$home" --uninstall
expect_ok "uninstall beside an identical file"
cmp -s "$root/claude/agents/b-planner.md" "$claude/agents/b-planner.md" || fail "uninstall deleted an identical user-owned file"
echo "install probe passed: identical-file"

# --- kernel markers: malformed refuse, modified blocks are preserved -----------------------------
for label in orphan-start duplicate-start reversed; do
  home=$(fresh_home "markers-$label")
  claude="$home/.claude"
  mkdir -p "$claude"
  case "$label" in
    orphan-start) printf '<!-- b-agentic:start -->\nmy notes\n' >"$claude/CLAUDE.md" ;;
    duplicate-start) printf '<!-- b-agentic:start -->\n<!-- b-agentic:start -->\nx\n<!-- b-agentic:end -->\n' >"$claude/CLAUDE.md" ;;
    reversed) printf '<!-- b-agentic:end -->\nx\n<!-- b-agentic:start -->\n' >"$claude/CLAUDE.md" ;;
  esac
  before=$(tree "$home")
  run "$home"
  expect_refused "malformed markers ($label)"
  grep -Fq 'markers' <<<"$err" || fail "marker refusal reason missing ($label): $err"
  [ "$before" = "$(tree "$home")" ] || fail "malformed markers left a partial install ($label)"
done
home=$(fresh_home markers-edited)
claude="$home/.claude"
run "$home"
expect_ok "install for an edited kernel block"
printf 'MY LOCAL RULE\n' >"$work/rule.txt"
awk '/<!-- b-agentic:end -->/ { while ((getline line < rule) > 0) print line } { print }' rule="$work/rule.txt" "$claude/CLAUDE.md" >"$work/CLAUDE.edited"
mv "$work/CLAUDE.edited" "$claude/CLAUDE.md"
grep -Fq 'MY LOCAL RULE' "$claude/CLAUDE.md" || fail "could not edit the kernel block fixture"
run "$home"
expect_ok "reinstall with an edited kernel block"
grep -Fq 'kept the kernel block' <<<"$err" || fail "no warning for the edited kernel block: $err"
grep -Fq 'MY LOCAL RULE' "$claude/CLAUDE.md" || fail "an edited kernel block was replaced without --force"
run "$home" --uninstall
expect_ok "uninstall with an edited kernel block"
grep -Fq 'MY LOCAL RULE' "$claude/CLAUDE.md" || fail "uninstall removed an edited kernel block"
run "$home" --force
expect_ok "forced install over an edited kernel block"
run "$home" --force
expect_ok "second forced install"
grep -Fq 'MY LOCAL RULE' "$claude/CLAUDE.md" && fail "--force did not replace the edited kernel block"
echo "install probe passed: kernel-markers"

# --- symlinks: config files are written through, managed parents are refused -----------------
home=$(fresh_home symlinked-config)
claude="$home/.claude"
mkdir -p "$claude" "$home/dotfiles"
printf '{"theme":"dark"}\n' >"$home/dotfiles/settings.json"
printf '# dotfile notes\n' >"$home/dotfiles/CLAUDE.md"
ln -s "$home/dotfiles/settings.json" "$claude/settings.json"
ln -s "$home/dotfiles/CLAUDE.md" "$claude/CLAUDE.md"
run "$home"
expect_ok "install with symlinked config files"
[ -L "$claude/settings.json" ] && [ -L "$claude/CLAUDE.md" ] || fail "a symlinked config file was replaced"
[ "$(jq -r '.permissions.deny | length > 0' "$home/dotfiles/settings.json")" = true ] || fail "settings were not written through the symlink"
grep -Fq 'Claude Code Workflow Kernel' "$home/dotfiles/CLAUDE.md" || fail "the kernel was not written through the symlink"
[ "$(jq -r .theme "$home/dotfiles/settings.json")" = dark ] || fail "user key lost behind the symlink"
run "$home" --uninstall
expect_ok "uninstall with symlinked config files"
[ -L "$claude/settings.json" ] && [ -L "$claude/CLAUDE.md" ] || fail "uninstall replaced a symlinked config file"
[ "$(jq -c . "$home/dotfiles/settings.json")" = '{"theme":"dark"}' ] || fail "uninstall did not restore the symlinked settings: $(cat "$home/dotfiles/settings.json")"
[ "$(cat "$home/dotfiles/CLAUDE.md")" = '# dotfile notes' ] || fail "uninstall did not restore the symlinked CLAUDE.md"

home=$(fresh_home symlinked-parent)
claude="$home/.claude"
mkdir -p "$claude" "$work/elsewhere"
ln -s "$work/elsewhere" "$claude/skills"
run "$home"
expect_refused "a symlinked managed parent"
grep -Fq 'is a symlink' <<<"$err" || fail "symlink refusal reason missing: $err"
[ -z "$(ls -A "$work/elsewhere")" ] || fail "wrote through a symlinked managed parent"
[ ! -e "$home/.claude/b-agentic/install.json" ] || fail "a refused install wrote a manifest"

home=$(fresh_home symlinked-pi)
mv "$home/.pi" "$work/realpi"
ln -s "$work/realpi" "$home/.pi"
ln -s "$home/.pi/agent" "$home/.claude"
pi_before=$(tree "$work/realpi")
run "$home"
expect_refused "a ~/.claude that resolves into a symlinked ~/.pi"
grep -Fq 'Pi runtime' <<<"$err" || fail "Pi refusal reason missing: $err"
[ "$pi_before" = "$(tree "$work/realpi")" ] || fail "a symlinked Pi tree was changed"
echo "install probe passed: symlinks"

# --- structural refusals happen before the first write, uninstall included ---------------------
for label in permissions-array hooks-event-object mcp-array; do
  home=$(fresh_home "shape-$label")
  mkdir -p "$home/.claude"
  case "$label" in
    permissions-array) printf '{"permissions":[]}\n' >"$home/.claude/settings.json" ;;
    hooks-event-object) printf '{"hooks":{"Stop":{}}}\n' >"$home/.claude/settings.json" ;;
    mcp-array) printf '{"mcpServers":[]}\n' >"$home/.claude.json" ;;
  esac
  before=$(tree "$home")
  run "$home"
  expect_refused "invalid nested shape ($label)"
  [ "$before" = "$(tree "$home")" ] || fail "an invalid nested shape left a partial install ($label)"
  [ ! -e "$home/.claude/skills" ] && [ ! -e "$home/.claude/b-agentic" ] || fail "assets were written before the refusal ($label)"
done
home=$(fresh_home uninstall-malformed)
claude="$home/.claude"
run "$home"
expect_ok "install before a malformed uninstall"
cp "$claude/settings.json" "$work/settings.good.json"
printf '{broken' >"$claude/settings.json"
before=$(tree "$home")
run "$home" --uninstall
expect_refused "uninstall with a malformed settings.json"
[ "$before" = "$(tree "$home")" ] || fail "a refused uninstall changed files"
cp "$work/settings.good.json" "$claude/settings.json"
run "$home" --uninstall
expect_ok "uninstall retry after repairing settings.json"
[ ! -e "$claude/skills" ] || fail "retry left skills behind"
echo "install probe passed: structural-refusals"

# --- backups never collide across rapid runs ------------------------------------------------------
home=$(fresh_home backups)
claude="$home/.claude"
mkdir -p "$claude"
printf '{"theme":"a"}\n' >"$claude/settings.json"
run "$home"
expect_ok "first install for backups"
printf '{"theme":"b"}\n' >"$work/theme-b.json"
jq -s '.[0] * .[1]' "$claude/settings.json" "$work/theme-b.json" >"$work/merged.json" && mv "$work/merged.json" "$claude/settings.json"
run "$home" --force
expect_ok "second install for backups"
[ "$(find "$claude/b-agentic/backups" -mindepth 1 -maxdepth 1 -type d | wc -l | tr -d ' ')" -ge 1 ] || fail "no backup directory"
find "$claude/b-agentic/backups" -type f -name '*settings.json' | grep -q . || fail "settings backup missing"
echo "install probe passed: backups"

# --- an upgrade retires the old managed push deny and keeps a user-owned one ---------------------------
home=$(fresh_home push-rule-upgrade)
claude="$home/.claude"
run "$home"
expect_ok "install before the push-rule upgrade"
# Simulate the previous release: a managed deny on plain pushes recorded in the manifest, and no ask rule.
jq '.permissions.deny += ["Bash(git push *)"] | .permissions.ask -= ["Bash(git push *)"]' "$claude/settings.json" >"$work/old-settings.json" && mv "$work/old-settings.json" "$claude/settings.json"
jq '.settings.permissions.deny += ["Bash(git push *)"] | .settings.permissions.ask -= ["Bash(git push *)"]' "$claude/b-agentic/install.json" >"$work/old-manifest.json" && mv "$work/old-manifest.json" "$claude/b-agentic/install.json"
jq '.permissions.deny += ["Bash(git push origin feature)"]' "$claude/settings.json" >"$work/user-settings.json" && mv "$work/user-settings.json" "$claude/settings.json"
run "$home" --force
expect_ok "upgrade over the old push deny"
[ "$(jq -r '.permissions.deny | index("Bash(git push *)") == null' "$claude/settings.json")" = true ] || fail "the old managed push deny survived the upgrade"
[ "$(jq -r '.permissions.ask | index("Bash(git push *)") != null' "$claude/settings.json")" = true ] || fail "the push ask rule was not added on upgrade"
[ "$(jq -r '.permissions.deny | index("Bash(git push origin feature)") != null' "$claude/settings.json")" = true ] || fail "the upgrade removed a user-owned deny rule"
echo "install probe passed: push-rule-upgrade"

# --- an upgrade retires the renamed skill: removed when unmodified, kept with a warning when edited ---
home=$(fresh_home skill-rename)
claude="$home/.claude"
run "$home"
expect_ok "install before the skill rename"
[ -f "$claude/skills/b-pr/SKILL.md" ] || fail "b-pr skill not installed"
[ ! -e "$claude/skills/b-pr-summary" ] || fail "retired b-pr-summary installed"
# Simulate the previous release: b-pr-summary installed and recorded in the manifest.
mkdir -p "$claude/skills/b-pr-summary"
printf 'old skill\n' >"$claude/skills/b-pr-summary/SKILL.md"
digest=$(sha256sum "$claude/skills/b-pr-summary/SKILL.md" | cut -d' ' -f1)
jq --arg d "$digest" '.files["skills/b-pr-summary/SKILL.md"] = $d' "$claude/b-agentic/install.json" >"$work/old-manifest.json" && mv "$work/old-manifest.json" "$claude/b-agentic/install.json"
run "$home" --force
expect_ok "upgrade over the retired b-pr-summary skill"
[ ! -e "$claude/skills/b-pr-summary" ] || fail "the unmodified retired skill was not removed"
[ -f "$claude/skills/b-pr/SKILL.md" ] || fail "the renamed skill disappeared"
# An edited retired copy is user-owned: keep it and warn.
mkdir -p "$claude/skills/b-pr-summary"
printf 'old skill\n' >"$claude/skills/b-pr-summary/SKILL.md"
jq --arg d "$digest" '.files["skills/b-pr-summary/SKILL.md"] = $d' "$claude/b-agentic/install.json" >"$work/old-manifest.json" && mv "$work/old-manifest.json" "$claude/b-agentic/install.json"
printf 'my own edit\n' >"$claude/skills/b-pr-summary/SKILL.md"
run "$home" --force
expect_ok "upgrade over an edited retired skill"
[ -f "$claude/skills/b-pr-summary/SKILL.md" ] || fail "an edited retired skill was removed"
grep -Fq 'modified since install' <<<"$err" || fail "no warning for the kept edited retired skill: $err"
echo "install probe passed: skill-rename"

# --- an upgrade retires the removed datagrip, tablepro, and excalidraw components (ADR-069) ---------------
removed_components='datagrip tablepro excalidraw'
# seed_removed <home>: the state a release that still shipped them left behind, all three recorded as selected.
seed_removed() {
  local dir="$1/.claude" id digest
  run "$1" -y
  expect_ok "install before the components were removed"
  for id in $removed_components; do
    mkdir -p "$dir/skills/b-$id"
    printf 'previous release b-%s\n' "$id" >"$dir/skills/b-$id/SKILL.md"
    digest=$(sha256sum "$dir/skills/b-$id/SKILL.md" | cut -d' ' -f1)
    jq --arg i "$id" --arg d "$digest" '
      .files["skills/b-\($i)/SKILL.md"] = $d | .optional_components[$i] = true
      | .settings.permissions.allow += (["mcp__\($i)__old_read"] - .settings.permissions.allow)
      | .settings.permissions.ask += (["mcp__\($i)__old_write", "Skill(mcp__\($i)__*)"] - .settings.permissions.ask)
      | if $i == "datagrip" then . else .mcp.servers[$i] = {"type":"http","url":"https://example.invalid/\($i)"} end' \
      "$dir/b-agentic/install.json" >"$work/m.json" && mv "$work/m.json" "$dir/b-agentic/install.json"
    jq --arg i "$id" '
      .permissions.allow += ((["mcp__\($i)__old_read", "mcp__\($i)__mine"]) - .permissions.allow)
      | .permissions.ask += (["mcp__\($i)__old_write", "Skill(mcp__\($i)__*)"] - .permissions.ask)' \
      "$dir/settings.json" >"$work/s.json" && mv "$work/s.json" "$dir/settings.json"
    # The DataGrip entry was always the user's; the other two were managed and recorded above.
    jq --arg i "$id" '.mcpServers[$i] = (if $i == "datagrip" then {"command":"my-datagrip"} else {"type":"http","url":"https://example.invalid/\($i)"} end)' \
      "$1/.claude.json" >"$work/c.json" && mv "$work/c.json" "$1/.claude.json"
  done
}
home=$(fresh_home removed-components)
claude="$home/.claude"
seed_removed "$home"
run "$home" -y
expect_ok "upgrade over the removed components"
for id in $removed_components; do
  [ ! -e "$claude/skills/b-$id" ] || fail "the unmodified removed skill b-$id was kept"
  if grep -Fq "\`b-$id\`" "$claude/CLAUDE.md"; then fail "the kernel still routes to the removed b-$id"; fi
  [ "$(jq -c --arg p "mcp__${id}__" '[.permissions[][]? | select(type == "string" and contains($p))]' "$claude/settings.json")" = "[\"mcp__${id}__mine\"]" ] \
    || fail "only the user's own $id rule may stay: $(jq -c --arg p "mcp__${id}__" '[.permissions[][]? | select(type == "string" and contains($p))]' "$claude/settings.json")"
done
[ "$(jq -c '[.mcpServers | has("tablepro"), has("excalidraw")]' "$home/.claude.json")" = '[false,false]' ] || fail "the recorded unmodified servers must be removed"
[ "$(jq -c '.mcpServers.datagrip' "$home/.claude.json")" = '{"command":"my-datagrip"}' ] || fail "the user's datagrip entry changed"
[ "$(jq -c '.optional_components | keys' "$claude/b-agentic/install.json")" = '["drawio","notion","playwright-ext"]' ] || fail "the manifest must list only the shipped components"
if jq -c '[.files, .mcp, .settings]' "$claude/b-agentic/install.json" | grep -Eq 'datagrip|tablepro|excalidraw'; then fail "the manifest still records a removed component"; fi
before=$(tree "$home")
run "$home" -y
expect_ok "re-run after the components were removed"
[ "$before" = "$(tree "$home")" ] || fail "a re-run after the removal changed files"
# An edited skill is kept with a warning, an edited server entry is kept; both are the user's now.
home=$(fresh_home removed-components-edited)
claude="$home/.claude"
seed_removed "$home"
printf 'mine\n' >>"$claude/skills/b-tablepro/SKILL.md"
jq '.mcpServers.tablepro.mine = true' "$home/.claude.json" >"$work/c.json" && mv "$work/c.json" "$home/.claude.json"
run "$home" -y
expect_ok "upgrade over an edited removed component"
grep -Fxq 'mine' "$claude/skills/b-tablepro/SKILL.md" || fail "an edited removed skill must be kept"
grep -Fq 'modified since install' <<<"$err" || fail "no warning for the kept edited skill: $err"
[ "$(jq -c '.mcpServers.tablepro' "$home/.claude.json")" = '{"type":"http","url":"https://example.invalid/tablepro","mine":true}' ] || fail "an edited removed server must be kept unchanged"
if [ -e "$claude/skills/b-excalidraw" ] || [ -e "$claude/skills/b-datagrip" ]; then fail "an unmodified removed skill was kept beside an edited one"; fi
if grep -Fq "\`b-tablepro\`" "$claude/CLAUDE.md"; then fail "the routing line must go even when the skill is kept"; fi
# Naming a removed component is refused before anything is written.
home=$(fresh_home removed-component-flags)
before=$(tree "$home")
for id in $removed_components; do
  for flag in --with --without; do
    run "$home" -y "$flag=$id"
    expect_refused "$flag=$id"
    grep -Fq "unknown optional component '$id' for $flag; valid ids: drawio, notion, playwright-ext" <<<"$err" || fail "$flag=$id must name the valid ids: $err"
  done
done
[ "$before" = "$(tree "$home")" ] || fail "a refused component flag wrote files"
echo "install probe passed: removed-components"

# --- an upgrade from a release that shipped the PreToolUse guards without onFailure replaces them, never duplicates ---
home=$(fresh_home hook-onfailure)
claude="$home/.claude"
run "$home"
expect_ok "install before the onFailure upgrade"
[ "$(jq '[.hooks.PreToolUse[].hooks[] | select(.onFailure == "block")] | length' "$claude/settings.json")" = 2 ] || fail "a fresh install must set onFailure block on both PreToolUse guards"
jq 'del(.hooks.PreToolUse[].hooks[].onFailure)' "$claude/settings.json" >"$work/s.json" && mv "$work/s.json" "$claude/settings.json"
jq 'del(.settings.hooks[].hook.onFailure)' "$claude/b-agentic/install.json" >"$work/m.json" && mv "$work/m.json" "$claude/b-agentic/install.json"
run "$home"
expect_ok "upgrade over guards without onFailure"
[ "$(jq '[.hooks.PreToolUse[].hooks[] | select(.onFailure == "block")] | length' "$claude/settings.json")" = 2 ] || fail "the upgrade did not add onFailure block to the guards"
[ "$(jq '[.hooks.PreToolUse[].hooks[] | select(.command | contains("b-path-guard.mjs"))] | length' "$claude/settings.json")" = 1 ] || fail "the upgrade duplicated the path guard"
if grep -Fq 'different matcher or fields' <<<"$err"; then fail "a clean onFailure upgrade must not warn: $err"; fi
before=$(tree "$home")
run "$home"
expect_ok "second upgrade after adding onFailure"
[ "$before" = "$(tree "$home")" ] || fail "a re-run after the onFailure upgrade changed files"

# A guard the user edited is kept as is and reported; the installer never adds a second copy beside it.
home=$(fresh_home hook-onfailure-edited)
claude="$home/.claude"
run "$home"
expect_ok "install before the edited onFailure upgrade"
jq '(.hooks.PreToolUse[] | select(.matcher == "Read|Edit|Write|NotebookEdit|Grep|Glob") | .hooks[0]) |= (del(.onFailure) | .timeout = 5)' "$claude/settings.json" >"$work/s.json" && mv "$work/s.json" "$claude/settings.json"
jq 'del(.settings.hooks[].hook.onFailure)' "$claude/b-agentic/install.json" >"$work/m.json" && mv "$work/m.json" "$claude/b-agentic/install.json"
run "$home"
expect_ok "upgrade over an edited guard"
grep -Fq 'different matcher or fields' <<<"$err" || fail "no warning for the kept edited guard: $err"
[ "$(jq '[.hooks.PreToolUse[].hooks[] | select(.command | contains("b-path-guard.mjs")) | select(.timeout == 5)] | length' "$claude/settings.json")" = 1 ] || fail "the user-edited guard was lost"
[ "$(jq '[.hooks.PreToolUse[].hooks[] | select(.command | contains("b-path-guard.mjs"))] | length' "$claude/settings.json")" = 1 ] || fail "a second path guard was added beside the edited one"

# --- an upgrade retires a hook the previous release shipped: settings stop naming the script before it goes ---
# shellcheck disable=SC2016 # The literal $HOME mirrors the command string stored in settings.json.
old_hook_cmd='node "$HOME/.claude/b-agentic/hooks/b-old-hook.mjs"'
# plant_old_hook <home> <matcher> [script]: simulate the previous release, which shipped hooks/<script> under <matcher>.
plant_old_hook() {
  local claude="$1/.claude" script=${3:-b-old-hook.mjs} digest command
  command=${old_hook_cmd//b-old-hook.mjs/$script}
  printf 'old hook\n' >"$claude/b-agentic/hooks/$script"
  digest=$(sha256sum "$claude/b-agentic/hooks/$script" | cut -d' ' -f1)
  jq --arg k "b-agentic/hooks/$script" --arg d "$digest" --arg m "$2" --arg c "$command" \
    '.files[$k] = $d | .settings.hooks += [{event: "PreToolUse", matcher: $m, hook: {type: "command", command: $c}}]' \
    "$claude/b-agentic/install.json" >"$work/m.json" && mv "$work/m.json" "$claude/b-agentic/install.json"
  jq --arg m "$2" --arg c "$command" '.hooks.PreToolUse += [{matcher: $m, hooks: [{type: "command", command: $c}]}]' \
    "$claude/settings.json" >"$work/s.json" && mv "$work/s.json" "$claude/settings.json"
}
# settings_has_old_hook <home> [script]: true when settings.json still names the old script.
settings_has_old_hook() { jq -e --arg s "${2:-b-old-hook.mjs}" '[.. | objects | select(.command? != null) | select(.command | contains($s))] | length > 0' "$1/.claude/settings.json" >/dev/null; }

home=$(fresh_home clickup-guard-retire)
claude="$home/.claude"
run "$home"
expect_ok "install before ClickUp guard retirement"
plant_old_hook "$home" 'mcp__clickup__createTask|mcp__clickup__updateTask' b-clickup-guard.mjs
run "$home"
expect_ok "retire the managed ClickUp guard"
[ ! -e "$claude/b-agentic/hooks/b-clickup-guard.mjs" ] || fail "owned ClickUp guard was not removed"
if settings_has_old_hook "$home" b-clickup-guard.mjs; then fail "settings still name the retired ClickUp guard"; fi

home=$(fresh_home hook-retire)
claude="$home/.claude"
run "$home"
expect_ok "install before retiring a hook"
plant_old_hook "$home" Notify
jq '.hooks.PreToolUse += [{matcher: "Mine", hooks: [{type: "command", command: "echo mine"}]}]' "$claude/settings.json" >"$work/s.json" && mv "$work/s.json" "$claude/settings.json"
run "$home"
expect_ok "upgrade over a retired hook"
[ ! -e "$claude/b-agentic/hooks/b-old-hook.mjs" ] || fail "the retired hook script was not removed"
if settings_has_old_hook "$home"; then fail "settings still name the retired hook"; fi
[ "$(jq '[.hooks.PreToolUse[] | select(.matcher == "Notify")] | length' "$claude/settings.json")" = 0 ] || fail "the emptied retired group was left behind"
[ "$(jq '[.hooks.PreToolUse[] | select(.hooks == [])] | length' "$claude/settings.json")" = 0 ] || fail "an empty hook group remains"
[ "$(jq '[.hooks.PreToolUse[] | select(.matcher == "Mine")] | length' "$claude/settings.json")" = 1 ] || fail "a user hook group was removed"
[ "$(jq '[.settings.hooks[] | select(.hook.command | contains("b-old-hook"))] | length' "$claude/b-agentic/install.json")" = 0 ] || fail "the manifest still records the retired hook"
if grep -Fq 'no longer ships' <<<"$err"; then fail "a clean retirement must not warn: $err"; fi
before=$(tree "$home")
run "$home"
expect_ok "second upgrade over a retired hook"
[ "$before" = "$(tree "$home")" ] || fail "a re-run after the retirement changed files"
run "$home" --uninstall
expect_ok "uninstall after the retirement"
[ "$(jq -c 'if .hooks then .hooks.PreToolUse | map(.matcher) else [] end' "$claude/settings.json")" = '["Mine"]' ] || fail "uninstall removed or kept the wrong hooks: $(cat "$claude/settings.json")"

# A user hook sharing the retired hook's group stays in that group.
home=$(fresh_home hook-retire-sibling)
claude="$home/.claude"
run "$home"
expect_ok "install before retiring a shared-group hook"
plant_old_hook "$home" Notify
jq '(.hooks.PreToolUse[] | select(.matcher == "Notify") | .hooks) += [{type: "command", command: "echo mine"}]' "$claude/settings.json" >"$work/s.json" && mv "$work/s.json" "$claude/settings.json"
run "$home"
expect_ok "upgrade over a retired hook sharing a group"
if settings_has_old_hook "$home"; then fail "settings still name the retired hook (shared group)"; fi
[ "$(jq -c '[.hooks.PreToolUse[] | select(.matcher == "Notify") | .hooks[].command]' "$claude/settings.json")" = '["echo mine"]' ] || fail "the user hook sharing the group was lost: $(cat "$claude/settings.json")"

# A hook the user edited is kept and reported, and so is the script it runs, until the entry is gone.
home=$(fresh_home hook-retire-modified)
claude="$home/.claude"
run "$home"
expect_ok "install before retiring an edited hook"
plant_old_hook "$home" Notify
jq '(.hooks.PreToolUse[] | select(.matcher == "Notify") | .hooks[0]) += {timeout: 5}' "$claude/settings.json" >"$work/s.json" && mv "$work/s.json" "$claude/settings.json"
run "$home"
expect_ok "upgrade over an edited retired hook"
settings_has_old_hook "$home" || fail "an edited retired hook was removed"
grep -Fq 'no longer ships' <<<"$err" || fail "no warning for the kept edited retired hook: $err"
[ -f "$claude/b-agentic/hooks/b-old-hook.mjs" ] || fail "the script of a kept hook was deleted, leaving a dangling hook"
[ "$(jq -r '.files["b-agentic/hooks/b-old-hook.mjs"] != null' "$claude/b-agentic/install.json")" = true ] || fail "the kept script lost its ownership record"
before=$(tree "$home")
run "$home"
expect_ok "second upgrade over an edited retired hook"
[ "$before" = "$(tree "$home")" ] || fail "a re-run changed files after keeping an edited hook"
# Once the user removes the entry, the next run deletes the script and its record.
jq 'del(.hooks.PreToolUse[] | select(.matcher == "Notify"))' "$claude/settings.json" >"$work/s.json" && mv "$work/s.json" "$claude/settings.json"
run "$home"
expect_ok "upgrade after the user removed the edited hook"
[ ! -e "$claude/b-agentic/hooks/b-old-hook.mjs" ] || fail "the script survived after its hook entry was removed"
[ "$(jq -r '.files["b-agentic/hooks/b-old-hook.mjs"] == null' "$claude/b-agentic/install.json")" = true ] || fail "the manifest still records the deleted script"
if grep -Fq 'no longer ships' <<<"$err"; then fail "a warning remained after the entry was removed: $err"; fi

# An identical hook the manifest never recorded is not ours: kept and reported.
home=$(fresh_home hook-retire-unrecorded)
claude="$home/.claude"
run "$home"
expect_ok "install before an unrecorded hook"
plant_old_hook "$home" Notify
jq 'del(.settings.hooks[] | select(.hook.command | contains("b-old-hook")))' "$claude/b-agentic/install.json" >"$work/m.json" && mv "$work/m.json" "$claude/b-agentic/install.json"
run "$home"
expect_ok "upgrade over an unrecorded hook"
settings_has_old_hook "$home" || fail "an unrecorded hook was removed"
grep -Fq 'no longer ships' <<<"$err" || fail "no warning for the unrecorded hook: $err"
[ -f "$claude/b-agentic/hooks/b-old-hook.mjs" ] || fail "the script of an unrecorded hook was deleted, leaving a dangling hook"
# A chained command naming the script is still found, and an unrelated path is not.
jq '.hooks.PreToolUse += [{matcher: "Chain", hooks: [{type: "command", command: "node /opt/my-b-agentic/hooks/other.mjs && echo done"}]}]' "$claude/settings.json" >"$work/s.json" && mv "$work/s.json" "$claude/settings.json"
run "$home"
expect_ok "upgrade with an unrelated user hook path"
if grep -Fq 'other.mjs' <<<"$err"; then fail "a user path outside .claude/b-agentic/hooks was reported: $err"; fi

# The script is already gone: the recorded settings entry is still retired.
home=$(fresh_home hook-retire-file-gone)
claude="$home/.claude"
run "$home"
expect_ok "install before a vanished hook script"
plant_old_hook "$home" Notify
rm "$claude/b-agentic/hooks/b-old-hook.mjs"
run "$home"
expect_ok "upgrade when the retired hook script is already gone"
if settings_has_old_hook "$home"; then fail "the recorded hook survived its missing script"; fi

# A dry run over a retiring state writes nothing.
home=$(fresh_home hook-retire-dry-run)
claude="$home/.claude"
run "$home"
expect_ok "install before a dry-run retirement"
plant_old_hook "$home" Notify
before=$(tree "$home")
run "$home" --dry-run
expect_ok "dry-run over a retiring hook"
[ "$before" = "$(tree "$home")" ] || fail "dry-run changed files while retiring a hook"

# Order: an interrupted run has already stopped naming the script when its file removal fails.
if [ "$(id -u)" = 0 ]; then
  echo "install probe skipped: hook-retire-order (root ignores directory modes)"
else
  for mode in upgrade uninstall; do
    home=$(fresh_home "hook-retire-order-$mode")
    claude="$home/.claude"
    run "$home"
    expect_ok "install before the ordering check ($mode)"
    plant_old_hook "$home" Notify
    chmod 555 "$claude/b-agentic/hooks"
    if [ "$mode" = upgrade ]; then run "$home"; else run "$home" --uninstall; fi
    chmod 755 "$claude/b-agentic/hooks"
    [ "$rc" != 0 ] || fail "removing a script from a read-only directory should fail ($mode)"
    [ -e "$claude/b-agentic/hooks/b-old-hook.mjs" ] || fail "the script was removed despite the failure ($mode)"
    if settings_has_old_hook "$home"; then fail "settings still name the script after the run failed: a dangling hook would be possible ($mode)"; fi
    if [ "$mode" = upgrade ]; then run "$home"; else run "$home" --uninstall; fi
    expect_ok "retry after the interrupted removal ($mode)"
    [ ! -e "$claude/b-agentic/hooks/b-old-hook.mjs" ] || fail "the retry did not remove the script ($mode)"
    if [ "$mode" = upgrade ]; then
      [ "$(jq '[.settings.hooks[] | select(.hook.command | contains("b-old-hook"))] | length' "$claude/b-agentic/install.json")" = 0 ] || fail "the final manifest still records the retired hook"
      [ "$(jq -r '.files["b-agentic/hooks/b-old-hook.mjs"] == null' "$claude/b-agentic/install.json")" = true ] || fail "the final manifest still records the retired script"
      [ "$(jq -r 'has("pending")' "$claude/b-agentic/install.json")" = false ] || fail "a committed manifest still carries pending state"
    else
      [ ! -e "$claude/b-agentic/install.json" ] || fail "the retried uninstall left the manifest"
    fi
  done
fi
echo "install probe passed: hook-retire"

# --- an upgrade retires the removed Codex review gate (ADR-043): its Bash hook, CLIs, and wrappers ---
codex_files=(bin/b-codex-review bin/b-codex-guard bin/b-codex-review.mjs bin/b-codex-verdict.mjs hooks/b-codex-guard.mjs)
# plant_codex_gate <home>: simulate the previous release, which shipped the gate files and the Bash tripwire.
plant_codex_gate() {
  local claude="$1/.claude" file digest
  for file in "${codex_files[@]}"; do
    [ "$file" = hooks/b-codex-guard.mjs ] && continue
    printf 'previous release %s\n' "$file" >"$claude/b-agentic/$file"
    digest=$(sha256sum "$claude/b-agentic/$file" | cut -d' ' -f1)
    jq --arg k "b-agentic/$file" --arg d "$digest" '.files[$k] = $d' "$claude/b-agentic/install.json" >"$work/m.json" \
      && mv "$work/m.json" "$claude/b-agentic/install.json"
  done
  plant_old_hook "$1" Bash b-codex-guard.mjs
}
codex_hooks() { jq '[.. | objects | select(.command? != null and (.command | contains("b-codex-guard")))] | length' "$1/.claude/settings.json"; }

home=$(fresh_home codex-retire)
claude="$home/.claude"
run "$home"
expect_ok "install before the Codex gate removal"
plant_codex_gate "$home"
jq '.hooks.PreToolUse += [{matcher: "Bash", hooks: [{type: "command", command: "echo mine"}]}]' "$claude/settings.json" >"$work/s.json" && mv "$work/s.json" "$claude/settings.json"
printf '["/repo"]\n' >"$claude/b-agentic/codex-approved-repos.json"
run "$home"
expect_ok "upgrade that removes the Codex gate"
for file in "${codex_files[@]}"; do
  [ ! -e "$claude/b-agentic/$file" ] || fail "the upgrade left $file"
  [ "$(jq -r --arg k "b-agentic/$file" '.files[$k] == null' "$claude/b-agentic/install.json")" = true ] || fail "the manifest still records $file"
done
[ "$(codex_hooks "$home")" = 0 ] || fail "the upgrade left the Codex hook in settings"
[ "$(jq '[.settings.hooks[] | select(.hook.command | contains("b-codex-guard"))] | length' "$claude/b-agentic/install.json")" = 0 ] || fail "the manifest still records the Codex hook"
[ "$(jq -c '[.hooks.PreToolUse[] | select(.matcher == "Bash") | .hooks[].command]' "$claude/settings.json")" = '["echo mine"]' ] || fail "the user's Bash hook was lost: $(cat "$claude/settings.json")"
[ "$(cat "$claude/b-agentic/codex-approved-repos.json")" = '["/repo"]' ] || fail "the user's approval store was touched"
before=$(tree "$home")
run "$home"
expect_ok "second upgrade after the Codex gate removal"
[ "$before" = "$(tree "$home")" ] || fail "a re-run after removing the Codex gate changed files"

home=$(fresh_home codex-retire-uninstall)
claude="$home/.claude"
run "$home"
expect_ok "install before the uninstall over the Codex gate"
plant_codex_gate "$home"
printf '["/repo"]\n' >"$claude/b-agentic/codex-approved-repos.json"
run "$home" --uninstall
expect_ok "uninstall over the Codex gate"
for file in "${codex_files[@]}"; do
  [ ! -e "$claude/b-agentic/$file" ] || fail "uninstall left $file"
done
[ "$(codex_hooks "$home")" = 0 ] || fail "uninstall left the Codex hook in settings"
[ -f "$claude/b-agentic/codex-approved-repos.json" ] || fail "uninstall removed the user's approval store"

# An edited helper is kept with a warning, and an edited hook entry keeps its script.
home=$(fresh_home codex-retire-edited)
claude="$home/.claude"
run "$home"
expect_ok "install before the edited Codex gate upgrade"
plant_codex_gate "$home"
printf 'my own edit\n' >"$claude/b-agentic/bin/b-codex-review.mjs"
jq '(.hooks.PreToolUse[] | select(.matcher == "Bash") | .hooks[0]) |= (.timeout = 5)' "$claude/settings.json" >"$work/s.json" && mv "$work/s.json" "$claude/settings.json"
run "$home"
expect_ok "upgrade over an edited Codex gate"
[ -f "$claude/b-agentic/bin/b-codex-review.mjs" ] || fail "an edited retired helper was removed"
grep -Fq 'modified since install' <<<"$err" || fail "no warning for the kept edited helper: $err"
[ "$(codex_hooks "$home")" = 1 ] || fail "the user-edited Codex hook was lost"
[ -f "$claude/b-agentic/hooks/b-codex-guard.mjs" ] || fail "the script of a kept hook was deleted, leaving a dangling hook"
echo "install probe passed: codex-retire"

# --- identical unmanaged kernel content is not ownership -------------------------------------------
home=$(fresh_home kernel-source)
run "$home"
expect_ok "install to capture the kernel block"
cp "$home/.claude/CLAUDE.md" "$work/identical-claude.md"
home=$(fresh_home kernel-identical)
mkdir -p "$home/.claude"
cp "$work/identical-claude.md" "$home/.claude/CLAUDE.md"
run "$home"
expect_ok "install beside an identical kernel block"
run "$home"
expect_ok "second install beside an identical kernel block"
[ "$(jq -r '.kernel_sha256' "$home/.claude/b-agentic/install.json")" = null ] || fail "an identical unmanaged kernel block was recorded as owned"
run "$home" --uninstall
expect_ok "uninstall beside an identical kernel block"
cmp -s "$work/identical-claude.md" "$home/.claude/CLAUDE.md" || fail "uninstall changed an identical user-owned kernel block"
echo "install probe passed: kernel-identical"

# --- every destination is validated before the first write ---------------------------------------------
home=$(fresh_home preflight-backups)
mkdir -p "$home/.claude/b-agentic"
ln -s "$home/.pi/agent" "$home/.claude/b-agentic/backups"
before=$(tree "$home")
run "$home"
expect_refused "a symlinked backups directory"
[ "$before" = "$(tree "$home")" ] || fail "a symlinked backups directory left a partial install"
[ ! -e "$home/.claude/skills" ] || fail "assets were written before the backups refusal"

home=$(fresh_home preflight-manifest-leaf)
mkdir -p "$home/.claude/b-agentic"
printf '{"schema":1}\n' >"$home/real-manifest.json"
ln -s "$home/real-manifest.json" "$home/.claude/b-agentic/install.json"
before=$(tree "$home")
run "$home"
expect_refused "a symlinked manifest file"
[ "$before" = "$(tree "$home")" ] || fail "a symlinked manifest left a partial install"

home=$(fresh_home preflight-uninstall)
mkdir -p "$home/.pi/agent/ba" "$home/.claude"
printf '{"schema":1,"files":{}}\n' >"$home/.pi/agent/ba/install.json"
ln -s "$home/.pi/agent/ba" "$home/.claude/b-agentic"
pi_before=$(tree "$home/.pi")
run "$home" --uninstall
expect_refused "uninstall with the assets directory behind a Pi symlink"
[ -f "$home/.pi/agent/ba/install.json" ] && [ "$pi_before" = "$(tree "$home/.pi")" ] || fail "uninstall removed or changed a protected manifest"

home=$(fresh_home preflight-ancestor)
mkdir -p "$home/.claude"
printf 'not a directory\n' >"$home/.claude/agents"
before=$(tree "$home")
run "$home"
expect_refused "a regular file where a managed directory belongs"
[ "$before" = "$(tree "$home")" ] || fail "a file ancestor left a partial install"
[ ! -e "$home/.claude/skills" ] && [ ! -e "$home/.claude/b-agentic" ] || fail "assets were written before the ancestor refusal"
echo "install probe passed: preflight"

# --- an interrupted update is recoverable by a retry and by an uninstall --------------------------------
if [ "$(id -u)" = 0 ]; then
  echo "install probe skipped: interrupted-update (root ignores directory modes)"
else
  src2="$work/src2"
  copy_source "$src2"
  printf '\n<!-- v2 -->\n' >>"$src2/skills/b-plan/SKILL.md"
  printf '\n<!-- v2 -->\n' >>"$src2/claude/agents/b-planner.md"
  printf '\n<!-- v2 kernel -->\n' >>"$src2/references/kernel.template.md"
  jq '.mcpServers |= with_entries(if .key == "shadcn" then .value.args += ["--v2"] else . end)' "$src2/claude/configs/mcp.base.json" >"$work/mcp2.json"
  mv "$work/mcp2.json" "$src2/claude/configs/mcp.base.json"
  old_skill=$(sha256sum "$root/skills/b-plan/SKILL.md" | cut -d' ' -f1)
  for mode in retry uninstall; do
    home=$(fresh_home "interrupted-$mode")
    claude="$home/.claude"
    run "$home"
    expect_ok "install v1 ($mode)"
    chmod 555 "$claude/agents"
    run_from "$home" "$src2"
    expect_refused "an update interrupted by an unwritable agents directory ($mode)"
    grep -Fq 'interrupted' <<<"$err" || fail "the interruption message is missing ($mode): $err"
    [ "$(jq -r '.files["skills/b-plan/SKILL.md"]' "$claude/b-agentic/install.json")" = "$old_skill" ] || fail "the committed ownership was overwritten by the intent ($mode)"
    [ "$(jq -r '.pending.files["skills/b-plan/SKILL.md"] | length' "$claude/b-agentic/install.json")" -ge 1 ] || fail "the pending update was not recorded ($mode)"
    chmod 755 "$claude/agents"
    if [ "$mode" = retry ]; then
      run_from "$home" "$src2"
      expect_ok "retry after an interrupted update"
      grep -Eq 'kept|modified since install' <<<"$err" && fail "the retry treated its own interrupted update as user changes: $err"
      cmp -s "$src2/skills/b-plan/SKILL.md" "$claude/skills/b-plan/SKILL.md" || fail "the retry did not finish the skill update"
      cmp -s "$src2/claude/agents/b-planner.md" "$claude/agents/b-planner.md" || fail "the retry did not finish the agent update"
      grep -Fq '<!-- v2 kernel -->' "$claude/CLAUDE.md" || fail "the retry did not update the kernel block"
      [ "$(jq -r '.mcpServers.shadcn.args | index("--v2") != null' "$home/.claude.json")" = true ] || fail "the retry did not update the MCP server"
      [ "$(jq -r 'has("pending")' "$claude/b-agentic/install.json")" = false ] || fail "a committed manifest still carries pending state"
      run_from "$home" "$src2" --uninstall
      expect_ok "uninstall after a recovered update"
    else
      run_from "$home" "$src2" --uninstall
      expect_ok "uninstall of an interrupted update"
      grep -Fq 'modified since install' <<<"$err" && fail "uninstall treated its own interrupted update as user changes: $err"
    fi
    [ ! -e "$claude/skills" ] && [ ! -e "$claude/agents" ] && [ ! -e "$claude/b-agentic/install.json" ] && [ ! -e "$claude/b-agentic/hooks" ] || fail "uninstall left managed assets behind ($mode)"
    [ ! -e "$claude/CLAUDE.md" ] || fail "uninstall left the kernel behind ($mode)"
    [ "$(jq -r '.mcpServers // {} | length' "$home/.claude.json")" = 0 ] || fail "uninstall left MCP servers behind ($mode)"
  done
  echo "install probe passed: interrupted-update"
fi

# --- a second interruption keeps older pending ownership (retired file, pending-only server) -------
if [ "$(id -u)" = 0 ]; then
  echo "install probe skipped: repeated-interruption (root ignores directory modes)"
else
  src_new="$work/src-new"
  copy_source "$src_new"
  printf '# extra agent\n' >"$src_new/claude/agents/b-extra.md"
  printf '\n// v2\n' >>"$src_new/claude/hooks/b-verify-gate.mjs"
  src_gone="$work/src-gone"
  copy_source "$src_gone"
  printf '\n// v3\n' >>"$src_gone/claude/hooks/b-verify-gate.mjs"
  probe_entry='{"type":"stdio","command":"legacy-probe","args":[]}'
  jq --argjson entry "$probe_entry" '.mcpServers.legacy_probe = $entry' "$src_new/claude/configs/mcp.base.json" >"$work/mcp.json" && mv "$work/mcp.json" "$src_new/claude/configs/mcp.base.json"
  home=$(fresh_home repeated-interruption)
  claude="$home/.claude"
  run "$home"
  expect_ok "install the base payload"
  # Interruption 1: b-extra.md is written, then the read-only hooks directory stops the run.
  chmod 555 "$claude/b-agentic/hooks"
  run_from "$home" "$src_new"
  expect_refused "first interruption"
  [ -f "$claude/agents/b-extra.md" ] || fail "the first run should have written the extra agent before stopping"
  [ "$(jq -r '.pending.files["agents/b-extra.md"] | length' "$claude/b-agentic/install.json")" -ge 1 ] || fail "the extra agent was not recorded as pending"
  [ "$(jq -r '.pending.mcp_servers | has("legacy_probe")' "$claude/b-agentic/install.json")" = true ] || fail "the pending-only server was not recorded"
  # The server write happens after the payload, so simulate it having landed before a crash.
  jq --argjson entry "$probe_entry" '.mcpServers.legacy_probe = $entry' "$home/.claude.json" >"$work/with-probe.json" && mv "$work/with-probe.json" "$home/.claude.json"
  # Interruption 2: the next run schedules both for removal but stops before it gets there.
  run_from "$home" "$src_gone"
  expect_refused "second interruption"
  [ -f "$claude/agents/b-extra.md" ] || fail "the second run removed the extra agent despite stopping early"
  [ "$(jq -r '.pending.files["agents/b-extra.md"] | length' "$claude/b-agentic/install.json")" -ge 1 ] || fail "the second interruption dropped the pending ownership of the retired file"
  [ "$(jq -r '.pending.mcp_servers | has("legacy_probe")' "$claude/b-agentic/install.json")" = true ] || fail "the second interruption dropped the pending-only server"
  chmod 755 "$claude/b-agentic/hooks"
  run_from "$home" "$src_gone" --uninstall
  expect_ok "uninstall after two interruptions"
  grep -Fq 'modified since install' <<<"$err" && fail "uninstall treated its own pending files as user changes: $err"
  [ ! -e "$claude/agents/b-extra.md" ] || fail "uninstall left the retired file behind"
  [ "$(jq -r '.mcpServers // {} | has("legacy_probe")' "$home/.claude.json")" = false ] || fail "uninstall left the pending-only server behind"
  [ ! -e "$claude/b-agentic/install.json" ] && [ ! -e "$claude/skills" ] || fail "uninstall left managed assets behind"
  echo "install probe passed: repeated-interruption"
fi

# --- a config symlink that resolves beneath a regular file is refused before any write ----------------
for leaf in CLAUDE.md settings.json claude.json; do
  home=$(fresh_home "config-ancestor-$leaf")
  claude="$home/.claude"
  mkdir -p "$claude"
  printf 'not a directory\n' >"$home/blocker"
  case "$leaf" in
    claude.json) ln -s "$home/blocker/claude.json" "$home/.claude.json" ;;
    *) ln -s "$home/blocker/$leaf" "$claude/$leaf" ;;
  esac
  before=$(tree "$home")
  run "$home"
  expect_refused "a $leaf symlink resolving beneath a regular file"
  grep -Fq 'not a directory' <<<"$err" || fail "ancestor refusal reason missing ($leaf): $err"
  [ "$before" = "$(tree "$home")" ] || fail "a bad $leaf topology left a partial install"
  [ ! -e "$claude/skills" ] && [ ! -e "$claude/b-agentic" ] || fail "assets were written before the $leaf refusal"
done
# The same topology introduced after an install must stop an uninstall before it removes anything.
for leaf in CLAUDE.md settings.json claude.json; do
  home=$(fresh_home "uninstall-ancestor-$leaf")
  claude="$home/.claude"
  run "$home"
  expect_ok "install before the $leaf topology changes"
  printf 'not a directory\n' >"$home/blocker"
  case "$leaf" in
    claude.json)
      rm "$home/.claude.json"
      ln -s "$home/blocker/claude.json" "$home/.claude.json"
      ;;
    *)
      rm "$claude/$leaf"
      ln -s "$home/blocker/$leaf" "$claude/$leaf"
      ;;
  esac
  before=$(tree "$home")
  run "$home" --uninstall
  expect_refused "uninstall with a $leaf symlink beneath a regular file"
  [ "$before" = "$(tree "$home")" ] || fail "a refused uninstall changed files ($leaf)"
done
home=$(fresh_home claude-dir-file)
printf 'a file\n' >"$home/.claude"
run "$home"
expect_refused "the Claude directory being a regular file"
echo "install probe passed: config-ancestors"

# --- destinations that resolve to the same file are refused (each is planned independently) ---------
# alias_case <name> <setup-body>: a sandbox where two destinations alias one file before install.
for alias in settings-mcp claudemd-settings settings-manifest settings-payload hardlink; do
  home=$(fresh_home "alias-$alias")
  claude="$home/.claude"
  mkdir -p "$claude/b-agentic"
  printf '{}\n' >"$home/shared.json"
  case "$alias" in
    settings-mcp)
      ln -s "$home/shared.json" "$claude/settings.json"
      ln -s "$home/shared.json" "$home/.claude.json"
      ;;
    claudemd-settings)
      ln -s "$home/shared.json" "$claude/CLAUDE.md"
      ln -s "$home/shared.json" "$claude/settings.json"
      ;;
    settings-manifest) ln -s "$claude/b-agentic/install.json" "$claude/settings.json" ;;
    settings-payload) ln -s "$claude/skills/b-plan/SKILL.md" "$claude/settings.json" ;;
    hardlink)
      printf '{}\n' >"$claude/settings.json"
      ln "$claude/settings.json" "$home/.claude.json"
      ;;
  esac
  before=$(tree "$home")
  run "$home"
  expect_refused "install with aliased destinations ($alias)"
  grep -Fq 'resolve to the same file' <<<"$err" || fail "alias refusal reason missing ($alias): $err"
  [ "$before" = "$(tree "$home")" ] || fail "an alias left a partial install ($alias)"
  [ ! -e "$claude/skills" ] && [ ! -e "$claude/agents" ] || fail "assets were written before the alias refusal ($alias)"
done
# An alias introduced after a clean install must stop an uninstall before it removes anything.
for alias in settings-mcp claudemd-settings hardlink; do
  home=$(fresh_home "uninstall-alias-$alias")
  claude="$home/.claude"
  run "$home"
  expect_ok "install before the $alias alias appears"
  case "$alias" in
    settings-mcp)
      rm "$home/.claude.json"
      ln -s "$claude/settings.json" "$home/.claude.json"
      ;;
    claudemd-settings)
      rm "$claude/CLAUDE.md"
      ln -s "$claude/settings.json" "$claude/CLAUDE.md"
      ;;
    hardlink)
      rm "$home/.claude.json"
      ln "$claude/settings.json" "$home/.claude.json"
      ;;
  esac
  before=$(tree "$home")
  run "$home" --uninstall
  expect_refused "uninstall with aliased destinations ($alias)"
  grep -Fq 'resolve to the same file' <<<"$err" || fail "uninstall alias refusal reason missing ($alias): $err"
  [ "$before" = "$(tree "$home")" ] || fail "an alias let an uninstall change files ($alias)"
done
# Distinct targets behind symlinks keep working.
home=$(fresh_home alias-distinct)
mkdir -p "$home/.claude" "$home/dotfiles"
printf '{}\n' >"$home/dotfiles/a.json"
printf '{}\n' >"$home/dotfiles/b.json"
ln -s "$home/dotfiles/a.json" "$home/.claude/settings.json"
ln -s "$home/dotfiles/b.json" "$home/.claude.json"
run "$home"
expect_ok "install with distinct symlinked config files"
run "$home" --uninstall
expect_ok "uninstall with distinct symlinked config files"
echo "install probe passed: config-aliases"

# --- a pending-only retired file that is also a config target is refused (interrupted-update state) ----
for leaf in CLAUDE.md settings.json claude.json; do
  home=$(fresh_home "pending-alias-$leaf")
  claude="$home/.claude"
  run "$home"
  expect_ok "install before the pending-alias fixture ($leaf)"
  case "$leaf" in claude.json) config="$home/.claude.json" ;; *) config="$claude/$leaf" ;; esac
  retired="$claude/b-agentic/retired.json"
  cp "$config" "$retired"
  rm "$config"
  ln -s "$retired" "$config"
  digest=$(sha256sum "$retired" | cut -d' ' -f1)
  jq --arg d "$digest" '.pending = {files: {"b-agentic/retired.json": [$d]}, kernel: [], mcp_servers: {}}' "$claude/b-agentic/install.json" >"$work/pending-manifest.json" && mv "$work/pending-manifest.json" "$claude/b-agentic/install.json"
  before=$(tree "$home")
  run "$home"
  expect_refused "install with a pending-only retired file aliasing $leaf"
  grep -Fq 'resolve to the same file' <<<"$err" || fail "pending alias refusal reason missing ($leaf): $err"
  [ "$before" = "$(tree "$home")" ] || fail "a pending-only alias let an install change files ($leaf)"
  [ -e "$retired" ] || fail "the config target was removed as a retired file ($leaf)"
  run "$home" --uninstall
  expect_refused "uninstall with a pending-only retired file aliasing $leaf"
  [ "$before" = "$(tree "$home")" ] || fail "a pending-only alias let an uninstall change files ($leaf)"
done
echo "install probe passed: pending-aliases"

# --- a rule an earlier version shipped and this version retired is removed only if it was ours -----------
home=$(fresh_home retired-rule)
claude="$home/.claude"
run "$home"
expect_ok "install before retiring a rule"
jq '.permissions.deny += ["Write(**/.env)", "Write(**/mine)"]' "$claude/settings.json" >"$work/s.json" && mv "$work/s.json" "$claude/settings.json"
jq '.settings.permissions.deny += ["Write(**/.env)"]' "$claude/b-agentic/install.json" >"$work/m.json" && mv "$work/m.json" "$claude/b-agentic/install.json"
run "$home"
expect_ok "reinstall retiring a recorded rule"
[ "$(jq -r '.permissions.deny | index("Write(**/.env)")' "$claude/settings.json")" = null ] || fail "a retired recorded rule was kept"
[ "$(jq -r '.permissions.deny | index("Write(**/mine)") != null' "$claude/settings.json")" = true ] || fail "a user rule that was never recorded was removed"
[ "$(jq -r '.settings.permissions.deny | index("Write(**/.env)")' "$claude/b-agentic/install.json")" = null ] || fail "the retired rule is still recorded as owned"
[ "$(jq -r '.permissions.deny | index("Read(**/.env)") != null' "$claude/settings.json")" = true ] || fail "a current rule went missing"
[ "$(jq -r '[.permissions.deny[] | select(startswith("Write("))] | length' "$root/claude/configs/settings.template.json")" = 0 ] || fail "the template must not ship Write(path) rules"
echo "install probe passed: retired-rules"

# --- bootstrap: dry-run mutates nothing, clones stay out of ~/.pi --------------------------------
home=$(fresh_home bootstrap)
run "$home" --dry-run --ref='bad ref'
expect_refused "invalid ref"
run "$home" --dry-run
expect_ok "checkout dry-run"
[ ! -e "$home/.claude" ] || fail "a checkout dry-run wrote files"
srcrepo="$work/srcrepo"
copy_source "$srcrepo"
git -C "$srcrepo" init -q .
git -C "$srcrepo" add -A
git -C "$srcrepo" -c user.email=probe@example.invalid -c user.name=probe commit -qm source
clone="$work/clone"
piped() {
  local home=$1
  shift
  rc=0
  out=$(cat "$root/install.sh" | env -u CLAUDE_CONFIG_DIR HOME="$home" B_AGENTIC_REPO="$srcrepo" B_AGENTIC_DIR="$clone" bash -s -- "$@" 2>"$work/stderr") || rc=$?
  err=$(cat "$work/stderr")
}
piped "$home" --dry-run
expect_refused "piped dry-run without a checkout"
[ ! -e "$clone" ] && [ ! -e "$home/.claude" ] || fail "a piped dry-run cloned or wrote files"
piped "$home" --uninstall
expect_refused "piped uninstall without a checkout"
[ ! -e "$clone" ] || fail "a piped uninstall cloned the source"
piped "$home"
expect_ok "piped install"
[ -d "$clone/.git" ] && [ -f "$home/.claude/skills/b-plan/SKILL.md" ] || fail "piped install did not clone and install"
head_before=$(git -C "$clone" rev-parse HEAD)
printf 'next\n' >"$srcrepo/NEXT.md"
git -C "$srcrepo" add NEXT.md
git -C "$srcrepo" -c user.email=probe@example.invalid -c user.name=probe commit -qm next
piped "$home" --update --dry-run
expect_ok "piped update dry-run"
[ "$(git -C "$clone" rev-parse HEAD)" = "$head_before" ] || fail "an update dry-run advanced the checkout"
piped "$home" --update
expect_ok "piped update"
[ -f "$clone/NEXT.md" ] || fail "an update did not fast-forward the checkout"
# --- bootstrap: a requested ref or --update is applied or refused, never ignored ------------------
home=$(fresh_home bootstrap-ref)
untouched=$(tree "$home")
refused_ref() { # <label> <expected message part>: the last run was refused and HOME is unchanged
  expect_refused "$1"
  grep -Fq -- "$2" <<<"$err" || fail "$1: unexpected message: $err"
  [ "$untouched" = "$(tree "$home")" ] && [ ! -e "$home/.claude" ] || fail "$1 wrote under HOME"
}
# A clone of the probe source stands for a local checkout that is not B_AGENTIC_DIR; its origin is
# then broken, so a refusal that still ran a fetch would fail with another message.
localsrc="$work/localsrc"
git clone -q "$srcrepo" "$localsrc"
git -C "$localsrc" remote set-url origin "$work/no-such-origin"
local_run() { # <env assignment or -> [args...]
  local assign=$1
  shift
  [ "$assign" != - ] || assign=B_AGENTIC_REF=
  rc=0
  out=$(env -u CLAUDE_CONFIG_DIR HOME="$home" B_AGENTIC_DIR="$work/unused-clone" "$assign" bash "$localsrc/install.sh" "$@" 2>"$work/stderr") || rc=$?
  err=$(cat "$work/stderr")
}
local_head=$(git -C "$localsrc" rev-parse HEAD)
local_run - --ref=main
refused_ref "a local ref without --update" "needs --update"
local_run - --dry-run --ref=main
refused_ref "a local dry-run ref without --update" "needs --update"
local_run - --statusline-only --ref=main
refused_ref "a local status line ref without --update" "needs --update"
local_run B_AGENTIC_REF=main
refused_ref "a local B_AGENTIC_REF without --update" "needs --update"
local_run - --uninstall --ref=main
refused_ref "a ref with --uninstall" "no effect with --uninstall"
local_run - --uninstall --update
refused_ref "--update with --uninstall" "--update has no effect with --uninstall"
local_run - --dry-run --update --ref=main
expect_ok "a local update dry-run with a ref"
grep -Fq "would update the source checkout: $localsrc to main" <<<"$out" || fail "a local update dry-run must name the ref: $out"
[ "$local_head" = "$(git -C "$localsrc" rev-parse HEAD)" ] || fail "a refused or dry run moved the checkout"
rm -rf "$localsrc/.git"
local_run - --ref=main
refused_ref "a ref in a source without .git" "needs a git checkout"
local_run - --update
refused_ref "--update in a source without .git" "--update needs a git checkout"
local_run - --dry-run
expect_ok "a plain dry-run from a source without .git"
# Live ref installs: the tag lives on a side branch and changes one managed skill, so the
# installed content, not only the checkout commit, shows that the requested ref was synced.
clone_branch=$(git -C "$clone" symbolic-ref --short HEAD)
src_branch=$(git -C "$srcrepo" symbolic-ref --short HEAD)
git -C "$srcrepo" checkout -q -b probe-side
printf '\nprobe-ref-marker\n' >>"$srcrepo/skills/b-plan/SKILL.md"
git -C "$srcrepo" -c user.email=probe@example.invalid -c user.name=probe commit -qam marked
git -C "$srcrepo" tag probe-ref
git -C "$srcrepo" checkout -q "$src_branch"
marked=$(git -C "$srcrepo" rev-parse probe-ref)
synced_ref() { # <label> <checkout> <home>: the last run checked out the tag and installed its content
  expect_ok "$1"
  [ "$(git -C "$2" rev-parse HEAD)" = "$marked" ] || fail "$1 did not check out the ref"
  grep -Fq probe-ref-marker "$3/.claude/skills/b-plan/SKILL.md" || fail "$1 did not sync the content of the ref"
}
checkout_run() { # <home> <checkout used as B_AGENTIC_DIR or not> <script dir> [args...]
  local home=$1 clone_dir=$2 dir=$3
  shift 3
  rc=0
  out=$(env -u CLAUDE_CONFIG_DIR HOME="$home" B_AGENTIC_DIR="$clone_dir" B_AGENTIC_REF= bash "$dir/install.sh" "$@" 2>"$work/stderr") || rc=$?
  err=$(cat "$work/stderr")
}
livesrc="$work/livesrc"
git clone -q "$srcrepo" "$livesrc"
git -C "$livesrc" tag -d probe-ref >/dev/null
livehome=$(fresh_home bootstrap-ref-local)
checkout_run "$livehome" "$work/unused-clone" "$livesrc" --update --ref=probe-ref
synced_ref "a local checkout with --update and a ref" "$livesrc" "$livehome"
for flags in "" --update; do
  clonedir="$work/clonedir$flags"
  git clone -q "$srcrepo" "$clonedir"
  git -C "$clonedir" tag -d probe-ref >/dev/null
  livehome=$(fresh_home "bootstrap-ref-clonedir$flags")
  checkout_run "$livehome" "$clonedir" "$clonedir" ${flags:+"$flags"} --ref=probe-ref
  synced_ref "the clone directory with a ref ${flags:-alone}" "$clonedir" "$livehome"
done
livehome=$(fresh_home bootstrap-ref-fresh)
keep_clone=$clone
clone="$work/fresh-ref-clone"
piped "$livehome" --ref=probe-ref
synced_ref "a piped fresh clone with a ref" "$clone" "$livehome"
clone=$keep_clone
# Piped with no clone: a ref or --update needs a destination that does not exist yet, refused
# before any git call. The shim records any call, so a refusal from git itself would fail here.
shim="$work/gitshim"
mkdir -p "$shim" "$work/occupied" "$work/newline-name" "$work/empty-dest"
printf '#!/bin/sh\n: >"%s"\nexit 99\n' "$work/git-called" >"$shim/git"
chmod +x "$shim/git"
printf 'keep\n' >"$work/occupied/file"
: >"$work/newline-name/"$'\n'
printf 'keep\n' >"$work/plainfile"
ln -s "$work/no-such-target" "$work/dangling"
# alias/.. is physically $work/phys, not $work: only a lookup that follows the link finds these.
mkdir -p "$work/phys/inner" "$work/alias-fresh"
ln -s "$work/phys/inner" "$work/alias"
ln -s "$work/no-such-target" "$work/phys/linked-dangling"
livehome=$(fresh_home bootstrap-ref-occupied)
occupied_before=$(tree "$livehome")
keep_clone=$clone
keep_path=$PATH
PATH="$shim:$PATH"
for clone in "$work/occupied" "$work/newline-name" "$work/empty-dest" "$work/empty-dest/" "$work/plainfile" \
  "$work/dangling" "$work/dangling/" "$work/dangling//" "$work/dangling/." "$work/alias/../linked-dangling" \
  "$work/alias/../linked-dangling/" "$work/nothere/../occupied" "$work/nothere/../dangling" "$work/nothere/.."; do
  for flag in --ref=probe-ref --update; do
    piped "$livehome" "$flag"
    expect_refused "piped $flag into $clone"
    grep -Fq "needs a destination that does not exist yet" <<<"$err" || fail "piped $flag into $clone: unexpected message: $err"
  done
done
PATH=$keep_path
clone=$keep_clone
[ ! -e "$work/git-called" ] || fail "a refused piped run called git"
[ ! -e "$work/nothere" ] || fail "a refused piped run created a parent folder"
[ "$occupied_before" = "$(tree "$livehome")" ] && [ ! -e "$livehome/.claude" ] || fail "a refused piped run wrote under HOME"
[ "$(ls -A "$work/occupied")" = file ] && [ -z "$(ls -A "$work/empty-dest")" ] && [ ! -e "$work/no-such-target" ] || fail "a refused piped run changed the destination"
# The reverse case: the textual form of this path exists, the entry it names does not, so the run
# reaches the clone. The shim stops it there; the later checkout check does not support such a path.
livehome=$(fresh_home bootstrap-ref-alias)
clone="$work/alias/../alias-fresh"
PATH="$shim:$PATH"
piped "$livehome" --ref=probe-ref
PATH=$keep_path
clone=$keep_clone
[ -e "$work/git-called" ] || fail "a missing destination behind a symlink and .. was refused before the clone: $err"
rm -f "$work/git-called"
# Without a ref or --update an empty destination is still cloned into, as before.
livehome=$(fresh_home bootstrap-empty)
clone="$work/empty-dest"
piped "$livehome"
expect_ok "a plain piped install into an empty destination"
clone=$keep_clone
# Piped: a ref alone is applied to the existing clone, and a plain uninstall still works although
# the run turns the update setting on by itself.
grep -Fq probe-ref-marker "$home/.claude/skills/b-plan/SKILL.md" 2>/dev/null && fail "the marker was installed before the ref was asked for"
piped "$home" --ref=probe-ref
synced_ref "a piped existing clone with a ref" "$clone" "$home"
piped "$home" --uninstall --ref=probe-ref
expect_refused "piped uninstall with a ref"
piped "$home" --uninstall --update
expect_refused "piped uninstall with --update"
[ -f "$home/.claude/skills/b-plan/SKILL.md" ] || fail "a refused piped uninstall removed files"
piped "$home" --uninstall
expect_ok "plain piped uninstall"
[ ! -e "$home/.claude/skills/b-plan/SKILL.md" ] || fail "a plain piped uninstall left files"
# The later cases update this clone again, which needs it back on its branch.
git -C "$clone" checkout -q "$clone_branch"
home=$(fresh_home bootstrap-pi)
pi_before=$(tree "$home/.pi")
rc=0
out=$(cat "$root/install.sh" | env -u CLAUDE_CONFIG_DIR HOME="$home" B_AGENTIC_REPO="$srcrepo" B_AGENTIC_DIR="$home/.pi/agent/src" bash -s 2>"$work/stderr") || rc=$?
[ "$rc" = 1 ] || fail "a clone destination under ~/.pi must be refused (exit $rc)"
[ ! -e "$home/.pi/agent/src" ] && [ "$pi_before" = "$(tree "$home/.pi")" ] || fail "a refused bootstrap touched the Pi tree"
mv "$home/.pi" "$work/realpi2"
ln -s "$work/realpi2" "$home/.pi"
rc=0
out=$(cat "$root/install.sh" | env -u CLAUDE_CONFIG_DIR HOME="$home" B_AGENTIC_REPO="$srcrepo" B_AGENTIC_DIR="$home/.pi/agent/src" bash -s 2>"$work/stderr") || rc=$?
[ "$rc" = 1 ] && [ ! -e "$work/realpi2/agent/src" ] || fail "a clone destination under a symlinked ~/.pi must be refused (exit $rc)"
echo "install probe passed: bootstrap"

# --- git destination overrides and a protected .git cannot redirect an update ------------------------
home=$(fresh_home bootstrap-env)
pi_before=$(tree "$home/.pi")
rc=0
out=$(cat "$root/install.sh" | env -u CLAUDE_CONFIG_DIR HOME="$home" B_AGENTIC_REPO="$srcrepo" B_AGENTIC_DIR="$clone" GIT_DIR="$home/.pi/agent/gd" GIT_WORK_TREE="$home/.pi/agent/wt" bash -s -- --update 2>"$work/stderr") || rc=$?
[ "$rc" = 0 ] || fail "an update with GIT_DIR and GIT_WORK_TREE in the environment failed (exit $rc): $(cat "$work/stderr")"
[ ! -e "$home/.pi/agent/gd" ] && [ ! -e "$home/.pi/agent/wt" ] && [ "$pi_before" = "$(tree "$home/.pi")" ] || fail "inherited git overrides redirected an update into the Pi tree"
clone3="$work/clone3"
cp -r "$clone" "$clone3"
mv "$clone3/.git" "$home/.pi/agent/realgit"
ln -s "$home/.pi/agent/realgit" "$clone3/.git"
pi_before=$(tree "$home/.pi")
rc=0
out=$(cat "$root/install.sh" | env -u CLAUDE_CONFIG_DIR HOME="$home" B_AGENTIC_REPO="$srcrepo" B_AGENTIC_DIR="$clone3" bash -s -- --update 2>"$work/stderr") || rc=$?
[ "$rc" = 1 ] || fail "an update whose .git lives under ~/.pi must be refused (exit $rc)"
[ "$pi_before" = "$(tree "$home/.pi")" ] || fail "a refused update touched the Pi tree"
echo "install probe passed: bootstrap-git"

# --- optional components: flags, persistence, removal, legacy inference ------------------------------------
opt_state() { jq -c '.optional_components' "$1/.claude/b-agentic/install.json"; }
# opt_present <home> <id>: skill (when the component has one), routing line, rules, and server of one component are all installed.
opt_present() {
  local dir="$1/.claude" skill server
  skill=$(jq -r --arg i "$2" '.optional_components[$i].skills[0] // empty' "$root/skills/registry.yaml")
  server=$(jq -r --arg i "$2" '.optional_components[$i].mcp_servers[0]' "$root/skills/registry.yaml")
  { [ -z "$skill" ] || { [ -f "$dir/skills/$skill/SKILL.md" ] && grep -Fq "\`$skill\`" "$dir/CLAUDE.md"; }; } \
    && { ! jq -e --arg s "$server" '.mcpServers | has($s)' "$root/claude/configs/mcp.base.json" >/dev/null \
      || [ "$(jq -r --arg s "$server" '.mcpServers | has($s)' "$1/.claude.json")" = true ]; } \
    && jq -e --arg p "mcp__${server}__" '[.permissions.allow[] | select(startswith($p))] | length > 0' "$dir/settings.json" >/dev/null
}
# opt_absent <home> <id>: none of the four (or the three, for a component without a skill) is installed.
opt_absent() {
  local dir="$1/.claude" skill server
  skill=$(jq -r --arg i "$2" '.optional_components[$i].skills[0] // empty' "$root/skills/registry.yaml")
  server=$(jq -r --arg i "$2" '.optional_components[$i].mcp_servers[0]' "$root/skills/registry.yaml")
  { [ -z "$skill" ] || { [ ! -e "$dir/skills/$skill" ] && ! grep -Fq "\`$skill\`" "$dir/CLAUDE.md"; }; } \
    && [ "$(jq -r --arg s "$server" '.mcpServers | has($s)' "$1/.claude.json")" = false ] \
    && ! jq -e --arg p "mcp__${server}__" '[.permissions.allow[] | select(startswith($p))] | length > 0' "$dir/settings.json" >/dev/null
}
home=$(fresh_home optional)
run "$home" -y
expect_ok "default install"
for id in drawio notion playwright-ext; do opt_absent "$home" "$id" || fail "$id must be absent by default"; done
run "$home" -y --with=drawio,playwright-ext
expect_ok "select two components"
{ opt_present "$home" drawio && opt_present "$home" playwright-ext; } || fail "selected components must be installed"
opt_absent "$home" notion || fail "unselected components must stay absent"
home_one=$(fresh_home optional-one)
run "$home_one" -y --with=drawio
expect_ok "select one component"
{ opt_present "$home_one" drawio && opt_absent "$home_one" playwright-ext && opt_absent "$home_one" notion; } || fail "an unselected component that ships an MCP server must stay absent"
run "$home_one" -y --with=notion
expect_ok "add a second component later"
{ opt_present "$home_one" drawio && opt_present "$home_one" notion && opt_absent "$home_one" playwright-ext; } || fail "a later --with must keep the recorded choice"
run "$home" -y
expect_ok "plain re-run keeps the recorded choice"
{ opt_present "$home" drawio && opt_present "$home" playwright-ext; } || fail "a plain re-run must not drop components"
[ "$(opt_state "$home")" = '{"drawio":true,"notion":false,"playwright-ext":true}' ] || fail "selection not persisted"
before=$(tree "$home")
run "$home" -y
expect_ok "idempotent re-run"
[ "$before" = "$(tree "$home")" ] || fail "re-run changed files"
run "$home" --dry-run --with=notion
expect_ok "dry-run"
[ "$before" = "$(tree "$home")" ] || fail "dry-run changed files"
run "$home" -y --without=playwright-ext
expect_ok "deselect one of two components"
{ opt_absent "$home" playwright-ext && opt_present "$home" drawio; } || fail "deselecting must remove only that component"
# A modified skill and an edited server survive deselection (the server with a warning).
printf 'mine\n' >>"$home/.claude/skills/b-drawio/SKILL.md"
jq '.mcpServers.drawio.args += ["--mine"]' "$home/.claude.json" >"$work/edited.json"
cp "$work/edited.json" "$home/.claude.json"
run "$home" -y --without=drawio
expect_ok "deselect an edited component"
[ -f "$home/.claude/skills/b-drawio/SKILL.md" ] || fail "an edited skill must be kept"
[ "$(jq -r '.mcpServers | has("drawio")' "$home/.claude.json")" = true ] || fail "an edited server must be kept"
grep -Fq "although its optional component is not selected" <<<"$err" || fail "a kept edited server must warn: $err"
if grep -Fq "\`b-drawio\`" "$home/.claude/CLAUDE.md"; then fail "the routing line must go even when the skill is kept"; fi
# Invalid combinations refuse without changing anything.
before=$(tree "$home")
run "$home" -y --with=nope
expect_refused "unknown id"
run "$home" -y --with=drawio --without=drawio
expect_refused "same id in both flags"
run "$home" --uninstall --with=drawio
expect_refused "flag with uninstall"
[ "$before" = "$(tree "$home")" ] || fail "refusals changed files"
# A manifest that predates the choice is inferred from what it owns.
home=$(fresh_home optional-legacy)
run "$home" -y --with=drawio,playwright-ext
expect_ok "install two components"
jq 'del(.optional_components)' "$home/.claude/b-agentic/install.json" >"$work/legacy-manifest.json"
cp "$work/legacy-manifest.json" "$home/.claude/b-agentic/install.json"
run "$home" -y
expect_ok "upgrade a manifest without a recorded choice"
for id in drawio playwright-ext; do opt_present "$home" "$id" || fail "$id must be kept for an existing install"; done
opt_absent "$home" notion || fail "a component the manifest never owned must stay absent"
[ "$(opt_state "$home")" = '{"drawio":true,"notion":false,"playwright-ext":true}' ] || fail "inferred selection must be recorded"
# Notion shipped in every install before it became optional, so an install that owns it keeps it when
# its recorded choice has no notion key, and only an explicit --without removes it.
home=$(fresh_home optional-notion-upgrade)
run "$home" -y --with=notion
expect_ok "select notion"
opt_present "$home" notion || fail "--with=notion must install the server and its allow rules"
[ "$(jq -c '.mcpServers.notion' "$home/.claude.json")" = "$(jq -c '.mcpServers.notion' "$root/claude/configs/mcp.base.json")" ] || fail "the notion entry must equal the managed entry"
jq 'del(.optional_components.notion)' "$home/.claude/b-agentic/install.json" >"$work/notion-manifest.json"
cp "$work/notion-manifest.json" "$home/.claude/b-agentic/install.json"
run "$home" -y
expect_ok "upgrade a recorded choice without a notion key"
opt_present "$home" notion || fail "an install that owns notion must keep it when the recorded choice lacks the key"
[ "$(jq -r '.notion' <<<"$(opt_state "$home")")" = true ] || fail "the kept notion selection must be recorded as true"
run "$home" -y --without=notion
expect_ok "deselect notion"
opt_absent "$home" notion || fail "--without=notion must remove an owned unmodified entry and its allow rules"
[ "$(jq -r '.permissions.ask | index("mcp__notion__notion-calendar-list-events") != null' "$home/.claude/settings.json")" = true ] || fail "notion ask rules must stay after deselecting"
[ "$(jq -r '.permissions.ask | index("Skill(mcp__notion__*)") != null' "$home/.claude/settings.json")" = true ] || fail "the notion skill rule must stay after deselecting"
run "$home" -y --with=notion
expect_ok "select notion again"
jq '.mcpServers.notion.mine = true' "$home/.claude.json" >"$work/notion-edited.json"
cp "$work/notion-edited.json" "$home/.claude.json"
run "$home" -y --without=notion
expect_ok "deselect an edited notion entry"
[ "$(jq -r '.mcpServers | has("notion")' "$home/.claude.json")" = true ] || fail "an edited notion entry must be kept"
grep -Fq "although its optional component is not selected" <<<"$err" || fail "a kept edited notion entry must warn: $err"
home=$(fresh_home optional-notion-user)
run "$home" -y
expect_ok "default install before a user adds notion"
jq '.mcpServers.notion = {"type":"http","url":"https://example.invalid/notion"}' "$home/.claude.json" >"$work/notion-user.json"
cp "$work/notion-user.json" "$home/.claude.json"
run "$home" -y
expect_ok "re-run with a user-owned notion entry"
[ "$(jq -c '.mcpServers.notion' "$home/.claude.json")" = '{"type":"http","url":"https://example.invalid/notion"}' ] || fail "a user-owned notion entry must be left untouched"
# The Playwright extension server is a second entry beside playwright; its unsafe and DevTools tools keep asking.
home=$(fresh_home optional-playwright-ext)
run "$home" -y --with=playwright-ext
expect_ok "select playwright-ext"
opt_present "$home" playwright-ext || fail "--with=playwright-ext must install the server and its allow rules"
[ "$(jq -c '.mcpServers.playwright_ext' "$home/.claude.json")" = "$(jq -c '.mcpServers.playwright_ext' "$root/claude/configs/mcp.base.json")" ] || fail "the playwright_ext entry must equal the managed entry"
ext_rule() { jq -r --arg l "$1" --arg r "mcp__playwright_ext__$2" '.permissions[$l] | index($r) != null' "$home/.claude/settings.json"; }
[ "$(ext_rule allow browser_start_video)" = true ] || fail "the video tools must be allowed when selected"
for tool in browser_run_code_unsafe browser_file_upload browser_drop browser_start_tracing; do
  [ "$(ext_rule ask "$tool")" = true ] || fail "playwright_ext $tool must ask"
done
run "$home" -y --without=playwright-ext
expect_ok "deselect playwright-ext"
opt_absent "$home" playwright-ext || fail "--without=playwright-ext must remove the entry and its allow rules"
[ "$(jq -r '.mcpServers | has("playwright")' "$home/.claude.json")" = true ] || fail "deselecting playwright-ext must keep playwright"
[ "$(ext_rule ask browser_run_code_unsafe)" = true ] || fail "playwright_ext ask rules must stay after deselecting"
# The doctor accepts a selection that leaves components out, and flags a missing selected one.
home=$(fresh_home optional-doctor)
run "$home" -y --with=drawio
expect_ok "doctor install"
python3 "$root/tooling/validate/skill_doctor.py" --home "$home" >"$work/doctor.txt" || fail "skill doctor must pass for a partial selection: $(cat "$work/doctor.txt")"
rm -rf "$home/.claude/skills/b-drawio"
if python3 "$root/tooling/validate/skill_doctor.py" --home "$home" >"$work/doctor.txt"; then fail "skill doctor must flag a missing selected skill"; fi
# The doctor flags what makes a skill's helper call fail with exit 126 or 127: a wrapper that is missing, not
# executable, or execs a bun that is gone, and a missing b_run.py or artifacts.yaml. A fresh install passes.
home=$(fresh_home doctor-wrappers)
run "$home" -y
expect_ok "doctor wrapper install"
doctor_bin="$home/.claude/b-agentic/bin"
doctor_flags() {
  local what=$1 expected=$2 status=0
  python3 "$root/tooling/validate/skill_doctor.py" --home "$home" >"$work/doctor.txt" || status=$?
  [ "$status" = 1 ] || fail "skill doctor must exit 1 for $what (exit $status)"
  grep '^payload:' "$work/doctor.txt" | grep -Fq "$expected" || fail "skill doctor must name '$expected' for $what: $(cat "$work/doctor.txt")"
}
python3 "$root/tooling/validate/skill_doctor.py" --home "$home" >"$work/doctor.txt" || fail "skill doctor must pass a fresh install: $(cat "$work/doctor.txt")"
grep -Fxq 'payload: ready' "$work/doctor.txt" || fail "a fresh install must report payload ready: $(cat "$work/doctor.txt")"
chmod 600 "$doctor_bin/b-state"
doctor_flags "a wrapper without the execute bit" "b-agentic/bin/b-state (not executable)"
chmod 700 "$doctor_bin/b-state"
mv "$doctor_bin/b-snapshot" "$work/b-snapshot.saved"
doctor_flags "a missing wrapper" "b-agentic/bin/b-snapshot (wrapper missing)"
mv "$work/b-snapshot.saved" "$doctor_bin/b-snapshot"
cp -p "$doctor_bin/b-snapshot" "$work/b-snapshot.saved"
sed 's#^exec [^ ]*#exec /nonexistent/bun#' "$work/b-snapshot.saved" >"$doctor_bin/b-snapshot"
doctor_flags "a wrapper whose bun is gone" "b-agentic/bin/b-snapshot (bun path not executable)"
sed 's#^exec [^ ]*#exec bun#' "$work/b-snapshot.saved" >"$doctor_bin/b-snapshot"
doctor_flags "a wrapper with a bare bun" "b-agentic/bin/b-snapshot (no absolute bun path)"
cp -p "$work/b-snapshot.saved" "$doctor_bin/b-snapshot"
mv "$doctor_bin/b_run.py" "$work/b_run.py.saved"
doctor_flags "a missing b_run.py" "b-agentic/bin/b_run.py"
mv "$work/b_run.py.saved" "$doctor_bin/b_run.py"
mv "$doctor_bin/b_run_lib.py" "$work/b_run_lib.py.saved"
doctor_flags "a missing b_run_lib.py" "b-agentic/bin/b_run_lib.py"
mv "$work/b_run_lib.py.saved" "$doctor_bin/b_run_lib.py"
mv "$home/.claude/b-agentic/references/artifacts.yaml" "$work/artifacts.yaml.saved"
doctor_flags "a missing artifacts.yaml" "b-agentic/references/artifacts.yaml"
mv "$work/artifacts.yaml.saved" "$home/.claude/b-agentic/references/artifacts.yaml"
python3 "$root/tooling/validate/skill_doctor.py" --home "$home" >"$work/doctor.txt" || fail "skill doctor must pass again once every file is restored: $(cat "$work/doctor.txt")"
# The doctors: an unselected server is optional, a selected-but-missing one is not, and a kept modified skill is not "extra".
home=$(fresh_home optional-doctors)
run "$home" -y --with=drawio
expect_ok "doctor install"
mcp=$(python3 "$root/tooling/validate/mcp_doctor.py" --home "$home" --allow-degraded)
grep -Fq 'notion: not installed: optional' <<<"$mcp" || fail "an unselected notion must be optional: $mcp"
grep -Fq 'playwright_ext: not installed: optional' <<<"$mcp" || fail "an unselected playwright_ext must be optional: $mcp"
jq 'del(.mcpServers.drawio)' "$home/.claude.json" >"$work/no-drawio.json"
cp "$work/no-drawio.json" "$home/.claude.json"
mcp=$(python3 "$root/tooling/validate/mcp_doctor.py" --home "$home" --allow-degraded)
grep -Fq 'drawio: missing:' <<<"$mcp" || fail "a selected but missing server must be reported missing: $mcp"
home=$(fresh_home optional-kept-skill)
run "$home" -y --with=drawio
expect_ok "kept-skill install"
printf 'mine\n' >>"$home/.claude/skills/b-drawio/SKILL.md"
run "$home" -y --without=drawio
expect_ok "deselect a modified skill"
python3 "$root/tooling/validate/skill_doctor.py" --home "$home" >"$work/doctor.txt" || fail "a kept modified skill must not fail the doctor: $(cat "$work/doctor.txt")"
# draw.io: the managed entry and exactly the read-only allow rules of the policy, only when selected.
drawio_allow() { jq -c '[.permissions.allow[] | select(startswith("mcp__drawio__")) | sub("^mcp__drawio__"; "")] | sort' "$1/.claude/settings.json"; }
drawio_reads=$(jq -c '[.classes as $c | .servers.drawio.tools | to_entries[] | select($c[.value].native_permission == "allow") | .key] | sort' "$root/references/mcp_operations.yaml")
[ "$drawio_reads" = '["get_drawio_reference","search_shapes"]' ] || fail "the drawio policy must allow exactly its two reference tools: $drawio_reads"
home=$(fresh_home optional-drawio)
run "$home" -y --with=drawio
expect_ok "select drawio"
opt_present "$home" drawio || fail "--with=drawio must install the skill, routing line, server, and allow rules"
[ "$(jq -cS '.mcpServers.drawio' "$home/.claude.json")" = "$(jq -cS '.mcpServers.drawio' "$root/claude/configs/mcp.base.json")" ] || fail "the drawio entry must equal the managed entry"
[ "$(drawio_allow "$home")" = "$drawio_reads" ] || fail "exactly the drawio read tools may be allowed: $(drawio_allow "$home")"
# The doctor blocks on any referenced but unset variable, honors a default, and never prints a header value.
home=$(fresh_home doctor-env)
run "$home" -y
expect_ok "doctor environment install"
doctor_env() { mcp=$(env -u CONTEXT7_API_KEY -u PROBE_UNSET_TOKEN python3 "$root/tooling/validate/mcp_doctor.py" --home "$home" --allow-degraded); }
# context7_header <value>: the value the installed context7 entry sends.
context7_header() { jq --arg v "$1" '.mcpServers.context7.headers.CONTEXT7_API_KEY = $v' "$home/.claude.json" >"$work/doctor-env.json" && cp "$work/doctor-env.json" "$home/.claude.json"; }
doctor_env
grep -Fq 'context7: blocked: CONTEXT7_API_KEY environment variable not present' <<<"$mcp" || fail "a referenced but unset key must block: $mcp"
# shellcheck disable=SC2016 # a literal ${NAME} reference, expanded by Claude Code
context7_header 'Bearer ${PROBE_UNSET_TOKEN}'
doctor_env
grep -Fq 'context7: blocked: PROBE_UNSET_TOKEN environment variable not present' <<<"$mcp" || fail "any referenced but unset variable must block: $mcp"
# shellcheck disable=SC2016
context7_header 'Bearer ${PROBE_UNSET_TOKEN:-synthetic-default}'
doctor_env
grep -Fq 'context7: configured:' <<<"$mcp" || fail "a reference with a default needs no variable: $mcp"
context7_header 'Bearer synthetic-literal'
doctor_env
grep -Fq 'context7: configured: remote endpoint present; not connected' <<<"$mcp" || fail "an entry without an env reference needs no variable: $mcp"
if grep -Fq 'synthetic-literal' <<<"$mcp"; then fail "the doctor must not print a header value"; fi
# A user's own differing entry is kept, selected or not.
home=$(fresh_home optional-drawio-user)
user_entry='{"type":"http","url":"http://127.0.0.1:9/mcp","headers":{"Authorization":"Bearer synthetic-user"}}'
printf '{"mcpServers":{"drawio":%s}}\n' "$user_entry" >"$home/.claude.json"
run "$home" -y --with=drawio
expect_ok "select drawio over a user entry"
grep -Fq "kept your existing MCP server 'drawio'" <<<"$err" || fail "a kept user drawio entry must warn: $err"
opt_present "$home" drawio || fail "the skill and allow rules must install beside a user drawio entry"
[ "$(jq -c '.mcpServers.drawio' "$home/.claude.json")" = "$user_entry" ] || fail "the user's drawio entry changed"
run "$home" -y --without=drawio
expect_ok "deselect drawio"
[ "$(jq -c '.mcpServers.drawio' "$home/.claude.json")" = "$user_entry" ] || fail "deselecting changed the user's drawio entry"
[ ! -e "$home/.claude/skills/b-drawio" ] || fail "deselecting must remove the unmodified b-drawio skill"
if grep -Fq "\`b-drawio\`" "$home/.claude/CLAUDE.md"; then fail "deselecting must remove the b-drawio routing line"; fi
[ "$(drawio_allow "$home")" = '[]' ] || fail "deselecting must remove the drawio allow rules"
[ "$(jq -r '.permissions.ask | index("mcp__drawio__open_drawio_xml") != null' "$home/.claude/settings.json")" = true ] || fail "drawio ask rules must stay after deselecting"
echo "install probe passed: optional-components"

# No installed skill points at an optional skill that is not installed, and an installed one keeps its source bytes.
home=$(fresh_home optional-references)
run "$home" -y
expect_ok "default install"
for installed in "$home"/.claude/skills/*/SKILL.md; do
  if grep -Fq '**b-drawio**' "$installed"; then fail "a default install must not reference the uninstalled b-drawio skill: $installed"; fi
done
run "$home" -y --with=drawio
expect_ok "select drawio"
cmp -s "$root/skills/b-drawio/SKILL.md" "$home/.claude/skills/b-drawio/SKILL.md" || fail "the installed b-drawio skill must keep its generated bytes"
python3 "$root/tooling/validate/skill_doctor.py" --home "$home" >"$work/doctor.txt" || fail "skill doctor must pass for a selected skill: $(cat "$work/doctor.txt")"
run "$home" -y --without=drawio
expect_ok "deselect drawio"
before=$(tree "$home")
run "$home" -y
expect_ok "re-run after deselect"
[ "$before" = "$(tree "$home")" ] || fail "a plain re-run after deselect must change nothing"
echo "install probe passed: optional-references"

# --- status line only: one script and one settings entry, upgradeable, removable, never over a full install ---
home=$(fresh_home statusline-only)
pi_before=$(tree "$home/.pi")
mkdir -p "$home/.claude"
printf '{"theme":"dark"}\n' >"$home/.claude/settings.json"
run "$home" -y --statusline-only --dry-run
expect_ok "status line dry-run"
[ ! -e "$home/.claude/b-agentic" ] || fail "a status-line dry-run must write nothing"
run "$home" -y --statusline-only
expect_ok "status line only install"
claude="$home/.claude"
[ -f "$claude/b-agentic/bin/b-statusline.mjs" ] || fail "the status line script must be installed"
cmp -s "$root/claude/bin/b-statusline.mjs" "$claude/b-agentic/bin/b-statusline.mjs" || fail "status line script differs from source"
# The template names bare `bun`; the installer swaps in the absolute path it found.
[ "$(jq -r '.statusLine.command' "$claude/settings.json")" = "$(jq -r '.statusLine.command' "$root/claude/configs/settings.template.json" | sed "s|^bun |$(command -v bun) |")" ] || fail "the status line entry must match the template"
[ "$(jq -r '.theme' "$claude/settings.json")" = dark ] || fail "existing settings must be preserved"
[ "$(jq -r 'has("permissions") or has("hooks")' "$claude/settings.json")" = false ] || fail "no permissions or hooks may be added: $(cat "$claude/settings.json")"
[ ! -e "$claude/skills" ] && [ ! -e "$claude/agents" ] && [ ! -e "$claude/CLAUDE.md" ] && [ ! -e "$home/.claude.json" ] || fail "status-line-only must not install skills, agents, the kernel, or MCP servers"
[ "$(find "$claude/b-agentic" -type f -not -path '*/backups/*' | wc -l | tr -d ' ')" = 2 ] || fail "only the script and the manifest may be installed: $(find "$claude/b-agentic" -type f)"
[ "$(jq -r '.scope' "$claude/b-agentic/install.json")" = statusline ] || fail "the manifest must record the status-line scope"
before=$(tree "$home")
run "$home" -y --statusline-only
expect_ok "status line re-run"
[ "$before" = "$(tree "$home")" ] || fail "a status-line re-run must change nothing"
# Flags that make no sense with it are refused.
run "$home" -y --statusline-only --with=drawio
expect_refused "--statusline-only with --with"
run "$home" -y --statusline-only --uninstall
expect_refused "--statusline-only with --uninstall"
# install.sh accepts --runtime=claude (a no-op); unknown runtimes and --migrate-legacy stay refused (ADR-020).
run "$home" -y --statusline-only --dry-run --runtime=claude
expect_ok "--runtime=claude is accepted"
for runtime in both codex; do
  run "$home" -y --dry-run --runtime=$runtime
  expect_refused "--runtime=$runtime"
  grep -Fq 'ADR-020' <<<"$err$out" || fail "the --runtime=$runtime refusal must point to ADR-020: $err $out"
done
run "$home" -y --dry-run --migrate-legacy
expect_refused "--migrate-legacy is no longer accepted"
# A plain uninstall removes exactly what it installed and restores the user's settings.
run "$home" --uninstall
expect_ok "status line uninstall"
[ ! -e "$claude/b-agentic/bin" ] || fail "the status line script must be removed"
[ "$(jq -c . "$claude/settings.json")" = '{"theme":"dark"}' ] || fail "uninstall must leave only the user's settings: $(cat "$claude/settings.json")"
[ "$pi_before" = "$(tree "$home/.pi")" ] || fail "status line install changed the Pi tree"
# A user-owned status line is kept, with a warning.
printf '{"statusLine":{"type":"command","command":"mine"}}\n' >"$claude/settings.json"
run "$home" -y --statusline-only
expect_ok "status line over a user-owned one"
[ "$(jq -r '.statusLine.command' "$claude/settings.json")" = mine ] || fail "a user-owned status line must be kept"
grep -Fq 'already sets a status line' <<<"$err" || fail "the kept status line must be reported: $err"
run "$home" --uninstall
expect_ok "uninstall beside a user-owned status line"
[ "$(jq -r '.statusLine.command' "$claude/settings.json")" = mine ] || fail "uninstall must keep the user's status line"
# A full install upgrades a status-line-only one in place; the reverse is refused.
home=$(fresh_home statusline-upgrade)
run "$home" -y --statusline-only
expect_ok "status line before full install"
run "$home" -y
expect_ok "full install over a status-line-only one"
[ "$(jq -r 'has("scope")' "$home/.claude/b-agentic/install.json")" = false ] || fail "a full install must drop the status-line scope"
[ "$(jq -r '.settings.statusLine | length' "$home/.claude/b-agentic/install.json")" = 1 ] || fail "the status line must stay owned after the upgrade"
before=$(tree "$home")
run "$home" -y --statusline-only
expect_refused "status line only over a full install"
grep -Fq 'records a full b-agentic install' <<<"$err" || fail "the refusal must explain: $err"
[ "$before" = "$(tree "$home")" ] || fail "a refused status-line-only run must write nothing"
# The scope guard also holds on every re-read of the manifest (the one after a confirmation prompt): a full
# install that lands while a status-line-only run is waiting must be refused, not planned as retired files.
guard_out=$(
  HOME="$home" PYTHONDONTWRITEBYTECODE=1 python3 - "$root" <<'PY' 2>&1
import sys
sys.path.insert(0, sys.argv[1] + "/tooling/install")
import claude_install as ci
installer = ci.Installer(__import__("pathlib").Path(sys.argv[1]), False, False, None, [], [], True)
try:
    installer.validate_destinations()
except ci.InstallError as exc:
    print("refused:", exc)
else:
    print("not refused")
PY
) || fail "scope guard probe crashed: $guard_out"
grep -Fq 'refused: ' <<<"$guard_out" || fail "validate_destinations must refuse a full manifest in status-line-only mode: $guard_out"
run "$home" --uninstall
expect_ok "full uninstall after upgrade"
[ "$(jq -c . "$home/.claude/settings.json")" = '{}' ] || fail "full uninstall must remove the status line too: $(cat "$home/.claude/settings.json")"
echo "install probe passed: statusline-only"

# --- terminal UI: header and confirm on a pty, reading answers from /dev/tty, stdin piped ----------------
cat >"$work/pty-run.py" <<'PY'
import os, pty, select, signal, subprocess, sys, time

home, *answers = sys.argv[1:]
env = {k: v for k, v in os.environ.items() if k not in {"NO_COLOR", "CLAUDE_CONFIG_DIR", "B_AGENTIC_CLAUDE_DIR", "B_AGENTIC_CLICKUP_MCP"}}
env.update(HOME=home, TERM="xterm-256color")
pid, fd = pty.fork()
if pid == 0:
    keep = {
        k: os.environ[k]
        for k in (
            "PROBE_ROOT",
            "PROBE_CMD",
            "B_AGENTIC_REPO",
            "B_AGENTIC_DIR",
            "PROBE_CURL_LOG",
            "PROBE_CURL_FAIL_URL",
            "PROBE_BIN_TARGET",
            "PROBE_RTK_LOG",
            "PROBE_TRACE_LOG",
            "PROBE_RTK_BAD_UTF8",
            "PROBE_RTK_SIGINT",
        )
        if k in os.environ
    }
    os.execvpe("bash", ["bash", "-c", os.environ["PROBE_CMD"]], {**env, **keep})
buf, start, last, since = b"", time.time(), time.time(), b""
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


while fd_open and time.time() - last < 20 and time.time() - start < 45:
    ready, _, _ = select.select([fd], [], [], 0.3)
    if ready:
        chunk = drain_fd()
        if chunk:
            buf, since, last = buf + chunk, since + chunk, time.time()
    # An answer is typed only once its prompt is on screen: input sent while the installer is still computing
    # (slow on a loaded runner) is flushed by the prompt's terminal-mode switch and the run then waits forever.
    elif answers and time.time() - last > 0.5 and (b"[Y/n]" in since or b"[y/N]" in since or b"Enter confirms" in since):
        answer = answers.pop(0)
        if answer.startswith("!"):  # a shell command run while the prompt is open; the prompt stays on screen
            subprocess.run(answer[1:], shell=True, env=env, check=True, timeout=15)
            last = time.time()
        else:
            os.write(fd, (answer + "\n").encode())
            last, since = time.time(), b""
    elif not answers and time.time() - last > 3:
        break
# Reap the child with a bound: a prompt that never got its answer would otherwise block here until the CI job
# limit. A child still alive after the grace period is killed and reported with what it printed.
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
# shellcheck disable=SC2016 # expanded by the child shell, which gets PROBE_ROOT in its environment
piped_install='echo ignored | bash "$PROBE_ROOT/install.sh"'
# shellcheck disable=SC2016
piped_bootstrap='cat "$PROBE_ROOT/install.sh" | bash -s'
present_stubs="$work/present-stubs"
mkdir -p "$present_stubs"
for tool in claude codegraph herdr-app; do
  printf '#!/bin/sh\nexit 0\n' >"$present_stubs/$tool"
done
cat >"$present_stubs/rtk" <<'SH'
#!/bin/sh
if [ "$1" = "init" ] && [ "$2" = "--show" ]; then
  printf '[ok] settings.json: RTK hooks configured (PreToolUse)\n'
fi
exit 0
SH
chmod +x "$present_stubs"/*

# tui_run <home> <command> [answers...]: the command on a pty with the answers typed in order.
tui_run() {
  local home=$1 command=$2
  shift 2
  PATH="$present_stubs:$PATH" PROBE_ROOT="$root" PROBE_CMD="$command" python3 "$work/pty-run.py" "$home" "$@" || fail "pty harness failed"
}
tui_run_refused() {
  local home=$1 command=$2
  shift 2
  local pty_rc=0
  PATH="$present_stubs:$PATH" PROBE_ROOT="$root" PROBE_CMD="$command" python3 "$work/pty-run.py" "$home" "$@" || pty_rc=$?
  [ "$pty_rc" -ne 0 ] || fail "expected pty command to fail: $command"
}
# tui_run_path <home> <path> <command> [answers...]: like tui_run with an explicit PATH.
tui_run_path() {
  local home=$1 path=$2 command=$3
  shift 3
  PATH="$path" PROBE_ROOT="$root" PROBE_CMD="$command" python3 "$work/pty-run.py" "$home" "$@" || fail "pty harness failed"
}
# Harness control: a child emitting expected output and exiting nonzero must fail the harness.
pty_fail_rc=0
PROBE_ROOT="$root" PROBE_CMD='printf "Installed\n"; exit 7' python3 "$work/pty-run.py" "$work" >/dev/null || pty_fail_rc=$?
[ "$pty_fail_rc" -eq 7 ] || fail "pty harness must propagate nonzero child status (got $pty_fail_rc)"
home=$(fresh_home tui)
tui_out=$(tui_run_refused "$home" "$piped_install" "" n)
grep -Fq 'Installation Summary' <<<"$tui_out" || fail "TUI summary box missing: $tui_out"
grep -Fq '┌' <<<"$tui_out" || fail "TUI header missing: $tui_out"
if grep -Fq '█' <<<"$tui_out"; then fail "the block-letter logo must not be drawn: $tui_out"; fi
grep -Fq 'Proceed with installation?' <<<"$tui_out" || fail "TUI confirm missing: $tui_out"
[ ! -e "$home/.claude/b-agentic/install.json" ] && [ ! -e "$home/.claude/skills" ] || fail "declining the confirm must change nothing"
tui_out=$(tui_run "$home" "$piped_install" "" y)
grep -Fq 'Installed' <<<"$tui_out" || fail "TUI installed box missing: $tui_out"
[ -f "$home/.claude/b-agentic/install.json" ] || fail "accepting the confirm must install"
[ "$(jq -r '.mcpServers | has("clickup")' "$home/.claude.json")" = false ] || fail "ClickUp stays off when declined"
# Excluded modes keep the plain output even on a terminal (no header, no boxes, no questions).
for mode in --dry-run --yes --uninstall; do
  tui_out=$(tui_run "$home" "$piped_install $mode")
  if grep -Fq '┌' <<<"$tui_out" || grep -Fq 'Installation Summary' <<<"$tui_out"; then fail "$mode must keep plain output: $tui_out"; fi
  grep -Fq 'b-agentic ' <<<"$tui_out" || fail "$mode printed no summary: $tui_out"
done
# Declining a piped bootstrap leaves the Claude configuration untouched.
home=$(fresh_home tui-bootstrap)
tui_out=$(B_AGENTIC_REPO="$srcrepo" B_AGENTIC_DIR="$home/src" tui_run_refused "$home" "$piped_bootstrap" "" n)
grep -Fq 'Proceed with installation?' <<<"$tui_out" || fail "bootstrap confirm missing: $tui_out"
[ ! -e "$home/.claude/b-agentic/install.json" ] && [ ! -e "$home/.claude/skills" ] || fail "declining a bootstrap must leave ~/.claude untouched"
# A destination alias created while the confirm is open is refused before any write.
home=$(fresh_home tui-alias)
# shellcheck disable=SC2016 # expanded by the harness shell, whose HOME is the sandbox
alias_cmd='!mkdir -p "$HOME/.claude" && ln -s "$HOME/.claude/settings.json" "$HOME/.claude.json"'
tui_out=$(tui_run_refused "$home" "$piped_install" "" "$alias_cmd" y)
grep -Fq 'resolve to the same file' <<<"$tui_out" || fail "an alias created during the confirm must be refused: $tui_out"
[ ! -e "$home/.claude/b-agentic/install.json" ] && [ ! -e "$home/.claude/skills" ] && [ ! -e "$home/.claude/settings.json" ] || fail "a refused alias must leave ~/.claude untouched"
# The bootstrap's clone/update lines are shown as steps under the header, not printed before it.
home=$(fresh_home tui-notes)
for expected in 'Cloning source' 'Updating source'; do
  tui_out=$(B_AGENTIC_REPO="$srcrepo" B_AGENTIC_DIR="$home/src" tui_run_refused "$home" "$piped_bootstrap" "" n)
  line=$(grep -nF "$expected" <<<"$tui_out" | head -1 | cut -d: -f1)
  header=$(grep -nF '┌' <<<"$tui_out" | head -1 | cut -d: -f1)
  [ -n "$line" ] && [ -n "$header" ] && [ "$header" -lt "$line" ] || fail "'$expected' must appear after the header: $tui_out"
done
# The checkbox list: nothing is checked on a fresh install; Space toggles the highlighted item.
home=$(fresh_home tui-checkbox)
tui_out=$(tui_run "$home" "$piped_install" " " y)
grep -Fq 'Enter confirms' <<<"$tui_out" || fail "the checkbox list must be shown: $tui_out"
grep -Fq '[ ] Notion' <<<"$tui_out" || fail "unselected components must show an empty box: $tui_out"
opt_present "$home" drawio || fail "the toggled component must be installed"
opt_absent "$home" notion || fail "an untouched component must stay absent"
tui_out=$(tui_run "$home" "$piped_install" "" y)
opt_present "$home" drawio || fail "Enter on a re-sync must keep the installed component"
tui_out=$(tui_run "$home" "$piped_install" " " y)
opt_absent "$home" drawio || fail "unchecking an installed component must remove it"
tui_out=$(tui_run "$home" "$piped_install --with=notion" y)
if grep -Fq 'Enter confirms' <<<"$tui_out"; then fail "--with must skip the checkbox: $tui_out"; fi
opt_present "$home" notion || fail "--with must install the component"
echo "install probe passed: tui"

# --- opt-in vendor tool prompts (AC-1, AC-2, AC-3, AC-5, AC-7, AC-8) ---------------------------------
# flat <text>: the text on one line without colors or box borders, so a warning wrapped inside a box can be matched whole.
flat() { printf '%s' "$1" | sed $'s/\033\\[[0-9;]*m//g; s/│/ /g' | tr '\r\n' '  ' | tr -s ' '; }
novendor="$work/novendor-bin"
mkdir -p "$novendor"
for util in bash sh env python3 git bun jq cat echo mkdir rm mv cp ln chmod touch tr head cut grep find sort xargs sha256sum dirname basename readlink mktemp sed awk wc ls test '['; do
  resolved=$(command -v "$util" 2>/dev/null || true)
  if [ -n "$resolved" ] && [ -x "$resolved" ]; then
    ln -sf "$resolved" "$novendor/$util"
  fi
done
for forbidden in claude rtk codegraph herdr-app curl; do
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
if [ -n "${PROBE_CURL_FAIL_URL:-}" ]; then
  case "$url" in *"$PROBE_CURL_FAIL_URL"*) printf 'exit 22\n'; exit 0 ;; esac
fi
case "$url" in
  https://claude.ai/install.sh)
    printf '#!/bin/sh\nmkdir -p "%s"\nprintf "#!/bin/sh\\nexit 0\\n" >"%s/claude"\nchmod +x "%s/claude"\n' \
      "$PROBE_BIN_TARGET" "$PROBE_BIN_TARGET" "$PROBE_BIN_TARGET"
    ;;
  https://raw.githubusercontent.com/rtk-ai/rtk/*)
    printf '#!/bin/sh\nmkdir -p "$HOME/.local/bin"\ncat >"$HOME/.local/bin/rtk" <<'"'"'RTK'"'"'\n#!/bin/sh\necho "rtk $*" >>"%s"\nif [ -n "${PROBE_TRACE_LOG:-}" ]; then echo "rtk $*" >>"$PROBE_TRACE_LOG"; fi\nif [ "$1" = init ] && [ "$2" = --show ]; then\n  if [ -n "${PROBE_RTK_BAD_UTF8:-}" ]; then\n    printf "\\377\\376\\375\\n"\n    exit 0\n  fi\n  if [ -n "${PROBE_RTK_SIGINT:-}" ]; then\n    kill -INT $$\n  fi\n  if [ -f "$HOME/.rtk-hook-done" ]; then\n    printf "[ok] settings.json: RTK hooks configured (PreToolUse)\\n"\n  else\n    printf "[--] settings.json: not configured\\n"\n  fi\n  exit 0\nfi\nif [ "$1" = init ] && [ "$2" = -g ] && [ "$3" = --hook-only ] && [ "$4" = --auto-patch ]; then\n  touch "$HOME/.rtk-hook-done"\n  exit 0\nfi\nexit 0\nRTK\nchmod +x "$HOME/.local/bin/rtk"\n' "$PROBE_RTK_LOG"
    ;;
  https://raw.githubusercontent.com/colbymchenry/codegraph/*)
    printf '#!/bin/sh\nmkdir -p "%s"\nprintf "#!/bin/sh\\nexit 0\\n" >"%s/codegraph"\nchmod +x "%s/codegraph"\n' \
      "$PROBE_BIN_TARGET" "$PROBE_BIN_TARGET" "$PROBE_BIN_TARGET"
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

# AC-1: all missing -> manifest exists before first vendor prompt -> accept all -> exact ordered trace.
home=$(fresh_home vendor-accept)
vbin="$work/vbin-accept"
curl_log="$work/curl-accept.log"
rtk_log="$work/rtk-accept.log"
trace_log="$work/trace-accept.log"
: >"$curl_log"
: >"$rtk_log"
: >"$trace_log"
# shellcheck disable=SC2016
manifest_check='!test -f "$HOME/.claude/b-agentic/install.json"'
tui_out=$(PROBE_CURL_LOG="$curl_log" PROBE_BIN_TARGET="$vbin" PROBE_RTK_LOG="$rtk_log" PROBE_TRACE_LOG="$trace_log" \
  tui_run_path "$home" "$curl_bin:$vbin:$novendor" "$piped_install" "" y "$manifest_check" y y y y y)
expected_trace=$(
  cat <<'TRACE'
curl -fsSL https://claude.ai/install.sh
curl -fsSL https://raw.githubusercontent.com/rtk-ai/rtk/refs/heads/master/install.sh
curl -fsSL https://raw.githubusercontent.com/colbymchenry/codegraph/main/install.sh
curl -fsSL https://releases.herdr.dev/app/install.sh
rtk init --show
rtk init -g --hook-only --auto-patch
TRACE
)
[ "$(cat "$trace_log")" = "$expected_trace" ] || fail "AC-1 ordered trace mismatch: $(cat "$trace_log")"
grep -Fq '.local/bin' <<<"$tui_out" || fail "AC-1 must warn to add ~/.local/bin to PATH: $tui_out"
[ -x "$vbin/claude" ] && [ -x "$home/.local/bin/rtk" ] && [ -x "$vbin/codegraph" ] && [ -x "$vbin/herdr-app" ] || fail "AC-1 stubs were not installed"
grep -Fq 'open Herdr once' <<<"$(flat "$tui_out")" || fail "AC-1 must tell the user to open Herdr once when its config home is missing: $tui_out"
if grep -Fq 'Install or update herdr-mods' <<<"$tui_out"; then fail "AC-1 must not offer herdr-mods without a Herdr config home: $tui_out"; fi
[ ! -e "$home/.config/herdr-app" ] || fail "AC-1 b-agentic must never create the Herdr config home"

# AC-2: decline (n / Enter) -> no curl or rtk init call, b-agentic installed.
home=$(fresh_home vendor-decline)
curl_log="$work/curl-decline.log"
rtk_log="$work/rtk-decline.log"
: >"$curl_log"
: >"$rtk_log"
tui_out=$(PROBE_CURL_LOG="$curl_log" PROBE_BIN_TARGET="$work/vbin-decline" PROBE_RTK_LOG="$rtk_log" \
  tui_run_path "$home" "$curl_bin:$novendor" "$piped_install" "" y n "" n n)
[ ! -s "$curl_log" ] || fail "AC-2 declining must not call curl: $(cat "$curl_log")"
[ ! -s "$rtk_log" ] || fail "AC-2 declining must not call rtk: $(cat "$rtk_log")"
[ -f "$home/.claude/b-agentic/install.json" ] || fail "AC-2 b-agentic must still install"

# AC-3: rtk in ~/.local/bin with hook unconfigured -> prompts once; re-run when configured -> no hook prompt.
home=$(fresh_home vendor-rtk-hook)
mkdir -p "$home/.local/bin"
vbin="$work/vbin-rtk-hook"
mkdir -p "$vbin"
printf '#!/bin/sh\nexit 0\n' >"$vbin/claude"
printf '#!/bin/sh\nexit 0\n' >"$vbin/codegraph"
printf '#!/bin/sh\nexit 0\n' >"$vbin/herdr-app"
chmod +x "$vbin/claude" "$vbin/codegraph" "$vbin/herdr-app"
rtk_log="$work/rtk-hook-only.log"
: >"$rtk_log"
cat >"$home/.local/bin/rtk" <<SH
#!/bin/sh
echo "rtk \$*" >>"$rtk_log"
if [ "\$1" = init ] && [ "\$2" = --show ]; then
  if [ -f "\$HOME/.rtk-hook-done" ]; then
    printf '[ok] settings.json: RTK hooks configured (PreToolUse)\n'
  else
    printf '[--] settings.json: not configured\n'
  fi
  exit 0
fi
if [ "\$1" = init ] && [ "\$2" = -g ] && [ "\$3" = --hook-only ] && [ "\$4" = --auto-patch ]; then
  touch "\$HOME/.rtk-hook-done"
  exit 0
fi
exit 0
SH
chmod +x "$home/.local/bin/rtk"
tui_out=$(tui_run_path "$home" "$curl_bin:$vbin:$novendor" "$piped_install" "" y y)
grep -Fq 'Configure RTK Claude Code hook' <<<"$tui_out" || fail "AC-3 hook prompt missing when unconfigured: $tui_out"
grep -Fxq 'rtk init -g --hook-only --auto-patch' "$rtk_log" || fail "AC-3 hook command did not run: $(cat "$rtk_log")"
: >"$rtk_log"
tui_out=$(tui_run_path "$home" "$curl_bin:$vbin:$novendor" "$piped_install" "" y)
if grep -Fq 'Configure RTK Claude Code hook' <<<"$tui_out"; then fail "AC-3 hook prompt must not appear once configured: $tui_out"; fi
grep -Fxq 'rtk init --show' "$rtk_log" || fail "AC-3 rtk init --show did not run"
if grep -Fq 'hook-only' "$rtk_log"; then fail "AC-3 must not re-run hook init when configured"; fi

# AC-5: -y, --dry-run, --uninstall, --statusline-only on terminal + non-terminal stdout -> no vendor prompt or curl.
home=$(fresh_home vendor-modes)
curl_log="$work/curl-modes.log"
prove_curl_log "$curl_bin/curl" "$curl_log"
for mode in -y --dry-run --statusline-only --uninstall; do
  if [ "$mode" = --statusline-only ]; then
    home_sl=$(fresh_home vendor-sl)
    tui_out=$(PROBE_CURL_LOG="$curl_log" tui_run_path "$home_sl" "$curl_bin:$novendor" "$piped_install $mode" y)
  elif [ "$mode" = --uninstall ]; then
    tui_out=$(PROBE_CURL_LOG="$curl_log" tui_run_path "$home" "$curl_bin:$novendor" "$piped_install $mode")
  else
    tui_out=$(PROBE_CURL_LOG="$curl_log" tui_run_path "$home" "$curl_bin:$novendor" "$piped_install $mode")
  fi
  if grep -Fq '[y/N]' <<<"$tui_out"; then fail "AC-5 $mode must not show vendor prompts: $tui_out"; fi
done
[ ! -s "$curl_log" ] || fail "AC-5 excluded modes must not call curl: $(cat "$curl_log")"
rc=0
env -u CLAUDE_CONFIG_DIR -u B_AGENTIC_CLAUDE_DIR -u B_AGENTIC_CLICKUP_MCP PROBE_CURL_LOG="$curl_log" HOME="$home" PATH="$curl_bin:$novendor" bash "$root/install.sh" >"$work/non-tty.out" 2>"$work/non-tty.err" || rc=$?
[ "$rc" -eq 0 ] || fail "AC-5 non-tty install failed: $(cat "$work/non-tty.err")"
[ ! -s "$curl_log" ] || fail "AC-5 non-tty must not call curl: $(cat "$curl_log")"

# AC-7: curl missing -> warning names skipped tools, all three curl prompts absent, exit 0.
home=$(fresh_home vendor-nocurl)
tui_out=$(tui_run_path "$home" "$novendor" "$piped_install" "" y)
grep -Fq 'curl is not on PATH; skipped offering claude, rtk, codegraph, herdr-app' <<<"$tui_out" || fail "AC-7 missing curl warning absent: $tui_out"
for skipped in claude rtk codegraph herdr-app; do
  if grep -Fq "Install $skipped" <<<"$tui_out"; then fail "AC-7 must not prompt for $skipped when curl is missing: $tui_out"; fi
done
[ -f "$home/.claude/b-agentic/install.json" ] || fail "AC-7 b-agentic must complete when curl is missing"

# AC-8: vendor command exits nonzero -> warns with name & status, later prompts still run, exit 0.
home=$(fresh_home vendor-fail)
vbin="$work/vbin-fail"
curl_log="$work/curl-fail.log"
rtk_log="$work/rtk-fail.log"
: >"$curl_log"
: >"$rtk_log"
tui_out=$(PROBE_CURL_LOG="$curl_log" PROBE_CURL_FAIL_URL="rtk-ai/rtk" PROBE_BIN_TARGET="$vbin" PROBE_RTK_LOG="$rtk_log" \
  tui_run_path "$home" "$curl_bin:$vbin:$novendor" "$piped_install" "" y y y y y)
grep -Fq 'rtk install exited with status 22' <<<"$tui_out" || fail "AC-8 failure warning missing: $tui_out"
[ -x "$vbin/claude" ] && [ -x "$vbin/codegraph" ] && [ -x "$vbin/herdr-app" ] || fail "AC-8 remaining tools must still be offered and installed"
[ -f "$home/.claude/b-agentic/install.json" ] || fail "AC-8 b-agentic install must remain intact"

# R2-3 regression: invalid UTF-8 from rtk init --show stays non-blocking and manifest stays intact.
home=$(fresh_home vendor-rtk-utf8)
vbin="$work/vbin-rtk-utf8"
curl_log="$work/curl-utf8.log"
rtk_log="$work/rtk-utf8.log"
: >"$curl_log"
: >"$rtk_log"
tui_out=$(PROBE_CURL_LOG="$curl_log" PROBE_BIN_TARGET="$vbin" PROBE_RTK_LOG="$rtk_log" PROBE_RTK_BAD_UTF8=1 \
  tui_run_path "$home" "$curl_bin:$vbin:$novendor" "$piped_install" "" y y y y y n)
[ -f "$home/.claude/b-agentic/install.json" ] || fail "R2-3 utf8 manifest missing"
grep -Fxq 'rtk init --show' "$rtk_log" || fail "R2-3 utf8 rtk init --show did not run"

# R2-3 regression: KeyboardInterrupt during rtk init --show is caught and returns cleanly with manifest intact.
home=$(fresh_home vendor-rtk-sigint)
mkdir -p "$home/.local/bin"
vbin="$work/vbin-rtk-sigint"
mkdir -p "$vbin"
printf '#!/bin/sh\nexit 0\n' >"$vbin/claude"
printf '#!/bin/sh\nexit 0\n' >"$vbin/codegraph"
printf '#!/bin/sh\nexit 0\n' >"$vbin/herdr-app"
chmod +x "$vbin/claude" "$vbin/codegraph" "$vbin/herdr-app"
cat >"$home/.local/bin/rtk" <<'SH'
#!/bin/sh
exit 0
SH
chmod +x "$home/.local/bin/rtk"
tui_out=$(
  PYTHONPATH="$root/tooling/install" HOME="$home" PATH="$vbin:$novendor" python3 - <<'PY'
import io, vendor_tools
class StubUi:
    interactive = True
    def confirm(self, q, default=False):
        return True
    def step(self, t, d=None):
        pass
def boom(path):
    raise KeyboardInterrupt
vendor_tools.rtk_hook_configured = boom
w, _ = vendor_tools.offer("claude", StubUi())
assert any("cancelled" in item for item in w), w
print("sigint-ok")
PY
)
grep -Fq 'sigint-ok' <<<"$tui_out" || fail "R2-3 sigint check failed: $tui_out"

# Herdr (ADR-051). AC-9: with herdr-app found and its config home present, the excluded modes never prompt or call curl.
curl_log="$work/curl-herdr-modes.log"
prove_curl_log "$curl_bin/curl" "$curl_log"
# Each mode gets its own home: --statusline-only refuses a home that already holds a full install.
for mode in -y --dry-run --statusline-only --uninstall; do
  home_h=$(fresh_home "vendor-herdr-modes${mode}")
  mkdir -p "$home_h/.config/herdr-app"
  if [ "$mode" = --statusline-only ]; then
    tui_out=$(PROBE_CURL_LOG="$curl_log" tui_run_path "$home_h" "$curl_bin:$present_stubs:$novendor" "$piped_install $mode" y)
  else
    tui_out=$(PROBE_CURL_LOG="$curl_log" tui_run_path "$home_h" "$curl_bin:$present_stubs:$novendor" "$piped_install $mode")
  fi
  if grep -Fq '[y/N]' <<<"$tui_out"; then fail "AC-9 $mode must not show Herdr prompts: $tui_out"; fi
done
# Home named without "Herdr" so the no-Herdr-output check below matches only real prompt text.
home_h=$(fresh_home vendor-modes-nontty)
mkdir -p "$home_h/.config/herdr-app"
rc=0
env -u CLAUDE_CONFIG_DIR -u B_AGENTIC_CLAUDE_DIR -u B_AGENTIC_CLICKUP_MCP PROBE_CURL_LOG="$curl_log" HOME="$home_h" PATH="$curl_bin:$present_stubs:$novendor" bash "$root/install.sh" >"$work/herdr-non-tty.out" 2>"$work/herdr-non-tty.err" || rc=$?
[ "$rc" -eq 0 ] || fail "AC-9 non-tty install failed: $(cat "$work/herdr-non-tty.err")"
[ ! -s "$curl_log" ] || fail "AC-9 excluded modes and non-tty must not call curl: $(cat "$curl_log")"
if grep -Fq 'herdr' "$work/herdr-non-tty.out"; then fail "AC-9 non-tty must not mention Herdr: $(cat "$work/herdr-non-tty.out")"; fi

# AC-4: herdr-mods is offered on every interactive run while the app and its config home exist, unpinned and without flags.
home=$(fresh_home vendor-herdr-every-run)
mkdir -p "$home/.config/herdr-app"
curl_log="$work/curl-herdr-every.log"
trace_log="$work/trace-herdr-every.log"
: >"$curl_log"
: >"$trace_log"
mods_question='Install or update herdr-mods (curl -fsSL https://raw.githubusercontent.com/dhoaibao/herdr-mods/main/install.sh | sh)?'
tui_out=$(PROBE_CURL_LOG="$curl_log" PROBE_TRACE_LOG="$trace_log" tui_run_path "$home" "$curl_bin:$present_stubs:$novendor" "$piped_install" "" y y)
grep -Fq "$mods_question" <<<"$tui_out" || fail "AC-4 herdr-mods prompt missing: $tui_out"
[ "$(cat "$trace_log")" = 'curl -fsSL https://raw.githubusercontent.com/dhoaibao/herdr-mods/main/install.sh' ] || fail "AC-4 first run must call only the unpinned herdr-mods command: $(cat "$trace_log")"
tui_out=$(PROBE_CURL_LOG="$curl_log" PROBE_TRACE_LOG="$trace_log" tui_run_path "$home" "$curl_bin:$present_stubs:$novendor" "$piped_install" "" y n)
grep -Fq "$mods_question" <<<"$tui_out" || fail "AC-4 herdr-mods prompt must be asked again on the next run: $tui_out"
[ "$(grep -c 'dhoaibao/herdr-mods' "$trace_log")" = 1 ] || fail "AC-4 declining must not call curl again: $(cat "$trace_log")"
tui_out=$(PROBE_CURL_LOG="$curl_log" PROBE_TRACE_LOG="$trace_log" tui_run_path "$home" "$curl_bin:$present_stubs:$novendor" "$piped_install" "" y "")
[ "$(grep -c 'dhoaibao/herdr-mods' "$trace_log")" = 1 ] || fail "AC-4 Enter must not run herdr-mods: $(cat "$trace_log")"

# AC-5: the app is present but its config home is not: one warning, no prompt, no folder created.
home=$(fresh_home vendor-herdr-nohome)
curl_log="$work/curl-herdr-nohome.log"
: >"$curl_log"
# Force the config path to wrap even with a short Linux temp directory.
tui_out=$(PROBE_CURL_LOG="$curl_log" tui_run_path "$home" "$curl_bin:$present_stubs:$novendor" "export COLUMNS=40; $piped_install" "" y)
warning=$(flat "$tui_out")
[ "$(grep -Fo 'open Herdr once' <<<"$warning" | wc -l)" -eq 1 ] || fail "AC-5 exactly one open-Herdr-once warning expected: $tui_out"
# Flattening a wrapped path inserts spaces inside it. Compare without them, bounded by the warning's text.
expected="Herdr config home $home/.config/herdr-app not found; open Herdr once"
grep -Fq "${expected// /}" <<<"${warning// /}" || fail "AC-5 the warning must name the config home: $tui_out"
if grep -Fq 'Install or update herdr-mods' <<<"$tui_out"; then fail "AC-5 must not offer herdr-mods: $tui_out"; fi
[ ! -s "$curl_log" ] || fail "AC-5 must not call curl: $(cat "$curl_log")"
[ ! -e "$home/.config/herdr-app" ] || fail "AC-5 b-agentic must not create the Herdr config home"

# AC-6: the app step declined or failed leaves herdr-app absent: no mods prompt and no Herdr line.
home=$(fresh_home vendor-herdr-declined)
mkdir -p "$home/.config/herdr-app"
vbin="$work/vbin-herdr-declined"
mkdir -p "$vbin"
for tool in claude codegraph; do
  printf '#!/bin/sh\nexit 0\n' >"$vbin/$tool"
done
cp "$present_stubs/rtk" "$vbin/rtk"
chmod +x "$vbin"/*
tui_out=$(PROBE_CURL_LOG="$work/curl-herdr-declined.log" PROBE_BIN_TARGET="$vbin" tui_run_path "$home" "$curl_bin:$vbin:$novendor" "$piped_install" "" y n)
if grep -Fq 'herdr-mods' <<<"$(flat "$tui_out")" || grep -Fq 'open Herdr once' <<<"$(flat "$tui_out")"; then fail "AC-6 a declined app step must leave no herdr-mods prompt or line: $tui_out"; fi
home=$(fresh_home vendor-herdr-appfail)
mkdir -p "$home/.config/herdr-app"
tui_out=$(PROBE_CURL_LOG="$work/curl-herdr-appfail.log" PROBE_CURL_FAIL_URL="releases.herdr.dev" PROBE_BIN_TARGET="$vbin" tui_run_path "$home" "$curl_bin:$vbin:$novendor" "$piped_install" "" y y)
grep -Fq 'herdr-app install exited with status 22' <<<"$(flat "$tui_out")" || fail "AC-7 app failure warning missing: $tui_out"
if grep -Fq 'Install or update herdr-mods' <<<"$(flat "$tui_out")" || grep -Fq 'open Herdr once' <<<"$(flat "$tui_out")"; then fail "AC-6 a failed app step must leave no herdr-mods prompt or line: $tui_out"; fi
[ -f "$home/.claude/b-agentic/install.json" ] || fail "AC-7 b-agentic install must remain intact after a failed app step"

# AC-7: a failing herdr-mods command only warns, and the installer still exits 0 with its manifest intact.
home=$(fresh_home vendor-herdr-modsfail)
mkdir -p "$home/.config/herdr-app"
tui_out=$(PROBE_CURL_LOG="$work/curl-herdr-modsfail.log" PROBE_CURL_FAIL_URL="dhoaibao/herdr-mods" tui_run_path "$home" "$curl_bin:$present_stubs:$novendor" "$piped_install" "" y y)
grep -Fq 'herdr-mods install exited with status 22' <<<"$(flat "$tui_out")" || fail "AC-7 herdr-mods failure warning missing: $tui_out"
[ -f "$home/.claude/b-agentic/install.json" ] || fail "AC-7 b-agentic install must remain intact after a failed herdr-mods"

# AC-8: curl missing with the app and its config home present: one herdr-mods warning, no prompt.
home=$(fresh_home vendor-herdr-nocurl)
mkdir -p "$home/.config/herdr-app"
tui_out=$(tui_run_path "$home" "$present_stubs:$novendor" "$piped_install" "" y)
grep -Fq 'curl is not on PATH; skipped offering herdr-mods' <<<"$(flat "$tui_out")" || fail "AC-8 herdr-mods curl warning missing: $tui_out"
if grep -Fq 'Install or update herdr-mods' <<<"$tui_out"; then fail "AC-8 must not prompt for herdr-mods without curl: $tui_out"; fi

# AC-4..AC-8 and the order for every runtime, without a terminal: offer() with a scripted UI, a patched _run_shell,
# a temporary HOME and a PATH holding only stubs, so nothing reaches the network or the real Herdr folder (AC-10).
herdr_out=$(
  PYTHONPATH="$root/tooling/install" WORK="$work" python3 - <<'PY'
import os
import pathlib
from pathlib import Path
from unittest.mock import patch

import vendor_tools

base = Path(os.environ["WORK"]) / "herdr-matrix"
home = base / "home"
bin_dir = base / "bin"
home.mkdir(parents=True)
bin_dir.mkdir()
os.environ["HOME"] = str(home)
os.environ["PATH"] = str(bin_dir)
os.environ.pop("HERDR_APP_HOME", None)
config = home / ".config" / "herdr-app"
APP, MODS = vendor_tools.HERDR_APP_INSTALL_CMD, vendor_tools.HERDR_MODS_INSTALL_CMD
APP_Q = f"Install herdr-app ({APP})?"
MODS_Q = f"Install or update herdr-mods ({MODS})?"


def stub(name):
    path = bin_dir / name
    path.write_text("#!/bin/sh\nexit 0\n")
    path.chmod(0o755)


def unstub(name):
    (bin_dir / name).unlink(missing_ok=True)


class Ui:
    interactive = True

    def __init__(self, answers):
        self.answers, self.questions = list(answers), []

    def confirm(self, question, default=False):
        self.questions.append(question)
        answer = self.answers.pop(0) if self.answers else False
        if isinstance(answer, BaseException):
            raise answer
        return answer

    def step(self, title, detail=None):
        pass


real_present, real_pi_hook = vendor_tools.pi_rtk_hook_present, vendor_tools._run_pi_hook
pi_ran = []


def run(runtime, answers, rc=0, boom=None, creates=None, hook=True, pi_hook=True):
    ran = []
    pi_ran.clear()

    def fake(command):
        ran.append(command)
        if boom is not None:
            raise boom
        if creates:
            stub(creates)
        return rc

    vendor_tools._run_shell = fake
    def fake_pi_hook(rtk_path):
        pi_ran.append(rtk_path)
        if boom is not None:
            raise boom
        return rc

    vendor_tools.rtk_hook_configured = lambda path: hook
    vendor_tools.pi_rtk_hook_present = lambda: pi_hook
    vendor_tools._run_pi_hook = fake_pi_hook
    ui = Ui(answers)
    warnings, installed = vendor_tools.offer(runtime, ui)
    return ui, ran, warnings, installed


for name in ("claude", "pi", "rtk", "codegraph", "curl"):
    stub(name)

# Order and parity: herdr-app is the last tool of every runtime, with the same command.
for runtime, tools in vendor_tools.RUNTIME_TOOLS.items():
    assert tools[-1] == ("herdr-app", APP), (runtime, tools)

# The app is missing: declined, accepted, failed.
ui, ran, warnings, installed = run("pi", [False])
assert ui.questions == [APP_Q] and ran == [] and warnings == [], (ui.questions, ran, warnings)
ui, ran, warnings, installed = run("pi", [True], rc=3)
assert ran == [APP] and warnings == ["herdr-app install exited with status 3"] and ui.questions == [APP_Q], warnings
ui, ran, warnings, installed = run("pi", [True])
assert ran == [APP] and ui.questions == [APP_Q] and warnings == [] and "herdr-app" not in installed, (warnings, installed)
ui, ran, warnings, installed = run("pi", [True], creates="herdr-app")
assert "herdr-app" in installed and ui.questions == [APP_Q], installed
assert warnings == [f"Herdr config home {config} not found; open Herdr once, then re-run install.sh to offer herdr-mods"], warnings
assert not config.exists(), "the config home must never be created"

# The app is present but the config home is missing: one line, no question.
ui, ran, warnings, installed = run("claude", [])
assert ui.questions == [] and ran == [] and len(warnings) == 1 and str(config) in warnings[0], (ui.questions, warnings)

# The app and the config home are present: asked every run.
config.mkdir(parents=True)
for runtime in ("claude", "pi", "all"):
    ui, ran, warnings, installed = run(runtime, [True])
    assert ui.questions == [MODS_Q] and ran == [MODS] and warnings == [] and "herdr-mods" in installed, (runtime, ui.questions)
    ui, ran, warnings, installed = run(runtime, [True])
    assert ui.questions == [MODS_Q] and ran == [MODS], (runtime, "asked again")
ui, ran, warnings, installed = run("pi", [False])
assert ran == [] and "herdr-mods" not in installed and warnings == []
ui, ran, warnings, installed = run("pi", [True], rc=1)
assert warnings == ["herdr-mods install exited with status 1"] and "herdr-mods" not in installed, warnings
ui, ran, warnings, installed = run("pi", [KeyboardInterrupt()])
assert warnings == ["herdr-mods install cancelled"], warnings
ui, ran, warnings, installed = run("pi", [True], boom=OSError("no sh"))
assert warnings == ["could not run herdr-mods install: no sh"], warnings

# Each RTK hook is asked before herdr-mods, only on its runtimes and only when missing.
CLAUDE_HOOK_Q = f"Configure RTK Claude Code hook ({vendor_tools.RTK_HOOK_CMD})?"
PI_HOOK_Q = f"Configure RTK Pi hook ({vendor_tools.RTK_PI_HOOK_CMD})?"
ui, ran, warnings, installed = run("claude", [False, False], hook=False, pi_hook=False)
assert ui.questions == [CLAUDE_HOOK_Q, MODS_Q], ui.questions
ui, ran, warnings, installed = run("pi", [False, False], hook=False, pi_hook=False)
assert ui.questions == [PI_HOOK_Q, MODS_Q] and pi_ran == [] and installed == set(), (ui.questions, pi_ran, installed)
ui, ran, warnings, installed = run("pi", [True, False], pi_hook=False)
assert pi_ran == [str(bin_dir / "rtk")] and installed == {"rtk-pi-hook"} and warnings == [], (pi_ran, installed, warnings)
ui, ran, warnings, installed = run("all", [False, False, False], hook=False, pi_hook=False)
assert ui.questions == [CLAUDE_HOOK_Q, PI_HOOK_Q, MODS_Q], ui.questions
for runtime in ("claude", "pi"):
    ui, ran, warnings, installed = run(runtime, [False])
    assert ui.questions == [MODS_Q], (runtime, ui.questions)

# OpenCode is no longer a vendor-tool runtime or a hook owner (ADR-068).
assert "opencode" not in vendor_tools.RUNTIME_TOOLS
assert not hasattr(vendor_tools, "OPENCODE_INSTALL_CMD")
assert not hasattr(vendor_tools, "RTK_OPENCODE_HOOK_CMD")
ui, ran, warnings, installed = run("all", [False, False], pi_hook=False)
assert ui.questions == [PI_HOOK_Q, MODS_Q], ui.questions
ui, ran, warnings, installed = run("all", [False, False], hook=False)
assert ui.questions == [CLAUDE_HOOK_Q, MODS_Q], ui.questions

# A failed, unrunnable, or cancelled Pi hook only warns, and herdr-mods is still asked.
ui, ran, warnings, installed = run("pi", [True, False], rc=2, pi_hook=False)
assert warnings == ["rtk Pi hook init exited with status 2"] and installed == set() and ui.questions == [PI_HOOK_Q, MODS_Q], warnings
ui, ran, warnings, installed = run("pi", [True, False], boom=OSError("no exec"), pi_hook=False)
assert warnings == ["could not set up the rtk Pi hook: no exec"] and ui.questions == [PI_HOOK_Q, MODS_Q], warnings
ui, ran, warnings, installed = run("pi", [KeyboardInterrupt(), False], pi_hook=False)
assert warnings == ["rtk Pi hook init cancelled"] and pi_ran == [] and ui.questions == [PI_HOOK_Q, MODS_Q], warnings


def run_unpatched(answers, present=real_present):
    vendor_tools.pi_rtk_hook_present, vendor_tools._run_pi_hook = present, real_pi_hook
    ui = Ui(answers)
    warnings, installed = vendor_tools.offer("pi", ui)
    return ui, warnings, installed


# The hook counts as present for a file or a link, even a dangling one.
pi_hook_file = home / ".pi" / "agent" / "extensions" / "rtk.ts"
pi_hook_file.parent.mkdir(parents=True)
pi_hook_file.write_text("// user content\n")
ui, warnings, installed = run_unpatched([False])
assert ui.questions == [MODS_Q], ui.questions
pi_hook_file.unlink()
pi_hook_file.symlink_to(base / "nowhere")
ui, warnings, installed = run_unpatched([False])
assert ui.questions == [MODS_Q], ui.questions
pi_hook_file.unlink()


def unreadable():
    raise PermissionError(13, "Permission denied")


ui, warnings, installed = run_unpatched([False], present=unreadable)
assert ui.questions == [MODS_Q] and len(warnings) == 1 and "could not set up the rtk Pi hook" in warnings[0], warnings

# The real command: exact arguments, and no PI_CODING_AGENT_DIR in the child.
pi_log = base / "rtk-pi.log"
(bin_dir / "rtk").write_text(f'#!/bin/sh\necho "$* dir=${{PI_CODING_AGENT_DIR-unset}} home=$HOME" >>"{pi_log}"\n')
os.environ["PI_CODING_AGENT_DIR"] = str(home / ".pi" / "agent")
ui, warnings, installed = run_unpatched([True, False])
assert pi_log.read_text() == f"init -g --agent pi --hook-only --auto-patch dir=unset home={home}\n", pi_log.read_text()
assert installed == {"rtk-pi-hook"} and warnings == [], (installed, warnings)
assert os.environ.pop("PI_CODING_AGENT_DIR") == str(home / ".pi" / "agent")
stub("rtk")

# No rtk: the Pi hook is never offered.
unstub("rtk")
ui, ran, warnings, installed = run("pi", [False, False], pi_hook=False)
assert PI_HOOK_Q not in ui.questions and pi_ran == [], ui.questions
stub("rtk")

# HERDR_APP_HOME: an existing folder is used, a missing one is named in the line, an empty value is ignored.
other = base / "other-herdr"
other.mkdir()
os.environ["HERDR_APP_HOME"] = str(other)
ui, ran, warnings, installed = run("pi", [False])
assert ui.questions == [MODS_Q], ui.questions
os.environ["HERDR_APP_HOME"] = str(base / "missing-herdr")
ui, ran, warnings, installed = run("pi", [])
assert ui.questions == [] and str(base / "missing-herdr") in warnings[0], warnings
os.environ["HERDR_APP_HOME"] = ""
ui, ran, warnings, installed = run("pi", [False])
assert ui.questions == [MODS_Q], ui.questions
os.environ.pop("HERDR_APP_HOME")

# An unreadable config home is a warning-only skip, not an aborted install (R1-1).
blocked = base / "blocked-herdr"
blocked.mkdir()
os.environ["HERDR_APP_HOME"] = str(blocked)
real_is_dir = pathlib.Path.is_dir


def blocked_is_dir(self):
    if str(self) == str(blocked):
        raise PermissionError(13, "Permission denied")
    return real_is_dir(self)


with patch.object(pathlib.Path, "is_dir", blocked_is_dir):
    ui, ran, warnings, installed = run("pi", [False])
assert ui.questions == [] and ran == [] and installed == set(), (ui.questions, ran, installed)
assert len(warnings) == 1 and str(blocked) in warnings[0] and "skipped offering herdr-mods" in warnings[0], warnings
os.environ.pop("HERDR_APP_HOME")

# R2-1: an unreadable ~/.local/bin entry must never raise from the shared lookup, at startup or after the app step.
unstub("herdr-app")
local_app = home / ".local" / "bin" / "herdr-app"
real_is_file = pathlib.Path.is_file


def guarded_is_file(self):
    if str(self) == str(local_app):
        raise PermissionError(13, "Permission denied")
    return real_is_file(self)


with patch.object(pathlib.Path, "is_file", guarded_is_file):
    ui, ran, warnings, installed = run("pi", [True])
    assert ui.questions == [APP_Q] and ran == [APP] and "herdr-app" not in installed, (ui.questions, ran, installed)
    ui, ran, warnings, installed = run("pi", [False])
    assert ui.questions == [APP_Q] and ran == [] and MODS_Q not in ui.questions, ui.questions
    assert vendor_tools.find_tool("herdr-app") is None
    hint_warnings = []
    vendor_tools._warn_local_bin_if_needed(["herdr-app"], hint_warnings)
    assert hint_warnings == [], hint_warnings
stub("herdr-app")

# curl missing with the app and the config home present.
unstub("curl")
ui, ran, warnings, installed = run("pi", [True])
assert ui.questions == [] and ran == [] and warnings == ["curl is not on PATH; skipped offering herdr-mods"], warnings
stub("curl")

# Not interactive: nothing is asked or run.
ui = Ui([True])
ui.interactive = False
assert vendor_tools.offer("pi", ui) == ([], set()) and ui.questions == []
print("herdr-matrix-ok")
PY
)
grep -Fq 'herdr-matrix-ok' <<<"$herdr_out" || fail "Herdr offer() matrix failed: $herdr_out"
echo "install probe passed: vendor tools"

# --- Bun runtime: required, hardened, no node fallback ---------------------------------
real_bun=$(command -v bun)
bun_dir=$(dirname "$real_bun")
nobun_path=$(printf '%s' "$PATH" | tr ':' '\n' | while IFS= read -r dir; do [ -x "$dir/bun" ] || printf '%s:' "$dir"; done)
nobun_path=${nobun_path%:}
flags='--no-env-file --config=/dev/null'
# runpath <home> <path> [args...]: the installer with one PATH.
runpath() {
  local home=$1 path=$2
  shift 2
  rc=0
  out=$(env -u CLAUDE_CONFIG_DIR -u B_AGENTIC_CLAUDE_DIR -u B_AGENTIC_CLICKUP_MCP HOME="$home" PATH="$path" bash "$root/install.sh" "$@" 2>"$work/stderr") || rc=$?
  err=$(cat "$work/stderr")
}
hook_cmds() { jq -r '[.hooks[][].hooks[].command, .statusLine.command] | .[]' "$1/.claude/settings.json"; }

home=$(fresh_home bunrt)
claude="$home/.claude"
mkdir -p "$claude"
cat >"$claude/settings.json" <<'JSON'
{"hooks": {"PreToolUse": [{"matcher": "Read", "hooks": [{"type": "command", "command": "echo mine"}]}]}}
JSON
before=$(tree "$home")
runpath "$home" "$nobun_path" -y
expect_refused "install without bun"
grep -Fq 'bun is required' <<<"$err" || fail "the refusal must say bun is required: $err"
[ "$before" = "$(tree "$home")" ] || fail "a refused install must write nothing"
runpath "$home" "$nobun_path" --dry-run
expect_refused "dry-run without bun"
runpath "$home" "$nobun_path" -y --statusline-only
expect_refused "status line only without bun"
[ "$before" = "$(tree "$home")" ] || fail "a refused dry-run or status-line install must write nothing"

runpath "$home" "$bun_dir:$nobun_path" -y
expect_ok "install with bun"
[ "$(hook_cmds "$home" | grep -c "^$real_bun $flags \"")" = 10 ] || fail "nine hooks and the status line must run the absolute bun path with the hardening flags: $(hook_cmds "$home")"
if hook_cmds "$home" | grep -Eq '(^|[ ;])node( |$)'; then fail "no managed command may use node: $(hook_cmds "$home")"; fi
[ "$(jq -r '[.hooks[][].hooks[]] | length' "$claude/settings.json")" = 10 ] || fail "managed hooks plus the user's own: $(jq -c .hooks "$claude/settings.json")"
[ "$(jq -r '.hooks.PreToolUse[] | select(.matcher == "Read") | .hooks[] | select(.command == "echo mine") | .command' "$claude/settings.json")" = "echo mine" ] || fail "the user's own hook must survive"
before=$(tree "$home")
runpath "$home" "$bun_dir:$nobun_path" -y
expect_ok "second bun install"
[ "$before" = "$(tree "$home")" ] || fail "a re-run changed files"

# The installed guard runs with the hardening: a repository's bunfig.toml preload and .env are not loaded,
# and the secret-path decision is unchanged.
guard_cmd=$(jq -r '.hooks.PreToolUse[] | select(.matcher | test("Read")) | .hooks[] | select(.command | contains("b-path-guard.mjs")) | .command' "$claude/settings.json")
trap_repo="$work/bunfig-repo"
mkdir -p "$trap_repo"
printf 'preload = ["./preload.ts"]\n' >"$trap_repo/bunfig.toml"
printf 'await Bun.write("%s/PRELOAD-RAN", "x");\n' "$work" >"$trap_repo/preload.ts"
printf 'B_AGENTIC_PROBE_ENV=loaded\n' >"$trap_repo/.env"
secret='{"tool_name":"Read","tool_input":{"file_path":"/repo/.env"}}'
rc=0
(cd "$trap_repo" && printf '%s' "$secret" | HOME="$home" PATH="$nobun_path" sh -c "$guard_cmd" >/dev/null 2>&1) || rc=$?
[ "$rc" = 2 ] || fail "the installed guard must block a secret path (exit $rc)"
[ ! -e "$work/PRELOAD-RAN" ] || fail "the guard ran the repository's bunfig.toml preload"
# A positive control: plain bun run from the same directory does load the preload and the .env, and the hardening
# flags the installer writes turn both off, so the checks above and below cannot pass for the wrong reason.
printf 'console.log(process.env.B_AGENTIC_PROBE_ENV ?? "");\n' >"$trap_repo/probe-env.ts"
control=$(cd "$trap_repo" && "$real_bun" probe-env.ts)
[ "$control" = loaded ] || fail "control: plain bun should load the repository's .env (got '$control'), so this probe cannot show the flag works"
[ -e "$work/PRELOAD-RAN" ] || fail "control: plain bun should run the repository's bunfig.toml preload"
rm -f "$work/PRELOAD-RAN"
hardened=$(cd "$trap_repo" && "$real_bun" --no-env-file --config=/dev/null probe-env.ts)
[ -z "$hardened" ] || fail "--no-env-file must keep the repository's .env out of the process (got '$hardened')"
[ ! -e "$work/PRELOAD-RAN" ] || fail "--config=/dev/null must keep the repository's preload from running"

# The three short wrappers (ADR-028): owner-executable, each naming the absolute bun with the hardening flags (b-run
# runs python3 -I -B), and runnable from the trap repository with no bun on PATH without loading its preload.
for wrapper in b-state b-run b-snapshot; do
  [ -x "$claude/b-agentic/bin/$wrapper" ] || fail "the $wrapper wrapper must be executable"
  if [ "$wrapper" = b-run ]; then
    grep -Fq 'exec python3 -I -B ' "$claude/b-agentic/bin/$wrapper" || fail "b-run must run python3 -I -B"
  else
    grep -Fq "exec $real_bun $flags " "$claude/b-agentic/bin/$wrapper" || fail "$wrapper must exec the absolute bun with the hardening flags"
  fi
done
rc=0
(cd "$trap_repo" && HOME="$home" PATH="$nobun_path" "$claude/b-agentic/bin/b-run" schema spec >/dev/null 2>&1) || rc=$?
[ "$rc" = 0 ] || fail "b-run must run with no bun on PATH (exit $rc)"
rc=0
(cd "$trap_repo" && HOME="$home" PATH="$nobun_path" "$claude/b-agentic/bin/b-state" check >/dev/null 2>&1) || rc=$?
[ "$rc" = 3 ] || fail "b-state must run outside a worktree and refuse with exit 3 (exit $rc)"
rc=0
(cd "$trap_repo" && HOME="$home" PATH="$nobun_path" "$claude/b-agentic/bin/b-snapshot" >/dev/null 2>&1) || rc=$?
[ "$rc" = 2 ] || fail "b-snapshot must run outside a worktree and refuse with exit 2 (exit $rc)"
[ ! -e "$work/PRELOAD-RAN" ] || fail "a wrapper ran the repository's bunfig.toml preload"

# Skills call the wrappers by path, so a wrapper path b-agentic does not own is refused before anything is written
# (a conflicting file, a symlink, an identical copy without the exec bit), never kept; --force repairs a file and
# still never replaces a symlink.
cp "$claude/b-agentic/bin/b-state" "$work/b-state.good"
home=$(fresh_home wrapcol)
claude="$home/.claude"
mkdir -p "$claude/b-agentic/bin"
printf '#!/bin/sh\nexit 0\n' >"$claude/b-agentic/bin/b-state"
chmod 700 "$claude/b-agentic/bin/b-state"
before=$(tree "$home")
runpath "$home" "$bun_dir:$nobun_path" -y
expect_refused "install over a conflicting wrapper"
grep -Fq 'was not installed by b-agentic' <<<"$err" || fail "the refusal must say the wrapper is not ours: $err"
[ "$before" = "$(tree "$home")" ] || fail "a refused wrapper collision must write nothing"
runpath "$home" "$bun_dir:$nobun_path" -y --force
expect_ok "forced install over a conflicting wrapper"
grep -Fq "exec $real_bun $flags " "$claude/b-agentic/bin/b-state" || fail "--force must replace the conflicting wrapper"
rm "$claude/b-agentic/bin/b-state"
ln -s /bin/true "$claude/b-agentic/bin/b-state"
runpath "$home" "$bun_dir:$nobun_path" -y --force
expect_refused "install over a wrapper symlink"
grep -Fq 'not a regular file' <<<"$err" || fail "the refusal must say the wrapper is a link: $err"
home=$(fresh_home wrapexec)
claude="$home/.claude"
mkdir -p "$claude/b-agentic/bin"
cp "$work/b-state.good" "$claude/b-agentic/bin/b-state"
chmod 600 "$claude/b-agentic/bin/b-state"
runpath "$home" "$bun_dir:$nobun_path" -y
expect_refused "install over an identical wrapper without the exec bit"
grep -Fq 'is not executable' <<<"$err" || fail "the refusal must say the wrapper is not executable: $err"
runpath "$home" "$bun_dir:$nobun_path" -y --force
expect_ok "forced install over an identical non-executable wrapper"
[ -x "$claude/b-agentic/bin/b-state" ] || fail "--force must repair the exec bit of an identical wrapper"

# A bun installed through a symlink keeps working after an upgrade swaps its target, and with no bun left the
# command fails (so a fail-closed hook blocks) instead of falling back to node.
mkdir -p "$work/linkbin"
ln -s "$real_bun" "$work/linkbin/bun"
home=$(fresh_home bunlink)
claude="$home/.claude"
runpath "$home" "$work/linkbin:$nobun_path" -y
expect_ok "install with a symlinked bun"
hook_cmds "$home" | grep -Fq "$work/linkbin/bun $flags " || fail "the symlink path must be kept, not resolved: $(hook_cmds "$home")"
guard_cmd=$(jq -r '.hooks.PreToolUse[] | select(.matcher | test("Read")) | .hooks[] | select(.command | contains("b-path-guard.mjs")) | .command' "$claude/settings.json")
rm "$work/linkbin/bun"
rc=0
printf '%s' "$secret" | HOME="$home" PATH="$nobun_path" sh -c "$guard_cmd" >/dev/null 2>&1 || rc=$?
[ "$rc" = 127 ] || [ "$rc" = 126 ] || fail "with bun gone the guard command must fail, not fall back (exit $rc)"
runpath "$home" "$nobun_path" -y --uninstall
expect_ok "uninstall without bun"
[ "$(jq -c . "$claude/settings.json")" = '{}' ] || fail "an uninstall without bun must still remove the managed entries: $(cat "$claude/settings.json")"
[ ! -e "$claude/b-agentic/bin/b-state" ] || fail "an uninstall must remove the short wrappers"

# Earlier installs recorded node commands (plain, or the ADR-017 bun-or-node form). Installing again swaps exactly
# those recorded entries to the bun form and leaves the user's own hooks alone.
for old_form in plain adr017; do
  home=$(fresh_home "swap-$old_form")
  claude="$home/.claude"
  mkdir -p "$claude"
  cat >"$claude/settings.json" <<'JSON'
{"hooks": {"PreToolUse": [{"matcher": "Read", "hooks": [{"type": "command", "command": "echo mine"}]}]}}
JSON
  runpath "$home" "$bun_dir:$nobun_path" -y
  expect_ok "install before the swap ($old_form)"
  # Rewrite the installed settings and the manifest the way the old installer would have written them.
  # shellcheck disable=SC2016 # jq program text, not shell expansion.
  rewrite='def old: sub("^[^ ]+ --no-env-file --config=/dev/null "; "node ") | if $form == "adr017" then "if [ -x \u0027/old/bun\u0027 ]; then exec \u0027/old/bun\u0027 " + (. | sub("^node "; "")) + "; else exec node " + (. | sub("^node "; "")) + "; fi" else . end;'
  jq --arg form "$old_form" "$rewrite"' (.hooks[][].hooks[] | select(.command | test("b-agentic")) | .command) |= old | (if .statusLine then .statusLine.command |= old else . end)' "$claude/settings.json" >"$work/settings.new" && cp "$work/settings.new" "$claude/settings.json"
  jq --arg form "$old_form" "$rewrite"' (.settings.hooks[].hook.command) |= old | (.settings.statusLine[].command) |= old' "$claude/b-agentic/install.json" >"$work/install.new" && cp "$work/install.new" "$claude/b-agentic/install.json"
  hook_cmds "$home" | grep -Fq "$real_bun" && fail "the rewrite to the old form did not take ($old_form)"
  runpath "$home" "$bun_dir:$nobun_path" -y
  expect_ok "install over the old form ($old_form)"
  [ "$(hook_cmds "$home" | grep -c "^$real_bun $flags \"")" = 10 ] || fail "the recorded $old_form entries must swap to the bun form: $(hook_cmds "$home")"
  [ "$(jq -r '[.hooks[][].hooks[]] | length' "$claude/settings.json")" = 10 ] || fail "the swap must replace, not add ($old_form): $(jq -c .hooks "$claude/settings.json")"
  [ "$(jq -r '.hooks.PreToolUse[] | select(.matcher == "Read") | .hooks[] | select(.command == "echo mine") | .command' "$claude/settings.json")" = "echo mine" ] || fail "the user's own hook must survive the swap ($old_form)"
done

# A node entry for a managed script that the manifest never recorded is the user's: it is kept, and reported,
# because without node that hook would fail.
home=$(fresh_home nodehook)
claude="$home/.claude"
mkdir -p "$claude"
cat >"$claude/settings.json" <<'JSON'
{"hooks": {"PreToolUse": [{"matcher": "Chain", "hooks": [{"type": "command", "command": "node \"$HOME/.claude/b-agentic/hooks/b-path-guard.mjs\""}]}]}}
JSON
runpath "$home" "$bun_dir:$nobun_path" -y
expect_ok "install with an unrecorded node hook"
grep -Fq 'with node, which b-agentic no longer supports' <<<"$out$err" || fail "an unrecorded node hook must be reported: $out $err"
[ "$(jq -r '[.hooks.PreToolUse[] | select(.matcher == "Chain")] | length' "$claude/settings.json")" = 1 ] || fail "the user's node hook entry must be kept"
echo "install probe passed: bun-runtime"

# --- the kit version: counted per runtime from git, all four fields or none (ADR-036) ----------------
# A private git copy of the source; its commits stay inside the work folder.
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
kit_manifest="$home/.claude/b-agentic/install.json"
run_from "$home" "$kit_src" -y
expect_ok "install from a clean git copy"
base_fields=$(kit_fields)
jq -e --arg head "$(kit_git rev-parse HEAD)" '.kit_seq == 1 and .kit_commit == $head and .kit_dirty == false and (.kit_date | test("^[0-9]{4}-[0-9]{2}-[0-9]{2}$"))' "$kit_manifest" >/dev/null || fail "the clean copy's version: $base_fields"
for other in REFERENCE.md pi/extensions/b-agentic/guard.mjs claude/configs/README.md; do
  kit_commit_change "$other"
  run_from "$home" "$kit_src" -y
  expect_ok "install after a commit to $other"
  [ "$(kit_fields)" = "$base_fields" ] || fail "a commit to $other must not change the Claude Code version: $(kit_fields)"
done
for own in claude/hooks/b-spec-context.mjs tooling/install/claude_install_ui.py; do
  previous=$(jq .kit_seq "$kit_manifest")
  kit_commit_change "$own"
  run_from "$home" "$kit_src" -y
  expect_ok "install after a commit to $own"
  jq -e --arg head "$(kit_git rev-parse HEAD)" --argjson seq "$((previous + 1))" '.kit_seq == $seq and .kit_commit == $head and .kit_dirty == false' "$kit_manifest" >/dev/null || fail "a commit to $own must count once: $(kit_fields)"
done
clean_fields=$(kit_fields)
printf '\n' >>"$kit_src/claude/hooks/b-spec-context.mjs"
run_from "$home" "$kit_src" -y
expect_ok "install with an uncommitted runtime change"
[ "$(kit_fields)" = "$(jq -c '.[3] = true' <<<"$clean_fields")" ] || fail "an uncommitted runtime change sets only kit_dirty: $(kit_fields)"
kit_git checkout -q -- claude/hooks/b-spec-context.mjs
printf '\n' >>"$kit_src/REFERENCE.md"
run_from "$home" "$kit_src" -y
expect_ok "install with an uncommitted document change"
[ "$(kit_fields)" = "$clean_fields" ] || fail "an uncommitted document change keeps the version clean: $(kit_fields)"
kit_git checkout -q -- REFERENCE.md
echo "install probe passed: kit-version"

# Kept user content: the version is recorded, but never as clean.
home=$(fresh_home kit-kept-file)
kit_manifest="$home/.claude/b-agentic/install.json"
run_from "$home" "$kit_src" -y
expect_ok "install before editing a managed file"
printf 'mine\n' >>"$home/.claude/skills/b-plan/SKILL.md"
run_from "$home" "$kit_src" -y
expect_ok "install over an edited managed file"
[ "$(kit_fields)" = "$(jq -c '.[3] = true' <<<"$clean_fields")" ] || fail "a kept file records a dirty version: $(kit_fields)"
home=$(fresh_home kit-kept-block)
kit_manifest="$home/.claude/b-agentic/install.json"
run_from "$home" "$kit_src" -y
expect_ok "install before editing the kernel block"
sed 's/<!-- b-agentic:start -->/<!-- b-agentic:start -->\
mine/' "$home/.claude/CLAUDE.md" >"$work/kit-claude.md" && cp "$work/kit-claude.md" "$home/.claude/CLAUDE.md"
run_from "$home" "$kit_src" -y
expect_ok "install over an edited kernel block"
[ "$(kit_fields)" = "$(jq -c '.[3] = true' <<<"$clean_fields")" ] || fail "a kept kernel block records a dirty version: $(kit_fields)"
home=$(fresh_home kit-kept-retired-hook)
kit_manifest="$home/.claude/b-agentic/install.json"
run_from "$home" "$kit_src" -y
expect_ok "install before retiring an edited hook"
plant_old_hook "$home" Notify
jq '(.hooks.PreToolUse[] | select(.matcher == "Notify") | .hooks[0]) += {timeout: 5}' "$home/.claude/settings.json" >"$work/s.json" && mv "$work/s.json" "$home/.claude/settings.json"
run_from "$home" "$kit_src" -y
expect_ok "upgrade over an edited retired hook"
[ -f "$home/.claude/b-agentic/hooks/b-old-hook.mjs" ] || fail "the script the edited hook runs must stay"
[ "$(kit_fields)" = "$(jq -c '.[3] = true' <<<"$clean_fields")" ] || fail "a retired hook that still runs records a dirty version: $(kit_fields)"
jq 'del(.hooks.PreToolUse[] | select(.matcher == "Notify"))' "$home/.claude/settings.json" >"$work/s.json" && mv "$work/s.json" "$home/.claude/settings.json"
run_from "$home" "$kit_src" -y
expect_ok "upgrade after the edited hook entry was removed"
[ "$(kit_fields)" = "$clean_fields" ] || fail "the version is clean again once the retired script is gone: $(kit_fields)"
# The same for what the retired loop and the manifest do not cover: a link, and a hook script never recorded.
for survivor in linked-hook unowned-hook linked-skill; do
  home=$(fresh_home "kit-retired-$survivor")
  kit_manifest="$home/.claude/b-agentic/install.json"
  run_from "$home" "$kit_src" -y
  expect_ok "install before leaving a $survivor"
  printf 'mine\n' >"$home/mine"
  if [ "$survivor" = linked-skill ]; then
    mkdir -p "$home/.claude/skills/b-gone"
    ln -s "$home/mine" "$home/.claude/skills/b-gone/SKILL.md"
    jq '.files["skills/b-gone/SKILL.md"] = ("0" * 64)' "$kit_manifest" >"$work/m.json" && mv "$work/m.json" "$kit_manifest"
  else
    plant_old_hook "$home" Notify
    if [ "$survivor" = linked-hook ]; then
      rm "$home/.claude/b-agentic/hooks/b-old-hook.mjs"
      ln -s "$home/mine" "$home/.claude/b-agentic/hooks/b-old-hook.mjs"
    else
      jq 'del(.files["b-agentic/hooks/b-old-hook.mjs"]) | del(.settings.hooks[] | select(.hook.command | contains("b-old-hook")))' "$kit_manifest" >"$work/m.json" && mv "$work/m.json" "$kit_manifest"
    fi
    jq '(.hooks.PreToolUse[] | select(.matcher == "Notify") | .hooks[0]) += {timeout: 5}' "$home/.claude/settings.json" >"$work/s.json" && mv "$work/s.json" "$home/.claude/settings.json"
  fi
  run_from "$home" "$kit_src" -y
  expect_ok "upgrade over a $survivor"
  [ "$(kit_fields)" = "$(jq -c '.[3] = true' <<<"$clean_fields")" ] || fail "a surviving $survivor records a dirty version: $(kit_fields)"
done
echo "install probe passed: kit-version-kept"

# A source that changes while an install runs gives no version: the installed files may come from either state.
kit_py() { # CODE [ARG]: Python with the source copy's installer loaded as c and the source as src.
  python3 -I -B -c 'import json, sys
from pathlib import Path
src = Path(sys.argv[1])
sys.path.insert(0, str(src / "tooling" / "install"))
import claude_install as c
exec(sys.argv[2])' "$kit_src" "$@"
}
kit_read=$(kit_py 'print(json.dumps(c.kit_version(src, "claude")))')
kit_py 'read = json.loads(sys.argv[3]); assert read and c.installed_kit(src, "claude", read) == read' "$kit_read" || fail "an unchanged source keeps its version"
kit_commit_change claude/hooks/b-spec-context.mjs
kit_py 'assert c.installed_kit(src, "claude", json.loads(sys.argv[3])) == {}' "$kit_read" || fail "a source that moved to another commit during an install must give no version"
clean_fields=$(kit_py 'k = c.kit_version(src, "claude"); print(json.dumps([k["kit_seq"], k["kit_date"], k["kit_commit"], k["kit_dirty"]], separators=(",", ":")))')
echo "install probe passed: kit-version-source-change"

# No version: nothing is guessed.
git clone -q --depth 1 "file://$kit_src" "$work/kit-shallow"
copy_source "$work/kit-plain"
for source in kit-shallow kit-plain; do
  home=$(fresh_home "$source-home")
  kit_manifest="$home/.claude/b-agentic/install.json"
  run_from "$home" "$work/$source" -y
  expect_ok "install from $source"
  kit_absent "$source"
done
home=$(fresh_home kit-statusline)
kit_manifest="$home/.claude/b-agentic/install.json"
run_from "$home" "$kit_src" --statusline-only -y
expect_ok "status-line-only install"
kit_absent "a status-line-only install"
home=$(fresh_home kit-modes)
kit_manifest="$home/.claude/b-agentic/install.json"
run_from "$home" "$kit_src" -y
expect_ok "install before the dry run"
before=$(tree "$home")
kit_commit_change claude/hooks/b-spec-context.mjs
run_from "$home" "$kit_src" --dry-run
expect_ok "dry run"
[ "$before" = "$(tree "$home")" ] || fail "a dry run must change no file"
run_from "$home" "$kit_src" --uninstall
expect_ok "uninstall"
[ ! -e "$kit_manifest" ] || fail "an uninstall leaves no manifest"
echo "install probe passed: kit-version-absent"

if [ "$(id -u)" = 0 ]; then
  echo "install probe skipped: kit-version-interrupted (root ignores directory modes)"
else
  for mode in update uninstall; do
    home=$(fresh_home "kit-interrupted-$mode")
    kit_manifest="$home/.claude/b-agentic/install.json"
    run_from "$home" "$kit_src" -y
    expect_ok "install before the interrupted $mode"
    jq -e 'has("kit_commit")' "$kit_manifest" >/dev/null || fail "the version before the interrupted $mode"
    chmod u-w "$home/.claude/skills/b-plan"
    if [ "$mode" = update ]; then
      kit_commit_change skills/b-plan/SKILL.md
      run_from "$home" "$kit_src" -y
    else
      run_from "$home" "$kit_src" --uninstall
    fi
    chmod u+w "$home/.claude/skills/b-plan"
    expect_refused "the interrupted $mode"
    [ -f "$kit_manifest" ] || fail "an interrupted $mode keeps its manifest"
    kit_absent "an interrupted $mode"
  done
  echo "install probe passed: kit-version-interrupted"
fi

# OpenCode runtime removed (ADR-068): --runtime=opencode is refused before any write and names the uninstall route.
home=$(fresh_home opencode-removed)
oc_before=$(tree "$home")
for args in "-y --runtime=opencode" "-y --runtime=opencode --uninstall"; do
  # shellcheck disable=SC2086 # args is a deliberate word list.
  run "$home" $args
  expect_refused "--runtime=opencode ($args)"
  grep -Fq 'ADR-068' <<<"$err$out" || fail "the opencode refusal must point to ADR-068: $err $out"
  grep -Fq '0d2aa5a0' <<<"$err$out" || fail "the opencode refusal must name the uninstall commit 0d2aa5a0: $err $out"
  [ "$oc_before" = "$(tree "$home")" ] || fail "a refused opencode run must write nothing"
done
echo "install probe passed: opencode-removed"
