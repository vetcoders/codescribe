#!/usr/bin/env python3
"""verify-color-sources.py - every colour the app paints comes from a known place.

The rule lives in docs/DESIGN_SYSTEM.md, Colour: system colours, not custom
ones, reached through the design-system tokens. This gate holds the app's
Swift and Rust sources to that rule in three checks:

  literal  a custom colour value written in source: a colour initialiser
           with a numeric argument (`NSColor(hex: 0x...)`, `Color(red: 0.9,
           ...)`, `CGColor(srgbRed: 0.9, ...)`, `NSColor(white: 0.5, ...)`),
           a six-digit hex string in Swift (`"16161C"`) and an RGBA tuple of
           four components between 0 and 1 in Rust;
  hue      a named system hue used directly (`.systemGreen`, `Color.red`,
           `.foregroundStyle(.orange)`). Screens reach colour through the
           tokens; only the files on the list name a hue;
  retired  a token of the retired palette (`olive`, `oliveStatus`,
           `brandAccent`, `terracottaText`, ...), as a member of `CSColor`,
           `CSPalette` or the overlay palette, or declared anew. No list
           allows these.

scripts/data/color-sources-allowed.txt is the list. One row per check and
file:

    <check><TAB><count><TAB><path><TAB><consent><TAB><what the values are>

  * a file may carry exactly as many hits of a check as its row says: more
    is a new colour source, fewer is a stale row that must be lowered;
  * a file with no row for a check may carry none;
  * `consent` names who allowed the values and when. The gate cannot verify
    it; it makes the claim explicit and reviewable in the diff.

Terracotta has its own, stricter gate (scripts/verify-dictation-color.py);
its literal values are counted here too, as values. Comments are not
counted; a comment paints nothing. Test targets and Rust `#[cfg(test)]`
modules are not scanned; a test asserts a colour, it does not put one on
screen. The website (`site/`) is a separate design surface and out of scope.

It builds nothing and runs no product code.

Usage:
  scripts/verify-color-sources.py          check sources against the list
  scripts/verify-color-sources.py --list   print every hit found

Exit codes:
  0 - sources and list agree
  1 - a hit outside the list, a retired token, or a stale or malformed row
  2 - usage error

Created by Vetcoders (c)2026
"""

from __future__ import annotations

import argparse
import re
import subprocess
import sys
from pathlib import Path

ALLOWED = "scripts/data/color-sources-allowed.txt"
RULE = "docs/DESIGN_SYSTEM.md (Colour)"
CHECKS = ("literal", "hue")

SOURCE_PREFIXES = ("macos/Codescribe/", "app/", "bridge/", "core/")
SOURCE_SUFFIXES = {".swift", ".rs"}
# Generated bindings carry no colour and are not hand-edited.
EXCLUDED_FILES = {"macos/Codescribe/Bridge/codescribe_ffi.swift"}

_NUMBER = r"(?:0x[0-9A-Fa-f]+|\d*\.?\d+)"
SWIFT_LITERAL = (
    re.compile(
        r"\b(?:NS|CG|UI)?Color\(\s*(?:hex|srgbRed|red|calibratedRed|deviceRed|displayP3Red"
        r"|white|calibratedWhite|deviceWhite|genericGamma22White|hue|gray)\s*:\s*" + _NUMBER
    ),
    re.compile(r"\bColor\(\s*\.(?:sRGB|sRGBLinear|displayP3)\b"),
    re.compile(r'"[0-9A-Fa-f]{6}"'),
)
_UNIT = r"(?:0?\.\d+|[01]\.\d+|\d+(?:\.\d+)?\s*/\s*255(?:\.0+)?)"
RUST_LITERAL = (re.compile(r"\(\s*" + r"\s*,\s*".join([_UNIT] * 4) + r"\s*\)"),)

_HUES = "red|green|blue|orange|yellow|purple|pink|mint|teal|cyan|indigo|brown|gray"
HUE = (
    re.compile(r"\.system(?:Red|Green|Blue|Orange|Yellow|Purple|Pink|Mint|Teal|Cyan|Indigo|Brown|Gray)\b"),
    re.compile(r"\b(?:Color|NSColor)\.(?:" + _HUES + r")\b"),
    re.compile(
        r"\.(?:foregroundStyle|foregroundColor|tint|fill|stroke|background)\(\s*\.(?:" + _HUES + r")\b"
    ),
)

RETIRED_NAMES = (
    "olive",
    "oliveLight",
    "oliveStatus",
    "eyebrowOlive",
    "brandAccent",
    "terracottaText",
    "terracottaDeep",
    "terracottaTintBars",
    "lexicon",
    "textFaintAlt",
    "ink",
)
_RETIRED = "|".join(RETIRED_NAMES)
RETIRED = (
    re.compile(r"\b(?:CSColor|CSPalette|palette|OverlayAppearancePalette)\.(?:" + _RETIRED + r")\b"),
    re.compile(r"\bstatic\s+(?:let|var|func)\s+(?:" + _RETIRED + r")\b"),
)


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
        if path
        and Path(path).suffix in SOURCE_SUFFIXES
        and path not in EXCLUDED_FILES
        and not is_test_source(path)
    )


def is_test_source(path: str) -> bool:
    """A Rust test file or test directory: it asserts colours, it paints none."""
    name = Path(path).name
    return "/tests/" in f"/{path}" or name == "tests.rs" or name.endswith("_tests.rs")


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


