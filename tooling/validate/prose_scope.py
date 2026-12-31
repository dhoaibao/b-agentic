#!/usr/bin/env python3

"""Refuse the probe-free --prose validation tier unless every uncommitted change is prose."""

from __future__ import annotations

import argparse
import os
import re
import subprocess
import sys
import tempfile
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
# No probe checks what these files say; the static checks do.
PROSE = re.compile(
    r"skills/[^/]+/(?:prompt|SKILL)\.md"
    r"|\.(?:claude|pi)/skills/[^/]+/SKILL\.md"
    r"|\.pi/prompts/[^/]+\.md"
    r"|docs/(?:[^/]+/)*[^/]+\.md"
    r"|AGENTS\.md|README\.md|REFERENCE\.md|pi/README\.md|claude/configs/README\.md"
)


# The index is read too: a staged change reverted only in the tree would still be committed.
CHANGES = (
    ("diff", "--name-only", "--no-renames", "-z", "HEAD", "--"),
    ("diff", "--cached", "--name-only", "--no-renames", "-z", "HEAD", "--"),
    ("ls-files", "--others", "--exclude-standard", "-z"),
)


def check(root: Path) -> list[str]:
    paths: set[str] = set()
    for args in CHANGES:
        result = subprocess.run(["git", "-C", str(root), *args], capture_output=True)
        if result.returncode != 0:
            return [f"git failed: git {args[0]} exited {result.returncode}"]
        paths.update(os.fsdecode(path) for path in result.stdout.split(b"\0") if path)
    if not paths:
        return ["no uncommitted change to check"]
    return [f"not a prose path: {path!r}" for path in sorted(paths) if not PROSE.fullmatch(path)]


def git(repo: Path, *args: str) -> None:
    subprocess.run(["git", "-C", str(repo), *args], check=True, capture_output=True)


def write(repo: Path, name: str, text: str = "x\n") -> None:
    path = repo / name
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text, encoding="utf-8")


def fixture(work: Path, name: str) -> Path:
    repo = work / name
    repo.mkdir()
    git(repo, "init", "-q")
    git(repo, "config", "user.email", "probe@example.invalid")
    git(repo, "config", "user.name", "probe")
    for path in ("docs/a.md", "skills/b-x/prompt.md", "claude/hooks/h.mjs", ".gitignore"):
        write(repo, path, "ignored.log\n" if path == ".gitignore" else "base\n")
    git(repo, "add", "-A")
    git(repo, "commit", "-qm", "base")
    return repo


def staged_then_reverted(repo: Path) -> None:
    write(repo, "claude/hooks/h.mjs", "staged\n")
    git(repo, "add", "claude/hooks/h.mjs")
    write(repo, "claude/hooks/h.mjs", "base\n")
    write(repo, "docs/a.md")


def self_test() -> int:
    every_prose_form = (
        "skills/b-x/prompt.md",
        "skills/b-x/SKILL.md",
        ".claude/skills/b-x/SKILL.md",
        ".pi/skills/b-x/SKILL.md",
        ".pi/prompts/b-x.md",
        "docs/new.md",
        "docs/deep/er/new.md",
        "AGENTS.md",
        "README.md",
        "REFERENCE.md",
        "pi/README.md",
        "claude/configs/README.md",
    )
    outside = (
        "claude/hooks/new.mjs",
        "references/kernel.template.md",
        "skills/registry.yaml",
        "claude/agents/b-x.md",
        "skills/b-x/extra.md",
        "skills/a/b/prompt.md",
        "docs/data.json",
        "tests/README.md",
        "new file.py",
    )
    # name, change, words every refusal must hold (empty: accepted)
    cases = [
        ("every prose form", lambda repo: [write(repo, path) for path in every_prose_form], ()),
        ("ignored file beside prose", lambda repo: [write(repo, "ignored.log"), write(repo, "docs/a.md")], ()),
        ("clean tree", lambda repo: None, ("no uncommitted change",)),
        ("tracked code change", lambda repo: write(repo, "claude/hooks/h.mjs"), ("claude/hooks/h.mjs",)),
        ("deleted code", lambda repo: (repo / "claude/hooks/h.mjs").unlink(), ("claude/hooks/h.mjs",)),
        (
            "code renamed to prose",
            lambda repo: git(repo, "mv", "claude/hooks/h.mjs", "docs/h.md"),
            ("claude/hooks/h.mjs",),
        ),
        ("staged code reverted in the tree", staged_then_reverted, ("claude/hooks/h.mjs",)),
        *[
            (f"outside {path}", lambda repo, path=path: [write(repo, path), write(repo, "docs/a.md")], (path,))
            for path in outside
        ],
    ]
    problems: list[str] = []
    # A caller's GIT_DIR or index would point every fixture at the real repository.
    for key in [key for key in os.environ if key.startswith("GIT_")]:
        del os.environ[key]
    os.environ.update(GIT_CONFIG_GLOBAL=os.devnull, GIT_CONFIG_SYSTEM=os.devnull)
    with tempfile.TemporaryDirectory() as work:
        for number, (name, change, words) in enumerate(cases):
            repo = fixture(Path(work), f"case-{number}")
            change(repo)
            errors = check(repo)
            text = "\n".join(errors)
            if bool(errors) != bool(words) or any(word not in text for word in words):
                problems.append(f"{name}: got {errors!r}")
        bare = Path(work) / "not-a-repository"
        bare.mkdir()
        if not any("git failed" in error for error in check(bare)):
            problems.append("a git failure was accepted")
    for problem in problems:
        print(f"prose-scope self-test failed: {problem}", file=sys.stderr)
    if problems:
        return 1
    print("prose-scope self-test passed")
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--self-test", action="store_true")
    if parser.parse_args().self_test:
        return self_test()
    errors = check(ROOT)
    for error in errors:
        print(f"prose-scope refused: {error}", file=sys.stderr)
    if errors:
        print("Run scripts/validate-skills.sh without --prose.", file=sys.stderr)
        return 1
    print("prose-scope passed")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
