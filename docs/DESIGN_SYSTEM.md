# Design system

x9bus is a native voice layer for macOS: dictation by shortcut into any app, a
floating overlay with a live transcript, the Agent window, and the bus — voice
channels to coding agents.

**Native, calm, Apple HIG first.** macOS supplies colour, material and
controls. The brand lives in the word `x9bus`, in the mark and in the mono
layer. Before any visual change: read the HIG page, then the code, then
change.

**Native by default.** x9bus is built on native macOS components and the Apple
Human Interface Guidelines. A departure is allowed when it has a functional or
design reason — it makes x9bus work better or easier to recognise — and it
needs the explicit prior consent of Monika or Maciej.

**Freedom to execute, not to set the standard.** An agent may correct and
refine the implementation within this system on its own: a spacing, an
alignment, a wrong token, a state that does not follow the rule. Consent is
needed to change a rule or to depart from one knowingly. Agents may propose
alternatives; a proposal is not a decision until Monika or Maciej approves it.

This is the one design-system document. It states the current standard —
rules and meanings; exact values live in the code it names. Update it when a
design rule changes, not for a correction made within the rules.

Related contracts, each the single owner of its subject:

- [`NAMING.md`](NAMING.md) — the spelling of the product name and the domains.
- [`DICTATION_COLOR.md`](DICTATION_COLOR.md) — where terracotta may appear.
- [`ADR/2026-11-08-WINDOW_GLASS_OWNERSHIP.md`](ADR/2026-11-08-WINDOW_GLASS_OWNERSHIP.md)
  — glass, chrome and reading surfaces.
- [`OVERLAY_PRESENTATION.md`](OVERLAY_PRESENTATION.md) — the bus window: bar,
  Agents panel, conversation and Intercom.
- [`LOCALIZATION.md`](LOCALIZATION.md) — String Catalogs and UI copy rules.

## Vocabulary

| Word             | Means                                                                                       | Not to be confused with |
| ---------------- | ------------------------------------------------------------------------------------------- | ----------------------- |
| accent           | the colour the user picked in macOS (System Settings › Appearance); `CSColor.chromeAccent`  | the brand               |
| state colour     | a system colour that carries one meaning                                                    | decoration              |
| dictation colour | terracotta, worn only while a dictation is recorded                                         | the accent, the brand   |
| mode colour      | the colour a recording wears: terracotta for dictation, indigo for an agent                 | the accent              |
| material         | the frosted backdrop of a large surface (`NSVisualEffectView`, e.g. `.sidebar`)             | glass                   |
| glass            | Liquid Glass (macOS 26+): the control layer above content — bars, headers, floating buttons | material                |
| sheet            | the content background of a window (`CSColor.sheet`, "Panel shade")                         | a card                  |
| card             | a rounded group in Settings                                                                 | the sheet               |
| veil             | the dimming layer over the glass of overlay reading surfaces; never on header glass         | a card                  |
| header           | the window band with the wordmark and controls; content scrolls under it                    | a section title         |
| bar              | the horizontal overlay form (MIDI): wordmark, wave, time, channel chips, controls           | the window header       |

## Colour

Source: `macos/Codescribe/DesignSystem/Tokens.swift` (`CSPalette` is the
truth layer, `CSColor` its SwiftUI projection).

### Rules

1. **System colours, not custom ones.** System colours carry light, dark and
   Increase Contrast variants and follow the user. The only custom values are
   terracotta, the sheet shades and the overlay veils.
