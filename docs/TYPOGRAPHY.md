# Typography

This document is the single owner of how x9bus sets text: which typefaces the
app uses and for what, how text is ranked, which tokens carry sizes and
weights, how text scales, and how long text behaves. It covers the native
macOS app. The website is a separate design surface (see
[Website](#website)).

It states rules. Exact values live in the code it names; where a value is
quoted here, it is part of the rule. Colour and contrast of text, the voice of
interface copy, and the geometry of individual bus forms are owned elsewhere
(see [Related documents](#related-documents)).

## Principles

- **Native first.** Text is set in the system face with the system's own
  metrics. A second face exists for one job only: technical meta and the
  eyebrow.
- **Two faces, no more.** The system face and JetBrains Mono. Nothing else is
  drawn in the app. The typeface of the name `x9bus` belongs to the brand
  rules (`BRAND.md`).
- **Legibility over geometry.** On reading surfaces, enlarged text wins over
  a fixed dimension: the layout adapts — text wraps, rows grow — rather than
  the text being cut.
- **Tokens, not numbers.** Screens take their faces from `CSFont` and their
  sizes from a surface's own scale (`SettingsScale`) or from the metrics type
  that owns the surface. They do not invent sizes, weights or tracking.

## Typefaces

| Face                 | Token                                    | Use                                                                                                                                                                   |
| -------------------- | ---------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| System face (SF Pro) | `CSFont.ui(_:_:)`                        | Everything a person reads as language: titles, labels, buttons, menus, sentences, statuses, names, the transcript, messages.                                          |
| JetBrains Mono       | `CSFont.mono(_:_:)`, `CSFont.nsMono(_:)` | Technical meta only: time, versions, keyboard shortcuts, code and logs, technical values shown as values (paths, identifiers), and eyebrows outside the setup wizard. |

- **JetBrains Mono is the only font the app bundles**
  (`Resources/Fonts/JetBrainsMono.ttf`, registered by `FontLoader`).
- **Never SF Mono.** The system monospaced face is only the fallback inside
  `CSFont.nsMono` when JetBrains Mono cannot load. Do not ask for it directly
  (`.monospaced` design, `.fontDesign(.monospaced)`,
  `monospacedSystemFont`).
- **Buttons, statuses, sentences and names are never in mono,** even when
  they sit next to meta.
- No other face, no icon font, no website face in the app.

## Roles and hierarchy

| Role              | Face and weight                                         | Notes                                                                                                                                             |
| ----------------- | ------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------- |
| Wordmark          | see `BRAND.md`                                          | The word `x9bus`, drawn by `Wordmark`. Its typeface, weight and tracking are brand rules.                                                         |
| Title             | system, semibold or bold                                | Names a page, a section, a step or a window region.                                                                                               |
| Reading body      | system, regular                                         | The transcript, conversation messages, Agent chat replies, composer input. The surface's own base size (see [Surface metrics](#surface-metrics)). |
| Label and control | system, medium or semibold                              | Setting names, control labels, chip names, menu items.                                                                                            |
| Supporting text   | system, regular                                         | Helper lines, descriptions, secondary facts, in secondary ink.                                                                                    |
| Status word       | system                                                  | A one-word state beside a row or in a badge.                                                                                                      |
| Meta              | mono, medium or semibold                                | Time, versions, shortcuts, code, logs, paths, identifiers.                                                                                        |
| Eyebrow           | mono, semibold, uppercase, wide tracking, secondary ink | A section marker above a group; `EyebrowLabel`. In the setup wizard it is set in the system face.                                                 |

- **Weights:** regular, medium, semibold and bold. Thin, light, heavy and
  black weights are not part of the system.
- **Ink:** primary ink for titles, names and reading text; secondary ink for
  supporting text. Text that carries information is never set in tertiary or
  decorative ink. Contrast thresholds are owned by the colour rules.

### Minimum size

- **Text is at least 10 pt at text scale 1.** This applies to every word,
  number and count in every surface, at the size the surface draws before the
  user's text scale.
- SF Symbol glyphs are not text and are not bound by this floor.
- **Exceptions** need the consent of Monika or Maciej and are listed here
  with their reason. There are none.

## Tokens

### Entry points

- `CSFont.ui(size, weight)` — the system face.
- `CSFont.mono(size, weight)` — JetBrains Mono; `CSFont.nsMono(size)` is its
  AppKit twin for `NSTextView`-backed text.
- `.csFont(size, weight)` and `.csMono(size, weight)` — the same faces,
  multiplied by the surface's text scale (see [Text scale](#text-scale)).
  Text views that build their own font (`NSTextView`, markdown bodies,
  composer fields) read `\.csTextScale` directly.

### Settings scale (`SettingsScale`)

The Settings central pane has its own type ladder. The sidebar is not part of
it.

| Rung           | Face   | Size | Weight   | Use                                                            |
| -------------- | ------ | ---- | -------- | -------------------------------------------------------------- |
| `pageTitle`    | system | 16   | semibold | the pane's one headline                                        |
| `pageBlurb`    | system | 12   | regular  | the sentence under the page title                              |
| `sectionTitle` | system | 14   | semibold | a section's title, above its cards                             |
| `settingName`  | system | 13   | semibold | one setting's name, inside a card                              |
| `settingValue` | system | 13   | semibold | one setting's current value                                    |
| `helper`       | system | 12   | regular  | what a setting does, under its name                            |
| `controlLabel` | system | 12   | semibold | the label of every flat Settings action                        |
| `statusBadge`  | system | 10   | semibold | a one-word state beside a row                                  |
| `metaKey`      | mono   | 11   | medium   | the key column of a key/value row                              |
| `monoValue`    | mono   | 12   | semibold | a value that is a path, an identifier, a version or a shortcut |

Two rules hold the ladder:

1. `pageTitle` > `sectionTitle` ≥ `settingName` > `helper`. A section title is
   never smaller or lighter than the settings under it; all rungs except the
   helper read at primary strength.
2. Titles sit above cards; setting names sit inside them.

### Surface metrics

A surface whose type is not on a shared ladder owns its base sizes in one
named place, and every view on that surface reads from it:

| Surface                                 | Owner                                            |
| --------------------------------------- | ------------------------------------------------ |
| Overlay transcript                      | `LiveTranscriptTextView`                         |
| Bus conversations and Intercom previews | `OverlayConversationMessageContent.bodyFontSize` |
| Agent chat replies                      | `MarkdownText.size`                              |
| Composers (Agent chat, bus)             | `ComposerControlMetrics.textSize`                |
| Bar chips and pills                     | `OverlayChannelPill`                             |
| Chip hover card                         | `OverlayChannelChipHoverCard`                    |
| Tray menu rows                          | `TrayRowScale`                                   |

A new surface names its base sizes the same way instead of scattering literals.

## Tracking, case and figures

- **Tracking** comes with the component that owns it: `EyebrowLabel` sets the
  eyebrow's wide tracking; the name's setting is a brand rule. Running text
  uses the system's own tracking; screens do not add their own.
- **Uppercase** comes only from a text style, through
  `.textCase(.uppercase)`. Copy is never typed in capitals and never converted
  with `.uppercased()`. Everything else is sentence case.
- **Figures that change in place** — counters, clocks, unread counts — use
  tabular figures (`.monospacedDigit()`) when set in the system face, so they
  do not jitter. JetBrains Mono is tabular by nature.

## Text scale

Three surfaces have a text size the user controls with ⌘+, ⌘− and ⌘0 while
the surface is the key window:

| Surface                               | Controller                           |
| ------------------------------------- | ------------------------------------ |
| Overlay (transcript, bus window, bar) | `AppModel.overlay.textScale`         |
| Intercom                              | `AppModel.overlay.intercomTextScale` |
| Agent chat                            | `AppModel.chatTextScale`             |

- **Independent.** Each surface keeps its own setting; changing one never
  changes another.
- **Range:** from 0.8 to 1.6 of the base size, in steps of 0.1
  (`TextScaleController`). ⌘0 returns to 1.0.
- **No scale elsewhere.** Settings, the tray menu, the setup wizard and the
  menu bar have no text-size control.
- **All text on a scaled surface scales.** It goes through `.csFont` /
  `.csMono` or reads `\.csTextScale`. What sits on a scaled line scales with
  it: the recording lamp, receipt checks, roster dots, inline glyphs and
  timestamps.

### Reading surfaces scale in full

The transcript, conversations, the agent list and the Agent chat scale at the
full multiplier. Their columns grow with the text. Enlarged text is not cut
to keep a dimension: it wraps, and the row gets taller.

### Compact surfaces stay compact

- **The bar** scales only part of the way: its chips stop growing at a bound.
  The bound is an implementation value (`OverlayChannelPill.headerScale(_:)`),
  not part of this rule.
- **The mini bar** keeps its size at every scale.
- **The chip hover card** scales with the text within a bounded width. At
  that bound its longer text lines wrap and its height accommodates them.
  The existing bounded reply preview keeps its own content budget.

Compact surfaces stay small and light at every scale. The bar may shorten a
name with an ellipsis, because the full text is one step away in the panel.
The hover card's text labels follow the wrapping policy above; its bounded
reply preview retains its separate content budget.

## Long text

- **Plan for longer text.** Polish runs longer than English. Widths follow
  their content; a fixed width for text is not a layout tool.
- **Wrap or truncate, never clip.** Reading text wraps. Where a line is
  structurally single — a chip, a row title, a header — it truncates with an
  ellipsis.
- **No automatic shrinking.** Text is never scaled down to fit
  (`minimumScaleFactor` and the like); it wraps or truncates instead. A
  surface that needs to shrink text needs the consent of Monika or Maciej, and
  the exception is then recorded here.
- **Where to cut:** at the end, except paths and repository names, which are
  cut in the middle.
- **Capsules never wrap.** When a capsule shares a line with a title, the
  title truncates first.

## Legibility and accessibility

- Text meets the contrast requirements of the colour rules on every surface
  and sheet shade it is drawn on, in both appearances and with Increase
  Contrast.
- Supporting text that carries real information is text, not decoration, and
  is held to the same requirement as primary text.

## Surfaces

| Surface                 | Rule                                                                                                                                                   |
| ----------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------ |
| Overlay transcript      | Reading surface. System face, regular, at the transcript's base size; scales in full.                                                                  |
| Bar and mini bar        | Compact. Chip names in the system face; the clock in mono. The bar scales part of the way; the mini bar does not scale.                                |
| Bus window and Intercom | Reading surfaces. Message bodies at the conversation base size; names in the system face; time and technical meta in mono. Intercom has its own scale. |
| Chip hover card         | Compact. System face; scales within its bound and wraps past it.                                                                                       |
| Agent chat              | Reading surface. Replies at the chat base size; code blocks, tool output and time in mono; scales in full.                                             |
| Settings                | `SettingsScale` only; no text scale.                                                                                                                   |
| Setup wizard            | System face only, eyebrow included; no mono; no text scale.                                                                                            |
| Tray menu               | System face at the sizes of `TrayRowScale`; shortcuts in mono; no text scale.                                                                          |
| Menu bar                | No text; the mark is a template image.                                                                                                                 |
| Website                 | See below.                                                                                                                                             |

## Website

The website and the app are separate design surfaces. Neither inherits the
other's typefaces or type scale. The website's faces, including Space
Grotesk, belong to the website's own code; the app never ships or uses them.

## Changing these rules

An agent may bring code in line with this document on its own: replace a
literal with the owning token, route scaled text through `.csFont` /
`.csMono`, swap SF Mono for JetBrains Mono, fix a truncation mode.

A new face, a new weight, a new named style or rung, a change to a rung's
value, a change to which surfaces scale or to their bounds, text below the
minimum size, text that shrinks to fit, and any other exception to a rule here
are decisions for Monika or Maciej. Propose them and wait.

## Related documents

- [`DESIGN_SYSTEM.md`](DESIGN_SYSTEM.md) — the system as a whole, colour and
  contrast, and the interface language.
- `BRAND.md` — the name, the wordmark, the mark and their
  typeface.
- [`LOCALIZATION.md`](LOCALIZATION.md) — copy, translation and how layouts
  survive longer translations.
- [`OVERLAY_PRESENTATION.md`](OVERLAY_PRESENTATION.md) — geometry and
  measurements of the bar, the mini bar, the hover card and the bus window.
