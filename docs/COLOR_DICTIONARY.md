# x9bus — colour dictionary

**Status:** x9bus semantic rules; colour sample layer and AppKit readings supplemented 2026-11-14. Implementation discrepancies and undetermined target values remain explicit; render measurements are indicated separately.

The dictionary defines the **meaning of colours**, their use and how tokens are assigned. It is not a code audit, a decision history or a catalogue of proposals. It applies alongside `docs/DESIGN_SYSTEM.md`. Current code symbol names should be mapped to roles, rather than treated as justification for retaining the old Codescribe colour scheme.

## 1. Model

| Level             | Definition                                                                                             | Example                               | Who decides                                         |
| ----------------- | ------------------------------------------------------------------------------------------------------ | ------------------------------------- | --------------------------------------------------- |
| **Role**          | Information conveyed to the user                                                                       | `presence.available`                  | Monika / Maciej — product and DS rules              |
| **Token**         | A named reference point in code; an adaptive token points to a pair of values for two themes           | `chromeAccent`, `terracottaLight`     | Implementation within the approved role and DS      |
| **Colour sample** | One specific custom value; a system colour is a dynamic source, its reading depends on the environment | `terakota-42` / `systemGreen` reading | Custom: DS; system: macOS and user settings         |
| **Family**        | Classification of a hue, not permission to use it                                                      | indigo, terracotta, neutrals          | Measurement description; does not confer a new role |

**Flow:** role → token → value in a specific theme/surface. The same state may have different forms of representation, but cannot be assigned arbitrary colours. Membership of a family alone does not give a colour sample a role. In documentation and tasks we use the name of the role or token, not just the family name.

An adaptive token is a pair of values: e.g. `terracottaLight` = `terakota-42` in the light theme and `terakota-82` in the dark theme. The pair can also point to the same colour. A system token remains dependent on macOS, the accent setting and accessibility settings; a measured pair does not turn it into fixed HEX values.

**Custom colour sample ID:** `rodzina-LL`, where LL is OKLCH L × 100 rounded to the nearest integer; neutrals: `n-<odcień>-LL`, where the hue is written as `cieply`, `chlodny` or `czysty`. We do not assign IDs to readings of system colours or to the results of recipes dependent on them. We do not add descriptive names to colour samples. The same colour sample may serve two approved roles if shape and location distinguish them; this does not override the usage boundaries in §2, including the neutrality of message acknowledgements.

Colour cannot be the sole carrier of state. It is supported by shape, icon, text or position. We do not add exceptions or new meanings based on a component's current appearance.

## 2. Canonical colour rules