2. **Semantic roles, not free colour.** Each state colour has one role and a
   closed list of contexts in which it may appear
   ([State colours](#state-colours)). A state wears the same colour
   everywhere. Agents do not add a meaning, a context or an exception on
   their own; that needs the consent of Monika or Maciej.
3. **Colour never alone.** Every state also has a glyph or a word. That does
   not replace contrast (rule 8).
4. **A correct state has no colour:** secondary text plus a check.
5. **Colour sparingly.** Only what is active, important or new gets colour. On
   glass, at most one control has a coloured fill.
6. **The accent belongs to the user.** Never override it or hardcode a
   replacement. The app ships no `AccentColor` asset; with Multicolor, macOS
   gives blue.
7. **The brand yields to content.** No logos or brand marks in every window.
8. **Legible in every appearance.** Regular text has a contrast of at least
   4.5:1 against its background; large text (18 pt and up) and bold text 3:1;
   a glyph or indicator that carries meaning 3:1; decoration has no threshold.
   This holds in Light and in Dark and with Increase Contrast, on every
   surface text really meets — sheets, cards, chips and glass.
   - Secondary text uses the system `secondaryLabelColor`. This is the one
     accepted exception: on light surfaces it sits below 4.5:1, and it stays
     because it is the system's own secondary rung.
   - A state colour is not the ink of text. The words stand in primary or
     secondary ink; the colour sits on the glyph, the dot or the underline.
     The exception is a deepened rung that itself meets 4.5:1, as
     `terracottaLight` does.

In the app always use the token, never a hex value.

### Accent — `CSColor.chromeAccent`

The accent marks selection, keyboard focus and the primary action of a view,
where there is one. System controls take it by themselves (sidebar selection, switches, the
focus outline); the app's own controls take it through
`csAction(prominent: true)`, `csChoice(selected: true)` and `CSProgressBar`. A
view has at most one accented action.

Exception: the selected conversation in the bus is neutral (`Color.primary` at
12 %), because the accent could blend into voice and presence colours.

### State colours

| Colour                | Role      | Permitted contexts                                                                                    | Token                                         |
| --------------------- | --------- | ----------------------------------------------------------------------------------------------------- | --------------------------------------------- |
| red (systemRed)       | error     | an error, a destructive action, something blocked                                                     | `CSColor.danger`                              |
| orange (systemOrange) | attention | a warning that asks for an action; work in progress (transcribing); an uncertain word in a transcript | `CSColor.amber`, `CSColor.modeProcessing`     |
| indigo (systemIndigo) | the agent | an agent speaks; your voice goes to an agent                                                          | `CSColor.assistive`, `CSColor.modeAgent`      |
| yellow (systemYellow) | silence   | silence detected during an active recording — the lamp for no detected speech, and nothing else       | `CSColor.indicatorSilence`                    |
| green (systemGreen)   | confirmed | a connected agent (presence dot only); a recognized gesture test                                      | `CSColor.success`                             |
| terracotta (custom)   | dictation | a dictation being recorded                                                                            | `CSColor.terracotta`, `CSColor.modeDictation` |

Yellow is the system yellow with no value of its own. It never means a
warning, work in progress or an idle agent.

The colours stay as they are. Before a context is moved to another colour or
split off, check how that state behaves in the running code and on screen;
this table alone is not grounds for a change.

Orange in the bus marks only transient technical warnings ("Agent channel
status unavailable"), never an agent's state or a message's fate. Green appears
nowhere but the presence dot and the gesture test. Red means error only.

### Terracotta — the dictation colour

[`DICTATION_COLOR.md`](DICTATION_COLOR.md) is the rule and
`scripts/data/dictation-color-allowed.txt` the list of places; the gate
`make verify-dictation-color` holds the code to that list. In short:

- terracotta (`#D97757`) is the colour of dictation and of nothing else;
- it is not a brand accent: not on the logo, the app icon, the wordmark,
  actions, selection, progress, links or decoration;
- at rest nothing is terracotta; the microphone and the brand dot are secondary
  ink;
- indigo is the agent's and shows when an agent speaks; the mark on an open
  agent channel wears the recording colour while the user speaks;
- a new place for the colour needs the consent of Monika or Maciej.

A recording wears the colour of its mode on every surface. Orange only while transcribing, yellow only for silence during a
recording, red only for errors.

### Text, lines, surfaces

| Role                           | Token                                            | System colour                               |
| ------------------------------ | ------------------------------------------------ | ------------------------------------------- |
| primary text                   | `CSColor.textHigh`, `CSColor.textBody`           | labelColor                                  |
| secondary text                 | `CSColor.textMuted`, `CSColor.secondaryInk`      | secondaryLabelColor                         |
| decoration, never text         | `CSColor.textFaint`, `CSColor.textTertiary`      | tertiaryLabelColor                          |
| lines, panel edge, bubble edge | `CSPalette.panelEdge`, `CSColor.hairline()`      | separatorColor                              |
| raised surface, control fill   | `CSColor.surfaceRaised()`, `CSColor.controlFill` | controlBackgroundColor                      |
| window canvas · code well      | `CSColor.windowCanvas` · `CSColor.codeWell`      | windowBackgroundColor · textBackgroundColor |
| content sheet                  | `CSColor.sheet`                                  | the user's shade                            |

**Strength ladder** (`CSAlpha`, on `Color.primary`): `subtle` 3 % (a raised
bubble, a quiet well) · `fill` 5 % (control, chip, card at rest) · `line` 8 %
(a line, a hovered fill) · `stroke` 12 % (a control's border). Surfaces pick a
level; they do not invent an alpha.

Links in prose use the system link colour through `csLink()`, underlined, with
the pointing hand. A word corrected by the dictionary is underlined, without
colour. An uncertain word in a transcript is underlined in orange; the word
itself stays in primary ink.

## Sheet, materials, glass

The sheet is the content background of every window outside its sidebar, so
Settings, Agent, the wizard, the tray menu and the overlay read as one surface.
The user picks a shade per appearance ("Panel shade").

Glass and material follow the glass contract,
[`ADR/2026-11-08-WINDOW_GLASS_OWNERSHIP.md`](ADR/2026-11-08-WINDOW_GLASS_OWNERSHIP.md).
Read it before touching glass, chrome, reading-background bounds or resize
feedback. This document does not restate it. In one breath: keep live optical
glass (G1); one coherent window with one header band (G2); one owner per
surface (G3); repair the cause, never paint over a chrome defect (G4); header
character survives presentation changes (G5); Reduce Transparency, Increase
Contrast and Reduce Motion keep priority (G6); frozen resize and gated hidden
animation (G7).

Glass is for controls and navigation, never for content (HIG Materials).
Conversation bubbles stay content, without glass.

Scrollers: no always-visible bar; at most a thin bar while scrolling
(`csAutohidingScrollers`).

## Typography

Source: `macos/Codescribe/DesignSystem/Typography.swift`,
`macos/Codescribe/Screens/Settings/SettingsScale.swift`.

| Face                           | Where                                                                                                                        |
| ------------------------------ | ---------------------------------------------------------------------------------------------------------------------------- |
| system (`CSFont.ui`, SF Pro)   | everything in the app: buttons, labels, sentences, titles, statuses                                                          |
| JetBrains Mono (`CSFont.mono`) | meta only: time, versions, shortcuts, code and logs, eyebrows. Never SF Mono (fallback only). The only font the app bundles. |
| Space Grotesk                  | the website only; the app does not ship it                                                                                   |

App ramp (`CSFont`): `hero` (bold, 64 by default), `bodyLg` 18, `title` 15
bold, `body` 14; mono: `eyebrow` 11 semibold, `metaMono` 11 medium.

Settings ramp (`SettingsScale`): `pageTitle` 16 semibold > `sectionTitle` 14
semibold ≥ `settingName` 13 semibold > `helper` 12; plus `pageBlurb` 12,
`controlLabel` 12 semibold, `statusBadge` 10 semibold, `metaKey` mono 11
medium, `monoValue` mono 12 semibold. A section title is never quieter than the
rows under it; titles sit above cards, setting names inside them.

Text scale (`TextScale.swift`): ⌘+ / ⌘− / ⌘0 separately for the overlay (read
from a distance) and Agent chat (read up close). It scales text and what sits
on its line (lamp, receipt checks, roster dots, overlay header pills). Scaled
text goes through `csFont` / `csMono`.

**Larger text comes first.** Legibility has priority over fixed dimensions:
chrome, padding and controls keep their size only while the larger text still
fits. Where it would be clipped or crowded, the layout adapts — the control
grows, the text wraps, the row gets taller. Enlarged text is never cut off to
preserve a dimension.

Long text: Polish runs longer than English — let text wrap or truncate (paths
and repository names in the middle); never fix widths. Capsules never wrap; the
title beside them truncates first. Uppercase only through a text style, never
typed.

## Spacing and shape

Source: `CSSpace`, `CSRadius` in `Tokens.swift`; `SettingsScale` for Settings.

Spacing scale (`CSSpace`): `xxs` 4 · `xs` 6 · `sm` 8 · `control` 9 · `md` 12 ·
`card` 14 · `lg` 20 · `section` 24 · `xl` 28 · `page` 32. `previewInset` 44 is
hit geometry, not padding. Screens cluster onto this scale; they do not invent
7, 11 or 15.

| Rhythm (Settings)                  | Token             |
| ---------------------------------- | ----------------- |
| card padding, row inset horizontal | `CSSpace.md`      |
| row inset vertical                 | `CSSpace.control` |
| between rows in a card             | `CSSpace.sm`      |
| section title → card               | `CSSpace.xs`      |
| between sections                   | `CSSpace.lg`      |
| page margin                        | `CSSpace.section` |

Radii (`CSRadius`): `chip` 8 (chips, actions, default focus) · `input` 8
(fields, code, callouts, tables) · `card` 12 · `composer` 12 · `window` 22
(overlay, tray menu). Pills and status badges are capsules.

Lines are thin: 1 px for separators and edges, down to one physical pixel
for the focus outline and the action edge. That is the default weight, not a
limit. An edge that carries meaning — focus above all — must be clearly
visible, and gets heavier where it is not, always with Increase Contrast.
The whole chip is the hit target, not just its label.

## Motion

Source: `macos/Codescribe/DesignSystem/Motion.swift`.

Motion says only "something is live". At rest, everything stands still.

Tempos (`CSMotion.Tempo`): `hover` 0.18 s · `enter` 0.35 s · `lampPulse` 1.2 s
· `processingArc` 1.2 s · `pulse` 2.4 s · `ripple` 2.5 s.

| Animation            | Value                            | Where                                              |
| -------------------- | -------------------------------- | -------------------------------------------------- |
| `CSMotion.ripple`    | ease-out 2.5 s, repeating        | ring around a live status dot, the microphone ring |
| `CSMotion.softpulse` | ease-in-out 2.4 s, autoreversing | live status dot                                    |
| `CSMotion.eq`        | per-bar duration, autoreversing  | waveform bars while listening                      |
| `CSMotion.floatIn`   | ease-out 0.35 s                  | appearing elements                                 |
| `CSMotion.blink`     | linear 1 s, autoreversing        | caret while an Agent turn streams                  |
| activity dash        | 0.6 s on/off                     | the dash at the end of dictated text               |
| lamp pulse           | 1.2 s                            | hands-free recording only                          |
| processing arc       | one turn per 1.2 s               | lamp while transcribing                            |

Rules: a repeating animation lives only in the active state, and the view
carrying it leaves the tree at rest (`StatusPill` vs `StaticStatusPill`) —
cancelling in place once burned 30–100 % CPU. Never change a tempo without
checking overlay heat. Reduce Motion: no ripples or pulses, clock-driven lamps
pause; a static state stays readable through glyph or dot plus word.

## Controls and states

Source: `macos/Codescribe/DesignSystem/Components.swift`.

- **Row and card actions** (Copy text, Open in Lab): native small bordered
  buttons, no brand colour, no custom face.
- **Flow actions** (wizard Back / Skip / Continue, model download):
  `csAction()`, at most one `csAction(prominent: true)` per view; only it
  wears the accent. A view that needs no primary action has none — do not add
  prominence to satisfy the rule.
- **Choice:** `csChoice(selected:)`. **Link in prose:** `csLink()`.
- **Switches:** the small macOS switch in the accent, labelled by its row.
  Multi-select lists: native checkbox.
- **Progress:** `CSProgressBar` for known progress; the native spinner for
  unknown progress.
- **Focus:** `csFocusOutline()` — a thin outline in the accent, following
  the control's shape, only for keyboard navigation in the active window
  (`CSFocusPolicy`). It must be clearly visible; see
  [Spacing and shape](#spacing-and-shape) for its weight. Keyboard focus
  behaves as macOS does — which controls take focus on a click and on Tab,
  Full Keyboard Access included — with no rule of our own on top. Never
  disable the focus effect.
- **Hover on message actions** changes only the text colour (secondary →
  primary), no fill.
- **Tooltips and names:** a button with a clear text label may go without a
  tooltip; an icon-only or ambiguous control has one. Every action has a name
  for VoiceOver, whatever it looks like.
- **State:** the glyph is the whole signal — a thin check (good), a warning
  sign, an error sign, an empty circle (saved, untested). The line beside it
  is plain secondary text. `StatusPill` is for live state only; `CSStatusBadge`
  for settled state.

## Iconography

Source: `macos/Codescribe/DesignSystem/CSIcon.swift`.

- **SF Symbols through `CSIcon` roles:** a screen names the role
  (`CSIconView(icon: .copy, …)`), never the raw symbol, so a glyph changes in
  one place. Colour follows meaning: the accent for the "Current" chevron, red
  for blocked or failed, the check in secondary text, decoration in secondary
  or tertiary. A raw `Image(systemName:)` call moves to a role
  when its file is touched.
- **Other glyphs need consent.** A character that is not an SF Symbol is a
  departure: it must be legible at its size in both appearances and carry a
  VoiceOver name, and it needs the consent of Monika or Maciej.
- The transcription control is the SF Symbol `note.text`, selected neutrally
  like the pin.
- No emoji in the interface; no custom icon font.

## Wordmark and mark

### Wordmark

Source: `Wordmark` in `Components.swift`; the name comes from
`macos/Codescribe/AppBranding.swift`, its one owner.

- The word alone, **`x9bus`**, lowercase, as [`NAMING.md`](NAMING.md) spells
  it: system face, bold, tracking −0.3, primary text. Default size 15; tray
  menu 14; window headers and the wizard 16; the overlay passes its own size.
  One per surface.
- A surface that needs a control before the word hands in its own view; the
  overlay hands in its close dot. `showsWord: false` draws only that view —
  the mini overlay puts its channel counter there.
- Never translated, coloured, set in mono, capitalised or made clickable.

### Mark

The mark reads **x9**: a lowercase x beside a 9
drawn as a speech bubble, the bubble's tail being the tail of the digit. Nine
is the number of channels.

- **One ink.** The default mark has no colour: light on the dark plate, dark on
  the light plate.
- **Kept variant:** the bubble-9 in the system indigo, the x in the default
  ink, on either plate. It is an alternative, not the default.
- **Never terracotta** (see [Terracotta](#terracotta--the-dictation-colour)).
- **App icon:** the mark on a rounded plate on the macOS icon grid (an
  824 px plate on a 1024 px canvas), in the ten sizes the asset catalog asks
  for.
- **Menu bar:** a one-ink template image; macOS tints it.
- The brand yields to content: the mark appears on the app icon, the menu bar,
  the website and documents, not inside windows.

### Mark files

Vector sources live in `assets/brand/`; every raster below is rendered from
them. Change the source first, then re-render.

| File                                                       | What it is                                                                     |
| ---------------------------------------------------------- | ------------------------------------------------------------------------------ |
| `assets/brand/x9bus-mark.svg`                              | the mark alone, `currentColor`                                                 |
| `assets/brand/x9bus-lockup.svg`                            | mark and word side by side, `currentColor`; the word is outlined Space Grotesk |
| `assets/brand/x9bus-app-icon-dark.svg`, `…-light.svg`      | the default icon on the dark and the light plate                               |
| `assets/brand/x9bus-app-icon-*-indigo.svg`                 | the kept indigo variant on either plate                                        |
| `assets/brand/x9bus-menubar-template.svg`                  | the menu-bar template on an 18 pt canvas                                       |
| `macos/Codescribe/Assets.xcassets/X9busAppIcon.appiconset` | the app icon, dark plate, ten sizes                                            |
| `macos/Codescribe/Assets.xcassets/MenuBarIcon.imageset`    | the menu-bar template at 18, 36 and 54 px                                      |
| `assets/icon.png`, `assets/AppIcon.icns`                   | the app icon at 1024 px and as an icon file                                    |
| `assets/logo.png`, `assets/logo-on-light.png`              | the mark alone: light ink for dark grounds, dark ink for light grounds         |
| `site/public/icon.png`                                     | the website favicon                                                            |

- **Plates and inks:** dark plate `#171717` with ink `#f4f2ec`; the light
  plate swaps the two. Indigo is the system indigo for that appearance.
- **Small sizes are drawn larger.** At 16 and 32 px the mark is enlarged on the
  plate and its strokes thickened; at 16 px the bubble's tail no longer
  resolves and the mark reads as x beside a dot.
- **Clear space** around the mark or the lockup: the height of the mark's x.

## Imagery

Use real product renders only. Every image shows the product as it looks now:
the current name, mark, palette and interface.

## Bus markers

Four questions, each answered in its own place with its own sign, so that no
single dot has to mean several things:

| Question                         | Answer                                                            |
| -------------------------------- | ----------------------------------------------------------------- |
| Is the agent there?              | the presence dot **before** the name, and a dimmed row            |
| Am I speaking to this agent now? | indigo on the wave, the chip's circle and the dot before the name |
| Do I have a new message from it? | a sign in primary text **after** the name or in the chip's corner |
| What happened to my message?     | receipts and words beside the message, never a dot by the name    |

This chapter says how each state looks and what it tells the user. How a
state is computed — thresholds, timing, the conditions of an acknowledgement —
belongs to the bus contract
([`OVERLAY_PRESENTATION.md`](OVERLAY_PRESENTATION.md)) and the code.

### Presence dot

On every surface with a name: `number · ● · name`; reception signs (antenna,
moon) follow the name. The list under ✦, the bus window sidebar, Intercom and
the card all read one projection. Bar chips carry no presence dot — the hover
card says it; exception: while an agent speaks, its chip shows a blinking
indigo dot just before the digit, inside its own margin, so the bar never
changes width.

| Look                         | Means                                                                                       |
| ---------------------------- | ------------------------------------------------------------------------------------------- |
| filled green                 | connected — expect a reaction                                                               |
| green with "!" inside        | stalled: connected, but not picking up a message that waits for it                          |
| "zzz" (system symbol, muted) | asleep under the moon: messages wait in its inbox                                           |
| empty ring (muted)           | disconnected: listener gone; new messages are rejected                                      |
| "?" in a circle (muted)      | no presence data                                                                            |
| filled indigo                | you are speaking to this agent now (microphone open on its channel)                         |
| blinking indigo              | the agent is speaking: its reply is being played aloud; the presence dot returns afterwards |
| antenna (indigo)             | channel 0 — everyone                                                                        |

**Moon and stall are different things.** The moon is your
choice ("Do not disturb"): the agent sleeps, messages wait. A stall is a
problem: the agent is connected, without the moon, and a message that waits
for it stays unacknowledged. Disconnected is neither: the listener is gone,
the row is dimmed and shows the empty ring.
**"zzz" appears only with the moon on**, never for a stall — everywhere: dot,
card, status glyph.

Resolution order: status unavailable → "?"; disconnected → ring; microphone
open → indigo (even without presence data); no data → "?"; moon → "zzz";
stalled → "!"; otherwise filled green. A disconnected row is dimmed — the same
state as the ring. A stall neither dims nor shows "zzz".

### New message — always primary text

| Where                           | Sign                                                                   |
| ------------------------------- | ---------------------------------------------------------------------- |
| agent chip on the bar, chip (0) | small dot in the corner                                                |
| list under ✦                    | dot at the row's end                                                   |
| bus window sidebar              | count badge                                                            |
| collapsed agent rail            | a count capsule beside the pill at its upper-right shoulder, max "99+" |
| hover card                      | line "N unread"                                                        |
| ✦ (bar and mini)                | dot on the button — only channel 0 and inbox 10                        |

Never orange, never indigo. It clears when the conversation opens in the
window; previews and the carousel do not count as read.

### Antenna and moon — two states each

| Sign    | On                                     | Off                                       |
| ------- | -------------------------------------- | ----------------------------------------- |
| antenna | visible, indigo — listens to channel 0 | struck through, muted — ignores channel 0 |
| moon    | filled, primary text — do not disturb  | outline, 45 %                             |

They always match the menu checkmarks ("Channel 0", "Do not disturb"). Antenna
off does not put the agent to sleep: it still receives direct messages. The
moon does: messages wait until it is off. A click toggles only the policy — it
never opens the conversation or touches the microphone.

### A message's fate

- ✓ — copy accepted.
- ✓✓ **Delivered** — grey, thin: the message reached the agent.
- ✓✓ **Acknowledged** — primary text, heavier stroke, plus the word: the
  agent confirmed that it received the message. The word is "Acknowledged",
  not "Read"; it says nothing about what the agent did with the message.
- Delivered and Acknowledged differ in weight and ink and by the word, never
  by colour alone.
- No sign by the name; in words under the preview: Held (countdown in the
  bubble). Dotted circle: no acknowledgement. In words: "Skipped: off channel
  0", "Could not send to the Agent".
- Shown under the bubble (sign and word) and in the sidebar row (sign;
  description on hover).
- "Sent, waiting for pickup" has no warning colour.

### Bar chips and the hover card

Channel 0 has a name: by default "Shared" (PL "Wspólny", short "Wsp."); the
user renames it in Settings › Shortcuts › "Fn and Agent channels". The name
stands under or beside 0 on the bar, on row 0 of the ✦ list and in
conversation headers ("0 · Shared").

Chip (0) is always first. Names keep the spelling from the attachment. The
hover card names the agent with its provider, its presence ("Online" /
"Inactive" / "No data", "· Not reading" when stalled), channel 0, "N unread"
when any, and the shortcut with a keyboard glyph. The card never speaks of a
message's fate. VoiceOver reads the same facts.

## Interface language

[`LOCALIZATION.md`](LOCALIZATION.md) owns the mechanics; this section owns the
voice.

**Tone: literal, short, calm.** The interface says what is true now and what
you can do about it. It does not sell, joke, or explain the implementation.
English is the source key; Polish ships in the same cut.

- Keep only copy that helps someone act, understand a state or decide. Keep
  limits, consequences, actionable errors and accessibility text; drop repeated
  explanations, implementation details and future plans.
- Sentence case everywhere (buttons, menus, rows, titles). Uppercase only from
  a style (the eyebrow).
- One question per wizard step, at most one sentence of explanation;
  diagnostics live in Settings › Agent.
- `·` joins meta ("worked · 2.1s", "Show earlier · 12 turns"); `›` writes a
  path ("Settings › Agent › AI models").
- Every colour in tooltips and VoiceOver has a name ("Yellow — Silence. Capture
  is live, but nothing has reached speaking level for over a second.").
- No emoji. Glyphs are SF Symbols; any other character needs consent (see
  [Iconography](#iconography)).
- Never translate: the wordmark, symbols, keys (⌘, Fn), paths, URLs, model and
  provider identifiers, proper names (x9bus, Whisper, Claude Code, Codex).
- Every string is localized where it is written. Logs, diagnostics, machine
  contracts, prompts sent to models, user and model content, and CLI output are
  never localized.
- The x9bus Agent takes a capital A; generic "agent", "AI agent" stay
  lowercase. An account the Agent uses is an **Agent account** / **Konto
  Agenta**.

### Reasoning level

Translate it like any setting: a level is a setting, not an identifier, so the
interface shows it in the app's language. Only model names stay verbatim.

- Setting name: "Reasoning level" / "Poziom rozumowania". Values: None / Brak
  (`none`), Minimal / Minimalny (`minimal`), Low / Niski (`low`), Medium /
  Średni (`medium`), High / Wysoki (`high`), Very high / Bardzo wysoki
  (`xhigh`). A new provider level gets its Polish name in the same cut (`max` →
  Maksymalny). "Model default" is unchanged.
- One sentence above the list on cost: a higher level is more thorough, but
  slower and more expensive.
- The API value (`high`) appears only where it is typed: the `/effort` chat
  command; its hints show the translated name with the value to type as a
  caption.

### Glossary

| Meaning                        | English                      | Polish                                   |
| ------------------------------ | ---------------------------- | ---------------------------------------- |
| basic operating mode           | Basic mode                   | Tryb podstawowy                          |
| Agent operating mode           | Agent mode                   | Tryb agentowy                            |
| Mode row value (License)       | Basic / Agent                | Podstawowy / Agentowy                    |
| lifetime agent offer           | Agent · one-time purchase    | Agent · zakup jednorazowy                |
| converting audio to text       | transcription                | transkrypcja                             |
| the resulting text             | transcript                   | transkrypt                               |
| the command                    | Transcribe                   | Transkrybuj                              |
| the Agent window's stored chat | conversation                 | rozmowa (feminine: "Usunąć tę rozmowę?") |
| account used by the Agent      | Agent account                | Konto Agenta                             |
| conversation width             | Standard / Wide / Full width | Standardowa / Szeroka / Pełna szerokość  |
| channel 0 (default name)       | Shared                       | Wspólny (short "Wsp.")                   |

- Never "Unlicensed" / "Bez licencji" for Basic mode, never "Agentic" for
  Agent mode. In Polish the mode is never "Agent" — that word names the offer.
- "recording", "dictation", "speech" are not umbrella names for transcription.
  An audio file is a recording ("nagranie"), never a transcript. "chat" stays
  the name of the mode ("Voice chat"); "session" stays reserved for dictation,
  the app session and bus agent sessions.
- Code identifiers (`threadID`, `ThreadRail`) are not renamed by display
  decisions.

## Website

The canonical domain is `x9bus.app` ([`NAMING.md`](NAMING.md)). The site is
**dark only** and has its own tokens (`site/src/styles/tokens.css`, shared with
Voice Lab). Marketing may carry the brand more strongly than the app; nothing
here transfers to the app.

- **Type:** Space Grotesk for everything; JetBrains Mono for eyebrows, meta and
  console labels. Self-hosted with latin-ext (Polish diacritics). Every style
  sets an explicit line height, so the font swap never shifts layout.
- **Buttons:** the primary button's label is dark on its fill, never white.
  Site buttons are never used in the app.
- **Accessibility:** a visible focus outline with an offset; a skip link
  appears on focus; `prefers-reduced-motion` stops every loop and reveals
  elements at once.
- **Copy:** describes user actions and setup requirements. It never turns a
  source invariant, a single demo or a delivery acknowledgement into an
  accuracy, latency, privacy or completion guarantee.

## Using this system

The app is native SwiftUI: build with `CSColor`, `CSFont`, `CSSpace`,
`CSRadius`, `CSAlpha`, `CSMotion` and the components named here, never with
hex values or invented spacing. `DesignGallery.swift` shows the tokens and
components in the running app.
