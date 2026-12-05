#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

fail_missing() {
  printf 'error: %s is required; %s\n' "$1" "$2" >&2
  exit 1
}

command -v python3 >/dev/null 2>&1 || fail_missing python3 "install Python 3.11+ and retry"
command -v ruff >/dev/null 2>&1 || fail_missing ruff "install Python quality tools with 'python3 -m pip install -r requirements-dev-quality.txt'"
command -v ty >/dev/null 2>&1 || fail_missing ty "install Python quality tools with 'python3 -m pip install -r requirements-dev-quality.txt'"
command -v shellcheck >/dev/null 2>&1 || fail_missing shellcheck "install ShellCheck and retry"
command -v shfmt >/dev/null 2>&1 || fail_missing shfmt "install Python quality tools with 'python3 -m pip install -r requirements-dev-quality.txt'"
command -v bun >/dev/null 2>&1 || fail_missing bun "install Bun and retry"
# The tools' shebangs name node, so they run through bun (ADR-018).
PRETTIER=(bun "$ROOT_DIR/node_modules/.bin/prettier")
MARKDOWNLINT=(bun "$ROOT_DIR/node_modules/.bin/markdownlint-cli2")
OXLINT=(bun "$ROOT_DIR/node_modules/.bin/oxlint")
# The type-aware pass starts tsgolint, whose launcher names node; bun run supplies one when none is installed.
command -v node >/dev/null 2>&1 || fail_missing node "run the checks through 'bun run quality', which supplies Bun's node"
[ -e "$ROOT_DIR/node_modules/.bin/tsgolint" ] || fail_missing tsgolint "install root development tools with 'bun install --frozen-lockfile'"
TSC=(bun "$ROOT_DIR/node_modules/.bin/tsc")
[ -e "$ROOT_DIR/node_modules/.bin/tsc" ] || fail_missing tsc "install root development tools with 'bun install --frozen-lockfile'"
[ -e "$ROOT_DIR/node_modules/.bin/oxlint" ] || fail_missing oxlint "install root development tools with 'bun install --frozen-lockfile'"
[ -e "$ROOT_DIR/node_modules/.bin/prettier" ] || fail_missing prettier "install root development tools with 'bun install --frozen-lockfile'"
[ -e "$ROOT_DIR/node_modules/.bin/markdownlint-cli2" ] || fail_missing markdownlint-cli2 "install root development tools with 'bun install --frozen-lockfile'"

is_generated() {
  case "$1" in skills/*/SKILL.md | claude/agents/* | claude/configs/settings.template.json) return 0 ;; *) return 1 ;; esac
}
is_json_compatible_yaml() {
  case "$1" in references/mcp_operations.yaml | references/capabilities.yaml | references/runtimes.yaml | references/artifacts.yaml | skills/registry.yaml) return 0 ;; *) return 1 ;; esac
}

python_files=() shell_files=() markdown_files=() prettier_files=() js_files=()
while IFS= read -r -d '' path; do
  [ -f "$path" ] || continue
  if is_generated "$path"; then
    case "$path" in claude/agents/*.md) prettier_files+=("$path") ;; esac
    continue
  fi
  case "$path" in
    *.py) python_files+=("$path") ;;
    *.sh | *.bash) shell_files+=("$path") ;;
    *.md)
      markdown_files+=("$path")
      prettier_files+=("$path")
      ;;
    *.ts | *.mjs | *.js)
      js_files+=("$path")
      prettier_files+=("$path")
      ;;
    *.json | *.jsonc | *.yml) prettier_files+=("$path") ;;
    *.yaml) is_json_compatible_yaml "$path" || prettier_files+=("$path") ;;
    *)
      first_line="$(head -n 1 "$path" 2>/dev/null || true)"
      case "$first_line" in '#!'*/bash | '#!'*/sh | '#!/usr/bin/env bash' | '#!/usr/bin/env sh') shell_files+=("$path") ;; esac
      ;;
  esac
done < <(git ls-files -co --exclude-standard -z)

run_if_files() {
  local label="$1" count="$2"
  shift 2
  [ "$count" -eq 0 ] && {
    printf '%s skipped: no tracked files\n' "$label"
    return 0
  }
  printf '%s\n' "$label"
  "$@"
}

# ShellCheck dominates this script's runtime and handles each file independently, so it runs one
# process per file, capped at the CPU count, and prints each file's output in input order.
# Only portable xargs flags are used (no `wait -n`, no `nproc`) so stock macOS and bash 3.2 work.
run_shellcheck() {
  local out jobs status=0 file
  out="$(mktemp -d)"
  jobs="$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 4)"
  # The inner script must expand in the child shell, not here.
  # shellcheck disable=SC2016
  printf '%s\0' "$@" | OUT_DIR="$out" xargs -0 -n1 -P"$jobs" bash -c '
    file=$1
    shellcheck --shell=bash --external-sources "$file" >"$OUT_DIR/${file//\//%}" 2>&1
  ' _ || status=$?
  for file in "$@"; do
    cat "$out/${file//\//%}" 2>/dev/null || true
  done
  rm -rf "$out"
  return "$status"
}

run_if_files 'Prettier' "${#prettier_files[@]}" "${PRETTIER[@]}" --check "${prettier_files[@]}"
run_if_files 'Oxlint' "${#js_files[@]}" "${OXLINT[@]}" --type-aware --deny-warnings "${js_files[@]}"
run_if_files 'TypeScript check' "${#js_files[@]}" "${TSC[@]}" -p tsconfig.json
run_if_files 'Ruff lint' "${#python_files[@]}" ruff check "${python_files[@]}"
run_if_files 'Ruff format check' "${#python_files[@]}" ruff format --check "${python_files[@]}"
run_if_files 'ty type check' "${#python_files[@]}" ty check "${python_files[@]}"
run_if_files 'ShellCheck' "${#shell_files[@]}" run_shellcheck "${shell_files[@]}"
# Flags on the command line give scripts without an extension the same style and override any .editorconfig.
run_if_files 'shfmt' "${#shell_files[@]}" shfmt -i 2 -ci -bn -d "${shell_files[@]}"
run_if_files 'Markdownlint' "${#markdown_files[@]}" "${MARKDOWNLINT[@]}" --config .markdownlint-cli2.jsonc "${markdown_files[@]}"
printf 'Repository quality checks passed.\n'
