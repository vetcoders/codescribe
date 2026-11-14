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
| Repository                                                    | `vetcoders/x9bus`                                                      |
| Domains                                                       | `x9bus.app` (canonical), `x9b.io` (redirect only); see section 2       |
| Bundle ID                                                     | `app.vetcoders.x9bus` (and derived `app.vetcoders.x9bus.…`)            |
| CLI commands                                                  | `x9bus`, `x9say`; any new command is `x9` + word, lowercase, no hyphen |
| Builds, packages, artifacts                                   | `x9bus-0.18.0.dmg`, `x9bus-nightly-…`                                  |
| Branches, commit scopes, labels                               | `x9bus`, e.g. `fix(x9bus): …`                                          |
| Folders and files in notes                                    | `x9bus`                                                                |

## 2. Domains

- `x9bus.app` is the canonical domain: the product website, the DMG download
  and the update feed address stored in the app.
- `x9b.io` is only a short redirect and the address of the install script. It
  is never written into a binary: nothing compiled or bundled into the app may
  contain it.

The canonical domain reads the same as the app bundle name (`x9bus.app`); the
context says which one is meant.

## 3. Polish text

- The name is declined normally, without an apostrophe: "w x9busie", "do
  x9busa".
- It stays lowercase at the start of a sentence. If that reads badly, rephrase
  the sentence; never change the spelling.

## 4. Technical exceptions

These follow programming-language conventions, not branding. None of these
spellings may appear in user-visible text.

- Type names in code (Swift, Rust) start with `X9bus`, e.g. `X9busAppIcon`.
  Never `X9Bus…`, in code or anywhere else.
- Environment variables and constants start with `X9BUS_`.

## 5. Forbidden spellings

`X9Bus`, `X9bus` (outside type names in code), `X9BUS` (outside environment
variables and constants), `x9Bus`, `x9-bus`, `x9 bus`, `x9 Bus`, `X9`, `Bus X9`
— and any other casing of the name that is not `x9bus`.

## 6. Enforcement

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

In CI a pull request is measured against its base branch and a push to `main`
against the commit before it. A push to any other branch is measured against
that branch's previous tip; a branch's first push has none and is measured
when its pull request opens.

The count can therefore only go down. `python3 scripts/verify-naming.py --list`
prints what is left; the burn-down is finished when
`python3 scripts/verify-naming.py --strict` passes.

The domain rule has no burn-down: the gate fails on any `x9b.io` in `app/`,
`bridge/`, `core/`, `macos/`, `services/`, `build.rs` or `Cargo.toml`.

This document, the changelog and `docs/releases/` are outside the scan: they
state the rule or record history.
