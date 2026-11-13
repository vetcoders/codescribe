#!/usr/bin/env python3
"""l10n-lint.py - static checks on the String Catalogs (no build, no Xcode).

Reads the catalogs as JSON and fails on structural damage that would ship as a
wrong or missing string:

  1. the source language is English and every catalog parses;
  2. no key is `stale` — a translation whose key left the code is orphaned and
     must be removed or re-keyed on purpose, never carried silently;
  3. every string reads the arguments its source provides, by number and by
     type — a translation against English, and English against the key the
     code passes arguments for. `%2$@ … %1$lld` against a source of
     `%@ … %lld` swaps an object and an integer and is refused; `%2$lld … %1$@`
     reorders them and passes. A `%#@name@` substitution counts as the argument
     it formats. Nothing may be added. Only a plural form may leave an argument
     out, and only the count that selects the form ("One recording"); a
     substitution without plural forms is refused, as the compiler refuses it;
  4. plural variations carry every form the language has, at every depth of a
     string and for each of its substitutions. The forms are the cardinal
     categories Unicode CLDR lists for the language (scripts/data/cldr), so
     this file names no language but the source; one CLDR has no rules for is
     refused, not held to less. A string varied as a whole has exactly one
     integer argument, since nothing else can name the count;
  5. every language the bundle carries is complete: a language declared in
     either catalog must translate every translatable key of both, because a
     bundle that claims a language it only partly carries gives a mixed
     interface. `--allow-partial` turns that into a report while a translation
     is being built up in the tree; the default is the gate a release needs.
     A unit in state `needs_review` (a draft written with the code, owed a
     reviewer — scripts/l10n-sheet.py import --draft) counts as present here
     and is reported as awaiting review;
  6. a translation that reads exactly as its English source is refused. A
     `translated` or `needs_review` unit carrying the English words back is the
     one way an untranslated string passes check 5: the state says somebody
     handled it and the catalog looks complete while the interface is English.
     A draft is allowed to be rough — it is not allowed to be English. Two
     strings escape: one that carries no letter at all (`%@`, `100%%` — the
     same in every language), and a key named in
     scripts/data/l10n-identical-allowed.txt, where a proper noun, a borrowed
     word or an identifier really is spelled the same, with the reason;
  7. no string, in any language, carries the retired spelling `CodeScribe`.
     The product's current name, x9bus, and every spelling of it belong to
     docs/NAMING.md and `make verify-naming`, which reads the catalogs too;
     this lint does not judge them;
  8. the permission prompts in InfoPlist.xcstrings match macos/project.yml word
     for word, so the catalog cannot drift from the plist it overrides;
  9. a key marked `shouldTranslate: false` skips check 5 entirely — no language
     owes it a translation — so that flag needs its own gate: the key must be
     named in scripts/data/l10n-untranslated-allowed.txt with the reason it
     needs none, or the flag passes an untranslated, user-visible string
     without a trace. A name on that list that no catalog still flags is a
     stale allowance and must be dropped.

It reports, without failing, translation coverage per language and count-bearing
keys that have no plural variations yet.

This is authoritative for the catalog files only. Whether the catalog matches
the Swift sources is a different question, answered by scripts/l10n-sync.sh
against a real build.

Usage:
  scripts/l10n-lint.py                 # validate (exit 1 on any failure)
  scripts/l10n-lint.py --report        # also list untranslated keys and plural candidates
  scripts/l10n-lint.py --allow-partial # report, not refuse, a partly translated language

Contract: docs/LOCALIZATION.md.

Created by Vetcoders (c)2026
"""

from __future__ import annotations

import functools
import json
import re
import sys
from collections import Counter
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
CATALOG_DIR = REPO / "macos" / "Codescribe" / "Resources" / "Localization"
# States that satisfy coverage: a reviewed translation, and a draft that ships
# while it waits for its reviewer (worksheet `--pending` lists the drafts).
COVERED_STATES = ("translated", "needs_review")
PROJECT_SPEC = REPO / "macos" / "project.yml"
SOURCE_LANGUAGE = "en"

# Retired spellings no string may carry, in any language, with the reason.
# The current product name is not listed here: scripts/verify-naming.py owns
# it (docs/NAMING.md) and reads these catalogs as well.
FORBIDDEN_SPELLINGS = {"CodeScribe": "a retired spelling; the product is x9bus, see docs/NAMING.md"}

