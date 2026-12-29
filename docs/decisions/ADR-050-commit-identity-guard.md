# ADR-050: A commit-identity rule in the kernel and ask prompts for identity overrides

- Status: Accepted
- Date: 2026-12-05
- Supersedes: none; refines [ADR-001](ADR-001-b-agentic-design-record.md) (its permission boundary) and follows [ADR-026](ADR-026-grounded-claims-rule.md) (one kernel rule inside the byte budget)
- Note: [ADR-076](ADR-076-rtk-removed.md) removed the `rtk` form of each rule below.

## Context

In a temporary clone with no git identity, an agent ran `git -c user.name=… -c user.email=… commit`
with the account email from its session context. Author and committer both became that email, on a
personal repository whose global git config named another one, and the commit was pushed. Nothing
in the kernel, the hooks, or the generated settings mentioned `user.email`, `--author`, or
`GIT_AUTHOR_*`: the blanket `Bash` allow let the command run without a prompt on both runtimes.

## Decision

- Add one bullet to the kernel's `Safety and tools`: commit only as the existing git config
  identity; never set it with `-c user.*`, `--author`, `GIT_AUTHOR_*`/`GIT_COMMITTER_*`, or
  `git config user.*`; if none is set, stop and ask. It bans setting an identity outright rather
  than only context-derived values, because a rule about the value's source cannot be checked
  from the command. It fits the kernel's byte budget without trimming other text.
- Add generated ask rules (`identity_ask_patterns` in `tooling/generate/registry_sync.py`, merged
  by `shell_pattern_rules`, so Claude Code settings and the Pi permission config get them from
  one source): `git -c KEY.*` (plain and with a quoted key) and `git config KEY.*` for each of
  `user`, `author`, and `committer`, the `include` and `includeIf` keys that pull in another config
  file, `--config-env`, and `git commit --au*` (which also covers the abbreviations git accepts,
  such as `--auth`), each plain, with a global-option form (`git * ...`) and under `rtk`, plus
  environment assignments of `GIT_AUTHOR_*`, `GIT_COMMITTER_*`, `GIT_CONFIG_*`, and `EMAIL` (no `rtk`
  form: an assignment leads the line). The layer is best effort: git has more spellings than a glob
  can name, so the list is not exhaustive and the kernel rule stays the main control.
- Guard both layers: `IDENTITY_DECISIONS` in `tooling/validate/mcp_policy.py` resolves concrete
  commands for Claude Code and Pi, `COMMIT_IDENTITY_REGRESSION` in `tooling/validate/behavior.py`
  keeps the kernel wording, and `tooling/validate/runtime_parity.py` checks both renders carry it.
- Rejected: a deny tier (it would block identity setting even after the user approves it, which
  contradicts "stop and ask"); `git * --author*` (it would make the read `git log --author=x` ask;
  the patterns name `commit`); value-requiring config patterns such as `git config user.* *` (a
  trailing ` *` also matches the bare command, so a read/write split does not hold); a Bash
  `PreToolUse` hook that parses commands (more machinery than one bounded concern needs, and shell
  parsing stays incomplete); extending the rule with "such as the account email" (over the byte
  budget).

## Consequences

- Reading an identity (`git config user.email`) asks too. Other benign commands ask when their text
  matches: a commit message that contains `GIT_AUTHOR_X=`, a search such as `rg GIT_AUTHOR_NAME=`,
  a `git add` or `git diff` whose file name looks like an identity key, `git log -S commit --author=bob`,
  and `--config-env` with any key. They only ask, never deny.
- Not matched by any pattern, so only the kernel rule stops them (the list is not exhaustive):
  case-variant keys (`-c User.Email=`), a quoted key in `git config`, `git config --edit`, `HOME=`
  or `XDG_CONFIG_HOME=` moving the user config, `git commit -C` or `--reuse-message` copying an
  existing author (it reuses an identity that exists, like `--amend`, which asks since
  [ADR-057](ADR-057-staging-and-amend-ask-rules.md)), wrappers,
  scripts and aliases (`bash -c`, `xargs`), history rewriters (`git filter-branch`,
  `rebase --exec`, `git commit-tree`), and edits to `.git/config` with file tools.
- The Claude Code permissions documentation says a deny or ask rule matches past any leading
  assignment (`Bash(rm *)` in deny still matches `FOO=bar rm -rf tmp/`) and that a rule is no
  security boundary around a program (<https://code.claude.com/docs/en/permissions>, read through
  Context7 on 2026-12-05). A live session was not run, so the assignment patterns are proven only
  under the repository's glob model. If the Pi permission classifier is active it may auto-approve
  asks, leaving the kernel rule as the backstop.
- Whether the rule changes model behavior is not tested; the effect is confirmed in a live session
  after the installer refreshes `~/.claude`, which this change does not do.

Evidence: [`references/kernel.template.md`](../../references/kernel.template.md),
[`tooling/generate/registry_sync.py`](../../tooling/generate/registry_sync.py),
[`tooling/validate/mcp_policy.py`](../../tooling/validate/mcp_policy.py),
[`tooling/validate/behavior.py`](../../tooling/validate/behavior.py),
[`tooling/validate/runtime_parity.py`](../../tooling/validate/runtime_parity.py).
