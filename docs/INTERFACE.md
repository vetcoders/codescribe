# Interface

x9bus is a native voice layer for macOS. This document brings together how its
interface is composed, how it responds, and which surface-specific patterns
qualify the shared rules. Start here when building or reviewing a native
surface, then follow the single owner of the detail you are changing.

> **Consolidation proposal — not a second active contract.** This complete draft
> integrates the existing interface rules and the prepared glass fragment from
> [PR #20](https://github.com/vetcoders/x9bus/pull/20), reviewed at
> `c3db6455a53f9b271d53452436828da3fe1eb86e`. Existing contracts remain
> authoritative until their routing and overlapping rules are migrated in an
> admitted documentation cut. This task changes none of those documents and does
> not certify the running interface. Unresolved source differences are
> identified under
> [Change boundaries](#9-design-ownership-and-change-boundaries).

The native app is the scope. The website has its own design surface. This is
neither a Swift class inventory nor an architecture or bus-protocol contract.
Exact token values stay with their existing owners.

## Reading map

1. [Interface principles and visual hierarchy](#1-interface-principles-and-visual-hierarchy)
2. [Windows, layout and geometry](#2-windows-layout-and-geometry)
3. [Glass, chrome and surfaces](#3-glass-chrome-and-surfaces)
4. [Controls, components and interaction states](#4-controls-components-and-interaction-states)
5. [Status, indicators and iconography](#5-status-indicators-and-iconography)
6. [Product surfaces and presentation patterns](#6-product-surfaces-and-presentation-patterns)
7. [Motion, transitions and responsiveness](#7-motion-transitions-and-responsiveness)
8. [Accessibility and adaptive behaviour](#8-accessibility-and-adaptive-behaviour)
9. [Design ownership and change boundaries](#9-design-ownership-and-change-boundaries)

## 1. Interface principles and visual hierarchy

x9bus is a native macOS voice layer. Its interface should feel calm and use
native macOS components and behaviour by default. A deliberate departure from a
macOS component or the Human Interface Guidelines needs a functional or design
reason and prior consent from Monika or Maciej. Corrections within the existing
system are free to make; a new rule, changed rule or exception needs their
decision. See the
[design system](DESIGN_SYSTEM.md#decisions-agents-do-not-make).

Give each part of a window a clear job. Navigation identifies destinations and
the current selection; controls act on the current task; the body carries the
conversation, transcript or settings the person came to use; supporting
information explains a setting or shows its state without competing with the
task. A section heading belongs above the group it introduces, with the setting
names inside that group. The brand yields to content. Use the existing semantic
controls and design tokens to express this hierarchy, and follow the separate
contracts for [type][typography], [colour][colour],
[localization](LOCALIZATION.md) and [naming](NAMING.md).

Reading surfaces must accommodate larger text: columns grow, text wraps and rows
become taller instead of clipping text to preserve a fixed dimension. Compact
surfaces have their own documented scaling and truncation behaviour; do not
extend their constraints to the reading canvas. See
[overlay presentation](OVERLAY_PRESENTATION.md) for the bus forms and
[typography][typography] for text scale.

## 2. Windows, layout and geometry

### Window composition

Agent and Settings use a native split-view composition: the sidebar navigates,
the detail contains the current work, and a single top header carries the window
identity and relevant actions. Preserve the native window controls, sidebar
toggle and their input regions. The shared sidebar gives both windows the same
navigation structure; each window supplies its own rows and optional content.
Its native split view owns column layout within the shared sidebar bounds. See
[glass, chrome and surfaces](#3-glass-chrome-and-surfaces) for the surface and
join contract.

Keep the detail's reading background out of the top and leading safe areas
occupied by the header and sidebar. Header material coverage and the native
controls' input exclusion are separate responsibilities. In Agent, Context
floats over the conversation: opening it does not consume a conversation column
or change the window floor. As the Agent header narrows, its existing layout
gives up the developer caption first, then compacts Context, and finally removes
the identity as a whole while retaining the actions.

### Rhythm and shape

Use `CSSpace` and `CSRadius` for the existing spacing and shape language, not
new arbitrary values. `SettingsScale` names the Settings detail pane's roles in
terms of shared tokens: page gutters, section spacing, the title-to-card gap,
card padding and row spacing. Section titles sit closer to their own cards than
to the preceding section. The shared sidebar owns its own column geometry;
changing the Settings detail scale must not redefine the shared tokens for other
surfaces. Token definitions and their intended uses are in
[Spacing and shape](DESIGN_SYSTEM.md#spacing-and-shape).

Keep the existing [scroller policy](DESIGN_SYSTEM.md#sheet-materials-glass): no
persistent legacy bar, at most the thin overlay indicator while scrolling.
Vertical lists have no horizontal scroller. A deliberately scroller-free action
rail retains an overflow hint; hiding its scroller does not remove scrolling.
The shared [scroller owner](../macos/Codescribe/DesignSystem/CSScroller.swift)
applies this policy rather than each view inventing its own.

### Resizing and geometry ownership

Each window's existing owner sets its native frame and minimum, in agreement
with its content and columns. Agent uses `AgentWindowMetrics` and
`AgentWindowChrome`; Settings uses its native scene and shared sidebar policy;
the overlay uses `DictationOverlayWindow` and `OverlayAgentDrawerLayout`. These
are implementation entry points, not independent design standards. In Agent and
Settings, preserve usable detail space when the sidebar opens; changing SwiftUI
layout alone does not establish the native window size. Check native controls
and sidebar reveal in both ordinary and fullscreen presentation. Actual pointer
operation and fullscreen reveal/exit require direct verification; the
carried-forward gaps are listed under
[Open glass acceptance](#open-glass-acceptance).

The expanded bus keeps readable minimums for both panes in split mode; resizing
does not implicitly fold either pane. Reveal, folding and divider gestures
retain their documented explicit behaviour. Transcription and Agents share one
native panel but keep independent last expanded sizes; compact forms do not
overwrite them. The panel owns those size profiles, while the existing overlay
window and drawer layout own native geometry and pane dimensions. Preserve the
documented placement anchor, resize feedback and on-screen constraints. For the
exact rules, owners and geometry checks, see
[overlay presentation](OVERLAY_PRESENTATION.md#resize-feedback-and-performance-boundary-2026-11-08)
and
[independent canvas sizes](OVERLAY_PRESENTATION.md#independent-canvas-sizes).

## 3. Glass, chrome and surfaces

x9bus uses native macOS materials to create a calm, coherent interface with
optical depth. Glass carries navigation and controls; reading surfaces support
sustained attention. The two layers must remain distinct in purpose and belong
to one considered window composition.

These rules apply to Agent, Settings, onboarding, and the overlay in mini, MIDI,
and expanded forms. Other consumers of the shared surfaces inherit the same
ownership, accessibility, and verification requirements. Membership in this
family does not make every card, form, or conversation a glass surface.

### Material character

Use public AppKit and SwiftUI materials for their intended roles. Prefer
standard navigation, controls, toolbars, and scroll-edge behaviour when they
meet the product requirements. A custom composition needs an explicit unmet
requirement, an explanation of why the standard component is insufficient, and a
controlled comparison. A particular view class or hierarchy is never the visual
goal.

Chrome glass must remain a live optical material. Colours, shapes, and moving
content remain perceptible through its blur, diffusion, and refraction. Letters
visible behind glass are not a defect by themselves. Foreground information and
controls must remain readable and usable without erasing the scene into a
uniform milky field.

A static blur, reduced window opacity, a stack of translucent rectangles, or the
presence of a glass API does not establish this result. Transparent gaps with
sharp, untreated background content do not provide the required material.
Desktop sampling and the treatment of content scrolling inside the window are
separate behaviours; verify both.

Use semantic materials and the design system's colour roles. Let macOS adapt
them to appearance, activation, contrast, and the scene. A sidebar, header, and
reading canvas need a harmonious temperature, depth, and tone, rather than
identical RGB values or a fixed colour under every backdrop.

### Surface roles and ownership

Every surface has one owner for its material, bounds, clipping, and effective
appearance policy. Foreground content and passive material can have different
input bounds while remaining one coordinated composition. Review the complete
backing chain, including ancestors; counting local background modifiers is
insufficient.

| Surface                                  | Required composition and boundary                                                                                                                                                                                                                                                                                                                                                                                                            |
| ---------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Native window shell                      | AppKit owns window buttons, the native sidebar toggle, and native titlebar behaviour. Preserve their appearance, hit regions, and keyboard operation.                                                                                                                                                                                                                                                                                        |
| Agent and Settings sidebars              | Native navigation owns the adaptive, full-height material, including its titlebar continuation. The shared sidebar component owns content and styling without installing a second material behind native navigation.                                                                                                                                                                                                                         |
| Agent and Settings headers               | One shared header composition owns a continuous glass band and its actual foreground identity and actions. Material coverage and the native controls' input exclusion are independent responsibilities.                                                                                                                                                                                                                                      |
| Agent conversation and Settings detail   | Each content area owns its quiet, neutral reading canvas below the header and beside the sidebar. Reading backgrounds respect the top and leading safe-area boundaries of the glass.                                                                                                                                                                                                                                                         |
| Agent Context                            | A compact, neutral, opaque card floats over the conversation below the header. It owns no decorative glass, takes no conversation-column width, and introduces no full-height trailing material. Opening it does not change the window floor or size.                                                                                                                                                                                        |
| Mini and MIDI overlay                    | The compact form's root chrome is its sole main material. Do not add another header sheet over it.                                                                                                                                                                                                                                                                                                                                           |
| Expanded overlay header                  | Its existing header owner supplies glass across the control band, independently of the reading canvas. The lower edge joins the body across the full width; outer corners follow the window, without rounded cut-outs at the internal join.                                                                                                                                                                                                  |
| Expanded overlay body                    | One reading-surface owner composes its material and reading veil. Both start below the measured header and cover the body, including space exposed during resizing. Neither backs the header glass.                                                                                                                                                                                                                                          |
| Floating control and navigation surfaces | Reuse their existing shared surface policy. A floating surface keeps the corners appropriate to its own bounds; it does not inherit an internal window join. Message bubbles remain content and acquire no decorative glass.                                                                                                                                                                                                                 |
| Onboarding                               | One wizard composition owns its whole-window glass backdrop, retained as a deliberate, limited product exception subject to content readability. Header, progress, and footer actions provide orientation and navigation; step headings, explanations, permission rows, forms, and summaries retain their reading/content role. The root backdrop does not reclassify them as chrome or grant blanket approval for glass on cards and forms. |
| Temporary resize presentation            | The resize owner reuses the source surface policies for the duration of the gesture. It owns no document or persistent alternative appearance.                                                                                                                                                                                                                                                                                               |

Repair or coherently replace the responsible owner. Do not add a parallel
header, duplicate material, or alternate renderer beside it. A temporary preview
of a hidden source is not permission for overlapping permanent owners.

### Window composition and joins

Agent and Settings have one header level. Glass spans the detail area from the
sidebar boundary to the right window edge, with the real branding, view
identity, and relevant actions composed in that band. Separate oval islands,
uncovered spaces between groups, duplicate identity, and an added title row do
not satisfy the requirement.

Collapsing the sidebar must preserve coherent material coverage around the
native controls as well as their input reachability. An exclusion needed for
clicks does not justify a visual hole. Sidebar expansion, minimum and normal
window widths, window movement and display changes, and supported fullscreen
entry, toolbar reveal, and exit must preserve the composition and safe areas.
Native controls, search, and actions must remain visible and reachable. As the
window narrows, the header sheds whole secondary elements in a fixed order
instead of clipping or truncating them: the caption leaves first, then an action
may compact to its icon while staying operable, and the view title leaves last.
An element is shown whole or not at all. Shedding never removes an action or a
native control, and the full composition returns when the width does.

Reading canvases must not extend into chrome sampling regions. Preserve their
bottom coverage and the readable area below native chrome when establishing a
window minimum. Opening a card, narrowing a window, or restoring a saved size
must not clip the composer or other essential content below the window.

Natural optical rims and subtle system separation are allowed. The small
coloured native rim is not a defect to eliminate. This does not approve a
painted rainbow border, accidental notch, uncovered strip, heavy artificial
edge, or activation-sensitive discontinuity. Investigate the owner of an
unexpected boundary before changing it.

Header height, material bleed, clip geometry, and accessory placement are
implementation choices. They may change through an evidenced repair that
preserves the result, native controls, and reading boundaries. Do not turn one
construction's point values into permanent design requirements.

### Reading comfort and the glass boundary

Conversations, code, settings, and explanatory text need quiet, neutral
surfaces. Use the shared sheet and reading-surface policies, including the
user's appearance-specific shade. Keep text, message bubbles, forms, and cards
in the content layer; do not add a glass effect to each item to create family
resemblance.

A reading veil belongs to its reading-surface owner and stays inside that
surface's bounds. Its presence is not permission to put a veil behind chrome or
increase opacity to conceal a join. The neutral Context card and opaque
accessibility canvases likewise retain their separate purposes.

Onboarding retains its whole-window glass appearance as a deliberate, limited
exception to the separation of glass chrome from reading content. Content
readability is a condition of this exception. Navigation and actions remain
distinguishable from the reading column, with comfortable foreground text
throughout the flow and the same accessibility requirements as other surfaces.
The exception applies to the wizard's shared backdrop; it does not authorise
glass on every card, form, or step, or establish a general rule for large
reading areas. Changing this material boundary requires an explicit product
decision and the corresponding readability and accessibility evidence; neither
silent glass removal nor an added opaque cover is authorised by a general
preference for content materials.

### Continuity through presentation changes

The same header retains its material character when content opens and when the
overlay changes mini → expanded → MIDI. At unchanged settings, opening the body
must not turn the header into a conspicuously different grey or cream plate.
Compare under the same scene, activation, appearance, and effective tint. Native
adaptation can change individual pixels; pixel equality across different scenes
is not required.

Preserve the distinction between live chrome and quiet content throughout the
transition and at rest. Do not equalise modes by making them opaque, extending
reading backing under the header, or weakening reading comfort. Geometry, corner
joins, foreground placement, and material coverage must remain coherent during
the transition, not only after it settles.

Developer glass tuning is an experiment, not a design token or a production
workaround. Native tint is not a blur, refraction, or glass-thickness control.
Retained developer values must not affect production, and tuning must not
silently alter Agent or Settings. A value used for a comparison does not
establish an approved palette or numeric recipe.

### Accessibility, foreground, and input

Respect Reduce Transparency, Increase Contrast, and Reduce Motion. Their
effective policies take priority over normal optical presentation. An opaque
accessibility surface is intentional; activating that path to hide an ordinary
material defect is not permitted. Where the app's opaque policy replaces a
sampling material, remove the sampling view rather than covering or hiding it.

Reduce Motion must reduce or replace automatic, repetitive animation and large
spatial morphs while preserving state, meaning, and actions. Static glass can
remain. Direct pointer tracking and the frozen-resize contract are preserved.
Test preferences set before opening a surface and changed while it is open;
restoring a preference must leave no stale layers or duplicate animations.

Use the design system's semantic foreground colours on the surfaces they
actually meet.

Require text contrast of at least 4.5:1, measured against the rendered effective
material in the scenes listed under change acceptance. When a scene fails,
repair the foreground: its semantic colour, weight, size, placement, or the
system's own vibrancy treatment. Do not reach the ratio by increasing veil or
tint opacity, adding backing, or flattening the glass; those remain forbidden
seam and tone covers.

If text over live glass still falls below the applicable threshold in a
contrasting scene after the foreground has been repaired, record the scene, the
measured ratio and the element as an open result and bring it to the Founder. In
normal live-glass presentation, this documented residual result does not by
itself trigger automatic STOP and does not close acceptance. It is neither an
automatic pass nor a reason to remove the material. Under Increase Contrast and
Reduce Transparency the opaque policy applies and the applicable thresholds must
hold, subject only to the existing system-secondary product exception stated
below; glass supplies no additional exception.

The reduced 3:1 threshold applies only to large-scale text: at least 18 pt, or
at least 14 pt when bold. Bold text below 14 pt still requires 4.5:1; weight
alone does not qualify for the lower threshold. These size and contrast criteria
follow
[WCAG 2.2, Contrast (Minimum)](https://www.w3.org/WAI/WCAG22/Understanding/contrast-minimum.html).
Meaningful icons and indicators require 3:1.

The existing x9bus exception for system secondary text using
`secondaryLabelColor`, which can fall below 4.5:1 on light surfaces, is a
product exception, not a WCAG exemption or a claim of conformance. It does not
waive contrast for custom muted ink or permit essential information to become
unreadable. Evaluate foreground contrast against the rendered effective material
in both appearances, activation states, relevant accessibility policies, and
contrasting scenes. A ratio between palette constants cannot certify text over
moving glass.

Passive material and decorative edges must not intercept clicks, keyboard focus,
selection, scrolling, dragging, or resizing. Native controls retain their real
implementation. Foreground actions stay usable at minimum width, with the
sidebar open or closed. A hover must not take keyboard focus; visual window
activation alone is not evidence of where keyboard input goes.

Preserve visible keyboard focus, native focus behaviour including Full Keyboard
Access, meaningful accessible names and states, and logical reading order.
Verify changed controls with keyboard-only operation, VoiceOver, and supported
Accessibility Inspector checks. An accessibility-tree entry or a successful hit
test does not prove that the action works. Record tool limitations and leave the
corresponding direct checks open until performed.

### Resizing and rendering cost

During expanded-overlay edge resizing, show a frozen image of the full
foreground content. Capture once per gesture and reuse it. Keep glyphs at their
original size; clip rather than stretch text or reflow Markdown at pointer
frequency. The source window retains its layout until the gesture commits.

The backdrop follows the preview bounds, including newly exposed space. The
header keeps its own live chrome and appearance policy, ending at the body join;
the reading material and veil remain below it. The frozen foreground must not
carry an old-sized opaque canvas, old rounded corners, or accumulated pixels
from earlier preview frames.

Release commits the final geometry and lays out the real content once.
Cancellation restores the original geometry, visibility, opacity, and input
state. Consecutive gestures must leave no stale preview or duplicate header.
Detached groups keep their separate header-only feedback; divider gestures keep
their existing deferred-layout contract. Both mechanics are specified in
[Overlay presentation — resize feedback and performance boundary](OVERLAY_PRESENTATION.md#resize-feedback-and-performance-boundary-2026-11-08).

Preserve scoped observation, coalesced projections, covered-conversation
rendering gates, and hidden/occluded animation gates. Covered glass controls
must not remain visibly floating over replacement content. Do not restore
expensive live Markdown reflow, per-frame UI work, or hidden decorative
animation to repair a visual defect. Idle UI schedules no decorative animation;
native material adaptation remains live.

Smoothness is part of the visible result. Still frames, capture counts, and
geometry tests do not establish latency or frame pacing. Compare actual gestures
and retain a profile when needed; unequal manual gestures are not a matched
performance benchmark. A reported lag remains unresolved until the relevant
running path is checked.

### Repair boundaries and change acceptance

Repair the cause of a seam, gap, tone jump, or unreadable foreground. Inspect
surface ownership, backing, coordinates, clipping, safe areas, and sampling. Do
not conceal the defect by:

- adding an opaque wash, stripe, or backing above or below chrome glass;
- bleeding a reading canvas into chrome, including a small negative padding or
  offset used to cover a seam;
- increasing veil or tint opacity, adding duplicate material, or drawing a
  synthetic border or shadow merely to hide the discontinuity;
- removing glass, suppressing all background letters, or disabling native
  adaptation to make captures match;
- selecting, hiding, or modifying private system views.

Do not remove or suppress a system window background as a purported repair
before establishing its role and the effect of its removal. Diagnostic
experiments are not product mechanisms. Material bleed beyond a legitimate clip
is different from painted masking, but still requires proof of coverage,
native-control reachability, and the intended optical result.

The prohibition on seam masking is an x9bus product rule. It does not claim that
Apple forbids every dimming layer in every context. Approved reading surfaces,
the neutral Context card, and accessibility policies are preserved; none is a
precedent for covering ordinary chrome.

Before admitting a surface or boundary change, retain evidence for the affected
user path:

| Check                    | Required evidence                                                                                                                                                        |
| ------------------------ | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| Material and foreground  | Light/Dark, active/inactive, neutral and contrasting colour/text scenes; both desktop response and scrolling beneath glass; rendered foreground contrast.                |
| Geometry and interaction | Minimum/normal widths, sidebar open/closed, Context open/closed where relevant, and supported fullscreen/reveal/exit; real native-control and foreground actions.        |
| Presentation continuity  | Mini → expanded → MIDI at unchanged settings, including the transition and settled result.                                                                               |
| Resize                   | Growth, shrinkage, release, cancellation, and consecutive gestures; source-layout invariance, new-space coverage, clipping, restoration, and actual latency.             |
| Accessibility            | Standard presentation, Reduce Transparency, Increase Contrast, and Reduce Motion; policy changes in both directions, keyboard-only use, VoiceOver, and supported audits. |
| Rendering cost           | Relevant capture/layout invariants, covered/hidden-window behaviour, and motion or profiling evidence for a performance claim.                                           |

Record exact base/head and build identity, platform, effective appearance,
accessibility policies, developer tint, trigger, owner, proposed mechanism, and
a before/after comparison capable of disproving it. Keep structural test results
separate from optical, interaction, accessibility, and performance results.
State untested OS/API branches, skipped cases, and remaining failures.

Use real desktop/compositor evidence for scene sampling. A single-window capture
can omit backdrop contribution or contain transparency displayed as black by an
image viewer. Distinguish it from a desktop capture and a fixture render; none
alone proves current optical behaviour or smoothness.

**Stop admission of the affected change** if it violates these rules, relies on
a cover instead of a causal repair, or claims acceptance without the relevant
evidence. The documented residual contrast scene in normal live-glass
presentation, escalated under
[Accessibility, foreground, and input](#accessibility-foreground-and-input), is
an open acceptance result rather than automatic STOP on that fact alone. This
does not permit masking, missing measurements, an accessibility-policy violation
or an unsupported acceptance claim. All other STOP conditions remain. An
unexplained image requires investigation. It does not establish a cause or
automatically implicate the newest change. Assess unrelated parts of a mixed
patch separately.

The Founder evaluates the visual result; engineering, interaction,
accessibility, and performance verification remain the implementer's
responsibility. A casual reaction, screenshot, experiment, or agent proposal
does not amend the design contract. A product change requires an explicit
Founder decision; current code does not supply that authorisation by itself.

### Platform references

Apple distinguishes Liquid Glass for navigation and controls from standard
materials in the content layer:
[Materials](https://developer.apple.com/design/human-interface-guidelines/materials).
Its adoption guidance favours system components and minimising interfering
custom backgrounds:
[Adopting Liquid Glass](https://developer.apple.com/documentation/technologyoverviews/adopting-liquid-glass)
and
[Toolbars](https://developer.apple.com/design/human-interface-guidelines/toolbars).
Foreground and assistive verification follow
[Accessibility](https://developer.apple.com/design/human-interface-guidelines/accessibility).
The continuous header, frozen full-content resize feedback, and prohibition on
opaque seam patches are x9bus product requirements.

### Open glass acceptance

The [glass review and migration record][glass-review] carries five open items
forward from the
[active ADR](ADR/2026-11-08-WINDOW_GLASS_OWNERSHIP.md#open-acceptance-at-the-documentation-checkpoint).
They are historical reports or missing evidence awaiting the relevant build
verification, not a claim that every issue reproduces today. Integrating this
chapter closes none of them.

| Open item                                                     | Evidence still required                                                                                                                                                                      |
| ------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Native sidebar button in Agent and Settings                   | Real pointer operation, native controls, fullscreen reveal and exit. Keyboard or hit-test success alone is insufficient.                                                                     |
| Transparent region near native controls and lower header band | Live compositor appearance and the responsible coverage/backing owner, especially with the sidebar collapsed. A window PNG alone cannot establish black paint or implicate Context.          |
| Header tone through mini → expanded → MIDI                    | Transition and settled continuity under the same scene, activation, appearance and effective tint, without opaque compensation.                                                              |
| Resize latency and transition quality                         | Real growth, shrinkage, release, cancellation and consecutive gestures, with motion or profiling evidence for a performance claim.                                                           |
| Onboarding readability and accessibility                      | Foreground readability, rendered contrast, assistive interaction and Reduce Motion. Its limited whole-window backdrop exception is already approved; its conditions still need verification. |

The small natural coloured rim remains an accepted characteristic. It is
separate from a notch, seam or uncovered-region report.

## 4. Controls, components and interaction states

Basis: [Controls and states](DESIGN_SYSTEM.md#controls-and-states) and the
shared [components](../macos/Codescribe/DesignSystem/Components.swift).

Use macOS-native interaction and accessibility behaviour. A control must
communicate its purpose and state through its label, shape, placement or
accessible value as well as its visual treatment. Colour roles and contrast
requirements belong to [the colour dictionary][colour]; typography and material
choices belong to their respective documents.

### Actions and choices

Use native small bordered buttons for row and card actions. Use `csAction()` for
flow actions; a view may have at most one prominent action, and may have none.
Use `csChoice(selected:)` for a selectable row or card. Its selected state has a
distinct edge and weight as well as its colour treatment. In prose, use
`csLink()` for a link to another place.

Use the small native switch, labelled by its row, for an on/off setting; use
native checkboxes for multi-select lists. Keep text fields identifiable by their
purpose and provide an accessible name for any adjacent icon-only action, such
as clearing search. Use native field behaviour; no new universal
field-validation pattern is established here.

Use a determinate progress bar when progress is known and the native spinner
when it is not. Progress, pending work and a completed result are distinct
states.

### Interaction and accessibility

Keyboard focus follows macOS conventions, including Full Keyboard Access. Use
`csFocusOutline()` to preserve a visible outline shaped to the control in the
active window; do not remove visible focus. Selection and keyboard focus are
separate states. Custom-drawn buttons, chips and cards retain a visible focus
treatment. Disabled actions remain recognisable as unavailable; a pressed action
provides feedback while enabled.

An icon-only or ambiguous control has a tooltip and every action has a VoiceOver
name. Preserve the full accessible label and tooltip when a visible name is
truncated. Expose relevant selected, active and unavailable states in
accessibility; a decorative glyph may be hidden only when its meaning is
available in the surrounding accessible element. Reduce Motion removes repeating
pulses and leaves a readable static representation. Do not require motion alone
to convey status.

Hover on message actions changes their text treatment without adding a fill.
Menus and context menus expose the available commands and checked policy states.
Keep navigation and independent microphone, playback and More actions as
separate targets; opening a conversation does not open its microphone.

A roster preview card is a bounded, interactive preview of already loaded
messages. Hovering or browsing it does not select the conversation or mark a
message read; opening it is an explicit action. Keep it open while the pointer
moves between its target and the card, and dismiss it after leaving both. Do not
let the card obscure the resize target. The chip hover card exposes its
displayed facts to VoiceOver. These preview patterns are specific to their
surfaces; ordinary menus and popovers keep native behaviour rather than
inheriting a carousel or hover-card design.

## 5. Status, indicators and iconography

Basis: [Bus markers](DESIGN_SYSTEM.md#bus-markers),
[iconography](DESIGN_SYSTEM.md#iconography), and the scoped roster/receipt
patterns in [Overlay presentation](OVERLAY_PRESENTATION.md).

Use SF Symbols through the shared `CSIcon` roles. When touching a raw
system-symbol call, route it through the owning role. New non-SF glyphs require
founder consent, legibility in both appearances and an accessible name. Do not
use emoji or a custom icon font in the interface. For status, pair a meaningful
glyph with plain explanatory text where the surface allows it; use a live status
pill for live state and a status badge for settled state. Warning and error
notices use distinct warning and error symbols with readable words. A spinner
with a pending label is not a success or delivery receipt.

### Recording and settled results

The overlay header uses its
[recording light](../macos/Codescribe/Screens/Overlay/OverlayRecordingLight.swift),
not a second live-status capsule. Hold-to-talk is steady, hands-free recording
may pulse, and transcribing uses an arc rather than the recording shape. A
finished take has no recording lamp. Tooltip and VoiceOver text name the state
and explain its meaning; semantic colour roles come from the colour contract.
With Reduce Motion, the static shape and description still communicate state.

A waveform presents available live input, not a claim about recognized speech.
The current
[input meter](../macos/Codescribe/Screens/Overlay/WaveformView.swift) does not
treat missing or delayed audio blocks as measured silence. Do not reinterpret
missing input as a silence or speech verdict.

For settled credential or permission state, an empty circle means saved but
untested; a check means verified. Neither is a live activity signal. Keep the
state word and accessible explanation consistent with the glyph.

### Bus: separate questions, separate signs

| Question                              | Presentation                                                                                                                                                                                      |
| ------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Is the agent present?                 | Presence mark before its name; a disconnected row is dimmed and remains available for history.                                                                                                    |
| Is voice active?                      | The open channel and playback have their own voice indicators; the speaking agent's mark blinks when motion is allowed. Its chip may show a speaking dot before the digit without changing width. |
| Is there an unread reply?             | A dot or count after the name, on the chip or in its corner, according to the surface.                                                                                                            |
| What happened to my outgoing message? | A receipt or explanation beside the message or its preview, not a presence dot.                                                                                                                   |

On named roster rows and cards, place the channel number, presence mark and name
together; reception marks follow the name. Bar chips are the explicit exception:
they carry no ordinary presence dot or disconnected ring. They dim when
disconnected, and their hover card provides presence details. During an agent's
spoken reply only, a speaking dot appears before the circled digit within the
existing chip width. A filled presence mark denotes a connected agent; an empty
ring denotes disconnection; a circled question mark denotes unavailable
presence; the system sleep symbol denotes Do not disturb. A stalled reader has
its own mark and explanation, distinct from sleep and disconnection. The exact
stalled glyph is an unresolved source difference; this draft does not select a
replacement. When the moon is on, sleep takes precedence over the stalled
presentation. Channel 0 uses an antenna in place of an agent presence mark.

Direct voice to an agent and the agent's spoken reply use the voice role
specified in [the colour dictionary][colour], with microphone and speaker
controls providing direction context. Dictation in a composer is a different
input mode; see [Dictation colour][dictation]. With Reduce Motion, a speaking
dot is static; microphone and speaker controls remain distinct.

Unread uses a corner dot on bar chips, a row-end dot in the agents list, a count
badge in the bus sidebar and a separate count capsule beside a folded rail pill.
The hover card can state the unread count. The agents button's unread dot covers
channel 0 and inbox 10. A preview or carousel visit does not itself mark a
conversation read. Keep the unread badge visible when space is tight.

The antenna and moon represent different reception policies. The antenna's
ordinary and struck-through forms distinguish channel 0 membership; the filled
and outline moon distinguish Do not disturb on and off. Their state agrees with
the corresponding menu checkmarks. Turning off channel 0 does not turn off
direct messages; Do not disturb holds messages. Toggling either policy does not
open a conversation or microphone.

### Delivery and notices

A single check means a copy was accepted. A thin double check means
**Delivered**; a heavier double check and the word **Acknowledged** mean the
agent confirmed receipt. An acknowledgement is not a claim that the agent
understood or completed the work. Show the mark and word under a message; a
compact roster mark has a descriptive tooltip and accessible text tied to that
outgoing message's own time. A held message is described as **Held**, without a
receipt mark by the name. Skipped and unreceipted deliveries need distinct signs
and explanations; sending failure is stated in words. Queue admission or
provider acceptance is not a delivered or acknowledged receipt.

These are presentation meanings, not a definition of how delivery,
acknowledgement, presence or stalled state is computed. The underlying mechanics
belong to [the bus contract](TRANSCRIPT_BUS.md); the detailed roster and preview
behaviour belongs to [Overlay presentation](OVERLAY_PRESENTATION.md).

## 6. Product surfaces and presentation patterns

Use shared rules unless a surface-specific pattern below qualifies them. Agent,
Settings, tray and onboarding descriptions identify the current composition;
they do not turn every implementation detail into a new product requirement.
[Overlay presentation](OVERLAY_PRESENTATION.md) retains detailed geometry and
mechanics. A view presents capture, conversation and delivery state without
becoming their owner.

### Agent and Context

The current Agent window uses a native split view: a thread rail on the side and
the conversation in the detail column. The conversation has a scrolling message
area and a composer dock. Its integrated header contains the conversation
identity when present, width mode, Context, pin and conversation menu. Sidebar
visibility is a user choice shared by the toolbar and native divider
interactions.

The current Context control opens a transient card over the conversation's upper
trailing corner. It presents available conversation facts and an entry to tool
settings; it is not another settings editor. The card narrows to available space
and scrolls vertically when necessary. At narrow header widths, Context becomes
an icon while retaining its accessible name and tooltip. Opening or closing it
is presentation state and does not alter the conversation or its draft.

### Settings

The current Settings window uses a searchable native sidebar of grouped sections
and a detail pane. A section is one sidebar row; its subdivisions appear as tabs
within the detail. Search can reveal a section through its tabs and land on the
relevant tab; deep links can land at a specific setting. Tab labels keep their
fitting width: when the strip does not fit, it scrolls horizontally instead of
widening or clipping the detail pane. The sidebar can be folded without
replacing the selected detail.

### Overlay forms

The overlay has Mini, Bar (MIDI) and Window forms. Mini at rest is content-sized
and presents close, transcription, microphone, Agents and preview controls; it
has no channel map, counter, waveform, timer or pin. A live take adds its
waveform, clock and applicable channel circles while preserving the upper-right
placement point; it returns to its resting width afterwards. A click on free
header background changes between compact forms; controls, resize bands and an
actual drag keep their own actions. The preview chevron's menu also offers Mini,
Bar and Window explicitly. No form adds a processing caption below the bar; the
phase remains available to assistive technology.

Showing the overlay or using its chrome does not take keyboard focus from the
application being dictated into. An explicit interaction with transcript text
can take focus for native selection, copying or the existing editing flow. The
[native panel](../macos/Codescribe/Screens/Overlay/DictationOverlayWindow.swift)
and
[transcript text view](../macos/Codescribe/Screens/Overlay/LiveTranscriptTextView.swift)
own this distinction; a hover preview remains non-key.

The channel map is an opt-in bar presentation. Its shared-channel chip leads the
agent chips and carries the shared channel's display name. Agent names retain
the spelling provided by their owners. Choosing a chip navigates to the
conversation; it is distinct from a microphone action. The map may use one or
two rows, without changing the meaning of its markers. Mini has no map. The
Agents control offers an interactive quick list on hover when appropriate; it is
suppressed when the full roster is already visible. This list offers the inbox
when available and the bound agents, while channel 0 remains on the bar rather
than appearing as another list row.

A roster row reserves separate targets for conversation navigation, audio and
secondary actions. Its identity, clock, descriptor, preview and status remain
legible; long names have their full tooltip and accessibility label. An
unselected row or folded rail entry can show a bounded recent-message carousel
without selecting the conversation. The preview remains reachable across the
pointer gap and does not take keyboard focus. The bar's shared-channel chip can
show its carousel even when that conversation is selected. Agent-chip hover
cards are non-interactive; their exact contents need reconciliation between the
existing contracts before they are prescribed here. Marker meanings and
accessible descriptions are governed by the
[design system](DESIGN_SYSTEM.md#bus-markers).

### Bus window and canvases

The horizontal Bus window keeps the current conversation header and its actions
visible with either the full roster or folded rail. The standard composer
reserves space beneath the message viewport; the shared Intercom presentation
uses its floating composer arrangement. Viewing a conversation, the named text
destination and the microphone indication are separate. A missing text
destination stays visibly unavailable with a usable chooser. Folding the roster
preserves the current conversation and draft. The Agents rail and reveal control
are available before a conversation is selected; the transcription canvas
instead presents its own transcript actions.

The full Agents column pins the shared channel and human inbox above the
scrolling agent rows. Each has its own selection target, unread indicator and
hover; previews stay in hover cards. The shared channel's controls remain
together. The list has no separate Agents title row: one fold control sits in
the top-right band without consuming a row or scrolling away. Its counterpart
stays in the same band on the folded rail. The divider remains an additional
drag interaction, not a second visible fold button.

Transcription and Agents share a native panel but retain independent last
expanded sizes. Mini and Bar dimensions do not overwrite those sizes. Switching
forms or canvases preserves the fold control's screen position where the display
permits; explicit placement and edge dragging retain their own behaviour.
Opening the full Agents canvas hides floating Intercom windows without closing
their instances; entering Intercom hides the default Agents widget. Visibility
changes do not change drafts, recipients or microphone state.

### Reading, history and supporting content

Keep reading position distinct from generation state. In the current
[Agent conversation](../macos/Codescribe/Screens/AgentChat/MessageList.swift),
new content follows the live edge only while the person is following it.
Scrolling back pauses that following; **Current** explicitly returns to the live
edge, and **Show earlier** reveals older turns. Ending a stream neither jumps
the viewport nor removes the way back. These controls navigate the reading
surface; they are not live-status badges.

Messages, code and quoted callouts remain content. The current
[message components](../macos/Codescribe/Screens/AgentChat/ChatComponents.swift)
provide selectable code, a Copy action and a textual Copied confirmation. A
folded oversized message limits the displayed payload; copying the message still
exports its full text. Preserve that distinction rather than silently copying
only the visible excerpt. Rendering budgets and highlighting mechanics stay with
their existing owners; typography and semantic colour roles stay in their
dedicated contracts.

### Intercom and fiszki

Intercom offers horizontal and vertical layouts. Horizontal prioritizes names
and separate audio and focus controls over waveform space at wide widths.
Vertical is an independent desktop group that can remain available while the
main overlay is closed or folded. Its header and agent pills form a group; free
header space drags it, and the wordmark folds it. When the group is taller than
the display, bounded navigation exposes full-size pills rather than shrinking
them. Message scrolling remains local to the expanded conversation.

Hovering a vertical pill reveals information and a preview without taking
keyboard focus. Clicking its name expands that conversation in place with
messages, draft, attachments and Send. Closing the expanded card retains its
draft. A deliberate drag of the detach grip or resizing an expanded group card
makes an independently placed window; a motionless click does not detach it.

A detached conversation window is a **fiszka**: a durable view instance of a
shared conversation, with its own position, size and window state. One agent has
one open fiszka; while detached, its group row is dimmed and brings the existing
window forward instead of making a duplicate. Restore preserves the instance's
presentation without starting capture or resending. If its exact owner is
unavailable, saved content remains readable and live actions withdraw. Minimize
and close operate on the window, not the agent. Mini fiszki retain identity and
audio controls; their close control appears on hover without moving those
controls. Open group cards and detached fiszki use a single-row title with the
descriptor on that line.

Resizing the attached group scales its attached cards together and persists
group zoom; detached fiszki retain independent geometry and ordinary text scale.
The roster and conversation have independent fold controls: revealing the roster
requests a side column, and the window grows to the split floor when the display
permits. Narrowing or resizing alone does not silently fold either pane.

Current composition entry points:
[Agent](../macos/Codescribe/Screens/AgentChat/AgentChatView.swift),
[Context](../macos/Codescribe/Screens/AgentChat/AgentContextPanel.swift), and
[Settings](../macos/Codescribe/Screens/Settings/SettingsView.swift). Their
source structure supports the descriptions above; it does not establish runtime
acceptance.

### Tray and onboarding

The current [tray](../macos/Codescribe/Screens/Tray/TrayMenuView.swift) is a
compact status-item panel with status and notices followed by primary actions,
quick settings and expandable Notes and Diagnostics groups. Help, About and Quit
remain accessible in the panel. Its disclosures collapse when the panel closes.

The current
[onboarding window](../macos/Codescribe/Screens/Onboarding/OnboardingView.swift)
places a fixed progress header and navigation footer around one reading column.
The step heading stays in place while the step body scrolls and transitions.
Back is offered when available, Skip on the optional API-key step, and the
primary action reflects the current step; Finish is unavailable until its
readiness condition is met. Each wizard step should ask one question and use at
most one explanatory sentence, as specified in the
[design system](DESIGN_SYSTEM.md#interface-language).

## 7. Motion, transitions and responsiveness

Basis: [Motion](DESIGN_SYSTEM.md#motion), shared
[CSMotion](../macos/Codescribe/DesignSystem/Motion.swift), and the
[resize boundary](OVERLAY_PRESENTATION.md#resize-feedback-and-performance-boundary-2026-11-08).

Use `CSMotion` and its existing surface owners; do not add another tempo or
animation catalogue. Motion communicates live activity; at rest, recurring
motion stops. Waveforms respond while listening, live status indicators may
pulse or ripple, the hands-free recording lamp pulses, and the processing lamp
indicates transcription. Streaming and dictated text may carry an activity
marker. Hover and entrance feedback are brief and purposeful. Message-action
hover changes the text treatment rather than adding a filled background.
Repeating animation belongs only to the active state; remove its animated view
when it becomes idle. Hidden or occluded surfaces must not keep decorative
animations running.

Reduce Motion suppresses ripples and pulses, pauses clock-driven lamps, and
reduces or replaces automatic repetitive movement and large transitions. State
remains understandable in its static presentation. Direct pointer tracking and
the frozen resize interaction remain available.

Mini, bar (MIDI), and expanded window are distinct presentations of the same
interface. Transitions preserve controls and their meaning; mini's live
expansion keeps its anchored edge and avoids clipping controls. With Reduce
Motion that change occurs in one step. A deliberate click on free header space
can change presentation; controls, resize gestures and drags do not become
presentation switches. Each expanded canvas retains its own size; mini and bar
dimensions do not overwrite it.

During expanded-window resize, show frozen content feedback while the source
frame stays fixed. Commit the final geometry on release; cancellation restores
the original state. Do not reflow the live reading content at pointer frequency.
Keep the existing visibility and covered-conversation rendering gates: a covered
conversation can return without reflow, and hidden surfaces do not alter drafts,
recipients, or microphone state. Material continuity and optical acceptance are
governed by [Glass and surfaces](#3-glass-chrome-and-surfaces); resize mechanics
remain in
[Overlay presentation](OVERLAY_PRESENTATION.md#resize-feedback-and-performance-boundary-2026-11-08).

## 8. Accessibility and adaptive behaviour

Use native keyboard behaviour, including Full Keyboard Access, and retain a
clearly visible focus indication for keyboard navigation. Every action needs a
meaningful VoiceOver name; icon-only or ambiguous controls also need a tooltip.
Expose meaningful state and progress to assistive technology, with a logical
reading order. Colour alone must not communicate state: pair it with a glyph or
words.

Respect the system's Reduce Transparency, Increase Contrast and Reduce Motion
settings. Preserve readable foregrounds in light and dark appearances and across
the surfaces they meet. The [Glass and surfaces](#3-glass-chrome-and-surfaces)
section owns material-specific accessibility and acceptance; [Color
dictionary][colour] owns colour and contrast details. Do not infer rendered
contrast or accessibility acceptance from palette values or code alone.

Text scale is independent for the overlay, Agent chat and Intercom. Reading
surfaces scale fully: text wraps and rows or columns grow instead of cutting off
enlarged content. Compact surfaces retain their documented bounds: the bar
scales partially and mini remains compact. The hover card's exact scaling rule
remains a [source difference](#unresolved-source-differences); this draft does
not select one. A compact name may be shortened when its full text is available
in the panel. Allow for longer localizations and constrained widths: wrap
reading text, or truncate structurally single lines with an ellipsis; do not
automatically shrink text to fit. Preserve available actions and their
accessible names as layouts adapt. See [Typography][typography] for the
surface-specific scale and text rules and [Localization](LOCALIZATION.md) for
translation and layout guidance.

## 9. Design ownership and change boundaries

### One owner per subject

This proposed master owns the interface's composition, visual and interaction
principles, presentation patterns, and declared surface exceptions. It routes to
the following subjects instead of redefining them.

| Subject                           | Single owner and boundary                                                                                                                                                                                                    |
| --------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Typography                        | [Typography][typography]: faces, type roles, size floors, metrics owners, text scale and long-text rules. This master specifies how layout accommodates them.                                                                |
| Colour                            | [Colour dictionary][colour] and the focused [Dictation colour][dictation] contract: semantic roles, permitted contexts, tokens, values and contrast criteria. No palette is created here.                                    |
| Interface wording and translation | [Localization](LOCALIZATION.md), with the existing [interface voice](DESIGN_SYSTEM.md#interface-language): copy, glossary and translation. This master requires readable, operable localized layouts.                        |
| Brand and naming                  | [Naming](NAMING.md) and the existing [wordmark and mark rules](DESIGN_SYSTEM.md#wordmark-and-mark). The planned `BRAND.md` will own brand when admitted; its absence grants no permission to redesign it here.               |
| Overlay geometry and mechanics    | [Overlay presentation](OVERLAY_PRESENTATION.md): geometry owners, window profiles, preview capture, divider/group mechanics and reuse of projections and commands. This master states the visible result and its exceptions. |
| Presence, delivery and transport  | [Transcript bus](TRANSCRIPT_BUS.md) and its existing state/command owners. This master describes signs and placement, never recomputes presence, stall, acknowledgement or unread.                                           |
| Technical ownership               | [Architecture](ARCHITECTURE.md), [Primitives](PRIMITIVES.md), [Delivery route](DELIVERY_ROUTE.md) and the relevant runtime contracts. No new recorder, reducer, route or configuration authority is introduced here.         |

The prepared glass fragment has been integrated into section 3, rather than
rewritten. Its [migration record][glass-review] maps G1–G7 and STOP to the named
subsections and preserves the open acceptance above. Until routing is admitted,
the [active glass ADR](ADR/2026-11-08-WINDOW_GLASS_OWNERSHIP.md) remains the
operative contract; the fragment is not another independent owner.

### Execute a rule; obtain a decision to change one

An agent may repair an implementation within an established rule: fix spacing or
alignment, use the owning token, restore keyboard focus or a native hit target,
correct clipping, or make a state follow its agreed presentation. Choose the
responsible existing owner and preserve the affected user path. A repair still
needs proportionate verification; calling it cosmetic does not exempt changes to
bounds, materials, focus or meaning.

Monika or Maciej decides a new rule or exception: departure from a macOS
component or the HIG; a new control pattern; a new or changed status sign or
meaning; a colour role or permitted context; brand or type-system changes; and
changes to the approved material boundaries. Use the specific subject's contract
for its decision boundary. Prepare the concrete proposal and its tradeoffs;
current code, an agent's preference or an experiment is not approval. When it is
unclear whether a change executes a rule or sets one, present the decision
before changing the rule.

### Unresolved source differences

The following differences are intentionally unresolved by this consolidation.
Preserve the applicable active contract while a product decision and the
corresponding documentation reconciliation are pending; do not choose whichever
source is convenient for an implementation.

| Topic                     | Difference requiring reconciliation                                                                                                                                                                                                                                                 |
| ------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Selected Bus conversation | The active DS specifies neutral selection; the PR #20 colour dictionary includes conversation selection in the user's accent. This master establishes neither a new tint nor a changed selection treatment.                                                                         |
| Stalled mark              | The active DS specifies an exclamation mark in the connected dot; the current status view uses a muted `minus.circle` and attributes it to a later decision. The source comment is not independently verified decision evidence.                                                    |
| Agent-chip hover card     | DS lists policy, unread and shortcut facts and excludes a message's fate. Overlay presentation and the current card include recent outgoing/incoming information. The card's final content needs one agreed specification.                                                          |
| Compact adaptation        | DS and proposed Typography describe hover-card scaling differently; Overlay presentation contains both shared fold-position and Mini-inset wording. Exact compact adaptation must be reconciled without losing readable text, available actions or the documented placement anchor. |

Other differences have explicit scopes: the roster's compact receipt treatment
is distinct from a message footer; Agent/Settings header elements may leave
whole while ordinary single-line names use the typographic truncation rule. The
master describes the unread indicator, not the events that clear it. The latest
documented direct-voice colour decision is routed through the focused dictation
contract; the older DS wording is not reproduced here.

### Verification and admission

Verify a change against its source of authority, the final implementation and
the actual affected interaction. Keep four conclusions separate: documentary
agreement, source/structural correctness, runtime behaviour, and product
acceptance. None proves the next by itself. A screenshot can support a visual
comparison but cannot establish keyboard operation, moving transitions or resize
latency. HTML component renditions illustrate a pattern; they are not the native
SwiftUI implementation or proof of optical glass. Their web tokens do not create
another app token system. The Founder evaluates the visual result; the
implementer retains responsibility for engineering, interaction, accessibility
and performance evidence.

For surface changes, use the
[glass acceptance matrix](#repair-boundaries-and-change-acceptance) and its STOP
rule. For other controls, exercise the changed path with pointer, keyboard and
relevant assistive settings, including narrow layouts and longer localized text.
Record the build and effective settings; leave unsupported or untested cases
explicitly open. Existing implementation gaps, including those recorded in the
colour dictionary's accessibility notes, are not made compliant by describing
the intended behaviour here.

Admission of this master requires a single coordinated documentation cut: route
existing entry points to the admitted interface rules, replace overlapping rules
with navigation to their owner, retain specialized contracts, reconcile the
source differences above, and preserve the G1–G7/STOP map and every open
acceptance item. This draft neither retires sources nor authorizes those edits.
Do not leave two active interface or glass standards after that migration.

<!-- PR #20 references are pinned because these domain documents are absent from
     this branch's base. Replace with local links in the admitted migration. -->

[typography]:
  https://github.com/vetcoders/x9bus/blob/c3db6455a53f9b271d53452436828da3fe1eb86e/docs/TYPOGRAPHY.md
[colour]:
  https://github.com/vetcoders/x9bus/blob/c3db6455a53f9b271d53452436828da3fe1eb86e/docs/COLOR_DICTIONARY.md
[dictation]:
  https://github.com/vetcoders/x9bus/blob/c3db6455a53f9b271d53452436828da3fe1eb86e/docs/DICTATION_COLOR.md
[glass-review]:
  https://github.com/vetcoders/x9bus/blob/c3db6455a53f9b271d53452436828da3fe1eb86e/docs/GLASS_REVIEW_AND_MIGRATION.md
