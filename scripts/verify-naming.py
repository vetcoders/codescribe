#!/usr/bin/env python3
"""verify-naming.py - keep the product name spelled one way: x9bus.

The rule lives in docs/NAMING.md. This gate reads tracked files and reports
every spelling the rule forbids. It builds nothing and runs no product code.

What is checked, and where:

  every tracked text file
      any casing of the name other than `x9bus`, and the split forms
      (`x9-bus`, `x9 bus`). Two technical spellings stay legal because a
      language convention demands them: an identifier that starts `X9bus`
      (never the form with a capital B) and a constant or environment
      variable that starts `X9BUS_`. `X9bus` is legal as an identifier only:
      inside a string literal it is text somebody will read, so there it
      must continue as an identifier (`"X9busAppIcon"`) or it is refused
      (`"X9bus"`, `"X9bus.app"`).

  human-facing files (Markdown, HTML, Astro, String Catalogs)
      additionally the capitalised short form on its own and the reversed
      form, and `X9bus` unless it is the start of a type name.

Spellings that predate the rule are not listed anywhere. The gate compares
each file with the same file at a base ref (the branch a cut merges into):

  * a file may not carry more violations than it carries at the base;
  * a file the base does not have may carry none (a rename inherits the
    count of the file it was renamed from);
  * an unreadable base refuses, it never passes.

So the count can only go down, nobody maintains a list, and two cuts that
each clean a file never conflict over one.

One check has no base and no burn-down: the short redirect domain must not
appear in anything compiled or bundled into the app (docs/NAMING.md, section
"Domains"). The canonical domain is the only one a binary may carry.

Usage:
  scripts/verify-naming.py --base origin/main   ratchet against a ref
  scripts/verify-naming.py --base-env           ratchet against $NAMING_BASE,
                                                else $L10N_BASE
  scripts/verify-naming.py --strict             fail on any violation at all
  scripts/verify-naming.py --list               print every violation found

Exit codes:
  0 - no file is worse than at the base (or, with --strict, no violation)
  1 - a violation was added
  2 - usage error or unreadable base ref

Created by Vetcoders (c)2026
"""

from __future__ import annotations

import argparse
import os
import re
import subprocess
import sys
from pathlib import Path

RULE = "docs/NAMING.md"

# Files that state the rule or record history are not judged by it.
EXCLUDED_FILES = {
    RULE,
    "scripts/verify-naming.py",
    "CHANGELOG.md",
    "Cargo.lock",
}
EXCLUDED_PREFIXES = ("docs/releases/",)

PROSE_SUFFIXES = {".md", ".mdx", ".html", ".astro", ".xcstrings"}
MAX_BYTES = 8 * 1024 * 1024

IDENT = "A-Za-z0-9_"
ANY_CASING = re.compile(rf"(?<![{IDENT}])[xX]9[bB][uU][sS](?P<tail>[{IDENT}]?)")
SPLIT_FORM = re.compile(rf"(?<![{IDENT}])[xX]9[ -][bB][uU][sS](?![{IDENT}])")
REVERSED_FORM = re.compile(rf"(?<![{IDENT}])Bus X9(?![{IDENT}])")
CAPITAL_SHORT_FORM = re.compile(rf"(?<![{IDENT}])X9(?![{IDENT}])")

# Sources that end up inside the shipped app or its helpers.
BINARY_SOURCE_PREFIXES = ("app/", "bridge/", "core/", "macos/", "services/")
BINARY_SOURCE_FILES = {"build.rs", "Cargo.toml"}
REDIRECT_DOMAIN = re.compile(r"(?<![A-Za-z0-9.-])x9b\.io(?![A-Za-z0-9-])", re.IGNORECASE)


def tracked_files(root: Path) -> list[str]:
    out = subprocess.run(
        ["git", "ls-files", "-z"], cwd=root, check=True, capture_output=True
    ).stdout
    return sorted(p for p in out.decode("utf-8", "surrogateescape").split("\0") if p)


def is_excluded(path: str) -> bool:
    return path in EXCLUDED_FILES or path.startswith(EXCLUDED_PREFIXES)


def read_text(path: Path) -> str | None:
    try:
        if not path.is_file() or path.is_symlink() or path.stat().st_size > MAX_BYTES:
            return None
        data = path.read_bytes()
    except OSError:
        return None
    if b"\0" in data:
        return None
    try:
        return data.decode("utf-8")
    except UnicodeDecodeError:
        return None


def inside_string_literal(line: str, position: int, openers: str) -> bool:
    """True when an unescaped quote opens before `position` and is not closed."""
    opener = ""
    index = 0
    while index < position:
        char = line[index]
        if char == "\\":
            index += 2
            continue
        if opener:
            if char == opener:
                opener = ""
        elif char in openers:
            opener = char
        index += 1
    return bool(opener)


def casing_is_legal(core: str, tail: str, prose: bool, quoted: bool) -> bool:
    if core == "x9bus":
        return True
    if core == "X9BUS":
        return tail == "_"
    if core == "X9bus":
        if prose:
            # It must visibly be a type name: the identifier continues with
            # a capital letter.
            return tail.isupper()
        # Code: an identifier. Quoted text has to continue as one.
        return bool(tail) or not quoted
    return False


# An apostrophe opens a string in shell, Python and configuration files. In
# Rust it marks a lifetime and Swift has no such literal, so there it is not
# a quote.
NO_APOSTROPHE_STRINGS = {".rs", ".swift"}