# Keys whose translation is allowed to read exactly as the English source: a
# proper noun, a borrowed word, an identifier. Every line carries its reason.
IDENTICAL_ALLOWED = REPO / "scripts" / "data" / "l10n-identical-allowed.txt"

# Keys allowed to carry `shouldTranslate: false` — skipping translation,
# coverage and the identical-to-source check entirely. Every line carries its
# reason; the gate below refuses a flag not named here, and a name here that
# no catalog still flags.
UNTRANSLATED_ALLOWED = REPO / "scripts" / "data" / "l10n-untranslated-allowed.txt"
# A blank line separates groups in that file and is never a key, so the one
# real key that is itself the empty string needs a stand-in no catalog key
# collides with.
EMPTY_KEY_MARKER = "(empty string)"

# Unicode CLDR cardinal plural rules, byte for byte as published in cldr-json
# (cldr-core/supplemental/plurals.json). Provenance and licence: NOTICE.
PLURAL_RULES = REPO / "scripts" / "data" / "cldr" / "plurals.json"

SPECIFIER = re.compile(
    r"%(?:(?P<number>\d+)\$)?"
    r"(?:#@(?P<rule>\w+)@"
    r"|(?P<own>arg)"
    r"|[-+ 0#]*\d*(?:\.\d+)?(?P<type>lld|llu|ld|lu|lf|d|u|f|@|s|a|c|x))"
)
INTEGER_TYPES = frozenset({"lld", "llu", "ld", "lu", "d", "u"})
COUNT_THEN_WORD = re.compile(r"%(?:\d+\$)?ll[du] [A-Za-z]")
USAGE_DESCRIPTION = re.compile(r'^\s+(NS\w+UsageDescription):\s*"(.*)"\s*$')
SUBSTITUTION = re.compile(r"%(?:\d+\$)?#@(\w+)@")


@functools.lru_cache(maxsize=None)
def plural_rules() -> dict[str, tuple[str, ...]]:
    """The plural categories of every locale CLDR has rules for, in CLDR order."""
    data = json.loads(PLURAL_RULES.read_text(encoding="utf-8"))
    return {
        locale.lower(): tuple(rule.removeprefix("pluralRule-count-") for rule in rules)
        for locale, rules in data["supplemental"]["plurals-type-cardinal"].items()
    }


def plural_categories(language: str) -> tuple[str, ...] | None:
    """The plural forms a language must supply, or None when CLDR has no rules.

    A catalog language may carry a script or a region (`zh-Hans`, `pt-BR`). The
    longest prefix CLDR knows decides: `pt-PT` keeps its own rules and `pt-BR`
    takes those of `pt`.
    """
    subtags = language.replace("_", "-").lower().split("-")
    while subtags:
        categories = plural_rules().get("-".join(subtags))
        if categories:
            return categories
        subtags.pop()
    return None


def arguments(
    text: str, substitutions: dict, own: tuple[int, str] | None = None
) -> tuple[dict[int, str], list[str]]:
    """The arguments a format string reads, as {argument number: conversion type}.

    Unnumbered specifiers take positions 1, 2, … in reading order, which is how
    the key the Swift compiler extracts numbers them. `%#@name@` reads the
    argument its substitution formats. `own` is the argument of the enclosing
    substitution: there `%arg` is that argument, and every other specifier must
    carry its number, because an unnumbered one has no position of its own.

    Returns the arguments and the reasons the string cannot be read reliably;
    with any reason present the arguments are not worth comparing.
    """
    found: dict[int, str] = {}
    problems: list[str] = []
    implicit = 0
    numbered = unnumbered = False
    for match in SPECIFIER.finditer(text.replace("%%", "")):
        number = int(match["number"]) if match["number"] else None
        if match["rule"]:
            rule = substitutions.get(match["rule"])
            if rule is None:
                continue  # reported as "used but not defined"
            kind = rule.get("formatSpecifier", "")
            declared = rule.get("argNum")
            if number is None:
                number = declared
            elif declared is not None and declared != number:
                problems.append(
                    f"`{match[0]}` names argument {number}, its substitution formats argument {declared}"
                )
        elif match["own"]:
            if own is None:
                problems.append("`%arg` is only meaningful inside a substitution")
                continue
            number, kind = own
        else:
            kind = match["type"]
        if number is None:
            if own is not None:
                problems.append(
                    f"`{match[0]}` inside a substitution has no argument number "
                    "(write the count as `%arg` and any other argument as `%N$…`)"
                )
                continue
            unnumbered = True
            implicit += 1
            number = implicit
        else:
            numbered = True
        if found.setdefault(number, kind) != kind:
            problems.append(f"argument {number} is read as both %{found[number]} and %{kind}")
    if numbered and unnumbered:
        # The positions guessed above are meaningless then; say only this.
        return found, ["numbered and unnumbered arguments are mixed (number every one)"]
    return found, problems


