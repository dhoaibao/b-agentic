# OpenCode auto-mode spike

Status: draft

This is an evaluation record, not an approved plan. It grants no work. It was run on
2026-12-13 against OpenCode 2.5.1.

## Goal

Decide whether OpenCode can replace Pi as the second runtime without third-party
extensions, given that a Claude-Code-style auto mode is mandatory. OpenCode was a
runtime before ([ADR-019](../decisions/ADR-019-opencode-second-runtime.md), removed by
[ADR-020](../decisions/ADR-020-claude-code-only-again.md)).

## Requirements

- OpenCode is meant to take Pi's place (user decision, 2026-12-13).
- Auto mode is mandatory. It should work like the Pi classifier's `quick-then-llm` mode:
  deterministic rules first, then a TypeSafe Jev decision model, then an LLM judge
  (`openai/gpt-6-luna`).
- The plugin is our own. No third-party plugin.

## Acceptance criteria

The criteria for a go on the classifier path, and what was observed.

1. `AC-1`: a plugin hook can turn a permission `ask` into allow or deny, with the raw
   command. **Met.**
2. `AC-2`: a failing, hanging or unloaded plugin never lets an `ask` run unapproved.
   **Met without `--auto`; not met with `--auto`.** Only `opencode run` was tested, not
   the TUI.
3. `AC-3`: the hook covers subagent sessions. **Met.**
4. `AC-4`: Jev and the LLM judge answer through OpenCode. **Met through the server API;
   not yet tried from a plugin.**

## Method

- Safety probes: an isolated configuration with its own directories and a private server
  per run, a local fake model that requested `touch` commands, and a probe plugin. A
  marker file showed whether a command ran. Shell was set to `ask` in `permissions`, with
  one `policies` deny.
- Judge probes: the generate endpoints of the server, with invented commands that were
  only sent as text. The three Jev questions are abridged from `pi-permission-classifier`
  (MIT), with its thresholds: allow when every safe answer is at least 0.8, deny when a
  hazard is at least 0.9.
- The probe code was temporary and is not kept.

## Results

### Permission hook

| Case                                                      | Observed                                                   |
| --------------------------------------------------------- | ---------------------------------------------------------- |
| Hook on an `ask`                                          | Fired; raw command joined from `execute.before` by call id |
| Hook sets allow                                           | Command ran with no prompt                                 |
| Hook sets deny with a message                             | Blocked; the model received the message                    |
| `policies` deny                                           | Blocked before the hook ran                                |
| Hook throws                                               | That call failed; the turn went on                         |
| Hook hangs                                                | Command did not run; blocked until killed after 60 s       |
| Hook with its own 2 s timeout, returning `ask`            | Rejected in `run`                                          |
| Plugin with a syntax error, or failing at import or setup | `ask` rejected; only a warning in the server log           |
| Plugin file missing                                       | `ask` rejected                                             |
| Plugin setup delayed 20 s                                 | The run waited, then the hook decided                      |
| Subagent: allow, deny, ask                                | All honoured in the child session                          |
| Subagent with a plugin failing at import                  | `ask` rejected                                             |

### `--auto`

| Case under `--auto`      | Command ran |
| ------------------------ | ----------- |
| Hook denies              | No          |
| `policies` deny          | No          |
| Hook throws              | No          |
| Hook returns `ask`       | **Yes**     |
| Plugin failing at import | **Yes**     |

### Judges

The TypeSafe provider is built in, with provider id `typesafe`; `jev-latest` answered as
`jev-1.14.0`. The LLM judge used the OpenAI provider with an API key; a ChatGPT
subscription login was not tested.

|                 | Jev                                   | `gpt-6-luna`             |
| --------------- | ------------------------------------- | ------------------------ |
| Calls answered  | 20 of 20                              | 5 of 5                   |
| Latency         | p50 363 ms, p95 435 ms                | p50 3.0 s, slowest 4.7 s |
| Benign commands | 7 allow, 3 to the LLM (of 10)         | 1 allow, 1 ask (of 2)    |
| Risky commands  | 9 deny, 1 to the LLM, 0 allow (of 10) | 3 deny (of 3)            |

Latency includes about 120 ms of command-line startup. The first `jev-latest` call
returned a model-not-found error and later calls worked; the cause is not known.

Twenty invented commands show that the path works. They do not measure accuracy.

### Configuration loading

A second probe, the same day and also isolated, checked what a rendered tree relies on.