def line_violations(line: str, prose: bool, openers: str = "\"'`") -> list[tuple[int, str]]:
    found: list[tuple[int, int, str]] = []
    for match in ANY_CASING.finditer(line):
        core = match.group(0)[:5]
        quoted = not prose and inside_string_literal(line, match.start(), openers)
        if not casing_is_legal(core, match.group("tail"), prose, quoted):
            found.append((match.start(), match.start() + 5, core))
    for match in SPLIT_FORM.finditer(line):
        found.append((match.start(), match.end(), match.group(0)))
    if prose:
        for pattern in (REVERSED_FORM, CAPITAL_SHORT_FORM):
            for match in pattern.finditer(line):
                found.append((match.start(), match.end(), match.group(0)))
    found.sort(key=lambda item: (item[0], -(item[1] - item[0])))
    kept: list[tuple[int, str]] = []
    covered_until = -1
    for start, end, text in found:
        if start < covered_until:
            continue
        kept.append((start, text))
        covered_until = end
    return kept


def text_violations(rel: str, text: str) -> list[tuple[int, int, str]]:
    if "9" not in text:
        return []
    suffix = Path(rel).suffix.lower()
    prose = suffix in PROSE_SUFFIXES
    openers = '"`' if suffix in NO_APOSTROPHE_STRINGS else "\"'`"
    rows = []
    for number, line in enumerate(text.splitlines(), start=1):
        for column, spelling in line_violations(line, prose, openers):
            rows.append((number, column + 1, spelling))
    return rows


def scan(root: Path) -> dict[str, list[tuple[int, int, str]]]:
    hits: dict[str, list[tuple[int, int, str]]] = {}
    for rel in tracked_files(root):
        if is_excluded(rel):
            continue
        text = read_text(root / rel)
        if text is None:
            continue
        rows = text_violations(rel, text)
        if rows:
            hits[rel] = rows
    return hits


def redirect_domain_hits(root: Path) -> list[tuple[str, int, int]]:
    hits = []
    for rel in tracked_files(root):
        if not (rel.startswith(BINARY_SOURCE_PREFIXES) or rel in BINARY_SOURCE_FILES):
            continue
        text = read_text(root / rel)
        if text is None:
            continue
        for number, line in enumerate(text.splitlines(), start=1):
            for match in REDIRECT_DOMAIN.finditer(line):
                hits.append((rel, number, match.start() + 1))
    return hits


def resolve_base(root: Path, ref: str) -> str:
    if not ref or ref.startswith("-"):
        print(f"verify-naming: refusing base ref {ref!r}", file=sys.stderr)
        raise SystemExit(2)
    known = subprocess.run(
        ["git", "rev-parse", "--verify", "--quiet", f"{ref}^{{commit}}"],
        cwd=root,
        capture_output=True,
        text=True,
    )
    if known.returncode != 0:
        print(f"verify-naming: base ref {ref!r} is not readable", file=sys.stderr)
        raise SystemExit(2)
    return known.stdout.strip()


def renames_since(root: Path, base: str) -> dict[str, str]:
    """Map a path in the working tree to the path it had at the base."""
    out = subprocess.run(
        ["git", "diff", "-M", "--name-status", "-z", "--diff-filter=R", base],
        cwd=root,
        check=True,
        capture_output=True,
    ).stdout.decode("utf-8", "surrogateescape")
    fields = [f for f in out.split("\0") if f]
    return {fields[i + 2]: fields[i + 1] for i in range(0, len(fields) - 2, 3)}


def count_at_base(root: Path, base: str, rel: str) -> int:
    shown = subprocess.run(["git", "show", f"{base}:{rel}"], cwd=root, capture_output=True)
    if shown.returncode != 0 or b"\0" in shown.stdout:
        return 0
    try:
        text = shown.stdout.decode("utf-8")
    except UnicodeDecodeError:
        return 0
    return len(text_violations(rel, text))


def main() -> int:
    parser = argparse.ArgumentParser(description="Product-name spelling gate.")
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--base", help="git ref no file may be worse than")
    mode.add_argument("--base-env", action="store_true", help="read the ref from $NAMING_BASE, else $L10N_BASE")
    mode.add_argument("--strict", action="store_true", help="fail on any violation")
    mode.add_argument("--list", action="store_true", help="print every violation")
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
    total = sum(len(rows) for rows in hits.values())
    redirect = redirect_domain_hits(root)
    for path, number, column in redirect:
        print(f"{path}:{number}:{column}: redirect domain in a binary source")

    if args.list or args.strict:
        for path in sorted(hits):
            for number, column, spelling in hits[path]:
                print(f"{path}:{number}:{column}: {spelling}")
        print(f"verify-naming: {total} in {len(hits)} files")
        if redirect:
            print(f"verify-naming: FAILED - redirect domain in binary sources; see {RULE}")
        return 1 if redirect or (args.strict and total) else 0

    # NAMING_BASE, when set, names a base for this gate alone; CI sets it for
    # a branch push, which is measured against the branch's previous tip.
    ref = (os.environ.get("NAMING_BASE") or os.environ.get("L10N_BASE", "")) if args.base_env else args.base
    base = resolve_base(root, ref)
    renamed = renames_since(root, base)

    errors = len(redirect)
    for path in sorted(hits):
        allowed = count_at_base(root, base, renamed.get(path, path))
        if len(hits[path]) > allowed:
            errors += 1
            print(f"{path}: {len(hits[path])} forbidden spelling(s), {allowed} at {ref}:")
            for number, column, spelling in hits[path]:
                print(f"  {path}:{number}:{column}: {spelling}")

    if errors:
        print(f"verify-naming: FAILED - the product is spelled x9bus; see {RULE}")
        return 1
    print(
        f"verify-naming: ok - no file is worse than at {ref};"
        f" {total} left to burn down in {len(hits)} files"
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
