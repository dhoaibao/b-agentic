#!/usr/bin/env python3

"""Fail when an always-loaded or skill prompt source cites a repository path that does not exist."""

from __future__ import annotations

import argparse
import contextlib
import io
import sys
from pathlib import Path

from citations import path_citations, resolve_path
from decision_design import candidate_paths


ROOT = Path(__file__).resolve().parents[2]
FIXED_SOURCES = ("references/kernel.template.md", "AGENTS.md")
# The installer copies references/ here, so a citation of an installed copy is checked against its source.
INSTALLED_PREFIX = ".claude/b-agentic/"
# Each entry is a path that is meant to be absent here. An entry nothing needs is an error.
EXCEPTIONS = {
    "docs/DESIGN.md": "b-design writes it in the user's project",
}


def source_labels() -> list[str]:
    prompts = sorted(path.relative_to(ROOT).as_posix() for path in ROOT.glob("skills/*/prompt.md"))
    return [*prompts, *FIXED_SOURCES] if prompts else []


def run(texts: dict[str, str], tracked: set[str], exceptions: dict[str, str]) -> list[str]:
    errors: list[str] = []
    needed: set[str] = set()
    for label, text in texts.items():
        for number, line in enumerate(text.splitlines(), 1):
            for citation in path_citations(line, tracked, include_prefix=False):
                if resolve_path(citation.removeprefix(INSTALLED_PREFIX), tracked):
                    continue
                if citation in exceptions:
                    needed.add(citation)
                    continue
                errors.append(f"{label}:{number}: cited path not found: {citation}")
    errors.extend(f"unused exception: {path}" for path in sorted(set(exceptions) - needed))
    return errors


def report(errors: list[str]) -> int:
    for error in errors:
        print(f"prompt-paths failed: {error}", file=sys.stderr)
    return 1 if errors else 0


def self_test() -> int:
    # Fixture paths are real files: resolve_path reads the working tree as well as the tracked set.
    tracked = {"references/capabilities.yaml", "tooling/validate/run.sh"}
    exceptions = {"docs/DESIGN.md": "fixture"}
    design = "Read `docs/DESIGN.md`."
    good = "\n".join(
        [
            design,
            "Run `tooling/validate/run.sh` and match `skills/*/prompt.md`.",
            "Record `docs/specs/<feature>.md`; see `~/.claude/b-agentic/references/capabilities.yaml`.",
        ]
    )
    cases = [
        (
            "missing code-span path",
            f"{design}\nRun `tooling/validate/gone.py`.",
            tracked,
            "AGENTS.md:2: cited path not found: tooling/validate/gone.py",
        ),
        (
            "missing link target",
            f"{design}\nSee [the record](docs/gone.md).",
            tracked,
            "cited path not found: docs/gone.md",
        ),
        (
            "installed path without its source",
            f"{design}\nSee `~/.claude/b-agentic/references/capabilities.yaml`.",
            {"tooling/validate/run.sh"},
            "cited path not found: .claude/b-agentic/references/capabilities.yaml",
        ),
        ("unused exception", "Run `tooling/validate/run.sh`.", tracked, "unused exception: docs/DESIGN.md"),
    ]
    problems: list[str] = []
    if run({"AGENTS.md": good}, tracked, exceptions):
        problems.append("a text with resolvable, wildcard, and placeholder paths was rejected")
    for name, text, files, expected in cases:
        captured = io.StringIO()
        with contextlib.redirect_stderr(captured):
            status = report(run({"AGENTS.md": text}, files, exceptions))
        if status != 1 or expected not in captured.getvalue():
            problems.append(f"{name}: expected exit status 1 with {expected!r}")
    for problem in problems:
        print(f"prompt-paths self-test failed: {problem}", file=sys.stderr)
    if problems:
        return 1
    print("prompt-paths self-test passed")
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--self-test", action="store_true")
    if parser.parse_args().self_test:
        return self_test()
    labels = source_labels()
    if not labels:
        return report(["no skill prompts found"])
    texts = {label: (ROOT / label).read_text(encoding="utf-8") for label in labels}
    status = report(run(texts, candidate_paths(), EXCEPTIONS))
    if status == 0:
        print(f"prompt-paths passed: {len(texts)} files")
    return status


if __name__ == "__main__":
    raise SystemExit(main())
