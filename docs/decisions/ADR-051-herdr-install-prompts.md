# ADR-051: Herdr desktop-app and herdr-mods install prompts

- Status: Superseded
- Superseded by [ADR-078](ADR-078-herdr-and-hc-removed.md): the Herdr prompts were removed.
- Date: 2026-12-05
- Supersedes: none; refines [ADR-033](ADR-033-opt-in-vendor-tool-installs.md) (its post-sync `[y/N]` prompt list) and [ADR-034](ADR-034-all-runtimes-install.md) (its deduplicated vendor prompt set)
- Superseded in part by [ADR-059](ADR-059-opencode-replaces-pi.md): the `pi` install and prompt entries end with Pi. [ADR-060](ADR-060-three-supported-runtimes.md) keeps Pi, so they stay.
- Note: [ADR-068](ADR-068-opencode-runtime-removed.md) removed the OpenCode runtime; "three runtimes" below now means Claude Code and Pi.
- Note: [ADR-076](ADR-076-rtk-removed.md) removed the RTK install and hook prompts named below.

## Context

The Herdr desktop app and its `herdr-mods` companion (the git-panel mod and themes) each install with an unpinned
`curl | sh` script, and both were missing from [ADR-033](ADR-033-opt-in-vendor-tool-installs.md)'s post-sync prompt
list: `tooling/install/vendor_tools.py` offered only `claude`/`pi`, `rtk`, `codegraph`, and the Claude Code RTK
hook, so a fresh machine still had to look up and copy `curl -fsSL https://releases.herdr.dev/app/install.sh | sh`
and the `dhoaibao/herdr-mods` main script by hand. Herdr differs from those tools in one way that shapes the design:
it is a desktop app, not a CLI, so it is absent from `PATH` until its own installer runs, and its installer owns the
user's config home (`~/.config/herdr-app`, or `HERDR_APP_HOME` when that variable is non-empty), which `herdr-mods`
needs before it can be installed.

## Decision

- **The app is offered as the last missing tool.** `RUNTIME_TOOLS` for `claude`, `pi`, and `all` each end with
  `("herdr-app", HERDR_APP_INSTALL_CMD)`, whose command is exactly
  `curl -fsSL https://releases.herdr.dev/app/install.sh | sh`; the existing missing-tool loop prompts for it after
  `codegraph`. The confirm-and-run body shared by that loop and the new step is extracted into one `_ask_and_run`
  helper, so every existing prompt text and warning string stays byte-identical and no caller changes.
- **herdr-mods is a separate step after the RTK hook, asked on every interactive run.** Once the app is found,
  `herdr_config_home()` resolves `HERDR_APP_HOME` when non-empty, else `~/.config/herdr-app`; when that path is a
  directory the installer asks
  `Install or update herdr-mods (curl -fsSL https://raw.githubusercontent.com/dhoaibao/herdr-mods/main/install.sh | sh)?`
  and runs exactly that unpinned command, with no `--force`, `--no-keys`, or environment override. The prompt returns
  on the next run by design: b-agentic cannot know which mods the user wants, and re-running the mods installer
  installs or updates them.
- **No config home, no prompt.** When the app is found but its config home is not a directory, exactly one warning
  names that path and says to open Herdr once, then re-run `install.sh`; b-agentic never creates the folder or writes
  a Herdr file itself. When the app is still absent after its own step (declined, failed, or `curl` missing), neither
  the mods prompt nor the config-home line is printed, and when `curl` is missing while herdr-mods is eligible the
  existing skipped-offering warning names `herdr-mods`.
- **Interactivity and failure contract unchanged from ADR-033.** Both prompts are `[y/N]` (default No) on `/dev/tty`
  only after b-agentic's own sync, and are skipped under `-y`/`--yes`, `--dry-run`, `--uninstall`, `--statusline-only`,
  a non-terminal stdout, or no `/dev/tty`; a declined, cancelled, failing, or unstartable command only warns, leaving
  the b-agentic manifest and the exit status unchanged. `herdr-app` (installed and found afterwards) and `herdr-mods`
  join the returned `installed` set, so the `~/.local/bin` off-`PATH` warning can name `herdr-app`.
- Rejected: pinning a commit or adding `--force`/`--no-keys` (the mod set is the user's choice, not b-agentic's); one
  combined app-and-mods prompt (the app and its config home must exist first); an `offered_once` marker that hides the
  mods prompt after one accept (the user must still be able to update); creating the config home from b-agentic (it is
  Herdr's own state); a macOS/Linux platform gate (Herdr's installer decides its own targets); changing
  `claude_install.py`, `all_install.py`, or a generated asset (the `offer()` return shape already carries the new
  names).

## Consequences

- The three runtimes stay in parity: `herdr-app` is the last missing-tool prompt per runtime, and the mods step runs
  on `claude`, `pi`, and `all` alike. `tests/install/claude-install-probe.sh` gained the pty cases for the
  config-home skip and the mods prompt, the failure and `curl`-missing warnings, the excluded modes, and a scripted
  `offer()` matrix over every runtime, `HERDR_APP_HOME`, and the config-home check;
  `tests/install/pi-install-probe.sh` and `tests/install/all-install-probe.sh` gained the Herdr stub, the two served
  `curl` URLs, the config home in their accept-all scenario, and the ordered trace lines.
- A user who declines either prompt sees no change beyond one skipped question; a user who accepts runs two upstream
  scripts whose behavior b-agentic does not verify, exactly as with ADR-033's tools. Because the mods prompt is asked
  again on every interactive run, a re-run always shows one extra question after the vendor prompts.
- The probes stay offline: their `curl` stubs serve both Herdr URLs, `HERDR_APP_HOME`, `HERDR_MODS_REF`, and
  `HERDR_MODS_SRC` are unset at probe start, the `offer()` matrix patches `_run_shell`, and `HOME` is a throwaway
  folder, so no real network, home directory, or Herdr config home is touched.

Evidence: [`tooling/install/vendor_tools.py`](../../tooling/install/vendor_tools.py),
[`tooling/install/pi_install.py`](../../tooling/install/pi_install.py),
[`tests/install/claude-install-probe.sh`](../../tests/install/claude-install-probe.sh),
[`tests/install/pi-install-probe.sh`](../../tests/install/pi-install-probe.sh),
[`tests/install/all-install-probe.sh`](../../tests/install/all-install-probe.sh),
[`install.sh`](../../install.sh), and
[`docs/runbooks/install-prerequisites.md`](../runbooks/install-prerequisites.md).
