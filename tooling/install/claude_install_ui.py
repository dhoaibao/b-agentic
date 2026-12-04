"""Terminal presentation for the b-agentic installer: header, timeline steps, boxes, and one confirm.

Standard library only. Rendering is enabled only when stdout is a terminal that is not `TERM=dumb`;
otherwise every method is a no-op and the installer keeps its plain, line-oriented output. Colors
follow `NO_COLOR`, and box-drawing characters fall back to ASCII when stdout is not UTF-8.
Questions are read from /dev/tty so they also work for `curl ... | bash`, where stdin is the pipe.
"""

from __future__ import annotations

import os
import re
import shutil
import sys
import textwrap
from typing import IO

ANSI = re.compile(r"\x1b\[[0-9;]*m")
UNICODE_GLYPHS = {
    "step": "◇",
    "done": "●",
    "ok": "✓",
    "bar": "│",
    "top": "┌",
    "tr": "╮",
    "bl": "╰",
    "br": "╯",
    "h": "─",
    "v": "│",
}
ASCII_GLYPHS = {
    "step": "o",
    "done": "*",
    "ok": "+",
    "bar": "|",
    "top": "+",
    "tr": "+",
    "bl": "+",
    "br": "+",
    "h": "-",
    "v": "|",
}
COLORS = {"cyan": "36", "green": "32", "yellow": "33", "dim": "2", "bold": "1", "blue": "34", "bright_blue": "94"}


def visible_len(text: str) -> int:
    return len(ANSI.sub("", text))


