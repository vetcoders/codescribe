# Naming: x9bus

**Rule:** always `x9bus` — one word, lowercase, digit 9. It applies everywhere,
with no exceptions in human-facing text.

Founder decision, 2026-11-12. The same rule is recorded in the fleet canon
(`vetcoders/vetcoders-agents`, `identity-naming/x9bus-naming.md`); the two texts
must stay identical in meaning.

## 1. Spelling by context

| Context                                                       | Spelling                                                               |
| ------------------------------------------------------------- | ---------------------------------------------------------------------- |
| Product name in prose, including sentence starts and headings | `x9bus`                                                                |
| Wordmark, logo, website, media, social, hashtag               | `x9bus`, `#x9bus`, `@x9bus`                                            |
| Short form                                                    | `x9`, only after the full name has appeared                            |
| App in Finder, Dock, menu bar, About window                   | `x9bus`, bundle `x9bus.app`                                            |
| Repository, URL, domain                                       | `vetcoders/x9bus`, `x9bus.…`                                           |
| Bundle ID                                                     | `app.vetcoders.x9bus` (and derived `app.vetcoders.x9bus.…`)            |
| CLI commands                                                  | `x9bus`, `x9say`; any new command is `x9` + word, lowercase, no hyphen |
| Builds, packages, artifacts                                   | `x9bus-0.18.0.dmg`, `x9bus-nightly-…`                                  |
| Branches, commit scopes, labels                               | `x9bus`, e.g. `fix(x9bus): …`                                          |
| Folders and files in notes                                    | `x9bus`                                                                |

## 2. Polish text

- The name is declined normally, without an apostrophe: "w x9busie", "do
  x9busa".
- It stays lowercase at the start of a sentence. If that reads badly, rephrase
  the sentence; never change the spelling.

## 3. Technical exceptions

These follow programming-language conventions, not branding. None of these
spellings may appear in user-visible text.

- Type names in code (Swift, Rust) start with `X9bus`, e.g. `X9busAppIcon`.
  Never `X9Bus…`, in code or anywhere else.
- Environment variables and constants start with `X9BUS_`.

## 4. Forbidden spellings

`X9Bus`, `X9bus` (outside type names in code), `X9BUS` (outside environment
variables and constants), `x9Bus`, `x9-bus`, `x9 bus`, `x9 Bus`, `X9`, `Bus X9`
— and any other casing of the name that is not `x9bus`.

## 5. Enforcement

`make verify-naming` (`scripts/verify-naming.py`) reads every tracked text file
and reports the forbidden spellings. It is part of `make check`, runs as a
pre-commit and pre-push hook, and runs in CI on every branch
(`.github/workflows/l10n.yml`).

Spellings that predate the rule are not listed anywhere. The gate compares each
file with the same file at the branch a cut merges into (`L10N_BASE`, default
`origin/main`):

- a file may not carry more violations than it carries at the base;
- a file the base does not have may carry none (a rename inherits the count of
  the file it was renamed from);
- an unreadable base refuses; it never passes.

The count can therefore only go down. `python3 scripts/verify-naming.py --list`
prints what is left; the burn-down is finished when
`python3 scripts/verify-naming.py --strict` passes.

This document, the changelog and `docs/releases/` are outside the scan: they
state the rule or record history.