def differences(
    found: dict[int, str], expected: dict[int, str], optional: frozenset[int] = frozenset()
) -> list[str]:
    """How `found` departs from the source arguments; `optional` may be left out."""
    out = []
    for number in sorted(found.keys() | expected.keys()):
        have, want = found.get(number), expected.get(number)
        if have == want:
            continue
        if want is None:
            out.append(f"argument {number} (%{have}) does not exist in the source")
        elif have is None:
            if number not in optional:
                out.append(f"argument {number} (%{want}) is missing")
        else:
            out.append(f"argument {number} is %{have}, the source has %{want}")
    return out


def leaf_units(localization: dict) -> list[tuple[str, dict]]:
    """Every string unit of one localization, labelled by its variation path."""
    units = []
    if "stringUnit" in localization:
        units.append(("", localization["stringUnit"]))
    for kind, cases in localization.get("variations", {}).items():
        for case, nested in cases.items():
            for label, unit in leaf_units(nested):
                units.append((f"{kind}.{case}{'.' + label if label else ''}", unit))
    return units


def plural_sets(node: dict, path: str = "") -> list[tuple[str, dict]]:
    """Every set of plural cases under one localization or substitution."""
    sets = []
    for kind, cases in node.get("variations", {}).items():
        if kind == "plural":
            sets.append((path, cases))
        for case, nested in cases.items():
            sets.extend(plural_sets(nested, f"{path}{'.' if path else ''}{kind}.{case}"))
    return sets


def in_plural(label: str) -> bool:
    return label.startswith("plural.") or ".plural." in label


def source_format(key: str, entry: dict) -> tuple[str, dict]:
    """The format string the code passes its arguments to, and its substitutions.

    An extracted key doubles as that string. A key written with `defaultValue:`
    is an identifier, so the English text stands in: the whole string, or its
    `other` form when English itself varies.
    """
    if entry.get("extractionState") != "extracted_with_value":
        return key, {}
    source = entry.get("localizations", {}).get(SOURCE_LANGUAGE, {})
    units = leaf_units(source)
    for label, unit in units:
        if label == "" or label.split(".")[-1] == "other":
            return unit.get("value", ""), source.get("substitutions", {})
    return key, {}


def source_texts(key: str, entry: dict) -> dict[str, str]:
    """The English text of every leaf of one key, by the same variation path the
    translations are labelled with, so a translation can be held against the
    words it was given rather than against the whole string."""
    source = entry.get("localizations", {}).get(SOURCE_LANGUAGE, {})
    texts = {label: unit.get("value", "") for label, unit in leaf_units(source)}
    for name, rule in source.get("substitutions", {}).items():
        for label, unit in leaf_units(rule):
            texts[f"{name}.{label}"] = unit.get("value", "")
    texts.setdefault("", source_format(key, entry)[0])
    return texts


def says_something(text: str) -> bool:
    """Whether a string carries a word at all.

    `%@`, `%1$lld/%2$lld`, `100%%` are the same in every language, so their
    being identical to the source is no evidence that nobody translated them.
    A string with a letter in it is.
    """
    return any(character.isalpha() for character in SPECIFIER.sub("", text.replace("%%", "")))


@functools.lru_cache(maxsize=None)
def identical_allowed() -> frozenset[str]:
    """The keys whose translation may read exactly as the English source."""
    lines = IDENTICAL_ALLOWED.read_text(encoding="utf-8").splitlines()
    return frozenset(filter(None, (line.split("#", 1)[0].strip() for line in lines)))


@functools.lru_cache(maxsize=None)
def untranslated_allowed() -> frozenset[str]:
    """The keys allowed to carry `shouldTranslate: false`.

    `EMPTY_KEY_MARKER` stands for the literal empty-string key: a blank line
    in the file is a separator, not a key, so the empty string cannot name
    itself there.
    """
    lines = UNTRANSLATED_ALLOWED.read_text(encoding="utf-8").splitlines()
    keys = (line.split("#", 1)[0].strip() for line in lines)
    return frozenset("" if key == EMPTY_KEY_MARKER else key for key in keys if key)