| Meaning                                                                      | Colour / source                                                            | Usage boundaries                                                                                                                                                                                                                                                                                                                                                   |
| ---------------------------------------------------------------------------- | -------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| **Choice, selection, focus**                                                 | `chromeAccent` = the accent set in macOS                                   | **One approach** for both native and custom controls, including the selected conversation on the bus. Backgrounds and outlines may use an appropriate alpha of the same accent. We do not add any new colour or token (2026-11-14).                                                                                                                                |
| **Voice communication with an agent / agents**                               | **one indigo**, shared token `agentIndigo`                                 | **Indigo in both directions**: when the user speaks to the agent and when the agent speaks to the user (2026-11-14). One colour for the corresponding indicators, icons and waveform; no separate shades of purple for these representations. The current distinction between directions remains. It does not automatically colour everything related to an agent. |
| **Dictation**                                                                | **terracotta**, token `dictationTerracotta`                                | Only signals and elements of the dictation function, including the microphone in the composer: the colour defines the input mode, not the later destination of the text (2026-11-14). It is not the colour of the brand, selection, links or warnings.                                                                                                             |
| **Recording in progress during dictation**                                   | custom red `indicatorRecording` / Rust `Recording` (#FF3B30)               | The red recording dot applies to dictation. When recording to an agent, the dot has the agent colour (indigo). The custom Rust red remains a deliberate colour exception; this does not waive contrast requirements (2026-11-14).                                                                                                                                  |
| **Agent active / available**                                                 | system **`NSColor.systemGreen`** (SwiftUI: `Color(nsColor: .systemGreen)`) | Green presence dot. **One system green**, no custom green palette. It does not mean “acknowledged” or general service readiness.                                                                                                                                                                                                                                   |
| **Silence during recording**                                                 | system yellow `indicatorSilence`                                           | **Only** silence detected during active recording; not a warning, not microphone calibration.                                                                                                                                                                                                                                                                      |
| **Technical warning / degradation**                                          | system orange, token `statusWarning`, + triangle and text                  | The function still works, but less well or requires attention. Do not use silence yellow or terracotta.                                                                                                                                                                                                                                                            |
| **Processing in progress**                                                   | system orange, token `statusProcessing`                                    | A separate role from warning, despite the same colour. Form: motion or spinner for processing, triangle for warning (2026-11-14).                                                                                                                                                                                                                                  |
| **Error / blockage / destructive action**                                    | system red or approved error token                                         | The function cannot perform its task. Missing required calibration that blocks transcription is an error, although recording itself may continue. Shape and content distinguish an error from a recording signal.                                                                                                                                                  |
| **Message acknowledgements: sent / delivered / acknowledged (Acknowledged)** | neutral foreground / secondary colour appropriate to the text hierarchy    | ✓ and ✓✓ remain neutral; **no indigo, green or terracotta** regardless of delivery stage.                                                                                                                                                                                                                                                                          |
| **Shortcut gesture recognised in a test**                                    | system `NSColor.systemGreen`                                               | Only a positive result of a gesture test in Settings; it is not a general “success = green” rule.                                                                                                                                                                                                                                                                  |
| **Text, neutral states, inactive elements**                                  | system text colours and neutral UI tokens                                  | Do not use a status colour without an assigned role.                                                                                                                                                                                                                                                                                                               |

**Indigo / terracotta boundary (2026-11-14):** the colour depends on the method of communication, not the message recipient. Voice conversation with an agent is indigo; dictation, including in the composer of a conversation with an agent, is terracotta.

There is **no** olive or any of its variants in the canonical x9bus palette as a colour for presence, message read status, OK status or headings. Nor do we bring back several historical purples under new names.

## 3. Roles in the interface

Readings in the new columns show **current code / AppKit values**, not a change to the rules in §2. Light = `.aqua`, dark = `.darkAqua`, Increase Contrast OFF; HC variants and method in §5.3. System HEX is always read together with the source name and alpha. For neutral roles, the column indicates the text hierarchy level, not one mandatory colour for all surfaces.

| Role                                            | Meaning and representation                                                                                                                    | Colour / token                                                                                                                                                         | Light colour sample / reading                                                                                                                                                                         | Dark colour sample / reading                      |
| ----------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------- |
| `interaction.selected`                          | Selected conversation, option, step or custom control                                                                                         | `chromeAccent`; native and custom elements respect the macOS accent                                                                                                    | `#F7821B`; user accent reading during measurement; bus: discrepancy in §4                                                                                                                             | `#F7821B`; user accent reading during measurement |
| `interaction.focus`                             | Keyboard / control focus                                                                                                                      | `chromeAccent` and native focus handling                                                                                                                               | `#F7821B`; user accent reading during measurement                                                                                                                                                     | `#F7821B`; user accent reading during measurement |
| `voice.agent`                                   | Voice communication with an agent in both directions: user speaks to agent, agent speaks to user (icon, waveform, indicator, dot beside name) | `agentIndigo` — **one colour value**                                                                                                                                   | `#6155F5`; Swift today; shared target token and Rust: §4                                                                                                                                              | `#6D7CFF`                                         |
| `voice.dictation`                               | Dictation mode; corresponding icons, waveform and microphone ring, including the microphone in the composer                                   | `dictationTerracotta`                                                                                                                                                  | `terakota-67` / Overlay `terakota-42`                                                                                                                                                                 | `terakota-67` / Overlay `terakota-82`             |
| `recording.silence`                             | Silence detected during an ongoing recording                                                                                                  | `indicatorSilence` — yellow                                                                                                                                            | `#FFCC00`                                                                                                                                                                                             | `#FFD600`                                         |
| `recording.active`                              | Recording in progress during dictation: red dot (cursor, menu bar). When recording to an agent, the dot has the colour `voice.agent`          | Custom red `indicatorRecording` / Rust `Recording`; deliberate exception, contrast threshold applies (§6); do not equate with `voice.dictation` or `recording.silence` | `czerwien-65` `#FF3B30`; custom value; cursor / menu bar                                                                                                                                              | `czerwien-65` `#FF3B30`                           |
| `presence.available`                            | Agent active / available; **solid green dot beside the name**                                                                                 | `systemGreen`                                                                                                                                                          | `#34C759`                                                                                                                                                                                             | `#30D158`                                         |
| `gesture.test.recognized`                       | Gesture correctly recognised during a test in Settings                                                                                        | `systemGreen`                                                                                                                                                          | `#34C759`                                                                                                                                                                                             | `#30D158`                                         |
| `presence.stalled`                              | Agent is present but has not read for a long time                                                                                             | Neutral `minus.circle`; no green exclamation-mark dot                                                                                                                  | `#000000` α 0.4980; code: mutedText, OverlayChannelStatusView.swift:3805                                                                                                                              | `#FFFFFF` α 0.5490                                |
| `presence.sleeping`                             | Agent sleeping                                                                                                                                | neutral moon glyph / `zzz`                                                                                                                                             | `#000000` α 0.4980; code: mutedText                                                                                                                                                                   | `#FFFFFF` α 0.5490                                |
| `presence.disconnected`                         | No connection or listener                                                                                                                     | neutral unavailability symbol and/or dimming                                                                                                                           | `#000000` α 0.4980; code: mutedText                                                                                                                                                                   | `#FFFFFF` α 0.5490                                |
| `presence.unknown`                              | State undetermined                                                                                                                            | neutral `?` symbol                                                                                                                                                     | `#000000` α 0.4980; code: mutedText                                                                                                                                                                   | `#FFFFFF` α 0.5490                                |
| `attention.unread`                              | New, unread message                                                                                                                           | neutral foreground colour; distinguished by position and shape                                                                                                         | `#000000` α 0.8471                                                                                                                                                                                    | `#FFFFFF` α 0.8471                                |
| `message.delivery.sent`                         | Sent                                                                                                                                          | neutral ✓ symbol; no semantic colours                                                                                                                                  | `#000000` α 0.8471 / `#000000` α 0.4980; roster: primaryText (`OverlayChannelStatusView.swift:3906`); footer: mutedText, acknowledged → primaryText (`OverlayConversationView.swift:1172–1174, 1478`) | `#FFFFFF` α 0.8471 / `#FFFFFF` α 0.5490           |
| `message.delivery.delivered`                    | Delivered                                                                                                                                     | neutral ✓✓ symbol; no semantic colours                                                                                                                                 | `#000000` α 0.8471 / `#000000` α 0.4980; roster: primaryText (`OverlayChannelStatusView.swift:3906`); footer: mutedText, acknowledged → primaryText (`OverlayConversationView.swift:1172–1174, 1478`) | `#FFFFFF` α 0.8471 / `#FFFFFF` α 0.5490           |
| `message.delivery.acknowledged`                 | Acknowledged (Acknowledged): agent acknowledged receipt                                                                                       | **neutral ✓✓ symbol + neutral text/state**; no indigo, green or other status colours                                                                                   | `#000000` α 0.8471 / `#000000` α 0.4980; roster: primaryText (`OverlayChannelStatusView.swift:3906`); footer: mutedText, acknowledged → primaryText (`OverlayConversationView.swift:1172–1174, 1478`) | `#FFFFFF` α 0.8471 / `#FFFFFF` α 0.5490           |
| `status.warning`                                | Function works with limitations or requires attention, but is not blocked                                                                     | `statusWarning` — system orange + triangle + description; menu bar: monochrome symbol                                                                                  | `#FF8D28`                                                                                                                                                                                             | `#FF9230`                                         |
| `status.error`                                  | Error or blockage of a function, e.g. missing calibration preventing transcription                                                            | system red / error token + description; menu bar: monochrome symbol                                                                                                    | `#FF383C`                                                                                                                                                                                             | `#FF4245`                                         |
| `status.processing`                             | Processing in progress; form: motion or spinner                                                                                               | `statusProcessing` — system orange; role separate from `status.warning`; not the silence colour                                                                        | `#FF8D28`                                                                                                                                                                                             | `#FF9230`                                         |
| `status.ready`                                  | Readiness of a function or service                                                                                                            | neutral or native control state; **do not create a second “OK” green**                                                                                                 | `#000000` α 0.4980; modeReady = secondaryInk                                                                                                                                                          | `#FFFFFF` α 0.5490                                |
| `transcript.uncertain`                          | Uncertain word                                                                                                                                | emphasis in the context of transcript text, not a general warning indicator                                                                                            | `#FF8D28`; current code; colour sample not approved                                                                                                                                                   | `#FF9230`                                         |
| `transcript.lexicon`                            | Word changed by the lexicon                                                                                                                   | separate, described lexicon marker                                                                                                                                     | `#000000` α 0.8471; underlined                                                                                                                                                                        | `#FFFFFF` α 0.8471                                |
| `text.primary` / `text.body` / `text.secondary` | Text hierarchy                                                                                                                                | adaptive macOS text colours or neutral tokens                                                                                                                          | `#000000` α 0.8471; secondary `#000000` α 0.4980                                                                                                                                                      | `#FFFFFF` α 0.8471; secondary `#FFFFFF` α 0.5490  |
| `decoration`                                    | Non-essential lines and decorations                                                                                                           | neutral secondary colours; do not pass them off as text or statuses                                                                                                    | `#000000` α 0.2588; textFaint; separator separately in §5                                                                                                                                             | `#FFFFFF` α 0.2471                                |

### Consistency of messages about transcription problems

**Severity is determined by the effect on the function, not the display location:**

- **Error (red):** the function is blocked. If recording continues but no transcript will be produced because required calibration is missing, this is a transcription error, not a recording error.
- **Warning (orange):** the function works, but to a limited extent or requires attention, e.g. when input is too quiet or live transcription is delayed.

**One source of truth:** for each refusal code, `AdmissionRefusalCopy` defines both severity and message text as separate data. Overlay, the tray menu and the Settings health footer (`SettingsHealthFooter`) use the same classification; text may be shorter depending on the surface, but cannot change the meaning of the problem. When transcription is blocked, the message refers to **transcription / required calibration**, and does not suggest that recording is broken. Short Settings message: “Transcription needs setup” (instead of “Recording needs setup”).

**Presentation exception:** the warning symbol in the macOS menu bar remains monochrome in line with system convention, regardless of whether the reported problem is an error or a warning. Severity still follows from the same blocking code; the triangle communicates a problem through shape, not colour.

**Presence and message delivery are two different things.** The green dot indicates an active agent. ✓, ✓✓ and “Acknowledged” indicate the message lifecycle, not the agent's presence. **All acknowledgement stages remain neutral**, including “Acknowledged”; we do not distinguish them with the agent colour or presence green. Bar chips do not have to duplicate the presence dot. No agent may interpret colours by family (“take some green”, “some purple”).

### Voice communication with an agent — implementation status

**Decision (2026-11-14):** indigo in both directions; the current state is good and works. We are not designing a distinction between directions through form now. A static equivalent is needed for Reduce Motion; we are not inventing a specific symbol without checking the current UI.

Description of the code (`vetcoders/x9bus` `main` @ `76ae4127`), not new behaviour.

- **User speaks to the agent** (recording in agent mode). Overlay: steady light in `CSPalette.assistive`; waveform, chip and bar stop in `CSColor.modeAgent` (`OverlayTakeMode.color`); solid dot beside the agent's name in `agentAccent` (`OverlayChannelStatusView.swift:3801`). The menu bar and dot beside the cursor show the **user's** voice (`CursorVoice`, Silero; `app/presentation/emitter.rs:88`): speaking → agent colour; pause → white dot with agent-coloured outline; words owed → agent colour, pulsing (`TrayStatusStore.swift:356–380`, `app/os/hold_badge.rs:219–230`). In agent mode, detected silence is not indicated in yellow — the agent colour takes precedence (`OverlayRecordingLight.swift:47`).
- **Agent speaks** (response playback). Overlay only: dot beside the agent's name flashes in `agentAccent` (0,6 s: 100 % / 35 %; `OverlayChannelStatusView.swift:3782, 3827`); in channel controls, speaker glyph `speaker.wave.3.fill` with `variableColor` animation, VoiceOver label “Speaking” (`:651, 672, 723–726`). The menu bar and cursor do not show agent speech.

| Distinction                                   | Beyond colour                     | Reduce Motion                                            |
| --------------------------------------------- | --------------------------------- | -------------------------------------------------------- |
| user speaks / agent speaks — dot beside name  | flashing only                     | flashing stopped at 100 % → **states indistinguishable** |
| user speaks / agent speaks — channel controls | microphone vs speaker glyph       | animations disabled, glyphs remain → distinguishable     |
| words owed — menu bar                         | pulsing (opacity 0,4–1,0, ~1,3 s) | **not supported**, continues pulsing (`App.swift:1275`)  |
| agent mode / words owed — cursor (Rust)       | pulsing, glow, diameter ×1,2      | **not supported** (`hold_badge.rs:197–209`)              |

## 4. Tokens and integration points

Below are the **target roles** and existing code locations that require mapping. This is not a list of colours considered correct simply because they already appear in the code.

| Target token / source                           | Light theme                                                                            | Dark theme                                                                             | Use                                                                                                                       |
| ----------------------------------------------- | -------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------- |
| `chromeAccent` → `NSColor.controlAccentColor`   | system                                                                                 | system                                                                                 | all selections and focus                                                                                                  |
| `agentIndigo`                                   | **same colour — target value undetermined; Swift today `systemIndigo`, readings §5.3** | **same colour — target value undetermined; Swift today `systemIndigo`, readings §5.3** | voice communication with agents in both directions; intended to replace historical `assistive*` and Rust agent indicators |
| `dictationTerracotta`                           | today `terakota-67`; label `terakota-42`                                               | today `terakota-67`; label `terakota-82`                                               | dictation only, including the microphone in the composer; mapping of existing `terracotta*` by role                       |
| `recordingActive`                               | custom #FF3B30                                                                         | custom #FF3B30                                                                         | red recording dot during dictation; deliberate exception, contrast threshold §6                                           |
| `presenceAvailable` → `NSColor.systemGreen`     | system                                                                                 | system                                                                                 | green dot for an active agent; replaces historical `oliveStatus`                                                          |
| `gestureTestRecognized` → `NSColor.systemGreen` | system                                                                                 | system                                                                                 | positive gesture test result in Settings                                                                                  |
| `messageDelivery` → neutral system colours      | system / neutral                                                                       | system / neutral                                                                       | ✓, ✓✓ and “Acknowledged” — without indigo or green                                                                        |
| `indicatorSilence`                              | system yellow                                                                          | system yellow                                                                          | silence during recording only                                                                                             |
| `statusWarning`                                 | system orange                                                                          | system orange                                                                          | warnings and degradation without blocking a function, sign: triangle; not yellow                                          |
| `statusProcessing`                              | system orange                                                                          | system orange                                                                          | processing in progress, form: motion or spinner; a role distinct from `statusWarning`                                     |
| `menuBarWarning`                                | system template icon colour                                                            | system template icon colour                                                            | monochromatic warning symbol regardless of severity; independent of the base mark                                         |
| `statusError`                                   | system red / token to be specified                                                     | system red / token to be specified                                                     | errors and blocks, including transcription blocked by missing required calibration                                        |
| `textPrimary` / `textBody` / `textSecondary`    | system / neutral                                                                       | system / neutral                                                                       | text                                                                                                                      |
| `surface` / `border`                            | system / neutral                                                                       | system / neutral                                                                       | backgrounds and borders                                                                                                   |
| `transcriptUncertain`                           | today `systemOrange` (§5.3); not approved                                              | today `systemOrange` (§5.3); not approved                                              | uncertainty in transcription                                                                                              |
| `transcriptLexicon`                             | `labelColor` (§5.3) + underline                                                        | `labelColor` (§5.3) + underline                                                        | lexicon marker                                                                                                            |

**The target names in this table are dictionary contracts, not a declaration that they already exist as Swift symbols.** The implementation should map the current `CSColor` / `CSPalette` / `OverlayAppearancePalette`, Rust indicators and CSS to the canonical role. Do not create separate, competing palettes for Overlay or different “versions of indigo” for individual surfaces.

### Existing symbols and target names

The left column contains **target dictionary names — they do not exist in code**, unless marked “exists”. The right-hand part contains actual symbols on `main` @ `76ae4127`. This document does not change names in code.

| Target name                                  | Existing symbols (Swift / Overlay / Rust)                                                                                                                                         | Value today                                                                         | Notes                                                                |
| -------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------- | -------------------------------------------------------------------- |
| `chromeAccent` (exists)                      | `CSPalette.chromeAccent`, `CSColor.chromeAccent`                                                                                                                                  | `NSColor.controlAccentColor`                                                        | `Tokens.swift:131, 198`                                              |
| `agentIndigo`                                | `CSPalette.assistive`, `CSPalette.assistiveLight`, `CSColor.assistive`, `CSColor.assistiveLight`, `CSColor.modeAgent`; Overlay `agentAccent`; Rust `IndicatorState::Agent`        | Swift: `systemIndigo` (both symbols); Rust: RGBA (0,6; 0,2; 0,9; α 0,85) ≈ #9933E6  | two different purples — discrepancy                                  |
| `dictationTerracotta`                        | `CSPalette.terracotta`, `CSPalette.terracottaLight`, `CSColor.terracotta`, `CSColor.terracottaLight`, `CSColor.modeDictation`, `CSColor.modeRecording`; Overlay `listeningStatus` | `terracotta` = #D97757 (constant); `terracottaLight` = #862C08 light / #E9B79F dark | Overlay uses `terracottaLight` (`OverlayAppearancePalette.swift:52`) |
| `recordingActive`                            | `CSPalette.indicatorRecording`, `CSColor.indicatorRecording`; Rust `IndicatorState::Recording`                                                                                    | #FF3B30; α 0,8 at the cursor, α 1 in the menu bar (`IndicatorPalette.opaqueColor`)  | approved exception (custom value)                                    |
| `presenceAvailable`                          | `CSPalette.success`, `CSColor.success`; Overlay `successStatus`                                                                                                                   | `systemGreen`                                                                       |                                                                      |
| `gestureTestRecognized`                      | `CSColor.success` (`ShortcutsPanel.swift:818`)                                                                                                                                    | `systemGreen`                                                                       |                                                                      |
| `indicatorSilence` (exists)                  | `CSPalette.indicatorSilence`                                                                                                                                                      | `systemYellow`                                                                      | `Tokens.swift:65`                                                    |
| `statusWarning`                              | `CSPalette.amber`, `CSPalette.amberLight`, `CSColor.amber`, `CSColor.amberLight`; Overlay `processingStatus` (sic), `microphoneWarning`                                           | `systemOrange`; `microphoneWarning` is calculated                                   | Overlay names mix roles                                              |
| `statusProcessing`                           | `CSPalette.modeProcessing`, `CSPalette.modeProcessingLight`, `CSColor.modeProcessing`; Rust `IndicatorState::Processing`                                                          | `systemOrange`; Rust RGBA (1,0; 0,5; 0,0; α 0,85) ≈ #FF8000                         |                                                                      |
| `statusError`                                | `CSPalette.danger`, `CSPalette.dangerLight`, `CSColor.danger`, `CSColor.dangerLight`; Overlay `errorStatus`                                                                       | `systemRed`                                                                         |                                                                      |
| `menuBarWarning`                             | `MenuBarWarningIndicator`                                                                                                                                                         | `exclamationmark.triangle.fill` in `NSColor.labelColor`                             | `TrayStatusStore.swift:76–111`                                       |
| `messageDelivery`                            | no separate symbol                                                                                                                                                                | ✓ / ✓✓ in neutral text                                                              | no status colours for acknowledgements                               |
| `textPrimary` / `textBody` / `textSecondary` | `textHigh`, `textBody`, `textMuted`, `secondaryInk`, `textFaint`, `textTertiary`; Overlay `primaryText`, `bodyText`, `mutedText`                                                  | `labelColor`, `secondaryLabelColor`, `tertiaryLabelColor`                           |                                                                      |
| `surface` / `border`                         | `CSColor.sheet`, `surfaceRaised(_:)`, `windowCanvas`, `codeWell`, `controlFill`, `hairline(_:)`, `CSPalette.panelEdge`; Overlay `desktopBackground`, `border`                     | see “Sheet backgrounds” and “System, adaptive, calculated colours and alpha”        |                                                                      |
| `transcriptUncertain`                        | Overlay `uncertainWord`                                                                                                                                                           | `systemOrange` (from `modeProcessingLight`)                                         | colour sample not approved                                           |
| `transcriptLexicon`                          | Overlay `lexiconMarker`                                                                                                                                                           | `labelColor` + underline                                                            |                                                                      |
| — no role                                    | Rust `IndicatorState::WordsOwed`, `Refused`, `AgentQuiet`                                                                                                                         | ≈ #FF9E00 α 1,0; ≈ #737380 α 0,92; #F7F7F7 α 0,95                                   | states without a role in the dictionary                              |

### Surfaces

| Surface                      | Rule                                                                                                                                                              |
| ---------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Native macOS                 | Respects the system accent, text and materials                                                                                                                    |
| Custom SwiftUI components    | The same roles and system accent for selection                                                                                                                    |
| Bus / Overlay                | The same roles without local colour exceptions                                                                                                                    |
| Rust indicator at the cursor | Consistent semantics; the respective base colour must not arbitrarily change agent indigo or silence yellow                                                       |
| Syntax highlighting          | System green may appear as a code syntax colour, without status meaning; syntax colours do not determine status colours                                           |
| Website / marketing          | A separate surface undergoing redesign. Current olive CSS values do not belong to the application palette and do not determine its statuses or dictation colours. |

### Sheet backgrounds (`SheetShade`, `SheetShadePreference`)

Source: `macos/Codescribe/Core/AppearancePreference.swift:69–155`, `Tokens.swift:84–93`. The sheet uses custom background values; the user selects one colour sample per theme. Stored in `UserDefaults`: `codescribe.sheet_shade.dark` / `codescribe.sheet_shade.light`; missing or invalid entry → “Today”.

| Symbol                 | Label         | Theme | HEX     | Relative luminance | Contrast with black / white |
| ---------------------- | ------------- | ----- | ------- | ------------------ | --------------------------- |
| `todayLight` (default) | Today         | light | #F6F3EE | 0,899              | 18,97 / 1,11                |
| `limestone`            | Limestone     | light | #DED9D3 | 0,699              | 14,97 / 1,40                |
| `travertine`           | Travertine    | light | #D9D3CD | 0,658              | 14,15 / 1,48                |
| `nightlyLight`         | Nightly       | light | #F0F0F0 | 0,871              | 18,43 / 1,14                |
| `todayDark` (default)  | Today         | dark  | #16161C | 0,008              | 1,17 / 18,02                |
| `softGraphite`         | Soft graphite | dark  | #1B1B1D | 0,011              | 1,22 / 17,20                |
| `warmCarbon`           | Warm carbon   | dark  | #201F1E | 0,014              | 1,28 / 16,46                |
| `nightlyDark`          | Nightly       | dark  | #070707 | 0,002              | 1,04 / 20,14                |

- `CSPalette.sheet` = `adaptive(light:dark:)` from two selected colour samples, read continuously; a change takes effect in open windows.
- Contrast: light `travertine` and `limestone` have the smallest margin (the darkest of the light ones); among the dark ones `warmCarbon` is the lightest. Contrast is calculated for each colour sample, not only the default. Numbers in the table: WCAG from HEX; black and white are reference points, not application text colours.
- Overlay with transparency disabled places `desktopBackground` = sheet (`OverlayAppearancePalette.swift:47`); `microphoneWarning` is calculated against all colour samples for the theme (`:54–57`).
- Threshold tests on the sheet: `textHigh` ≥ 7,0, `textBody` ≥ 4,5, `textMuted` ≥ 3,5 (`DesignSystemAdaptiveTests.swift:127–136`). Swift tests are not run in any CI workflow.

### System, adaptive, calculated colours and alpha

| Type                     | Symbol                                        | Behaviour                                                                                                                                        | Source                                                                  |
| ------------------------ | --------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------ | ----------------------------------------------------------------------- |
| system                   | `secondaryInk` (= `textMuted`)                | `NSColor.secondaryLabelColor`; the system chooses the value and alpha for the theme and increased contrast — no single HEX                       | `Tokens.swift:98, 121, 175`                                             |
| system                   | `surfaceRaised(_:)`                           | always `NSColor.controlBackgroundColor` (opaque); alpha argument ignored                                                                         | `Tokens.swift:156–158`                                                  |
| system                   | `hairline(_:)`, `panelEdge`                   | always `NSColor.separatorColor`; argument ignored                                                                                                | `Tokens.swift:125, 162–166`                                             |
| constant                 | `terracotta`                                  | #D97757 in both themes                                                                                                                           | `Tokens.swift:55`                                                       |
| adaptive, custom         | `terracottaLight`                             | #862C08 / #E9B79F; `adaptive()` selects only the light–dark axis, increased contrast variants receive the same values                            | `Tokens.swift:42–47, 112`                                               |
| adaptive, user choice    | `sheet`                                       | two `SheetShade` colour samples                                                                                                                  | `Tokens.swift:84–93`                                                    |
| calculated               | `accentWash`                                  | light: accent in sRGB; dark: accent mixed 50 % with white; the caller chooses alpha. No uses in code.                                            | `Tokens.swift:137–145`                                                  |
| alpha on `Color.primary` | `CSAlpha.subtle` / `fill` / `line` / `stroke` | 0,03 / 0,05 / 0,08 / 0,12; result depends on the background, there is no fixed HEX                                                               | `Tokens.swift:232–240`                                                  |
| alpha on accent          | `CSAlpha.selectionWash` / `selectionStroke`   | 0,13 / 0,45 on `chromeAccent` (`csChoice`)                                                                                                       | `Tokens.swift:243–244`, `Components.swift:329, 337`                     |
| Rust → Swift             | `IndicatorPalette.opaqueColor`                | RGBA from Rust with alpha forced to 1 (menu bar); cursor draws with original alpha                                                               | `IndicatorPalette.swift:24–26`                                          |
| Overlay snapshot         | `OverlayColorToken(_:in:)`                    | colour resolved once per process in `.aqua` / `.darkAqua`; palette fields have no increased contrast variants and do not change during operation | `OverlayColorToken.swift:20–30`, `OverlayAppearancePalette.swift:42–43` |
| calculated Overlay       | `microphoneWarning`                           | `processingStatus` darkened (brightness) to 3:1 on every sheet colour sample for the theme                                                       | `OverlayAppearancePalette.swift:54–57`, `OverlayColorToken.swift:91`    |

### Overlay, menu bar and Rust indicator

**`OverlayAppearancePalette`** (`OverlayAppearancePalette.swift:47–63`):

| Field                                    | Token / source                        | Light — measurement                                          | Dark — measurement                                           | Semantic role                                             |
| ---------------------------------------- | ------------------------------------- | ------------------------------------------------------------ | ------------------------------------------------------------ | --------------------------------------------------------- |
| `desktopBackground`                      | `CSPalette.sheet`                     | `#F6F3EE`                                                    | `#16161C`                                                    | `surface`                                                 |
| `border`                                 | `CSPalette.panelEdge`                 | `#000000` α 0.1000                                           | `#FFFFFF` α 0.1200                                           | `border`                                                  |
| `primaryText` / `bodyText` / `mutedText` | `textHigh` / `textBody` / `textMuted` | `#000000` α 0.8471 / `#000000` α 0.8471 / `#000000` α 0.4980 | `#FFFFFF` α 0.8471 / `#FFFFFF` α 0.8471 / `#FFFFFF` α 0.5490 | `text*`                                                   |
| `listeningStatus`                        | `terracottaLight`                     | `#862C08`                                                    | `#E9B79F`                                                    | `voice.dictation`                                         |
| `processingStatus`                       | `amberLight`                          | `#FF8D28`                                                    | `#FF9230`                                                    | name indicates processing, value comes from warning token |
| `microphoneWarning`                      | calculated from `processingStatus`    | `#B0611C`                                                    | `#FF9230`                                                    | calibration chip icon                                     |
| `successStatus`                          | `success`                             | `#34C759`                                                    | `#30D158`                                                    | `presence.available`                                      |
| `errorStatus`                            | `dangerLight`                         | `#FF383C`                                                    | `#FF4245`                                                    | `status.error`                                            |
| `agentAccent`                            | `assistiveLight`                      | `#6155F5`                                                    | `#6D7CFF`                                                    | `voice.agent`                                             |
| `uncertainWord`                          | `modeProcessingLight`                 | `#FF8D28`                                                    | `#FF9230`                                                    | `transcript.uncertain`                                    |
| `lexiconMarker`                          | `textHigh` + underline                | `#000000` α 0.8471                                           | `#FFFFFF` α 0.8471                                           | `transcript.lexicon`                                      |
| `shadowOpacity`                          | numerical value, not a colour sample  | 0,16                                                         | 0,20                                                         | shadow; `OverlayAppearancePalette.swift:64`               |

Values: new AppKit process, Increase Contrast OFF, default sheet shades; assignment source `Screens/Overlay/OverlayAppearancePalette.swift:47–64`. `appearance` is a `.light` / `.dark` input, not a colour. `desktopBackground` with a custom preference has a different sheet colour sample (table below); the test did not read the live x9bus preference. `microphoneWarning` = light `#B0611C` (3,09–4,15:1 on all light backgrounds), dark `#FF9230` (7,37–9,02:1). When starting a new process with Increase Contrast ON: `#C55300` / `#FFA056`, respectively 3,07–4,11:1 / 8,16–9,99:1. The palette has only a light–dark axis and is static for the process; this measurement does not prove that an already running Overlay refreshes after an accessibility change. `lexiconMarker` takes `textHigh` despite the comment about secondary ink in the source.

**Menu bar** (`TrayStatusStore.swift:356–380`, `App.swift:1236–1255`). The mark is a template in the menu bar colour; an activity dot appears beside it:

| State                                                   | Dot                                                              | Role                |
| ------------------------------------------------------- | ---------------------------------------------------------------- | ------------------- |
| starting, idle, success, error, thermal, hotkeyConflict | none                                                             | —                   |
| listening — dictation                                   | `indicatorRecording` (#FF3B30)                                   | `recording.active`  |
| listening — agent, voice speaking or unobserved         | `modeAgent`                                                      | `voice.agent`       |
| listening — agent, pause                                | `indicatorAgentQuiet` (#F7F7F7) with `modeAgent` outline         | `voice.agent`       |
| listening — agent, words owed                           | `modeAgent`, pulsing                                             | `voice.agent`       |
| processing                                              | `modeProcessing`                                                 | `status.processing` |
| transcription blocked (in every state)                  | `MenuBarWarningIndicator` triangle beside the mark, `labelColor` | `menuBarWarning`    |

**Dot at the cursor (Rust).** Rust owns the palette (`app/os/hold_badge.rs:141–150`); the bridge `bridge/src/tray_status.rs:125` (`indicator_palette()`) passes it to Swift, which reads it in `IndicatorPalette.swift:11` (legend in Settings, `ShortcutsPanel.swift:335`; menu bar via `opaqueColor`, alpha = 1). These are not `CSPalette` aliases.

| Rust state   | RGBA from code         | ≈ HEX   | When and how                                                    | Relation                                                              |
| ------------ | ---------------------- | ------- | --------------------------------------------------------------- | --------------------------------------------------------------------- |
| `Recording`  | 1; 0,231; 0,188; 0,8   | #FF3B30 | Hold: steady; Toggle: pulsing                                   | `indicatorRecording` = same base without alpha                        |
| `WordsOwed`  | 1; 0,62; 0; 1          | #FF9E00 | dictation, when text cannot keep up with speech                 | different orange from `systemOrange`; no role in the dictionary       |
| `Processing` | 1; 0,5; 0; 0,85        | #FF8000 | processing, pulsing                                             | different orange from `modeProcessing` (`systemOrange`)               |
| `Agent`      | 0,6; 0,2; 0,9; 0,85    | #9933E6 | agent mode: glow, diameter ×1,2; pulses when words are owed     | different purple from `assistive` / `assistiveLight` (`systemIndigo`) |
| `AgentQuiet` | 0,97; 0,97; 0,97; 0,95 | #F7F7F7 | agent mode, pause in user's speech; outline in `Agent` colour   | not `textHigh`; `indicatorAgentQuiet` = same base without alpha       |
| `Refused`    | 0,45; 0,45; 0,5; 0,92  | #737380 | rejected chord (vacant channel digit): one-off flash with label | no role in the dictionary                                             |

Mode mapping: `app/os/hold_badge.rs:164–230` (`BadgeMode`, `voice_color`, `voice_pulses`).

### Consistency of existing code

On `main` (`76ae4127`) the application uses `CSPalette.success` / `CSColor.success` based on the system `systemGreen`; there is no custom Swift/Rust green palette. The indication in `OverlayIntercomWidget.swift` of a successful transition to an agent panel or thread uses this green **outside the approved presence and gesture test roles** — this is an implementation discrepancy to be corrected, not a new dictionary rule. The historical term “olive” in comments and guides does not mean an olive colour is present in the current application palette. Documents describing the current appearance should use the name `systemGreen`; historical records are not rewritten.

Other discrepancies between the implementation and dictionary rules (`main` @ `76ae4127`):

1. **Two agent purples.** Swift: `systemIndigo`; cursor and legend in Settings: RGBA ≈ #9933E6 α 0,85 (`hold_badge.rs:147`). Violates “one indigo”.
2. **Agent colour name.** The light says “Violet” in its tooltip and VoiceOver (`OverlayRecordingLight.swift:70`); the colour is `systemIndigo`.
3. **Neutral conversation selection in the bus:** `primaryText` fill 6 %, `secondaryInk` outline 45 % (`OverlayConversationView.swift:1277–1284`) instead of `chromeAccent`.
4. **Missing calibration as a warning.** Dictionary: error (red). Code: Overlay chip icon `microphoneWarning` (orange), tray menu row `modeProcessingLight` (orange, `TrayMenuView.swift:127`); Settings footer red (`AgentStatusSection.swift:598`) with text “Recording needs setup” (`SettingsViewModel.swift:628–652`). Severity and content do not yet come from `AdmissionRefusalCopy`.
5. **Orange roles mixed in symbols.** Warning in the tray drawn with the processing token (`modeProcessingLight`); Overlay field `processingStatus` takes its value from the warning token (`amberLight`).
6. **`ModeDot`** defaults to terracotta (`Components.swift:355`).
7. **`accentWash`** defined, unused (`Tokens.swift:137`).
8. **Rust states without a role in the dictionary:** `WordsOwed` (orange during dictation), `Refused` (grey), `AgentQuiet` (white).
9. **Additional oranges in Rust.** `Processing` ≈ #FF8000 α 0,85 instead of system orange (the processing role does not permit an additional shade); `WordsOwed` ≈ #FF9E00 is another custom orange (`hold_badge.rs:145–146`).
10. **Microphone in the bus composer in indigo.** Agent chat composer: `RippleMic` in terracotta (`ChatComponents.swift`); draft microphone in the bus composer while recording in `agentAccent` (`OverlayConversationComposer.swift:663–666`, `main` @ `a47093cc`). Decision: microphone in the composer = terracotta.

## 5. Families, samples and tokens

**We include only samples that actually belong to approved x9bus roles.** We do not copy historical palettes in full. We do not freeze system values as HEX — macOS selects them according to the environment. `agentIndigo` remains the target shared token; the `systemIndigo` measurement does not establish a new constant or approve the Rust purple. The custom `indicatorAgentQuiet` is described in the token table and in §4 as a state without an approved role; we do not add it to the role catalogue.

The shortened paths below are relative to `macos/Codescribe/`, unless `app/` or `bridge/` is specified. L/D = light/dark. Contrast for foreground colours is the min–max range against **all four backgrounds of the given theme** from §4, not just “Today”; we do not give this range for the sheet backgrounds themselves. The results concern an opaque sheet; glass and render composition remain to be measured.

### 5.1. Families present in the code

The bands are envelopes calculated from the current custom values and system readings from §5.3 (four variants). They describe these values; they are not generators of new samples. For neutrals, a very small C diminishes the significance of H.

| Family              | OKLCH band of measured values | In code                                                       |
| ------------------- | ----------------------------- | ------------------------------------------------------------- |
| Indigo              | H 274.7–281.6°; C 0.121–0.230 | `systemIndigo`; readings, without IDs                         |
| System green        | H 147.0–147.4°; C 0.161–0.208 | `systemGreen`; readings, without IDs                          |
| System yellow       | H 73.5–97.5°; C 0.121–0.182   | `systemYellow`; readings, without IDs                         |
| System orange       | H 46.0–57.1°; C 0.144–0.172   | `systemOrange`; readings, without IDs                         |
| System red          | H 22.1–25.7°; C 0.193–0.233   | `systemRed`; readings, without IDs                            |
| Terracotta          | H 38,7–46,9°; C 0,067–0,131   | `terracotta`, `terracottaLight`                               |
| Indicator red       | H 28,7°; C 0,232              | custom base `indicatorRecording`; not systemRed               |
| Warm neutrals       | H 67,7–80,7°; C 0,002–0,011   | `warmCarbon`, `todayLight`, `limestone`, `travertine`         |
| Cool neutrals       | H 285,3–286,1°; C 0,004–0,012 | `todayDark`, `softGraphite`                                   |
| Achromatic neutrals | C < 0,0000001; H undefined    | `nightlyLight`, `nightlyDark` and system text and backgrounds |

The macOS accent is the user’s choice, so it has no fixed family band; the current reading is in §5.3. The divergent custom Rust purples and oranges remain in §4 — without being included in the approved palette or assigned new semantics. `site/` does not participate in families or samples.

### 5.2. Custom samples — tables by family

#### Terracotta

| ID            | HEX       | OKLCH (L C H)       | Light contrast (min–max) | Dark contrast (min–max)  | Token·theme; file:line                               |
| ------------- | --------- | ------------------- | ------------------------ | ------------------------ | ---------------------------------------------------- |
| `terakota-67` | `#D97757` | 0.6724 0.1308 38.8° | 2.10–2.82:1              | 5.27–6.45:1              | `terracotta·L/D`; `DesignSystem/Tokens.swift:55`     |
| `terakota-42` | `#862C08` | 0.4240 0.1304 38.7° | 5.95–7.98:1              | — not used in this theme | `terracottaLight·L`; `DesignSystem/Tokens.swift:112` |
| `terakota-82` | `#E9B79F` | 0.8184 0.0669 46.9° | — not used in this theme | 9.20–11.26:1             | `terracottaLight·D`; `DesignSystem/Tokens.swift:112` |

#### Indicator red

| ID            | HEX       | OKLCH (L C H)       | Light contrast (min–max)          | Dark contrast (min–max)           | Token·theme; file:line                                                             |
| ------------- | --------- | ------------------- | --------------------------------- | --------------------------------- | ---------------------------------------------------------------------------------- |
| `czerwien-65` | `#FF3B30` | 0.6542 0.2321 28.7° | not applicable: cursor / menu bar | not applicable: cursor / menu bar | `indicatorRecording·L/D`; `DesignSystem/Tokens.swift:62; app/os/hold_badge.rs:144` |

#### Warm neutrals — sheet

| ID            | HEX       | OKLCH (L C H)       | Light contrast (min–max)         | Dark contrast (min–max)          | Token·theme; file:line                               |
| ------------- | --------- | ------------------- | -------------------------------- | -------------------------------- | ---------------------------------------------------- |
| `n-cieply-24` | `#201F1E` | 0.2400 0.0024 67.7° | — not used in this theme         | not applicable: sheet background | `warmCarbon·D`; `Core/AppearancePreference.swift:72` |
| `n-cieply-97` | `#F6F3EE` | 0.9651 0.0074 80.7° | not applicable: sheet background | — not used in this theme         | `todayLight·L`; `Core/AppearancePreference.swift:74` |
| `n-cieply-89` | `#DED9D3` | 0.8876 0.0098 72.7° | not applicable: sheet background | — not used in this theme         | `limestone·L`; `Core/AppearancePreference.swift:75`  |
| `n-cieply-87` | `#D9D3CD` | 0.8699 0.0106 67.7° | not applicable: sheet background | — not used in this theme         | `travertine·L`; `Core/AppearancePreference.swift:76` |

#### Cool neutrals — sheet

| ID             | HEX       | OKLCH (L C H)        | Light contrast (min–max) | Dark contrast (min–max)          | Token·theme; file:line                                 |
| -------------- | --------- | -------------------- | ------------------------ | -------------------------------- | ------------------------------------------------------ |
| `n-chlodny-20` | `#16161C` | 0.2029 0.0119 285.3° | — not used in this theme | not applicable: sheet background | `todayDark·D`; `Core/AppearancePreference.swift:70`    |
| `n-chlodny-22` | `#1B1B1D` | 0.2230 0.0038 286.1° | — not used in this theme | not applicable: sheet background | `softGraphite·D`; `Core/AppearancePreference.swift:71` |

#### Achromatic neutrals — sheet

| ID            | HEX       | OKLCH (L C H)   | Light contrast (min–max)         | Dark contrast (min–max)          | Token·theme; file:line                                 |
| ------------- | --------- | --------------- | -------------------------------- | -------------------------------- | ------------------------------------------------------ |
| `n-czysty-13` | `#070707` | 0.1286 0.0000 — | — not used in this theme         | not applicable: sheet background | `nightlyDark·D`; `Core/AppearancePreference.swift:73`  |
| `n-czysty-96` | `#F0F0F0` | 0.9551 0.0000 — | not applicable: sheet background | — not used in this theme         | `nightlyLight·L`; `Core/AppearancePreference.swift:77` |

`indicatorRecording` is a custom, opaque projection of the #FF3B30 base; for the cursor Rust uses α 0,8. We do not determine contrast against the sheet for the indicator. Rust creates DeviceRGB (`app/os/hold_badge.rs:1156–1160`), so its components / approximate HEX are not a measurement of sRGB pixels. The rounded `#F7F7F7` for `indicatorAgentQuiet` comes from 0,97 in each channel, not from the constant 247/255.

### 5.3. System colours — measurement of four variants

Reading on 2026-11-14 on **macOS 27.2.1 (26B131)**. L/D: `.aqua` / `.darkAqua` with Increase Contrast OFF. HC L/HC D: `.accessibilityHighContrastAqua` / `.accessibilityHighContrastDarkAqua` with **Increase Contrast enabled system-wide**. `NSWorkspace` confirmed OFF/ON and Reduce Transparency OFF. After the measurements, the Increase Contrast setting was restored to OFF. `NSApplication.shared` was initialised in both processes; the colour was materialised through `cgColor` inside `performAsCurrentDrawingAppearance`, then converted to sRGB. The table gives the RGB base approximated to 8 bits and a separate alpha; this is not the colour of the resulting pixel. Without an appended alpha, α = 1. System readings **are not assigned sample IDs**.

| AppKit source                    | L                  | D                  | HC L               | HC D               |
| -------------------------------- | ------------------ | ------------------ | ------------------ | ------------------ |
| `NSColor.systemIndigo`           | `#6155F5`          | `#6D7CFF`          | `#564ADE`          | `#A7AAFF`          |
| `NSColor.systemGreen`            | `#34C759`          | `#30D158`          | `#008932`          | `#4AD968`          |
| `NSColor.systemYellow`           | `#FFCC00`          | `#FFD600`          | `#A16A00`          | `#FEDF43`          |
| `NSColor.systemOrange`           | `#FF8D28`          | `#FF9230`          | `#C55300`          | `#FFA056`          |
| `NSColor.systemRed`              | `#FF383C`          | `#FF4245`          | `#E9152D`          | `#FF6165`          |
| `NSColor.controlAccentColor`     | `#F7821B`          | `#F7821B`          | `#BD5600`          | `#B75E10`          |
| `NSColor.labelColor`             | `#000000` α 0.8471 | `#FFFFFF` α 0.8471 | `#000000`          | `#FFFFFF`          |
| `NSColor.secondaryLabelColor`    | `#000000` α 0.4980 | `#FFFFFF` α 0.5490 | `#000000` α 0.7569 | `#FFFFFF` α 0.6980 |
| `NSColor.tertiaryLabelColor`     | `#000000` α 0.2588 | `#FFFFFF` α 0.2471 | `#000000` α 0.5569 | `#FFFFFF` α 0.4980 |
| `NSColor.separatorColor`         | `#000000` α 0.1000 | `#FFFFFF` α 0.1200 | `#000000` α 0.2000 | `#FFFFFF` α 0.2000 |
| `NSColor.windowBackgroundColor`  | `#FFFFFF`          | `#1E1E1E`          | `#FFFFFF`          | `#202020`          |
| `NSColor.textBackgroundColor`    | `#FFFFFF`          | `#1E1E1E`          | `#FFFFFF`          | `#202020`          |
| `NSColor.controlBackgroundColor` | `#FFFFFF`          | `#1E1E1E`          | `#FFFFFF`          | `#202020`          |

The current effective accent was read as the `controlAccentColor` above; we do not assign it a setting name or a fixed role for orange. With OFF `bestMatch` indicated Aqua/DarkAqua, with ON AccessibilityAqua/AccessibilityDarkAqua. On this macOS, forcing the HC name alone with the setting off was not enough to obtain HC values.

The OKLCH below describes the **RGB base before alpha**. Contrast accounts for alpha on each sheet background, by compositing sRGB channels in accordance with `OverlayColorToken.composited`. All numbers come from the float measurement, not the rounded HEX.

#### Indigo — system readings (without IDs)

| Source·variant      | HEX + alpha | Base OKLCH (L C H)   | Contrast on 4 backgrounds of the relevant theme (min–max) |
| ------------------- | ----------- | -------------------- | --------------------------------------------------------- |
| `systemIndigo`·L    | `#6155F5`   | 0.5595 0.2296 279.3° | 3.43–4.60:1                                               |
| `systemIndigo`·D    | `#6D7CFF`   | 0.6413 0.1928 274.7° | 4.68–5.73:1                                               |
| `systemIndigo`·HC L | `#564ADE`   | 0.5152 0.2158 279.3° | 4.13–5.53:1                                               |
| `systemIndigo`·HC D | `#A7AAFF`   | 0.7686 0.1210 281.6° | 7.71–9.44:1                                               |

#### Green — system readings (without IDs)

| Source·variant     | HEX + alpha | Base OKLCH (L C H)   | Contrast on 4 backgrounds of the relevant theme (min–max) |
| ------------------ | ----------- | -------------------- | --------------------------------------------------------- |
| `systemGreen`·L    | `#34C759`   | 0.7303 0.1944 147.4° | 1.50–2.01:1                                               |
| `systemGreen`·D    | `#30D158`   | 0.7556 0.2082 147.0° | 8.14–9.96:1                                               |
| `systemGreen`·HC L | `#008932`   | 0.5492 0.1614 147.4° | 3.06–4.10:1                                               |
| `systemGreen`·HC D | `#4AD968`   | 0.7839 0.1969 147.2° | 8.95–10.95:1                                              |

#### Yellow — system readings (without IDs)

| Source·variant      | HEX + alpha | Base OKLCH (L C H)  | Contrast on 4 backgrounds of the relevant theme (min–max) |
| ------------------- | ----------- | ------------------- | --------------------------------------------------------- |
| `systemYellow`·L    | `#FFCC00`   | 0.8652 0.1768 90.4° | 1.02–1.37:1                                               |
| `systemYellow`·D    | `#FFD600`   | 0.8848 0.1816 94.9° | 11.65–14.26:1                                             |
| `systemYellow`·HC L | `#A16A00`   | 0.5689 0.1209 73.5° | 3.09–4.15:1                                               |
| `systemYellow`·HC D | `#FEDF43`   | 0.9039 0.1673 97.5° | 12.42–15.20:1                                             |

#### Orange — system readings (without IDs)

| Source·variant      | HEX + alpha | Base OKLCH (L C H)  | Contrast on 4 backgrounds of the relevant theme (min–max) |
| ------------------- | ----------- | ------------------- | --------------------------------------------------------- |
| `systemOrange`·L    | `#FF8D28`   | 0.7533 0.1720 55.7° | 1.56–2.09:1                                               |
| `systemOrange`·D    | `#FF9230`   | 0.7619 0.1670 57.1° | 7.37–9.02:1                                               |
| `systemOrange`·HC L | `#C55300`   | 0.5812 0.1634 46.0° | 3.07–4.11:1                                               |
| `systemOrange`·HC D | `#FFA056`   | 0.7887 0.1439 56.5° | 8.16–9.99:1                                               |

#### Red — system readings (without IDs)

| Source·variant   | HEX + alpha | Base OKLCH (L C H)  | Contrast on 4 backgrounds of the relevant theme (min–max) |
| ---------------- | ----------- | ------------------- | --------------------------------------------------------- |
| `systemRed`·L    | `#FF383C`   | 0.6532 0.2328 25.7° | 2.41–3.23:1                                               |
| `systemRed`·D    | `#FF4245`   | 0.6620 0.2246 25.1° | 4.79–5.87:1                                               |
| `systemRed`·HC L | `#E9152D`   | 0.5938 0.2332 24.7° | 3.07–4.12:1                                               |
| `systemRed`·HC D | `#FF6165`   | 0.6982 0.1926 22.1° | 5.60–6.86:1                                               |

#### User accent — system readings (without IDs)

| Source·variant            | HEX + alpha | Base OKLCH (L C H)  | Contrast on 4 backgrounds of the relevant theme (min–max) |
| ------------------------- | ----------- | ------------------- | --------------------------------------------------------- |
| `controlAccentColor`·L    | `#F7821B`   | 0.7247 0.1741 54.0° | 1.73–2.32:1                                               |
| `controlAccentColor`·D    | `#F7821B`   | 0.7247 0.1741 54.0° | 6.40–7.83:1                                               |
| `controlAccentColor`·HC L | `#BD5600`   | 0.5732 0.1533 49.2° | 3.15–4.22:1                                               |
| `controlAccentColor`·HC D | `#B75E10`   | 0.5775 0.1397 53.7° | 3.62–4.43:1                                               |

#### System neutrals — system readings (without IDs)

| Source·variant                | HEX + alpha        | Base OKLCH (L C H) | Contrast on 4 backgrounds of the relevant theme (min–max) |
| ----------------------------- | ------------------ | ------------------ | --------------------------------------------------------- |
| `labelColor`·L                | `#000000` α 0.8471 | 0.0000 0.0000 —    | 10.93–13.81:1                                             |
| `labelColor`·D                | `#FFFFFF` α 0.8471 | 1.0000 0.0000 —    | 12.09–14.28:1                                             |
| `labelColor`·HC L             | `#000000`          | 0.0000 0.0000 —    | 14.15–18.97:1                                             |
| `labelColor`·HC D             | `#FFFFFF`          | 1.0000 0.0000 —    | 16.46–20.14:1                                             |
| `secondaryLabelColor`·L       | `#000000` α 0.4980 | 0.0000 0.0000 —    | 3.63–3.87:1                                               |
| `secondaryLabelColor`·D       | `#FFFFFF` α 0.5490 | 1.0000 0.0000 —    | 5.85–6.24:1                                               |
| `secondaryLabelColor`·HC L    | `#000000` α 0.7569 | 0.0000 0.0000 —    | 8.45–10.10:1                                              |
| `secondaryLabelColor`·HC D    | `#FFFFFF` α 0.6980 | 1.0000 0.0000 —    | 8.61–9.73:1                                               |
| `tertiaryLabelColor`·L        | `#000000` α 0.2588 | 0.0000 0.0000 —    | 1.83–1.87:1                                               |
| `tertiaryLabelColor`·D        | `#FFFFFF` α 0.2471 | 1.0000 0.0000 —    | 2.08–2.26:1                                               |
| `tertiaryLabelColor`·HC L     | `#000000` α 0.5569 | 0.0000 0.0000 —    | 4.38–4.76:1                                               |
| `tertiaryLabelColor`·HC D     | `#FFFFFF` α 0.4980 | 1.0000 0.0000 —    | 5.06–5.28:1                                               |
| `separatorColor`·L            | `#000000` α 0.1000 | 0.0000 0.0000 —    | 1.24–1.25:1                                               |
| `separatorColor`·D            | `#FFFFFF` α 0.1200 | 1.0000 0.0000 —    | 1.31–1.45:1                                               |
| `separatorColor`·HC L         | `#000000` α 0.2000 | 0.0000 0.0000 —    | 1.57–1.60:1                                               |
| `separatorColor`·HC D         | `#FFFFFF` α 0.2000 | 1.0000 0.0000 —    | 1.73–1.91:1                                               |
| `windowBackgroundColor`·L     | `#FFFFFF`          | 1.0000 0.0000 —    | 1.11–1.48:1                                               |
| `windowBackgroundColor`·D     | `#1E1E1E`          | 0.2350 0.0000 —    | 1.01–1.21:1                                               |
| `windowBackgroundColor`·HC L  | `#FFFFFF`          | 1.0000 0.0000 —    | 1.11–1.48:1                                               |
| `windowBackgroundColor`·HC D  | `#202020`          | 0.2435 0.0000 —    | 1.01–1.24:1                                               |
| `textBackgroundColor`·L       | `#FFFFFF`          | 1.0000 0.0000 —    | 1.11–1.48:1                                               |
| `textBackgroundColor`·D       | `#1E1E1E`          | 0.2350 0.0000 —    | 1.01–1.21:1                                               |
| `textBackgroundColor`·HC L    | `#FFFFFF`          | 1.0000 0.0000 —    | 1.11–1.48:1                                               |
| `textBackgroundColor`·HC D    | `#202020`          | 0.2435 0.0000 —    | 1.01–1.24:1                                               |
| `controlBackgroundColor`·L    | `#FFFFFF`          | 1.0000 0.0000 —    | 1.11–1.48:1                                               |
| `controlBackgroundColor`·D    | `#1E1E1E`          | 0.2350 0.0000 —    | 1.01–1.21:1                                               |
| `controlBackgroundColor`·HC L | `#FFFFFF`          | 1.0000 0.0000 —    | 1.11–1.48:1                                               |
| `controlBackgroundColor`·HC D | `#202020`          | 0.2435 0.0000 —    | 1.01–1.24:1                                               |

#### Calculated recipes — without IDs

| Source·variant              | HEX + alpha | Base OKLCH (L C H)  | Contrast on 4 backgrounds of the relevant theme (min–max) |
| --------------------------- | ----------- | ------------------- | --------------------------------------------------------- |
| `CSPalette.accentWash`·L    | `#F7821B`   | 0.7247 0.1741 54.0° | 1.73–2.32:1                                               |
| `CSPalette.accentWash`·D    | `#FBC39C`   | 0.8583 0.0825 56.0° | 10.50–12.85:1                                             |
| `CSPalette.accentWash`·HC L | `#BD5600`   | 0.5732 0.1533 49.2° | 3.15–4.22:1                                               |
| `CSPalette.accentWash`·HC D | `#DCB499`   | 0.7981 0.0597 55.6° | 8.63–10.57:1                                              |
| `microphoneWarning`·L       | `#B0611C`   | 0.5733 0.1281 56.0° | 3.09–4.15:1                                               |
| `microphoneWarning`·D       | `#FF9230`   | 0.7619 0.1670 57.1° | 7.37–9.02:1                                               |
| `microphoneWarning`·HC L    | `#C55300`   | 0.5812 0.1634 46.0° | 3.07–4.11:1                                               |
| `microphoneWarning`·HC D    | `#FFA056`   | 0.7887 0.1439 56.5° | 8.16–9.99:1                                               |

Recipe sources: `Tokens.swift:137–145` (`accentWash`) and `OverlayAppearancePalette.swift:53–57`, `OverlayColorToken.swift:78–100` (`microphoneWarning`). For `accentWash` the contrast concerns the measured base itself with α=1; alpha applied by the consumer will change the result. For `microphoneWarning` the calculations use the 8-bit result of the actual Overlay palette.

Sources for token assignments: `Tokens.swift:58–71, 96–100, 114–125, 131, 156–175`; specific mappings and uses are in §5.4. The system backgrounds in the rows above were compared with the sheet only to orient the surfaces, not as a test of text legibility. Contrast results for status colours do not imply approval for their use in any role.

#### macOS accents — all settings

`chromeAccent` still means **the accent selected by the user**. `#F7821B` in §3 and earlier tables is a reading of the Orange setting during measurement, not the application’s target accent. Below are `NSColor.controlAccentColor` readings for the eight settings available in macOS: blue, purple, pink, red, orange, yellow, green and graphite. We do not assign them IDs of our own colour samples.

Measured on macOS **27.2.1 (26B131)** by actually switching each accent in System Settings. Each measurement ran in a separate process after `NSApplication.shared`. L/D = `.aqua` / `.darkAqua` with Increase Contrast OFF; HC L/HC D = `.accessibilityHighContrastAqua` / `.accessibilityHighContrastDarkAqua` with the setting ON, confirmed by `NSWorkspace`. The value was accepted after confirmation of the setting and two consecutive identical AppKit readings; the UI label could change before the colour propagated. HEX is the rounded sRGB float; all measured accents have α = 1. Contrast is min–max against all four backgrounds of the relevant theme from §4, accounting for alpha; it is not a measurement of rendering over glass. After measurement, the initial Orange accent and Increase Contrast OFF were restored; the text selection colour and Dark mode match the initial record.

| macOS accent        | Variant | controlAccentColor ≈ | α   | OKLCH (L C H)        | Contrast on 4 backgrounds (min–max) |
| ------------------- | ------- | -------------------- | --- | -------------------- | ----------------------------------- |
| blue (Blue)         | L       | `#007AFF`            | 1   | 0.6028 0.2177 257.4° | 2.71–3.63:1                         |
| blue (Blue)         | D       | `#007AFF`            | 1   | 0.6028 0.2177 257.4° | 4.10–5.01:1                         |
| blue (Blue)         | HC L    | `#0040DD`            | 1   | 0.4645 0.2420 263.3° | 5.09–6.83:1                         |
| blue (Blue)         | HC D    | `#1774DA`            | 1   | 0.5653 0.1761 255.3° | 3.56–4.36:1                         |
| purple (Purple)     | L       | `#953D96`            | 1   | 0.5130 0.1621 327.2° | 4.18–5.60:1                         |
| purple (Purple)     | D       | `#A550A7`            | 1   | 0.5686 0.1574 326.5° | 3.37–4.13:1                         |
| purple (Purple)     | HC L    | `#953D96`            | 1   | 0.5130 0.1621 327.2° | 4.18–5.60:1                         |
| purple (Purple)     | HC D    | `#C131C3`            | 1   | 0.5903 0.2361 327.5° | 3.52–4.31:1                         |
| pink (Pink)         | L       | `#F74F9E`            | 1   | 0.6811 0.2145 355.5° | 2.15–2.89:1                         |
| pink (Pink)         | D       | `#F74F9E`            | 1   | 0.6811 0.2145 355.5° | 5.15–6.30:1                         |
| pink (Pink)         | HC L    | `#CF307A`            | 1   | 0.5783 0.2023 357.7° | 3.25–4.35:1                         |
| pink (Pink)         | HC D    | `#D4317D`            | 1   | 0.5884 0.2063 357.7° | 3.55–4.35:1                         |
| red (Red)           | L       | `#E0383E`            | 1   | 0.5999 0.2040 24.2°  | 2.94–3.95:1                         |
| red (Red)           | D       | `#FF5257`            | 1   | 0.6794 0.2089 23.1°  | 5.17–6.33:1                         |
| red (Red)           | HC L    | `#C4262B`            | 1   | 0.5338 0.1929 25.5°  | 3.87–5.19:1                         |
| red (Red)           | HC D    | `#DD363C`            | 1   | 0.5928 0.2029 24.3°  | 3.66–4.48:1                         |
| orange (Orange)     | L       | `#F7821B`            | 1   | 0.7247 0.1741 54.0°  | 1.73–2.32:1                         |
| orange (Orange)     | D       | `#F7821B`            | 1   | 0.7247 0.1741 54.0°  | 6.40–7.83:1                         |
| orange (Orange)     | HC L    | `#BD5600`            | 1   | 0.5732 0.1533 49.2°  | 3.15–4.22:1                         |
| orange (Orange)     | HC D    | `#B75E10`            | 1   | 0.5775 0.1397 53.7°  | 3.62–4.43:1                         |
| yellow (Yellow)     | L       | `#FFC726`            | 1   | 0.8564 0.1676 86.9°  | 1.05–1.41:1                         |
| yellow (Yellow)     | D       | `#FFC600`            | 1   | 0.8536 0.1745 87.5°  | 10.45–12.79:1                       |
| yellow (Yellow)     | HC L    | `#9C6B00`            | 1   | 0.5647 0.1181 77.2°  | 3.13–4.20:1                         |
| yellow (Yellow)     | HC D    | `#9B6D05`            | 1   | 0.5676 0.1165 79.0°  | 3.59–4.40:1                         |
| green (Green)       | L       | `#62BA46`            | 1   | 0.7092 0.1749 138.9° | 1.64–2.20:1                         |
| green (Green)       | D       | `#62BA46`            | 1   | 0.7092 0.1749 138.9° | 6.76–8.28:1                         |
| green (Green)       | HC L    | `#3A8524`            | 1   | 0.5487 0.1508 139.5° | 3.10–4.16:1                         |
| green (Green)       | HC D    | `#3A8524`            | 1   | 0.5487 0.1508 139.5° | 3.57–4.37:1                         |
| graphite (Graphite) | L       | `#989898`            | 1   | 0.6797 0.0000 —      | 1.94–2.61:1                         |
| graphite (Graphite) | D       | `#8C8C8C`            | 1   | 0.6401 0.0000 —      | 4.89–5.99:1                         |
| graphite (Graphite) | HC L    | `#6B6B6B`            | 1   | 0.5278 0.0000 —      | 3.59–4.81:1                         |
| graphite (Graphite) | HC D    | `#757575`            | 1   | 0.5624 0.0000 —      | 3.57–4.37:1                         |

#### Proximity of accent and state colours

In each column we compare the accent with the state colour from **the same measurement and variant**: warning / processing = `systemOrange`, agent voice = `systemIndigo`, presence = `systemGreen`, error = `systemRed`, silence = `systemYellow`. This corresponds to the current code values; the shared `systemOrange` does not combine the meanings of warning and processing into a new role. The `microphoneWarning` field, which calculates a different shade for a specific icon, remains described separately in §4 and the recipes table.

The **ΔE_OK** distance is the Euclidean distance in OKLab expressed in OKLCH coordinates:

`ΔE_OK = √((L₁−L₂)² + (C₁−C₂)² + 2·C₁·C₂·(1−cos(h₁−h₂)))`.

L and C are on a scale of 0–1; angles in the cos function are in radians. When C = 0, the angle does not affect the result. We do not calculate distance by subtracting raw H degrees. A smaller number means a smaller distance between the base colours in this metric. “Closest” is the minimum of the five columns, **not a distinguishability threshold, an assessment of compliance or a rule of use**. For the graphite accent, the comparison includes lightness and saturation, not hue matching; the closest colour from a limited list does not mean graphite has the colour of that state. Alpha and background composition do not participate in the ΔE_OK of the base colours.

| Accent              | Variant | ΔE warning / processing | ΔE agent voice | ΔE presence | ΔE error | ΔE silence | Closest of the five                   |
| ------------------- | ------- | ----------------------- | -------------- | ----------- | -------- | ---------- | ------------------------------------- |
| blue (Blue)         | L       | 0.4113                  | 0.0960         | 0.3611      | 0.4087   | 0.4718     | `systemIndigo` — agent voice          |
| blue (Blue)         | D       | 0.4108                  | 0.0767         | 0.3818      | 0.4014   | 0.4852     | `systemIndigo` — agent voice          |
| blue (Blue)         | HC L    | 0.4022                  | 0.0853         | 0.3548      | 0.4341   | 0.3765     | `systemIndigo` — agent voice          |
| blue (Blue)         | HC D    | 0.3868                  | 0.2209         | 0.3730      | 0.3556   | 0.4777     | `systemIndigo` — agent voice          |
| purple (Purple)     | L       | 0.3349                  | 0.1767         | 0.4175      | 0.2465   | 0.4615     | `systemIndigo` — agent voice          |
| purple (Purple)     | D       | 0.3008                  | 0.1724         | 0.4107      | 0.2170   | 0.4396     | `systemIndigo` — agent voice          |
| purple (Purple)     | HC L    | 0.2176                  | 0.1611         | 0.3255      | 0.2158   | 0.2346     | `systemIndigo` — agent voice          |
| purple (Purple)     | HC D    | 0.3386                  | 0.2497         | 0.4743      | 0.2278   | 0.4825     | `systemRed` — error                   |
| pink (Pink)         | L       | 0.2101                  | 0.3000         | 0.3997      | 0.1212   | 0.3429     | `systemRed` — error                   |
| pink (Pink)         | D       | 0.2151                  | 0.2676         | 0.4164      | 0.1142   | 0.3649     | `systemRed` — error                   |
| pink (Pink)         | HC L    | 0.1539                  | 0.2719         | 0.3525      | 0.1072   | 0.2090     | `systemRed` — error                   |
| pink (Pink)         | HC D    | 0.2696                  | 0.2786         | 0.4354      | 0.1393   | 0.4264     | `systemRed` — error                   |
| red (Red)           | L       | 0.1868                  | 0.3465         | 0.3740      | 0.0609   | 0.3378     | `systemRed` — error                   |
| red (Red)           | D       | 0.1430                  | 0.3283         | 0.3759      | 0.0246   | 0.3084     | `systemRed` — error                   |
| red (Red)           | HC L    | 0.0843                  | 0.3277         | 0.3105      | 0.0723   | 0.1478     | `systemRed` — error                   |
| red (Red)           | HC D    | 0.2254                  | 0.3123         | 0.3998      | 0.1062   | 0.3824     | `systemRed` — error                   |
| orange (Orange)     | L       | 0.0292                  | 0.4081         | 0.2687      | 0.1350   | 0.1782     | `systemOrange` — warning / processing |
| orange (Orange)     | D       | 0.0390                  | 0.3541         | 0.2800      | 0.1273   | 0.2028     | `systemOrange` — warning / processing |
| orange (Orange)     | HC L    | 0.0156                  | 0.3405         | 0.2392      | 0.1151   | 0.0660     | `systemOrange` — warning / processing |
| orange (Orange)     | HC D    | 0.2113                  | 0.3055         | 0.3229      | 0.1592   | 0.3468     | `systemRed` — error                   |
| yellow (Yellow)     | L       | 0.1377                  | 0.4940         | 0.2230      | 0.2931   | 0.0165     | `systemYellow` — silence              |
| yellow (Yellow)     | D       | 0.1286                  | 0.4237         | 0.2157      | 0.2851   | 0.0393     | `systemYellow` — silence              |
| yellow (Yellow)     | HC L    | 0.0888                  | 0.3319         | 0.1654      | 0.1888   | 0.0091     | `systemYellow` — silence              |
| yellow (Yellow)     | HC D    | 0.2284                  | 0.3076         | 0.2865      | 0.2079   | 0.3430     | `systemRed` — error                   |
| green (Green)       | L       | 0.2345                  | 0.4093         | 0.0397      | 0.3464   | 0.2127     | `systemGreen` — presence              |
| green (Green)       | D       | 0.2302                  | 0.3474         | 0.0631      | 0.3390   | 0.2208     | `systemGreen` — presence              |
| green (Green)       | HC L    | 0.2314                  | 0.3466         | 0.0239      | 0.3297   | 0.1515     | `systemGreen` — presence              |
| green (Green)       | HC D    | 0.3095                  | 0.3384         | 0.2409      | 0.3301   | 0.3735     | `systemGreen` — presence              |
| graphite (Graphite) | L       | 0.1871                  | 0.2591         | 0.2009      | 0.2343   | 0.2563     | `systemOrange` — warning / processing |
| graphite (Graphite) | D       | 0.2067                  | 0.1928         | 0.2381      | 0.2257   | 0.3048     | `systemIndigo` — agent voice          |
| graphite (Graphite) | HC L    | 0.1719                  | 0.2162         | 0.1628      | 0.2424   | 0.1277     | `systemYellow` — silence              |
| graphite (Graphite) | HC D    | 0.2681                  | 0.2390         | 0.2964      | 0.2357   | 0.3803     | `systemRed` — error                   |

Blue is closest to indigo in every variant, pink and red to red, green to green. For purple, orange and yellow, the closest colour of these five changes in HC D; the full distances remain in the table, without a conclusion of indistinguishability. The user’s accent may be close to a state colour — role recognition also continues to rely on shape, icon, text and location (§1–§2).

Sources: [accent readings and measurement method](color-dictionary/README.md#accent-measurements), [float values, contrast against each background and all distances](color-dictionary/accent-analysis.json), [calculation script](color-dictionary/analyze.py). Contrasts use the unchanged `SheetShade` values from `Core/AppearancePreference.swift:70–77`. This describes current system readings; it does not establish new colours or semantic rules.

### 5.4. Application tokens (`CSPalette` / `CSColor`)

The names below are existing symbols. L/D readings are from the normal contrast measurement; HC for system sources is in §5.3. `CSPalette` / `CSColor` pairs have the same values unless a row specifies one type. “Declaration” in an example means that no consumer was found outside the definition — we do not add a fictitious use. The target names from §4 remain dictionary contracts.

| Token                                                             | Light                                           | Dark                                             | Declaration and examples of use (file:line)                                                               |
| ----------------------------------------------------------------- | ----------------------------------------------- | ------------------------------------------------ | --------------------------------------------------------------------------------------------------------- |
| `terracotta` (CSPalette / CSColor)                                | `terakota-67` `#D97757`                         | `terakota-67` `#D97757`                          | `Tokens.swift:55, 181`; `OverlayRecordingLight.swift:111`; `OverlayState.swift:436` through modeDictation |
| `terracottaLight` (CSPalette / CSColor)                           | `terakota-42` `#862C08`                         | `terakota-82` `#E9B79F`                          | `Tokens.swift:112, 183`; `OverlayAppearancePalette.swift:52`                                              |
| `assistive / assistiveLight` (CSPalette / CSColor)                | `#6155F5`                                       | `#6D7CFF`                                        | `Tokens.swift:58, 114, 186–187`; `OverlayRecordingLight.swift:114`; `WaveformView.swift:313`              |
| `indicatorRecording` (CSPalette / CSColor)                        | `#FF3B30` (α 1)                                 | `#FF3B30` (α 1)                                  | `Tokens.swift:62, 194`; `TrayStatusStore.swift:361`; Rust source `app/os/hold_badge.rs:144`               |
| `indicatorAgentQuiet` (CSPalette / CSColor)                       | ≈ `#F7F7F7` (RGB 0,97; α 1)                     | ≈ `#F7F7F7` (RGB 0,97; α 1)                      | `Tokens.swift:67, 195`; `TrayStatusStore.swift:363`; no approved role (§4)                                |
| `indicatorSilence` (CSPalette)                                    | `#FFCC00`                                       | `#FFD600`                                        | `Tokens.swift:65`; `OverlayRecordingLight.swift:112`                                                      |
| `danger / dangerLight` (CSPalette / CSColor)                      | `#FF383C`                                       | `#FF4245`                                        | `Tokens.swift:68, 119, 208–209`; `UserPanel.swift:495`; `Components.swift:510`                            |
| `success` (CSPalette / CSColor)                                   | `#34C759`                                       | `#30D158`                                        | `Tokens.swift:71, 212`; `ShortcutsPanel.swift:818`; `OverlayAppearancePalette.swift:58`                   |
| `sheet / sheetLightHex / sheetDarkHex` (CSPalette; CSColor.sheet) | selected L colour sample; default `n-cieply-97` | selected D colour sample; default `n-chlodny-20` | `Tokens.swift:84–93, 150`; `SettingsView.swift:47`; `AgentChatView.swift:459`                             |
| `textHigh / textBody` (CSPalette / CSColor)                       | `#000000` α 0.8471                              | `#FFFFFF` α 0.8471                               | `Tokens.swift:96–97, 215–216`; `OverlayAppearancePalette.swift:49–50`; `Components.swift:559`             |
| `textMuted / secondaryInk` (CSPalette / CSColor)                  | `#000000` α 0.4980                              | `#FFFFFF` α 0.5490                               | `Tokens.swift:98, 121, 175, 217`; `Typography.swift:40`; `TrayMenuView.swift:148`                         |
| `textFaint` (CSPalette / CSColor)                                 | `#000000` α 0.2588                              | `#FFFFFF` α 0.2471                               | `Tokens.swift:100, 218`; `TrayRow.swift:110`; decoration                                                  |
| `amber / amberLight` (CSPalette / CSColor)                        | `#FF8D28`                                       | `#FF9230`                                        | `Tokens.swift:117, 122, 204–205`; `VoiceLabPanel.swift:763`; `AgentPanel.swift:110`                       |
| `modeProcessing` (CSPalette / CSColor)                            | `#FF8D28`                                       | `#FF9230`                                        | `Tokens.swift:118, 192`; `WaveformView.swift:238`; `TrayStatusStore.swift:367`                            |
| `modeProcessingLight` (CSPalette)                                 | `#FF8D28`                                       | `#FF9230`                                        | `Tokens.swift:123`; `TrayMenuView.swift:127`                                                              |
| `panelEdge` (CSPalette)                                           | `#000000` α 0.1000                              | `#FFFFFF` α 0.1200                               | `Tokens.swift:125`; `OverlayAppearancePalette.swift:48`                                                   |
| `chromeAccent` (CSPalette / CSColor)                              | `#F7821B`                                       | `#F7821B`                                        | `Tokens.swift:131, 198`; `Components.swift:329, 337` — selection                                          |
| `accentWash` (CSPalette / CSColor)                                | `#F7821B`                                       | `#FBC39C`                                        | `Tokens.swift:137–145, 200`; no consumer in the reading; declaration `Tokens.swift:137, 200`              |
| `surfaceRaised(_:)` (CSColor)                                     | `#FFFFFF`                                       | `#1E1E1E`                                        | `Tokens.swift:156–158`; declaration `Tokens.swift:156`; alpha argument ignored                            |
| `hairline(_:)` (CSColor)                                          | `#000000` α 0.1000                              | `#FFFFFF` α 0.1200                               | `Tokens.swift:162–166`; `MessageList.swift:788`; argument ignored                                         |
| `windowCanvas` (CSColor)                                          | `#FFFFFF`                                       | `#1E1E1E`                                        | `Tokens.swift:169`; `DesignGallery.swift:70`                                                              |
| `codeWell` (CSColor)                                              | `#FFFFFF`                                       | `#1E1E1E`                                        | `Tokens.swift:170`; `ChatComponents.swift:673`                                                            |
| `controlFill` (CSColor)                                           | `#FFFFFF`                                       | `#1E1E1E`                                        | `Tokens.swift:171`; `Composer.swift:495`                                                                  |
| `textTertiary` (CSColor)                                          | `#000000` α 0.2588                              | `#FFFFFF` α 0.2471                               | `Tokens.swift:173`; `MessageTimestamp.swift:252`                                                          |
| `modeDictation / modeRecording` (CSColor)                         | `#D97757`                                       | `#D97757`                                        | `Tokens.swift:189, 191`; `OverlayState.swift:436`; `WaveformView.swift:315`                               |
| `modeAgent` (CSColor)                                             | `#6155F5`                                       | `#6D7CFF`                                        | `Tokens.swift:190`; `TrayStatusStore.swift:364, 373`                                                      |
| `modeReady` (CSColor)                                             | `#000000` α 0.4980                              | `#FFFFFF` α 0.5490                               | `Tokens.swift:193`; no consumer in the reading; declaration `Tokens.swift:193`                            |

`adaptive(light:dark:)` and `sheetColor(preference:)` are map constructors, not additional colour samples (`Tokens.swift:42–47, 88–93`). `accentWash`: L = accent, D = system blending 50% with white; the D measurement `#FBC39C` is an AppKit result, not a manual average of channels. With HC the result is `#BD5600` / `#DCB499`. `CSAlpha` remains a recipe with alpha (§4), not a catalogue of new HEX values.

### 5.5. Sources, method and measurement limits

Code source: `vetcoders/x9bus`, `main` @ `76ae4127a5d1b03e888104ebd3732fe093c5174e`. The colour sample layer covers only the native application; `site/` is omitted. [Reading of sources and assignments](color-dictionary/source-inventory.json), [AppKit OFF/ON measurement](color-dictionary/system-colours.json), [probe code and limitations](color-dictionary/README.md#system-colour-measurement), [calculations for own colour samples and each background](color-dictionary/custom-samples.json).

OKLCH: linear sRGB → OKLab → OKLCH; H undefined at C < 0,0000001. WCAG 2.x contrast: luminance 0,2126 R + 0,7152 G + 0,0722 B after sRGB linearisation (threshold 0,04045); ratio (lighter + 0,05)/(darker + 0,05). Reference checks: black/white 21:1; L of white ≈1 and black 0. Table values are rounded; source floats and alpha remain in JSON.

The Overlay probe compiled unchanged `Tokens.swift`, `OverlayAppearance.swift`, `OverlayColorToken.swift` and `OverlayAppearancePalette.swift` with an isolated representation of `SheetShade` and default preferences. It did not read the shade settings of the running x9bus. An uncalled bridge stub refuses attempts to fetch Rust colours; their values come solely from code. System colours and the `microphoneWarning` result are actual AppKit readings / execution of palette sources, not guesses from names or a screenshot.

**Still to be measured:** the resulting composition over live glass and the screen background, the Rust cursor indicator and menu bar on actual backgrounds, and the behaviour of an already running Overlay after accessibility settings change. We do not assign them sheet contrast or declare optical acceptance / WCAG compliance based on calculations. The AppKit measurement applies to this system and accent, not all macOS configurations.

## 6. Accessibility

- Normal text: at least **4,5:1**. Large text: at least **3:1**. Essential non-text elements and signs needed to recognise a state: at least **3:1**, according to the relevant WCAG 2.x criteria.
- The measurement applies to the **actual combination** of colour, alpha and background in a given mode. One result for the default background does not imply compliance for all backgrounds, including custom sheet shades.
- The state is also recognisable without colour. Do not use low-contrast decorative tokens as text or essential indicators.
- We verify the menu bar at its target size and in both macOS modes.

- Accessibility gaps found in the code (`main` @ `76ae4127`):
  - dot next to the agent’s name: with Reduce Motion “user speaking” and “agent speaking” look the same (`OverlayChannelStatusView.swift:3782–3785`), and the dot itself is hidden from VoiceOver;
  - the menu bar dot pulsing and cursor dot animations (Rust) do not respect Reduce Motion (`App.swift:1275`, `hold_badge.rs:197–209`);
  - the `OverlayAppearancePalette` fields and `terracottaLight` have no increased contrast variants (`OverlayColorToken.swift:30`, `Tokens.swift:42–47`);
  - the contrast of the red recording dot (#FF3B30, α 0,8 at the cursor) is not measured; a colour exception does not exempt it from the 3:1 threshold;
  - with Reduce Motion the hold and hands-free light differs only in its name in the tooltip and VoiceOver (`DictationOverlayView.swift:221`, `OverlayRecordingLight.swift:95–101`);
  - the triangle in the menu bar has no accessibility description of its own (`TrayStatusStore.swift:88`); the state is conveyed by the button label from the tooltip (`App.swift:1270`).

## 7. Maintenance rules

We update the dictionary when an **approved role, token, its representation or mapping to colour values** changes. We do not add commit history, usage counts, one-off audit results or a register of unresolved issues.

The prevailing direction: **macOS nativeness**. Agents may correct the implementation within the adopted rules. New semantics, a different colour for a role or a deliberate departure require prior explicit consent from Monika or Maciej.
