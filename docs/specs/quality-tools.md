# Quality tools program

Status: draft

## Goal

Close the static-analysis gaps in the repository quality checks: JavaScript and TypeScript linting
and type checking, Python type checking, a wider Ruff rule set, and shell formatting. Tools are
pinned and chosen for speed and effectiveness.

## Requirements

### Runs

| Run                   | Goal                                              | State       |
| --------------------- | ------------------------------------------------- | ----------- |
| add-oxlint-ruff-rules | oxlint 1.96.0 and Ruff rules `B`, `UP`, `SIM`     | in progress |
| add-ty                | Pinned `ty` type checking for Python              | pending     |
| add-tsc-checkjs       | TypeScript 7 `checkJs` for `.mjs` and `.ts` files | pending     |
| oxlint-type-aware     | `oxlint-tsgolint` type-aware linting              | pending     |
| add-shfmt             | Pinned `shfmt` check and shell reformat           | pending     |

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

| Run                   | Phase   | Question                      | Chosen (recommended)                              | Alternatives                             | Basis       |
| --------------------- | ------- | ----------------------------- | ------------------------------------------------- | ---------------------------------------- | ----------- |
| add-oxlint-ruff-rules | clarify | UP017 in installed `b-run`    | Ignore for `claude/bin/*.py`, keep `timezone.utc` | `datetime.UTC`; `target-version` py310   | User answer |
| add-oxlint-ruff-rules | clarify | Intentional control regexes   | Disable at the line with a reason                 | Turn the rule off; rewrite without regex | User answer |
| add-oxlint-ruff-rules | clarify | Record of the oxlint choice   | Edit ADR-018 in place                             | New ADR; no ADR change                   | User answer |
| add-oxlint-ruff-rules | clarify | Which tools                   | All five runs                                     | Drop type-aware; drop `shfmt`            | User answer |
| add-oxlint-ruff-rules | clarify | Commit branch                 | `main`                                            | New branch (was recommended)             | User answer |
| add-oxlint-ruff-rules | clarify | Where to install pinned tools | The user's quality-tools virtual environment      | Temporary virtual environment            | User answer |
