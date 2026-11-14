# Colour dictionary measurement evidence

These files support [the colour dictionary](../COLOR_DICTIONARY.md). They are
recordings and reproducible calculations, not additional palette definitions.
The dictionary specifies the current sample IDs and semantic roles; the captured
calculation inputs retain their original labels. No application code is changed
by this evidence package.

Measurements were taken on 2026-11-14, macOS 27.2.1 (26B131). The source revision
for the palette probe is `76ae4127a5d1b03e888104ebd3732fe093c5174e`.

## System colour measurement

- `source-inventory.json` records token declarations, source locations, example
  uses, sheet shades and Rust indicator values at that revision.
- `system-colours.json` contains separate OFF and ON processes for the system
  Increase Contrast setting. Each process records four requested appearances,
  their resolved names and best matches, float sRGB channels and alpha, the
  NSWorkspace accessibility flags, and the calculated Overlay palette.
- `custom-samples.json` contains the custom-colour calculations, every sheet
  contrast and the black/white reference checks. Rust indicator values are
  recorded separately from sheet contrast.

`probe.swift` initializes `NSApplication.shared`, materializes each colour's
`cgColor` inside `performAsCurrentDrawingAppearance`, then converts it to sRGB.
A failed conversion terminates the probe. The recorded OFF/ON flag is read from
NSWorkspace; requesting a high-contrast appearance name with the system setting
OFF did not, on this system, produce the high-contrast values.

The probe uses the unchanged `Tokens.swift`, `OverlayAppearance.swift`,
`OverlayColorToken.swift` and `OverlayAppearancePalette.swift` from the source
revision. `SheetShadeStub.swift` reproduces the exact shade sets and default
preferences from that revision without reading the running application's
preferences. Its bridge stub terminates if a Rust indicator colour is requested;
those indicator values come from source inspection, not this probe. The original
attempt to compile the preference implementation was blocked by the sandbox's
Observation macro-server restriction.

On a macOS checkout of the recorded source revision, the probe can be built with
these evidence files:

```sh
swiftc -o /tmp/x9bus-colour-probe \
  docs/color-dictionary/probe.swift \
  docs/color-dictionary/SheetShadeStub.swift \
  macos/Codescribe/DesignSystem/Tokens.swift \
  macos/Codescribe/Screens/Overlay/OverlayAppearance.swift \
  macos/Codescribe/Screens/Overlay/OverlayColorToken.swift \
  macos/Codescribe/Screens/Overlay/OverlayAppearancePalette.swift
/tmp/x9bus-colour-probe
```

The evidence directory must be available at the paths above. Reproduction must
record the actual system settings and restore them afterwards; running the
probe alone does not toggle Increase Contrast or the accent.

The Overlay projection has a light/dark axis and samples its colours once per
process. The captured ON process demonstrates its values at initialization;
it does not prove refresh of an already running Overlay after a settings change.
The probe uses default sheet preferences and does not measure rendered glass,
the desktop backdrop, the cursor or menu-bar pixels.

## Accent measurements

`accent-measurements.json` groups sixteen complete recordings by measurement ID:
`blue-off`, `blue-on`, `purple-off`, `purple-on`, `pink-off`, `pink-on`, `red-off`,
`red-on`, `orange-off`, `orange-on`, `yellow-off`, `yellow-on`, `green-off`,
`green-on`, `graphite-off` and `graphite-on`.

Each accent was selected in System Settings, rather than injected into the probe.
OFF supplies `.aqua` and `.darkAqua`; ON supplies
`.accessibilityHighContrastAqua` and `.accessibilityHighContrastDarkAqua`.
NSWorkspace confirmed the recorded OFF/ON state of Increase Contrast;
Reduce Transparency remained OFF.
The global appearance stayed Dark; colours were resolved individually in the
requested drawing appearances.

The setting and two consecutive identical fresh-process accent readings were
required before accepting a recording. Except for the initial sample, an accent
change also had to produce a different result from the previous accent; a
contrast-setting change had to differ from the preceding variant of that
accent. This avoids accepting the previous colour while settings propagate.
The initial Orange accent, Increase Contrast OFF, text highlight colour and
appearance preferences were restored after measurement.

`accent-analysis.json` stores the 32 selected variants, source measurement ID,
float RGBA, OKLCH, contrast against each of the four sheet backgrounds, all five
state-colour distances and their minimum. Source identifiers point into
`accent-measurements.json`; `custom-samples.json` supplies the sheet colours.

Recalculate it without changing macOS settings or running the application:

```sh
python3 docs/color-dictionary/analyze.py
```

The calculation uses the recorded accent and state colours from the same
appearance and process. Delta E is Euclidean OKLab distance expressed through
OKLCH polar coordinates. It introduces no visibility threshold or usage rule.

These measurements do not establish live UI contrast, optical acceptance,
application test results or accessibility compliance. The limits stated in the
dictionary remain in force.