def lint_arguments(key: str, entry: dict, complain) -> None:
    """Check every string of every language against the arguments of the source."""
    source_text, source_rules = source_format(key, entry)
    expected, problems = arguments(source_text, source_rules)
    for problem in problems:
        complain(SOURCE_LANGUAGE, "", f"source: {problem}")
    if problems:
        return
    everything = frozenset(expected)
    integers = [number for number, kind in expected.items() if kind in INTEGER_TYPES]

    def check(language, label, text, rules, own=None, optional=frozenset()):
        found, unreadable = arguments(text, rules, own)
        for problem in unreadable or differences(found, expected, optional):
            complain(language, label, problem)

    for language, localization in entry.get("localizations", {}).items():
        rules = localization.get("substitutions", {})
        units = leaf_units(localization)
        count = frozenset()
        if any(in_plural(label) for label, _ in units):
            if len(integers) == 1:
                count = frozenset(integers)
            else:
                complain(
                    language,
                    "",
                    f"plural forms on a string with {len(integers)} integer arguments "
                    "(use one substitution per count)",
                )
        for label, unit in units:
            optional = count if in_plural(label) else frozenset()
            check(language, label, unit.get("value", ""), rules, optional=optional)

        used = set(SUBSTITUTION.findall("\n".join(unit.get("value", "") for _, unit in units)))
        for name in sorted(used - rules.keys()):
            complain(language, "", f"substitution '{name}' is used but not defined")
        for name, rule in rules.items():
            number, kind = rule.get("argNum"), rule.get("formatSpecifier")
            if not isinstance(number, int) or not kind:
                complain(language, name, "substitution needs `argNum` and `formatSpecifier`")
                continue
            if name not in used:
                complain(language, name, "substitution is defined but not used")
            if not plural_sets(rule):
                # xcstringstool refuses this shape: "Cannot reference 'name'
                # from here because it is not a plural variation".
                complain(language, name, "substitution has no plural forms")
            # The rest of the sentence carries the other arguments, so a form
            # owes only its own count — and only a plural form may spell it out.
            others = everything - {number}
            for label, unit in leaf_units(rule):
                check(
                    language,
                    f"{name}.{label}" if label else name,
                    unit.get("value", ""),
                    rules,
                    own=(number, kind),
                    optional=everything if in_plural(label) else others,
                )


def catalog_languages(path: Path) -> set[str]:
    """The languages one catalog carries, besides the source."""
    try:
        catalog = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return set()
    return {
        language
        for entry in catalog.get("strings", {}).values()
        for language in entry.get("localizations", {})
    } - {SOURCE_LANGUAGE}


