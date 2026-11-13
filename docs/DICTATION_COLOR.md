# Dictation colour

**Rule:** terracotta (`#D97757`) is the colour of dictation and of nothing
else. It appears only while the microphone is taking a dictation, and only in
the places on the list below.

Founder decision, 2026-11-13 (it confirms D6 of 2026-11-06: a recording wears
the colour of its mode — terracotta for dictation, the system indigo for
speech to an agent).

## What follows from it

- Terracotta is not a brand accent. It does not go on the logo, the app icon,
  the wordmark, actions, selection, progress, links or decoration.
- At rest nothing is terracotta. The colour means "the microphone is
  listening to a dictation"; a surface that is not recording does not wear it.
- Speech to an agent paints the same places in the system indigo
  (`CSColor.assistive`), never in terracotta.
- A new place for the colour needs the consent of Monika or Maciej. Without
  it the answer is no.

## The list

`scripts/data/dictation-color-allowed.txt` names every source file that
references the colour, how many times, who allowed it and where it shows. That
file is the list this rule speaks of; this document does not repeat it.

The tokens are `CSColor.terracotta` and `CSColor.terracottaLight`, with the
aliases `modeDictation`, `modeRecording` and the overlay palette's
`listeningStatus`. They are defined in
`macos/Codescribe/DesignSystem/Tokens.swift` and
`macos/Codescribe/Screens/Overlay/OverlayAppearancePalette.swift`.

## Enforcement

`make verify-dictation-color` (`scripts/verify-dictation-color.py`) reads the
Swift and Rust sources of the app and counts references to those tokens and to
the literal colour values. Comments are not counted and test targets are not
scanned.

- A file may carry exactly as many references as its row says. More is a new
  use of the colour and fails; fewer is a stale row and fails until the row is
  lowered or removed.
- A file with no row may carry none.
- Every row states who consented and when. The gate cannot verify consent; it
  makes the claim explicit, so a row added without it is visible in review.

The gate is part of `make check`, runs as a pre-commit and pre-push hook, and
runs in CI on every branch (`.github/workflows/l10n.yml`).

## Outside this rule

The website (`site/`) has its own tokens and is not scanned. Colours defined in
asset catalogs are not scanned either; the app defines none there today.
