# Codescribe — Agent Guide

Codescribe is a macOS dictation app. A Rust core (`core/`, `app/`) does audio
capture, speech recognition and transcript assembly; a Swift app (`macos/`)
draws the UI and talks to the core through UniFFI bindings (`bridge/`).
This file tells a coding agent where authority lives and how to verify a change.

## One owner per responsibility

Each runtime responsibility has exactly one owner. Change the owner; do not add
a parallel path, a wrapper or a fallback next to it. When a second owner is
found, remove it rather than wrapping it.

| Responsibility | Owner |
| --- | --- |
| Identity of every spoken occurrence | `core/pipeline/acoustic_ledger.rs`. Text is a label attached to an occurrence, never its key. |
| Sealing an utterance | PCM energy plus Silero VAD valleys on the same capture epoch. String equality never creates, merges or deletes an occurrence. |
| Microphone | `RecordingController` (`app/controller/mod.rs`). Dictation, agent and assistive modes route downstream; none opens its own recorder. |
| Transcript document | `TranscriptReducer` in `app/presentation/emitter.rs`. `OverlayState.swift` is a projection and keeps no document state of its own. |
| Transcript bus | `app/presentation/transcript_bus.rs` only observes committed reducer events and never reinterprets the document. |
| Delivery routing | `app/controller/delivery_route.rs`. Delivery follows the user's explicit target, never OS focus alone. |
| Runtime configuration | `settings.json` → `core/config/loader.rs` → one immutable runtime snapshot. |

Terminal events release the microphone, the UI phase and the agent thread.

Avoid introducing `shim`, `compat`, `legacy`, `adapter-for-old`,
`fallback-to-previous` or `TODO remove` layers in code, diffs and commits.

## Contracts

- `docs/STT_CONTRACT.md` — recognition engines and adjudication.
- `docs/TRANSCRIPT_BUS.md` — bus events, privacy and paths.
- `docs/HOTKEYS_CONTRACT.md` — gestures, ownership and modes.
- `docs/DELIVERY_ROUTE.md` — destination selection.
- `docs/OVERLAY_PRESENTATION.md` — the bus window: bar, Agents panel,
  conversation and Intercom.
- `docs/ADR/2026-11-08-WINDOW_GLASS_OWNERSHIP.md` — the canonical glass contract:
  product requirements, surface owners, forbidden masking fixes and optical/
  performance acceptance. Read it before changing glass, chrome, reading
  backgrounds or resize feedback, including layout changes to their bounds.
- `docs/ENV_REGISTRY.toml` — every environment variable the app reads.
- `docs/LOCALIZATION.md` — String Catalogs and UI copy rules.
- `docs/DESIGN_SYSTEM.md` — the design system: colour, type, spacing, motion,
  controls, the wordmark and the mark, bus markers and interface language.
  Work within it freely; changing a rule or departing from
  one needs the consent of Monika or Maciej, and the document is updated when
  a rule changes.
- `docs/INTERFACE.md` — non-binding consolidation proposal for native layout,
  controls, surfaces and interaction. Active contracts remain authoritative
  until coordinated admission.
- `docs/COLOR_DICTIONARY.md` — colour roles, token mappings, measured samples
  and their measurement limits.
- `docs/TYPOGRAPHY.md` — typefaces, type roles and tokens, the 10 pt floor,
  text scale per surface and long-text behaviour.
- `docs/GLASS_AND_SURFACES.md` — non-binding proposal for the future
  `INTERFACE.md`, not a replacement for the active glass ADR. Its rule map and
  open acceptance record are in `docs/GLASS_REVIEW_AND_MIGRATION.md`.
- `docs/DICTATION_COLOR.md` — terracotta is the colour of dictation only; the
  list of allowed places and the `make verify-dictation-color` gate. A new use
  needs a founder's consent.
- `scripts/data/color-sources-allowed.txt` — every custom colour value and every
  directly named system hue in the app, held by `make verify-color-sources`;
  tokens of the retired palette are refused. A new row needs a founder's consent.
- `docs/NAMING.md` — the product is spelled `x9bus`: spelling by context, the
  two technical exceptions, forbidden forms and the `make verify-naming` gate.
- `docs/PRIMITIVES.md` — workspace roots and runtime building blocks.
- `docs/ADR/README.md` — architecture decisions, standing "no" rules and revisit triggers.
- `docs/RELEASE_ROLLBACK_RUNBOOK.md` — Sparkle `appcast.xml`, GitHub Release and client rollback procedure.
- `.agents/skills/control-codescribe/SKILL.md` — local control CLI (`bin/control-codescribe`) for self-verification.
- `.agents/skills/ship-pr/SKILL.md` — deterministic PR shipping loop (`npx kcd-skills@latest autopilot ship-pr`).

Glass changes must satisfy the contract's G1–G7 and STOP rule. Preserve live
native glass and foreground legibility; do not mask seams or tone changes with
opaque backing. A structural test pass alone does not establish optical or
resize-performance acceptance. Keep accessibility reading surfaces intact.

After changing the Rust bridge API, regenerate the Swift bindings with
`make app-bindings`. Do not edit `macos/Codescribe/Bridge/codescribe_ffi.swift`
by hand.

## Build and verify

| Command | What it does |
| --- | --- |
| `make check` | Formatting, Clippy, Semgrep, the env registry and the ledger gate. |
| `make verify` | Hermetic Rust tests and doctests (the CI contract). |
| `make test-swift` | Regenerates bindings and runs the Swift test suite (Swift 6 strict concurrency, warnings as errors). |
| `make install-app` | Builds and replaces `/Applications/x9bus.app`, then arms `restart-if-idle` (`RESTART_AFTER_INSTALL=0` skips it). |
| `make restart-if-idle` | Arms a background waiter that restarts the app at its first idle moment, only when a newer build is installed, and says "Zrobione". See `docs/RESTART_IF_IDLE.md`. |
| `make release-standard` | Notarized distribution DMG. A local `install-app` build is not a release. |

Worktrees share one Cargo `target` directory in the main checkout: `make` sets
`CARGO_TARGET_DIR` and `CARGO_BUILD_BUILD_DIR` from the common Git directory.
When calling Cargo directly, point both at that same absolute path and run
`scripts/target-source-guard.sh "$CARGO_TARGET_DIR"` first: workspace crates
share artifact names across worktrees, and without the guard Cargo can reuse
the build of the worktree that compiled last instead of compiling yours.

Swift targets build without warning suppression; suppressors are not allowed.

## Commits

Every completed cut must have its own authored commit before handoff or
installation. Do not leave finished changes uncommitted for the user to commit.
Stage only the cut's files or hunks; preserve unrelated work. Source-only workers
return a committed checkpoint using `docs/COMPILE_EMBARGO.md` without running
compiler or test hooks; the designated integrator owns verification and admission.

Commit messages follow `.commitmsg`: a scoped subject, a body that explains
what changed and why, and an `Authored-By:` trailer.