def code_lines(text: str, rust: bool) -> list[tuple[int, str]]:
    """Every line's code, with comments blanked and, in Rust, the lines of a
    `#[cfg(test)]` module dropped."""
    lines: list[tuple[int, str]] = []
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
        lines.append((number, code_part(line)))
    if not rust:
        return lines
    kept: list[tuple[int, str]] = []
    armed = False
    depth = 0
    for number, code in lines:
        if depth:
            depth += code.count("{") - code.count("}")
            continue
        if armed and re.search(r"\bmod\s+\w+\s*\{", code):
            armed = False
            depth = code.count("{") - code.count("}")
            continue
        if re.search(r"#\[cfg\(test\)\]", code):
            armed = True
            continue
        if code.strip():
            armed = False
        kept.append((number, code))
    return kept


def hits(text: str, rust: bool) -> dict[str, list[tuple[int, int, str]]]:
    literal = RUST_LITERAL if rust else SWIFT_LITERAL
    found: dict[str, list[tuple[int, int, str]]] = {"literal": [], "hue": [], "retired": []}
    for number, code in code_lines(text, rust):
        for check, patterns in (("literal", literal), ("hue", () if rust else HUE), ("retired", RETIRED)):
            for pattern in patterns:
                for match in pattern.finditer(code):
                    found[check].append((number, match.start() + 1, match.group(0)))
    return {check: sorted(rows) for check, rows in found.items() if rows}


def scan(root: Path) -> dict[str, dict[str, list[tuple[int, int, str]]]]:
    result: dict[str, dict[str, list[tuple[int, int, str]]]] = {check: {} for check in (*CHECKS, "retired")}
    for rel in tracked_sources(root):
        try:
            text = (root / rel).read_text(encoding="utf-8")
        except (OSError, UnicodeDecodeError):
            continue
        for check, rows in hits(text, rel.endswith(".rs")).items():
            result[check][rel] = rows
    return result


def load_allowed(root: Path) -> tuple[dict[tuple[str, str], int], list[str]]:
    rows: dict[tuple[str, str], int] = {}
    errors: list[str] = []
    path = root / ALLOWED
    if not path.is_file():
        return rows, [f"{ALLOWED}: missing"]
    for number, raw in enumerate(path.read_text(encoding="utf-8").splitlines(), start=1):
        if not raw.strip() or raw.startswith("#"):
            continue
        fields = raw.split("\t")
        if len(fields) != 5 or not all(field.strip() for field in fields):
            errors.append(
                f"{ALLOWED}:{number}: expected <check><TAB><count><TAB><path><TAB><consent><TAB><what>"
            )
            continue
        check, count, rel = fields[0], fields[1], fields[2]
        if check not in CHECKS:
            errors.append(f"{ALLOWED}:{number}: check must be one of {', '.join(CHECKS)}")
            continue
        if not count.isdigit() or int(count) < 1:
            errors.append(f"{ALLOWED}:{number}: count must be a positive number")
            continue
        if (check, rel) in rows:
            errors.append(f"{ALLOWED}:{number}: duplicate {check} row for {rel}")
            continue
        rows[(check, rel)] = int(count)
    return rows, errors


def main() -> int:
    parser = argparse.ArgumentParser(description="Colour source gate.")
    parser.add_argument("--list", action="store_true", help="print every hit")
    args = parser.parse_args()

    root = Path(
        subprocess.run(
            ["git", "rev-parse", "--show-toplevel"],
            check=True,
            capture_output=True,
            text=True,
        ).stdout.strip()
    )
    found = scan(root)

    if args.list:
        total = 0
        for check in (*CHECKS, "retired"):
            for path in sorted(found[check]):
                for number, column, text in found[check][path]:
                    total += 1
                    print(f"{check}\t{path}:{number}:{column}: {text}")
        print(f"verify-color-sources: {total} hits")
        return 0

    allowed, errors = load_allowed(root)
    for message in errors:
        print(message)
    failures = len(errors)

    for path in sorted(found["retired"]):
        failures += 1
        print(f"{path}: a token of the retired palette - it does not come back:")
        for number, column, text in found["retired"][path]:
            print(f"  {path}:{number}:{column}: {text}")

    for check in CHECKS:
        listed_paths = {rel for (kind, rel) in allowed if kind == check}
        for path in sorted(set(found[check]) | listed_paths):
            rows = found[check].get(path, [])
            listed = allowed.get((check, path), 0)
            if len(rows) > listed:
                failures += 1
                print(f"{path}: {len(rows)} {check} colour source(s), the list allows {listed}:")
                for number, column, text in rows:
                    print(f"  {path}:{number}:{column}: {text}")
            elif len(rows) < listed:
                failures += 1
                print(
                    f"{path}: the {check} row says {listed}, the file has {len(rows)}"
                    f" - lower the row in {ALLOWED}"
                )

    if failures:
        print(
            "verify-color-sources: FAILED - colour comes from the design-system tokens;"
            f" a new custom value or a hue named outside them needs consent and a row in {ALLOWED}."
            f" See {RULE}"
        )
        return 1
    print(
        f"verify-color-sources: ok - {sum(allowed.values())} listed colour sources in"
        f" {len({rel for (_, rel) in allowed})} files, none outside the list, no retired token"
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
