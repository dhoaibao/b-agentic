# ADR-057: Ask prompts for stage-all and amend

- Status: Accepted
- Date: 2026-12-12
- Supersedes: [ADR-050](ADR-050-commit-identity-guard.md) in part (`git commit --amend` no longer runs without a prompt)
- Note: [ADR-076](ADR-076-rtk-removed.md) removed the `rtk` form of each rule below.

## Context

The `b-commit` skill rules out `git add -A`, `git add .`, and `git commit --amend`, but nothing in the generated
settings mentioned them: the blanket `Bash` allow ran each without a prompt on both runtimes, so the rule held only
while the model followed the skill text.

## Decision

- Add generated ask rules (`stage_all_ask_patterns` in `tooling/generate/registry_sync.py`, merged by
  `shell_pattern_rules`, so Claude Code and Pi get them from one source), each plain and under `rtk`:
  `git add` with `-A`, `--all` or its `--al` abbreviation, the `-vA`, `-fA`, or `-nA` clusters, or a whole `.` or `./`
  word; and `git commit` with `--amend` or an `--am` abbreviation. Each also matches the global-option form
  (`git * ...`).
- They ask rather than deny: the user may want an amend or a full stage.
- `STAGING_DECISIONS` in `tooling/validate/mcp_policy.py` resolves concrete commands for both runtimes.
- Rejected: a deny tier (it would block the command after the user asks for it); `git add .*` (it would also match
  `git add .gitignore`); a `PreToolUse` hook that parses commands (more machinery than one bounded concern needs);
  rules for the forbidden CodeGraph commands (left out, to be reconsidered).

## Consequences

- Benign commands whose text matches also ask, such as `git remote add origin .`, `git log --grep add .`,
  `git add --no-all .`, or a commit message that contains ` --amend` or `add .`.
- Not matched, so only the skill and kernel text cover them: other flag clusters (`-NA`), `--no-ignore-removal`, a
  `GIT_INDEX_FILE=` prefix, wrappers and scripts, and `git add -u`, `git add :/`, or `git commit -a`, which `b-commit`
  does not name.
- The match is proven only under the repository's glob model; no live session was run. If the Pi permission classifier
  is active it may auto-approve an ask.
- The rules reach `~/.claude` and `~/.pi/agent` at the next install.

Evidence: [`tooling/generate/registry_sync.py`](../../tooling/generate/registry_sync.py),
[`tooling/validate/mcp_policy.py`](../../tooling/validate/mcp_policy.py),
[`skills/b-commit/prompt.md`](../../skills/b-commit/prompt.md).
