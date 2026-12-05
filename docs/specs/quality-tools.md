# Quality tools program

Status: implemented

## Goal

Close the static-analysis gaps in the repository quality checks: JavaScript and TypeScript linting
and type checking, Python type checking, a wider Ruff rule set, and shell formatting. Tools are
pinned and chosen for speed and effectiveness.

## Requirements

### Runs

| Run                   | Goal                                              | State           |
| --------------------- | ------------------------------------------------- | --------------- |
| add-oxlint-ruff-rules | oxlint 1.96.0 and Ruff rules `B`, `UP`, `SIM`     | done (f06f3ac5) |
| add-ty                | Pinned `ty` type checking for Python              | done (f6bc9b53) |
| add-tsc-checkjs       | TypeScript 7 `checkJs` for `.mjs` and `.ts` files | done (1c666dee) |
| oxlint-type-aware     | `oxlint-tsgolint` type-aware linting              | done (3deaf7c3) |
| add-shfmt             | Pinned `shfmt` check and shell reformat           | done            |

### Standing approval

- Date: 2026-12-04, by the user, for all five runs; later criteria are approved unread.
- Consent: each run commits its QA-passed candidate on `main`; never push or open a PR.
- Envelope: `package.json`, `bun.lock`, `.oxlintrc.json`, `tsconfig.json`, `pyproject.toml`,
  `requirements-dev-quality.txt`, `.editorconfig`, `.prettierignore`, `.gitignore`, `.husky/**`,
  `.github/workflows/validate.yml`, `scripts/**`, `tooling/**`, `claude/bin/**`, `claude/hooks/**`,
  `pi/**`, `tests/**`, `install.sh`, `AGENTS.md`, `README.md`, `REFERENCE.md`, `docs/decisions/**`,
  `docs/specs/**`.
- Hard stops: push or PR; a path outside the envelope; an unlisted run or a needed split; a change
  to an approved criterion or an earlier run's behavior; a refused program approval; a question
  without one recommended option; a dirty tree, or a branch behind or diverged from `origin`.
- Time stop: the first one of each run continues automatically; a second one asks.

## Acceptance criteria

- AC-1: every run reaches `done` with its checks, review, and QA passing.
- AC-2: `bun run quality` runs every added tool at its pinned version and passes.

## Out of scope

Biome, ESLint, push, and pull requests.

## Decisions