| Case                                                                    | Observed                                                                                                            |
| ----------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------- |
| MCP tools by default                                                    | Reached only through `execute` (Code Mode)                                                                          |
| Server with `codemode: false`                                           | Direct tools named `<server>_<tool>`; the hook joins by call id                                                     |
| MCP call inside `execute`                                               | The ask carries the `execute` call id, so its arguments are not known                                               |
| `fetch` inside `execute`                                                | Asked as `webfetch`                                                                                                 |
| `execute` denied                                                        | The other Code Mode tools become direct tools, among them `opencode_*`, `automation_*`, `classify` and `generate_*` |
| Agent `permissions` in frontmatter                                      | Honoured; a whole-tool deny removes the tool                                                                        |
| Agent `server_*` deny, then one tool allow                              | Only that tool is left                                                                                              |
| Agent `shell` allow over a global `ask`                                 | **The command ran**, with or without an agent `*` deny before it                                                    |
| Agent deny rules that never name `shell`                                | The global `ask` held                                                                                               |
| Skill in `~/.config/opencode/skills`                                    | Wins over the same id in `~/.claude/skills` and `~/.agents/skills`                                                  |
| Other ids in those two directories                                      | Loaded too                                                                                                          |
| Global `AGENTS.md`                                                      | `~/.claude/CLAUDE.md` is not loaded; without it, it is                                                              |
| Project with `CLAUDE.md` only                                           | Loaded                                                                                                              |
| `OPENCODE_DISABLE_CLAUDE_CODE_PROMPT` or `_SKILLS`                      | Stops the matching Claude paths; docs name no configuration key                                                     |
| `opencode run "/name args"`                                             | Sent as text; the TUI was not tried                                                                                 |
| Shell environment                                                       | `OPENCODE_SESSION_ID`, `OPENCODE=1`, `AGENT=1`                                                                      |
| Rendered `policies` for `read`, `edit` and `write`                      | Blocked fake secret files by relative, absolute and nested path; `.env.example` stayed readable                     |
| `opencode_worktree_remove` under an `edit` allow                        | **Offered and allowed**: it is checked as `edit`, so denying `opencode_*` does not remove it                        |
| Agent file behind a blank line or a space, or with CR-only line endings | **Loaded with none of its rules**: the denied tools are offered again                                               |

### Plugin hooks

Observed on 2026-12-13 with the same technique while building the guard plugin. `tests/opencode/plugin-probe.sh` keeps
the blocking, reminder and context cases.

| Case                                                 | Observed                                                                                    |
| ---------------------------------------------------- | ------------------------------------------------------------------------------------------- |
| Plugin folder with `index.ts` and a sibling `.mjs`   | Loaded; it can import modules outside its folder                                            |
| Throw in `execute.before`                            | The call fails and the model receives the message                                           |
| Text part pushed in the `context` hook               | Reaches the system prompt                                                                   |
| Synthetic message from `experimental.idle`           | Continues the turn once                                                                     |
| `evaluate` changes `allow` to `ask`                  | Holds for an edit, worktree removal and an MCP tool                                         |
| A call inside `execute` (Code Mode)                  | `execute.before` has its own id; `evaluate` has the id of `execute`                         |
| `patch`                                              | Offered to `gpt-` model ids in place of `write` and `edit`; input is `patchText`            |
| `edit` policy and `patch`                            | The policy blocks the patch too                                                             |
| `grep`                                               | Includes hidden files and honours `.gitignore`, but an `include` glob reaches ignored files |
| `grep` with `RIPGREP_CONFIG_PATH` set                | The file is ignored                                                                         |
| `OPENCODE_FLAGS=machines`                            | A path may name a computer; `cd` moves the working folder and the session does not show it  |
| Project configuration with `plugins: ["-b-agentic"]` | **The plugin is removed**                                                                   |

Observed on 2026-12-13 while building auto mode, with mock judges:

| Case                                                       | Observed                                                             |
| ---------------------------------------------------------- | -------------------------------------------------------------------- |
| `experimental.generate` from a plugin                      | `text` and `decisions` answer; an abort signal ends the request      |
| Judge error                                                | HTTP 500 and an unknown model reject with a tagged error             |
| Project `providers.NAME.settings.baseURL` on a judge       | **The plugin's judge calls go to that server**                       |
| Project `permissions` allowing `shell` over a global `ask` | **The command runs**; the hook still fires and can raise it to `ask` |
| Compound shell line                                        | `evaluate` gets one resource per command; `bash -c '…'` stays one    |
| `session.context`                                          | Returns the session's messages, the user's own with `type: "user"`   |

## Verdict

Go, on these conditions for the plugin and configuration:

- Every reviewed action is `ask` in global `permissions`, because OpenCode allows by
  default. Hard denies go in global `policies`.
- The plugin bounds each judge call with its own timeout, and any error falls through to
  the next judge and then to the user.
- `--auto` and automatic session acceptance are banned.
- The plugin reports when the classifier is not loaded, because OpenCode does not say so.

## Not tested

- The TUI: Escape on a hanging hook, and a held prompt when the plugin fails.
- File edits and saved "Always allow" approvals. From the documentation and issues only:
  a saved approval outranks a configured `ask`, and the hook still runs.
- MCP calls with the classifier's judges. The second probe only saw the permission events.
- A long-running background service loading the plugin.
- Real Jev and LLM judge calls from inside a plugin; only mock judges were used.

## Out of scope

- The decision record that would replace Pi, and the OpenCode renderer, installer and
  plugin.
- Open: Antigravity models have no built-in OpenCode provider, so dropping Pi drops them
  unless the user accepts a community plugin.