class Ui:
    def __init__(self, stream: IO[str] | None = None, enabled: bool = True) -> None:
        self.out = stream or sys.stdout
        env = os.environ
        self.fancy = enabled and bool(self.out.isatty()) and env.get("TERM", "") != "dumb"
        self.color = self.fancy and "NO_COLOR" not in env
        encoding = (getattr(self.out, "encoding", None) or "").lower().replace("_", "-")
        self.glyph = UNICODE_GLYPHS if encoding in {"utf-8", "utf8"} else ASCII_GLYPHS
        self.tty_in: IO[str] | None = None
        self.tty_out: IO[str] | None = None
        if self.fancy:
            try:
                self.tty_in = open("/dev/tty")  # noqa: SIM115 - held for the lifetime of the run
                self.tty_out = open("/dev/tty", "w")  # noqa: SIM115
            except (OSError, ValueError):
                self.close()

    @property
    def interactive(self) -> bool:
        return self.tty_in is not None and self.tty_out is not None

    def close(self) -> None:
        for handle in (self.tty_in, self.tty_out):
            if handle is not None:
                handle.close()
        self.tty_in = self.tty_out = None

    # -- primitives -----------------------------------------------------------------
    def style(self, text: str, *names: str) -> str:
        if not self.color or not names:
            return text
        codes = ";".join(COLORS[name] for name in names)
        return f"\x1b[{codes}m{text}\x1b[0m"

    def width(self) -> int:
        return max(40, min(shutil.get_terminal_size((100, 24)).columns, 100))

    def emit(self, line: str = "") -> None:
        print(line, file=self.out)

    def bar(self) -> str:
        return self.style(self.glyph["bar"], "blue")

    # -- layout -----------------------------------------------------------------------
    def header(self) -> None:
        if not self.fancy:
            return
        self.emit()
        self.emit(f"{self.style(self.glyph['top'], 'blue')}  {self.style(' b-agentic ', 'bright_blue', 'bold')}")

    def step(self, title: str, detail: str | None = None, *, bold: bool = False, done: bool = False) -> None:
        if not self.fancy:
            return
        marker = self.style(self.glyph["done" if done else "step"], "green" if not done else "cyan")
        self.emit(self.bar())
        self.emit(f"{marker}  {self.style(title, 'bold') if bold else title}")
        if detail:
            self.emit(f"{self.bar()}  {self.style(detail, 'dim')}")

    def box(self, title: str, lines: list[str], *, tone: str | None = None) -> None:
        if not self.fancy:
            return
        inner = self.width() - 6
        body: list[str] = []
        for line in lines:
            if visible_len(line) <= inner:
                body.append(line)
                continue
            plain = ANSI.sub("", line)
            indent = " " * (len(plain) - len(plain.lstrip()))
            body.extend(textwrap.wrap(plain, inner, initial_indent="", subsequent_indent=indent + "  ") or [""])
        width = max([visible_len(title) + 2, *(visible_len(line) for line in body)])
        g = self.glyph
        head = self.style(title, tone, "bold") if tone else self.style(title, "bold")
        rule = self.style(g["h"] * (width + 1 - visible_len(title)) + g["tr"], "blue")
        edge = self.style(g["v"], "blue")
        self.emit(self.bar())
        self.emit(f"{self.style(g['step'], 'green')}  {head} {rule}")
        self.emit(f"{self.bar()}  {' ' * width}  {edge}")
        for line in body:
            self.emit(f"{self.bar()}  {line}{' ' * (width - visible_len(line))}  {edge}")
        self.emit(f"{self.bar()}  {' ' * width}  {edge}")
        self.emit(self.style(g["bl"] + g["h"] * (width + 4) + g["br"], "blue"))

    # -- input ------------------------------------------------------------------------
    def checklist(self, title: str, options: list[tuple[str, str]], selected: set[str]) -> set[str]:
        """Checkbox list on /dev/tty: arrows or j/k move, Space toggles, Enter accepts.

        Without a terminal the current selection is returned and nothing is printed. If the terminal
        cannot switch to cbreak mode, or colors are disabled (NO_COLOR), a numbered line prompt is used instead.
        """
        chosen = set(selected)
        if self.tty_in is None or self.tty_out is None or not options:
            return chosen
        self.emit(self.bar())
        self.tty_out.write(f"{self.style(self.glyph['step'], 'green')}  {self.style(title, 'bold')}\n")
        try:
            import termios
            import tty
        except ImportError:
            termios = tty = None  # type: ignore[assignment]
        saved = None
        fd = -1
        if termios is not None:
            try:
                fd = self.tty_in.fileno()
                saved = termios.tcgetattr(fd)
            except (OSError, ValueError, termios.error):
                saved = None
        # NO_COLOR also keeps the output free of escape codes.
        if saved is None or termios is None or tty is None or not self.color:
            self.checklist_lines(options, chosen)
        else:
            try:
                tty.setcbreak(fd)
                self.checklist_keys(fd, options, chosen)
            finally:
                termios.tcsetattr(fd, termios.TCSADRAIN, saved)
        labels = [label.split(" (")[0] for key, label in options if key in chosen]
        self.emit(f"{self.bar()}  {self.style(', '.join(labels) if labels else 'None', 'dim')}")
        return chosen

    def checklist_rows(self, options: list[tuple[str, str]], chosen: set[str], index: int) -> str:
        rows = []
        for position, (key, label) in enumerate(options):
            pointer = self.style(">", "cyan") if position == index else " "
            mark = "[x]" if key in chosen else "[ ]"
            rows.append(f"\x1b[2K\r{self.bar()}  {pointer} {mark} {label}\n")
        return "".join(rows)

    def checklist_keys(self, fd: int, options: list[tuple[str, str]], chosen: set[str]) -> None:
        import select

        assert self.tty_out is not None
        out = self.tty_out
        index = 0
        out.write(f"{self.bar()}  {self.style('Up/Down move, Space toggles, Enter confirms', 'dim')}\n")
        out.write(self.checklist_rows(options, chosen, index))
        out.flush()
        while True:
            key = os.read(fd, 1)
            if key in (b"", b"\r", b"\n"):
                break
            if key == b"\x03":
                raise KeyboardInterrupt
            if key == b"\x1b":
                sequence = b""
                while select.select([fd], [], [], 0.05)[0] and len(sequence) < 2:
                    sequence += os.read(fd, 1)
                key = {b"[A": b"k", b"[B": b"j"}.get(sequence, b"")
            if key == b" ":
                name = options[index][0]
                chosen.symmetric_difference_update({name})
            elif key == b"k":
                index = (index - 1) % len(options)
            elif key == b"j":
                index = (index + 1) % len(options)
            else:
                continue
            out.write(f"\x1b[{len(options)}A" + self.checklist_rows(options, chosen, index))
            out.flush()

    def checklist_lines(self, options: list[tuple[str, str]], chosen: set[str]) -> None:
        assert self.tty_in is not None and self.tty_out is not None
        for _ in range(3):
            for number, (key, label) in enumerate(options, start=1):
                self.tty_out.write(f"{self.bar()}  {number}. [{'x' if key in chosen else ' '}] {label}\n")
            self.tty_out.write(f"{self.bar()}  Numbers to toggle (space separated), Enter confirms: ")
            self.tty_out.flush()
            reply = self.tty_in.readline().strip()
            if reply == "":
                return
            for token in reply.replace(",", " ").split():
                if token.isdigit() and 1 <= int(token) <= len(options):
                    chosen.symmetric_difference_update({options[int(token) - 1][0]})

    def confirm(self, question: str, default: bool = True, *, say_answer: bool = True) -> bool:
        """Ask on /dev/tty; without a terminal the default is returned and nothing is printed."""
        if self.tty_in is None or self.tty_out is None:
            return default
        hint = "Y/n" if default else "y/N"
        answer = default
        for _ in range(3):
            self.emit(self.bar())
            self.tty_out.write(f"{self.style(self.glyph['step'], 'green')}  {self.style(question, 'bold')} [{hint}] ")
            self.tty_out.flush()
            reply = self.tty_in.readline()
            if reply == "":  # end of input keeps the default rather than looping
                break
            reply = reply.strip().lower()
            if reply == "":
                break
            if reply in {"y", "yes"}:
                answer = True
                break
            if reply in {"n", "no"}:
                answer = False
                break
        if say_answer:
            self.emit(f"{self.bar()}  {self.style('Yes' if answer else 'No', 'dim')}")
        return answer