def lint_catalog(
    path: Path,
    errors: list[str],
    report: list[str],
    languages: set[str] | None = None,
    allow_partial: bool = False,
) -> None:
    """Lint one catalog. `languages` is every language the bundle carries (the
    union over both catalogs); each is held to full coverage here. None means
    the languages this catalog declares itself."""
    name = path.name
    try:
        catalog = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError) as error:
        errors.append(f"{name}: unreadable catalog: {error}")
        return
    if catalog.get("sourceLanguage") != SOURCE_LANGUAGE:
        errors.append(f"{name}: sourceLanguage must be '{SOURCE_LANGUAGE}'")
    strings = catalog.get("strings", {})

    translatable = 0
    untranslated_flagged = 0
    translated = Counter()
    untranslated: dict[str, list[str]] = {}
    reviewing: dict[str, list[str]] = {}
    if languages is None:
        languages = {
            language for entry in strings.values() for language in entry.get("localizations", {})
        }
    languages = set(languages) - {SOURCE_LANGUAGE}
    plural_candidates = []
    unruled = set()
    allow_identical = identical_allowed()
    allow_untranslated = untranslated_allowed()

    for key, entry in strings.items():
        if entry.get("extractionState") == "stale":
            errors.append(f"{name}: stale key (no longer in code): {key!r}")
        localizations = entry.get("localizations", {})
        spelled = [(SOURCE_LANGUAGE, "", key)]
        for language, localization in localizations.items():
            spelled += [(language, label, unit.get("value", "")) for label, unit in leaf_units(localization)]
            for sub, rule in localization.get("substitutions", {}).items():
                spelled += [(language, f"{sub}.{label}", unit.get("value", "")) for label, unit in leaf_units(rule)]
        for language, label, text in spelled:
            for spelling, reason in FORBIDDEN_SPELLINGS.items():
                if spelling in text:
                    where = f" [{label}]" if label else ""
                    errors.append(f"{name}: {language}{where}: spells `{spelling}` ({reason}) in {key!r}")
        if entry.get("shouldTranslate") is False:
            untranslated_flagged += 1
            if key not in allow_untranslated:
                errors.append(
                    f"{name}: key {key!r} marked shouldTranslate=false without an entry in "
                    "scripts/data/l10n-untranslated-allowed.txt"
                )
            continue
        translatable += 1

        source = localizations.get(SOURCE_LANGUAGE, {})
        source_text, _ = source_format(key, entry)
        varies = "plural" in source.get("variations", {}) or source.get("substitutions")
        if not varies and COUNT_THEN_WORD.search(source_text):
            plural_candidates.append(key)

        def complain(language: str, label: str, problem: str, key: str = key) -> None:
            where = f" [{label}]" if label else ""
            errors.append(f"{name}: {language}{where}: {problem} for {key!r}")

        lint_arguments(key, entry, complain)
        english = source_texts(key, entry)

        for language, localization in localizations.items():
            units = leaf_units(localization)
            required = plural_categories(language)
            sets = plural_sets(localization)
            for label, rule in localization.get("substitutions", {}).items():
                units.extend((f"{label}.{path}", unit) for path, unit in leaf_units(rule))
                sets.extend(
                    (f"{label}{'.' + path if path else ''}", cases)
                    for path, cases in plural_sets(rule)
                )
            if sets and required is None:
                unruled.add(language)
            for where, plural in sets:
                absent = [case for case in required or () if case not in plural]
                if absent:
                    complain(language, where, f"plural forms missing ({', '.join(absent)})")
            if language != SOURCE_LANGUAGE and key not in allow_identical:
                for label, unit in units:
                    if unit.get("state") not in COVERED_STATES:
                        continue  # an untranslated unit is check 5's business
                    value = unit.get("value", "")
                    source_value = english.get(label, english.get("", ""))
                    if value.strip() != source_value.strip() or not says_something(value):
                        continue
                    complain(
                        language,
                        label,
                        f"reads exactly as the English source ({value.strip()!r}) while its "
                        f"state is '{unit.get('state')}' — an untranslated string counts as "
                        "covered that way and the bundle looks complete in English "
                        f"(translate it, or name the key in {IDENTICAL_ALLOWED.relative_to(REPO)} "
                        "with the reason it is the same word in this language)",
                    )
            if language != SOURCE_LANGUAGE:
                if units and all(unit.get("state") in COVERED_STATES for _, unit in units):
                    translated[language] += 1
                    if any(unit.get("state") == "needs_review" for _, unit in units):
                        reviewing.setdefault(language, []).append(key)

        for language in languages:
            localization = localizations.get(language)
            units = leaf_units(localization) if localization else []
            if not units or any(unit.get("state") not in COVERED_STATES for _, unit in units):
                untranslated.setdefault(language, []).append(key)

    for language in sorted(unruled):
        errors.append(
            f"{name}: language '{language}' has plural forms, and "
            f"{PLURAL_RULES.relative_to(REPO)} has no plural rules for it "
            "(check the language code, or refresh the CLDR data)"
        )
    for language in sorted(languages):
        done = translated[language]
        if done == 0:
            errors.append(
                f"{name}: language '{language}' is declared but carries no translations"
            )
        elif done < translatable and not allow_partial:
            errors.append(
                f"{name}: language '{language}' is partly translated "
                f"({done}/{translatable}); a language the bundle carries must be complete "
                "(scripts/l10n-sheet.py import, or --allow-partial while it is being built up)"
            )
        drafts = len(reviewing.get(language, []))
        report.append(
            f"{name}: {language}: {done}/{translatable} translated"
            + (f", {drafts} awaiting review" if drafts else "")
        )
        for key in sorted(untranslated.get(language, [])):
            report.append(f"  untranslated ({language}): {key!r}")
        for key in sorted(reviewing.get(language, [])):
            report.append(f"  awaiting review ({language}): {key!r}")
    report.append(f"{name}: {len(strings)} keys, {translatable} translatable")
    report.append(f"{name}: untranslated by flag: {untranslated_flagged} (allow-listed)")
    for key in sorted(plural_candidates):
        report.append(f"  count without plural variations: {key!r}")