| Run                   | Phase     | Question                                          | Chosen (recommended)                                     | Alternatives                                                | Basis                        |
| --------------------- | --------- | ------------------------------------------------- | -------------------------------------------------------- | ----------------------------------------------------------- | ---------------------------- |
| add-oxlint-ruff-rules | clarify   | UP017 in installed `b-run`                        | Ignore for `claude/bin/*.py`, keep `timezone.utc`        | `datetime.UTC`; `target-version` py310                      | User answer                  |
| add-oxlint-ruff-rules | clarify   | Intentional control regexes                       | Disable at the line with a reason                        | Turn the rule off; rewrite without regex                    | User answer                  |
| add-oxlint-ruff-rules | clarify   | Record of the oxlint choice                       | Edit ADR-018 in place                                    | New ADR; no ADR change                                      | User answer                  |
| add-oxlint-ruff-rules | clarify   | Which tools                                       | All five runs                                            | Drop type-aware; drop `shfmt`                               | User answer                  |
| add-oxlint-ruff-rules | clarify   | Commit branch                                     | `main`                                                   | New branch (was recommended)                                | User answer                  |
| add-oxlint-ruff-rules | clarify   | Where to install pinned tools                     | The user's quality-tools virtual environment             | Temporary virtual environment                               | User answer                  |
| add-ty                | clarify   | Location of the `ty` config                       | `pyproject.toml`                                         | `ty.toml`; command flags only                               | auto: planner recommendation |
| add-ty                | clarify   | Unresolved imports                                | `extra-paths` for `tooling/install`                      | Inline ignores; import refactor                             | auto: planner recommendation |
| add-ty                | clarify   | Where `ty` runs                                   | Quality script and lint-staged                           | Quality script only; separate CI step                       | auto: planner recommendation |
| add-ty                | clarify   | Rule levels                                       | Defaults; warnings fail                                  | Downgrade rules; baseline                                   | auto: planner recommendation |
| add-ty                | clarify   | How diagnostics are fixed                         | Typing-only; narrow ignore with a reason                 | Blanket ignores; refactors                                  | auto: planner recommendation |
| add-ty                | clarify   | Dead mypy ignores                                 | `typing.cast`                                            | `ty: ignore`                                                | auto: planner recommendation |
| add-ty                | clarify   | UP017 comment                                     | State the Python 3.11+ floor of ADR-010                  | Drop it; use `datetime.UTC`                                 | auto: planner recommendation |
| add-ty                | clarify   | ADR for `ty`                                      | None; record here                                        | New ADR; edit ADR-018                                       | auto: planner recommendation |
| add-ty                | clarify   | Local `ty` install                                | The user's quality-tools virtual environment             | Temporary virtual environment                               | auto: planner recommendation |
| add-ty                | clarify   | Output format                                     | Default                                                  | Concise                                                     | auto: planner recommendation |
| add-ty                | clarify   | Worker steps                                      | None                                                     | Hand fix steps to a worker                                  | auto: planner recommendation |
| add-tsc-checkjs       | clarify   | Versions                                          | `typescript` 7.0.2, `@types/node` 22.20.7, exact         | `@types/node` 26; caret ranges                              | auto: planner recommendation |
| add-tsc-checkjs       | clarify   | Configuration file                                | Root `tsconfig.json`                                     | `jsconfig.json`; command flags                              | auto: planner recommendation |
| add-tsc-checkjs       | clarify   | ESM for the Pi entry                              | `type: module` in the root `package.json`                | `module preserve`; rename to `index.mts`                    | auto: planner recommendation |
| add-tsc-checkjs       | clarify   | Pi packages not installed                         | Type-only `tests/pi/pi-modules.d.ts`                     | Dev dependencies; suppressions; exclusion                   | auto: planner recommendation |
| add-tsc-checkjs       | clarify   | Strictness                                        | `strict` false                                           | `strict` or `strictNullChecks` now                          | auto: planner recommendation |
| add-tsc-checkjs       | clarify   | How diagnostics are fixed                         | JSDoc only                                               | Suppressions; runtime defaults                              | auto: planner recommendation |
| add-tsc-checkjs       | clarify   | Checked files                                     | All `.mjs` and `.ts`                                     | Folder list; Git file list                                  | auto: planner recommendation |
| add-tsc-checkjs       | clarify   | Where `tsc` runs                                  | Quality script                                           | lint-staged; separate CI step                               | auto: planner recommendation |
| add-tsc-checkjs       | clarify   | Target                                            | `es2023`                                                 | Compiler default                                            | auto: planner recommendation |
| add-tsc-checkjs       | clarify   | Decision record                                   | ADR-018 in place and `AGENTS.md`                         | New ADR; none                                               | auto: planner recommendation |
| add-tsc-checkjs       | clarify   | Location of the declarations                      | `tests/pi/`                                              | `pi/extensions/`                                            | auto: planner recommendation |
| add-tsc-checkjs       | clarify   | Worker steps                                      | None                                                     | Hand fix steps to a worker                                  | auto: planner recommendation |
| oxlint-type-aware     | clarify   | `oxlint-tsgolint` version                         | 7.0.2009, exact                                          | Caret range; newer version                                  | auto: planner recommendation |
| oxlint-type-aware     | clarify   | Typed rules                                       | Those in the correctness category                        | Pedantic or suspicious rules                                | auto: planner recommendation |
| oxlint-type-aware     | clarify   | `no-useless-default-assignment`                   | Off; it needs `strictNullChecks`                         | Enable `strictNullChecks`; second config; per-file disables | auto: planner recommendation |
| oxlint-type-aware     | clarify   | Where type-aware runs                             | Quality script and CI                                    | lint-staged; config switch                                  | auto: planner recommendation |
| oxlint-type-aware     | clarify   | Running without Node                              | Rely on the `bun run` node shim                          | `OXLINT_TSGOLINT_PATH`; require Node                        | auto: planner recommendation |
| oxlint-type-aware     | clarify   | How findings are fixed                            | Real fixes                                               | Disable comments; `localeCompare`                           | auto: planner recommendation |
| oxlint-type-aware     | clarify   | Record                                            | ADR-018 in place                                         | New ADR; change `AGENTS.md`                                 | auto: planner recommendation |
| oxlint-type-aware     | clarify   | Validation suite                                  | Default suite and audit                                  | `--release`                                                 | auto: planner recommendation |
| oxlint-type-aware     | clarify   | Worker steps                                      | None                                                     | Hand the fix step to a worker                               | auto: planner recommendation |
| add-shfmt             | clarify   | `shfmt` pin                                       | `shfmt-py` 4.2.0 (`shfmt` 3.14.1)                        | Upstream 3.15.0; unpinned system binary                     | auto: planner recommendation |
| add-shfmt             | clarify   | Printer flags                                     | `-i 2 -ci -bn`                                           | Tabs; `-kp`; `-sr`; `-s`                                    | auto: planner recommendation |
| add-shfmt             | clarify   | Location of the flags                             | Command line                                             | `.editorconfig`                                             | auto: planner recommendation |
| add-shfmt             | clarify   | Where `shfmt` runs                                | Quality script and lint-staged                           | Quality script only; separate CI step                       | auto: planner recommendation |
| add-shfmt             | clarify   | Checked files                                     | Shell list including `env` shebangs                      | `shfmt -f .`; leave the hook out                            | auto: planner recommendation |
| add-shfmt             | clarify   | Check mode                                        | `-d`                                                     | `-l`                                                        | auto: planner recommendation |
| add-shfmt             | clarify   | Version gate in the script                        | None                                                     | Compare the version                                         | auto: planner recommendation |
| add-shfmt             | clarify   | Proof of unchanged behavior                       | Syntax-tree comparison, byte reproduction, release suite | Read the diff only; minified output                         | auto: planner recommendation |
| add-shfmt             | clarify   | Record                                            | This document and `AGENTS.md`                            | New ADR; ADR-018                                            | auto: planner recommendation |
| add-shfmt             | clarify   | Validation suite                                  | `--release` and audit                                    | Default suite only                                          | auto: planner recommendation |
| add-shfmt             | clarify   | Commits                                           | Reformat, then wiring                                    | One commit; hunk staging                                    | auto: planner recommendation |
| add-shfmt             | clarify   | State of this run                                 | Done, without a hash                                     | In progress; hash added later                               | auto: planner recommendation |
| add-shfmt             | clarify   | Worker steps                                      | None                                                     | Hand the reformat to a worker                               | auto: planner recommendation |
| add-shfmt             | implement | AC-5 and the wiring of `scripts/quality-check.sh` | Exempt only the three wiring changes                     | Stop the run                                                | User answer                  |
