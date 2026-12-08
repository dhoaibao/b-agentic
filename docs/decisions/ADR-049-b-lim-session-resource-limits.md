# ADR-049: `b-lim` runs an agent session under a shared resource cap

- Status: Superseded
- Date: 2026-12-03
- Supersedes: none; refines [ADR-028](ADR-028-short-helper-wrappers.md) (a wrapper
  that is a whole script) and [ADR-045](ADR-045-helpers-on-agent-path.md) (one more
  name on the helper `PATH`, meant for the user's own terminal)
- Superseded by: [ADR-053](ADR-053-b-lim-removed.md) (`b-lim` was removed). The launcher
  this record describes was last present at commit `60e59579`; paths it cites that no
  longer exist are written as plain text.

## Context

Heavy test runs that an agent starts in the user's other projects take nearly all the
CPU, and the machine becomes hard to use meanwhile. A prompt rule to limit tests would
only be advice. A generic wrapper such as `b-lim <any command>` on the agent's `PATH`
would get around the permission rules, which allow `Bash` and deny or ask by command
prefix.

## Decision

- **Wrap the session, not the command.** `b-lim claude [ARGS...]` and
  `b-lim pi [ARGS...]` start the agent in a systemd user scope, so the operating system
  limits the agent and every process it starts. Only those two exact names run; anything
  else exits 2 before any program runs.
- **One shared slice.** Every such session joins `blim.slice`. The name has no dash,
  because systemd reads a dash as nesting, and a nested slice's `CPUWeight` would not
  compete with the desktop's.
- **Defaults.** `CPUQuota` is the online threads (`getconf`, not `nproc`, which can
  shrink under a quota) times 60%, `CPUWeight` 20, `MemoryHigh` 40%, `MemoryMax` 50%.
  `B_LIM_CPU`, `B_LIM_MEM_HIGH`, and `B_LIM_MEM_MAX` override them; each must be a plain
  number with an accepted unit, so no further property can be passed to `systemctl`. A
  `MemoryHigh` above `MemoryMax` in the same kind of unit is set as asked with a warning.
- **Run-time limits.** Each launch runs `systemctl --user set-property --runtime`. No
  unit file is written, and installers still write only inside their own sync roots and
  no shell startup file. The user adds the `PATH` line once.
- **Fail open, and say so.** Without a usable systemd user manager, or when the limits
  cannot be set, the agent runs without a limit after a warning. A `cpu` or `memory`
  controller that is not delegated gets a warning naming the limits lost. This is a
  courtesy cap for the user's own machine, not a security boundary.
- **Arguments unchanged.** Where `systemd-run` knows `--expand-environment`, it is
  turned off: by default it rewrites `$VARIABLE` and `$$` inside the agent's arguments.
- **Both runtimes.** Both installers ship the same script, owner-executable, owned by
  the manifest and removed on uninstall. The kernel, skills, hooks, and permission rules
  do not change.

## Consequences

- The latest launch's values apply to every running `b-lim` session. They last until the
  systemd user manager stops (at logout, or only at reboot with lingering) or the slice
  is reverted.
- Reaching `MemoryMax` can kill a process of the capped sessions, the agent included.
- Tests run slower, and short test timeouts can fail. The quota sits on the slice, so a
  test runner can still count every CPU and start that many workers.
- Containers created by the Docker daemon, swap, disk, and network are not limited.
- A session opened without `b-lim`, for example from an IDE, is not limited.
- An agent can call `b-lim` itself. It reaches nothing that running `claude` or `pi`
  directly does not, but it can change the shared limits, as `systemctl --user` already
  could.

Measured on an 8-thread machine with systemd 259 and `cpu memory pids` delegated: a
scope with `CPUQuota=200%` held eight busy loops to about 10 CPU-seconds over 5
seconds, and `systemd-run --user --scope` rewrote `$HOME` and `a$$b` in the arguments
by default but left them alone with `--expand-environment=no`. Two concurrent `b-lim`
sessions, each with eight busy loops, used about 4.7 CPUs together under the 480%
slice quota, and `nproc` inside them still printed 8.

Evidence: claude/bin/b-lim,
[`tooling/install/claude_install.py`](../../tooling/install/claude_install.py),
[`tooling/install/pi_install.py`](../../tooling/install/pi_install.py),
tests/blim/blim-probe.sh (refusal, the calls made,
overrides, and each fallback, with fake systemd tools), and the install probes
[`tests/install/claude-install-probe.sh`](../../tests/install/claude-install-probe.sh)
and [`tests/install/pi-install-probe.sh`](../../tests/install/pi-install-probe.sh).

## Rejected

- A generic command wrapper: it would bypass the prefix permission rules.
- A kernel rule to prefix test commands: nothing enforces it.
- `AllowedCPUs` pinning: without the `cpuset` controller delegated it silently does
  nothing under `--user`.
- Limits as properties of each scope: every session would get its own cap.
- A slice file under `~/.config`: outside the installers' sync roots.
- `nice` alone: it caps nothing.