def lint_untranslated_allowlist(catalogs: list[Path], errors: list[str]) -> None:
    """Every key named in scripts/data/l10n-untranslated-allowed.txt must still
    carry `shouldTranslate: false` somewhere in the bundle. A name that was
    renamed, removed from the catalog or regained a translation leaves a
    stale allowance behind, which hides the next flag added without one
    exactly as well as a missing entry does."""
    flagged: set[str] = set()
    for path in catalogs:
        try:
            catalog = json.loads(path.read_text(encoding="utf-8"))
        except (OSError, ValueError):
            continue
        flagged |= {
            key
            for key, entry in catalog.get("strings", {}).items()
            if entry.get("shouldTranslate") is False
        }
    for key in sorted(untranslated_allowed() - flagged):
        errors.append(
            f"scripts/data/l10n-untranslated-allowed.txt: {key!r} is listed but no catalog "
            "marks it shouldTranslate=false (stale allowance — drop the line, or restore the flag)"
        )


def lint_usage_descriptions(errors: list[str]) -> None:
    """InfoPlist.xcstrings overrides the plist at runtime; keep the two identical."""
    try:
        catalog = json.loads((CATALOG_DIR / "InfoPlist.xcstrings").read_text(encoding="utf-8"))
        spec = PROJECT_SPEC.read_text(encoding="utf-8")
    except (OSError, ValueError) as error:
        errors.append(f"InfoPlist.xcstrings: cannot compare with project.yml: {error}")
        return
    declared = {}
    for line in spec.splitlines():
        match = USAGE_DESCRIPTION.match(line)
        if match:
            declared[match.group(1)] = match.group(2)
    strings = catalog.get("strings", {})
    for key, text in declared.items():
        unit = strings.get(key, {}).get("localizations", {}).get(SOURCE_LANGUAGE, {})
        value = unit.get("stringUnit", {}).get("value")
        if value is None:
            errors.append(f"InfoPlist.xcstrings: missing {key} (declared in project.yml)")
        elif value != text:
            errors.append(f"InfoPlist.xcstrings: {key} differs from project.yml")
    for key in strings:
        if key.endswith("UsageDescription") and key not in declared:
            errors.append(f"InfoPlist.xcstrings: {key} is not declared in project.yml")


def main(argv: list[str]) -> int:
    verbose = "--report" in argv[1:]
    allow_partial = "--allow-partial" in argv[1:]
    unknown = [arg for arg in argv[1:] if arg not in ("--report", "--allow-partial")]
    if unknown:
        print("usage: scripts/l10n-lint.py [--report] [--allow-partial]", file=sys.stderr)
        return 2

    try:
        plural_rules()
    except (OSError, ValueError, KeyError, AttributeError) as error:
        rules = PLURAL_RULES.relative_to(REPO)
        print(f"l10n-lint: cannot read the plural rules in {rules}: {error}", file=sys.stderr)
        return 1

    try:
        identical_allowed()
    except OSError as error:
        allowed = IDENTICAL_ALLOWED.relative_to(REPO)
        print(f"l10n-lint: cannot read the identity allowlist in {allowed}: {error}", file=sys.stderr)
        return 1

    try:
        untranslated_allowed()
    except OSError as error:
        allowed = UNTRANSLATED_ALLOWED.relative_to(REPO)
        print(f"l10n-lint: cannot read the untranslated allowlist in {allowed}: {error}", file=sys.stderr)
        return 1

    errors: list[str] = []
    report: list[str] = []
    catalogs = sorted(CATALOG_DIR.glob("*.xcstrings"))
    if not catalogs:
        errors.append(f"no catalogs under {CATALOG_DIR.relative_to(REPO)}")
    # A language is a property of the bundle, not of one table: declared in
    # either catalog, it is owed in both.
    languages: set[str] = set()
    for path in catalogs:
        languages |= catalog_languages(path)
    for path in catalogs:
        lint_catalog(path, errors, report, languages, allow_partial)
    lint_untranslated_allowlist(catalogs, errors)
    lint_usage_descriptions(errors)

    for line in report:
        if verbose or not line.startswith("  "):
            print(line)
    if errors:
        for line in errors:
            print(f"l10n-lint: {line}", file=sys.stderr)
        print(f"l10n-lint: {len(errors)} problem(s)", file=sys.stderr)
        return 1
    print("l10n-lint: catalogs are structurally sound.")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
