# Install prerequisites

Install the tools b-agentic expects outside this repository, on Debian/Ubuntu
Linux. Commands were checked against each project's official docs on 2026-11-09
(and native `curl` installers for Pi, CodeGraph, Claude Code, and RTK were
re-checked on 2026-11-23). Re-check versions before pinning. On interactive
terminal installs (`./install.sh` or `--runtime=pi` without `-y`,
`--dry-run`, `--uninstall`, or `--statusline-only`), the installer offers
post-sync `[y/N]` prompts to run the native `curl` installers for missing
`claude`/`pi`, `rtk`, `codegraph`, and the Herdr desktop app, and — on every
interactive run, once the app and its config home (`~/.config/herdr-app`, or a
non-empty `HERDR_APP_HOME`) exist — `herdr-mods` (plus
`rtk init -g --hook-only --auto-patch` on Claude Code and
`rtk init -g --agent pi --hook-only --auto-patch` on Pi, each only when that hook is
missing); a missing Herdr config
home only warns to open Herdr once and re-run; `bun`, `node`, `git`, and `curl`
remain manual steps.
Which tool each MCP needs is listed in [REFERENCE.md](../../REFERENCE.md).

## Prerequisites

- Debian/Ubuntu Linux with `sudo`, `curl`, and `zsh` or `bash`.
- Read each `curl | sh` script before running it.

## Steps

1. Install the base packages. `eza` is missing from Ubuntu 22.04 and Debian 12
   default repos, so add it only if `apt-cache policy eza` shows a candidate.

   ```bash
   sudo apt install -y python3 git ripgrep fd-find jq
   sudo apt install -y eza   # only where a candidate exists
   ```

2. Install `gh` from GitHub's official apt repo. The distro `gh` package is
   discouraged upstream, and Snap is too.

   ```bash
   (type -p wget >/dev/null || (sudo apt update && sudo apt install wget -y)) \
     && sudo mkdir -p -m 755 /etc/apt/keyrings \
     && out=$(mktemp) && wget -nv -O$out https://cli.github.com/packages/githubcli-archive-keyring.gpg \
     && cat $out | sudo tee /etc/apt/keyrings/githubcli-archive-keyring.gpg > /dev/null \
     && sudo chmod go+r /etc/apt/keyrings/githubcli-archive-keyring.gpg \
     && sudo mkdir -p -m 755 /etc/apt/sources.list.d \
     && echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main" | sudo tee /etc/apt/sources.list.d/github-cli.list > /dev/null \
     && sudo apt update \
     && sudo apt install gh -y
   ```

