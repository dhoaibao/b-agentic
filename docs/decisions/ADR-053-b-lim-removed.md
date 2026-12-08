# ADR-053: `b-lim` is removed

- Status: Accepted
- Date: 2026-12-08
- Supersedes: [ADR-049](ADR-049-b-lim-session-resource-limits.md) (`b-lim` runs an agent
  session under a shared resource cap)

## Context

[ADR-049](ADR-049-b-lim-session-resource-limits.md) added `b-lim claude|pi`, which starts
an agent session in a systemd user scope under `blim.slice`, so heavy test runs would not
take the whole machine. In use, the CPU load that still exceeded 90% came from integration
and end-to-end tests that run in Docker. Docker here is rootful with the systemd cgroup
driver, so its containers sit in `system.slice`, outside any user-scope slice. ADR-049
already listed Docker containers as not limited. The cap held only the agent and its
direct child processes, which were not the main load, so it added little for the cost of
a launcher, its probe, installer wiring, and documentation.

## Decision

- Remove the launcher and its probe, its structure check in
  [`tooling/validate/shared.py`](../../tooling/validate/shared.py), its entry in the
  wrapper lists of [`tooling/install/claude_install.py`](../../tooling/install/claude_install.py)
  and [`tooling/install/pi_install.py`](../../tooling/install/pi_install.py), and its
  documentation. The launcher was last present at commit `60e59579`.
- The Pi installer reads every wrapper from `pi/bin` again; its shared-wrapper list,
  whose only member was `b-lim`, is gone.
- The launcher's path moves to the Pi `retired` kit paths, never deleted, so `kit_seq`
  keeps counting (ADR-036).
- A reinstall on either runtime retires an installed `b-lim` the manifest recorded, as it
  does for any file this source no longer ships; an edited copy is kept with a warning.
  An uninstall still removes a recorded copy.
- Capping test load, Docker included, is left to the user's own system configuration.
  Adding a cap to b-agentic again needs a new ADR that supersedes this one.

## Consequences

- Agent sessions run without a b-agentic resource cap. After a reinstall, `b-lim` is
  `command not found`; start `claude` or `pi` directly.
- Limits an earlier `b-lim` launch set on `blim.slice` are run-time properties: they stay
  until the systemd user manager stops or `systemctl --user revert blim.slice` runs, and a
  session still running inside that slice keeps them until it exits. Nothing here changes
  them.
- The installers' PATH next step names `b-run`, `b-state`, and `b-snapshot` only.

Evidence: [`tooling/install/claude_install.py`](../../tooling/install/claude_install.py)
(the wrapper lists and the Pi `retired` kit path),
[`tooling/install/pi_install.py`](../../tooling/install/pi_install.py) (the wrapper list and
the retirement of files no longer shipped), and
[`tests/install/pi-install-probe.sh`](../../tests/install/pi-install-probe.sh) (an upgrade
retires a recorded `b-lim`).
