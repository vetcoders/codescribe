#!/usr/bin/env python3
"""verify-dictation-color.py - terracotta is the colour of dictation, nothing else.

The rule lives in docs/DICTATION_COLOR.md. Terracotta (`#D97757`) is the one
custom colour the app owns, and it means one thing: the microphone is taking a
dictation. Every place that paints it is on an explicit list, and the list
grows only with a founder's consent.

This gate reads Swift and Rust sources of the app and counts references to
the colour: the tokens `terracotta` and `terracottaLight` and their aliases
`modeDictation`, `modeRecording` and the overlay palette's `listeningStatus`,
used as members (`CSColor.terracotta`, `.modeDictation`), and the literal
values `D97757`, `862C08` and `E9B79F`. Comments are not counted; a comment
paints nothing. Test targets are not scanned; a test asserts a colour, it
does not put one on screen.

scripts/data/dictation-color-allowed.txt is the list. One row per file:

    <count><TAB><path><TAB><consent><TAB><where the colour appears>

  * a file may carry exactly as many references as its row says: more is a
    new use of the colour, fewer is a stale row that must be lowered;
  * a file with no row may carry none;
  * `consent` names who allowed the use and when. The gate cannot verify
    it; it makes the claim explicit and reviewable in the diff.

It builds nothing and runs no product code.

Usage:
  scripts/verify-dictation-color.py          check sources against the list
  scripts/verify-dictation-color.py --list   print every reference found

Exit codes:
  0 - sources and list agree
  1 - a reference outside the list, or a stale or malformed row
  2 - usage error

Created by Vetcoders (c)2026
"""

from __future__ import annotations

import argparse
import re
import subprocess
import sys
from pathlib import Path

ALLOWED = "scripts/data/dictation-color-allowed.txt"
RULE = "docs/DICTATION_COLOR.md"

SOURCE_PREFIXES = ("macos/Codescribe/", "app/", "bridge/", "core/")
SOURCE_SUFFIXES = {".swift", ".rs"}
# Generated bindings carry no colour and are not hand-edited.
EXCLUDED_FILES = {"macos/Codescribe/Bridge/codescribe_ffi.swift"}

MEMBER = re.compile(r"\.(terracottaLight|terracotta|modeDictation|modeRecording|listeningStatus)\b")
LITERAL = re.compile(r"(?i)(?<![0-9a-f])(D97757|862C08|E9B79F)(?![0-9a-f])")
LINE_COMMENT = re.compile(r"//.*$")


def tracked_sources(root: Path) -> list[str]:
    out = subprocess.run(
        ["git", "ls-files", "-z", "--", *SOURCE_PREFIXES],
        cwd=root,
        check=True,
        capture_output=True,
    ).stdout.decode("utf-8", "surrogateescape")
    return sorted(
        path
        for path in out.split("\0")
        if path and Path(path).suffix in SOURCE_SUFFIXES and path not in EXCLUDED_FILES
    )


def code_part(line: str) -> str:
    """The line without its trailing `//` comment. A `//` inside a string
    literal (a URL) is kept: only a comment marker outside quotes counts."""
    in_string = False
    index = 0
    while index < len(line) - 1:
        char = line[index]
        if char == "\\":
            index += 2
            continue
        if char == '"':
            in_string = not in_string
        elif not in_string and char == "/" and line[index + 1] == "/":
            return line[:index]
        index += 1
    return line


def references(text: str) -> list[tuple[int, int, str]]:
    rows = []
    in_block = False
    for number, raw in enumerate(text.splitlines(), start=1):
        line = raw
        if in_block:
            end = line.find("*/")
            if end < 0:
                continue
            line = " " * (end + 2) + line[end + 2 :]
            in_block = False
        while "/*" in code_part(line):
            start = code_part(line).find("/*")
            end = line.find("*/", start + 2)
            if end < 0:
                line = line[:start]
                in_block = True
                break
            line = line[:start] + " " * (end + 2 - start) + line[end + 2 :]
        code = code_part(line)
        for pattern in (MEMBER, LITERAL):
            for match in pattern.finditer(code):
                rows.append((number, match.start() + 1, match.group(0)))
    return sorted(rows)


def scan(root: Path) -> dict[str, list[tuple[int, int, str]]]:
    hits = {}
    for rel in tracked_sources(root):
        try:
            text = (root / rel).read_text(encoding="utf-8")
        except (OSError, UnicodeDecodeError):
            continue
        rows = references(text)
        if rows:
            hits[rel] = rows
    return hits


def load_allowed(root: Path) -> tuple[dict[str, int], list[str]]:
    rows: dict[str, int] = {}
    errors: list[str] = []
    path = root / ALLOWED
    if not path.is_file():
        return rows, [f"{ALLOWED}: missing"]
    for number, raw in enumerate(path.read_text(encoding="utf-8").splitlines(), start=1):
        if not raw.strip() or raw.startswith("#"):
            continue
        fields = raw.split("\t")
        if len(fields) != 4 or not all(field.strip() for field in fields):
            errors.append(f"{ALLOWED}:{number}: expected <count><TAB><path><TAB><consent><TAB><where>")
            continue
        count, rel = fields[0], fields[1]
        if not count.isdigit() or int(count) < 1:
            errors.append(f"{ALLOWED}:{number}: count must be a positive number")
            continue
        if rel in rows:
            errors.append(f"{ALLOWED}:{number}: duplicate row for {rel}")
            continue
        rows[rel] = int(count)
    return rows, errors


def main() -> int:
    parser = argparse.ArgumentParser(description="Dictation colour gate.")
    parser.add_argument("--list", action="store_true", help="print every reference")
    args = parser.parse_args()

    root = Path(
        subprocess.run(
            ["git", "rev-parse", "--show-toplevel"],
            check=True,
            capture_output=True,
            text=True,
        ).stdout.strip()
    )
    hits = scan(root)

    if args.list:
        for path in sorted(hits):
            for number, column, text in hits[path]:
                print(f"{path}:{number}:{column}: {text}")
        print(f"verify-dictation-color: {sum(map(len, hits.values()))} in {len(hits)} files")
        return 0

    allowed, errors = load_allowed(root)
    for message in errors:
        print(message)
    failures = len(errors)
    for path in sorted(set(hits) | set(allowed)):
        found, listed = len(hits.get(path, [])), allowed.get(path, 0)
        if found > listed:
            failures += 1
            print(f"{path}: {found} reference(s) to the dictation colour, the list allows {listed}:")
            for number, column, text in hits[path]:
                print(f"  {path}:{number}:{column}: {text}")
        elif found < listed:
            failures += 1
            print(f"{path}: the list says {listed}, the file has {found} - lower the row in {ALLOWED}")

    if failures:
        print(
            "verify-dictation-color: FAILED - terracotta is the colour of dictation only;"
            f" a new use needs a founder's consent and a row in {ALLOWED}. See {RULE}"
        )
        return 1
    print(
        f"verify-dictation-color: ok - {sum(allowed.values())} references in"
        f" {len(allowed)} listed files, none outside the list"
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