3. Install Node through nvm. Only the npm-packaged tools below and the repository's validation suite and
   probes need it; b-agentic's own hooks and scripts run with Bun. The tag below was the latest on 2026-11-09; check
   the [nvm releases](https://github.com/nvm-sh/nvm/releases) for a newer one.
   Open a new shell afterwards.

   ```bash
   curl -o- https://raw.githubusercontent.com/nvm-sh/nvm/v0.41.0/install.sh | bash
   nvm install --lts
   ```

4. Install Bun, which b-agentic requires: the managed hooks, status line, and helper scripts run with it, and it
   provides `bunx`. The installer refuses without it. Open a new shell afterwards.

   ```bash
   curl -fsSL https://bun.com/install | bash
   ```

5. Install Claude Code with Anthropic's native installer. The npm route
   (`npm install -g @anthropic-ai/claude-code`, no `sudo`, Node 22 or later)
   also works.

   ```bash
   curl -fsSL https://claude.ai/install.sh | bash
   ```

6. Install RTK (Rust Token Killer, `rtk-ai/rtk`). The interactive installer
   offers this script automatically when `rtk` is missing.

   ```bash
   curl -fsSL https://raw.githubusercontent.com/rtk-ai/rtk/refs/heads/master/install.sh | sh
   export PATH="$HOME/.local/bin:$PATH"
   ```

   Do not run `cargo install rtk`: that crates.io name may resolve to an
   unrelated project. From source, use
   `cargo install --git https://github.com/rtk-ai/rtk --branch master rtk`.
   `brew install rtk-ai/tap/rtk` also works.

7. Install optional CodeGraph (`colbymchenry/codegraph`). Once `codegraph` is
   on `PATH`, the installed Claude Code (`SessionStart`) and Pi (`session_start` /
   `session_compact`) hooks automatically run `codegraph sync -q <root>`
   (incremental, without stopping any daemon) in the background for a Git
   worktree that already has a valid local index—pinning
   `CODEGRAPH_DIR=.codegraph`, suppressing watch-fallback Git hook
   installation (`CODEGRAPH_FORCE_WATCH=1`), forcing child
   `core.fsmonitor=false`, and disabling per-job telemetry
   (`CODEGRAPH_TELEMETRY=0`, `DO_NOT_TRACK=1`). They never run `init`, so run
   `codegraph init` yourself once per project. They silently skip a checkout
   with no index or a symlinked or invalid `.codegraph`, submodules or nested
   repositories, symlinked, protected, or oddly named source paths, `include`
   config overrides, or any configured Git `clean`/`process` filter (Git LFS
   included); the check is point-in-time and does not guard against another
   process changing files afterward. Outside Git worktrees they do nothing, and
   missing `codegraph` fails open silently. Agents themselves still never run
   `codegraph init`, `codegraph index`, or `codegraph sync`. The interactive installer offers the native `curl` script when
   `codegraph` is missing (`npm i -g @colbymchenry/codegraph` is the fallback).

   ```bash
   curl -fsSL https://raw.githubusercontent.com/colbymchenry/codegraph/main/install.sh | sh
   cd <project> && codegraph init
   ```

   For Pi (`--runtime=pi`), install Pi itself with its native script when not
   using the installer's interactive prompt:

   ```bash
   curl -fsSL https://pi.dev/install.sh | sh
   ```

8. Install the Herdr desktop app and its `herdr-mods` companion (the git-panel
   mod and themes). The interactive installer offers the app's native script when
   `herdr-app` is missing, and then asks about `herdr-mods` on every run once the
   app and its config home (`~/.config/herdr-app`, or a non-empty
   `HERDR_APP_HOME`) exist. Open Herdr once first if that folder is missing:
   b-agentic only warns to open it and re-run the installer, and never creates
   the folder itself.

   ```bash
   curl -fsSL https://releases.herdr.dev/app/install.sh | sh
   herdr-app   # open it once, so ~/.config/herdr-app exists
   curl -fsSL https://raw.githubusercontent.com/dhoaibao/herdr-mods/main/install.sh | sh
   ```

9. Set the API keys in your shell environment for the MCP servers you use:
   `CONTEXT7_API_KEY`, `BRAVE_API_KEY`, and `FIRECRAWL_API_KEY`. Firecrawl also requires
   `FIRECRAWL_API_URL`, which has no default: use `https://api.firecrawl.dev` for the
   cloud service.

## Verify

Each command should print a version, and `rtk gain` should print a savings
dashboard:

```bash
python3 --version && git --version && rg --version && fdfind --version \
  && jq --version && gh --version && bun --version && node --version && bunx --version \
  && claude --version && rtk --version && rtk gain && codegraph --version
scripts/mcp-doctor.sh --allow-degraded
```

`mcp-doctor.sh` reports launcher and environment-variable presence only. It does
not start servers or read secret values.

## Troubleshooting

- **`nvm`, `bun`, or `rtk` not found:** open a new shell, or add its install
  directory to `PATH` (`~/.local/bin` for `rtk`).
- **`rtk --version` works but `rtk gain` fails:** the wrong `rtk` package is
  installed. Run `cargo uninstall rtk` and reinstall with the script above.
- **`fd` not found:** Debian installs the binary as `fdfind`. Optionally run
  `mkdir -p ~/.local/bin && ln -s "$(command -v fdfind)" ~/.local/bin/fd`.
- **Do not run `rtk init -g` (without `--hook-only`), `rtk init --claude-md`, or
  `codegraph install` alongside b-agentic's installer.** They edit
  `~/.claude/settings.json`, the MCP config, and `CLAUDE.md` or `AGENTS.md`, which
  the installer already merges.
- **Optional rtk hook:** `rtk init -g --hook-only` is supported and user-owned.
  It adds one Bash `PreToolUse` entry to `~/.claude/settings.json` that rewrites
  supported commands to their `rtk` form, and writes nothing to `CLAUDE.md`. The
  installer leaves that entry alone on sync and uninstall because it never
  recorded it. Preview with `rtk -v init -g --hook-only --dry-run` (`-v` is only recognized before the subcommand), install it
  yourself, restart Claude Code, then check `rtk init --show` and `rtk verify`.
  The verify gate treats `rtk read` as a file read, not a check.
  **Auto mode conflict:** when the hook rewrites a command that Claude Code's auto mode has already reviewed, the call
  fails with "gave no verdict ... a hook changed this call's input", and can take the other calls of that response
  with it. A command that already has `rtk` in front of every part the hook would rewrite is left unchanged. To drop
  the hook, run `rtk init -g --uninstall` and restart Claude Code; an interactive install offers it again (default No).
  That command also removes RTK's other global integrations, such as its OpenCode plugin. Preview it with
  `rtk init -g --uninstall --dry-run`; adding `-v` prints the whole settings file to the terminal.
- **Optional rtk hook on Pi:** `rtk init -g --agent pi --hook-only` writes RTK's
  extension to `~/.pi/agent/extensions/rtk.ts`, which rewrites `bash` commands to
  their `rtk` form. It is user-owned: the installer offers it when the file is
  absent and leaves it alone on sync and uninstall. Remove it with
  `rtk init -g --agent pi --uninstall`.
- **RTK edition:** the default build is Apache-2.0 plus BUSL-1.1. An
  Apache-2.0-only build is available with `RTK_EDITION=oss` on the install
  script. Install one edition only.
- **Unverified:** `bunx --version`, `nvm install --lts`, and the plain apt
  package names are standard usage but were not confirmed against official docs.
