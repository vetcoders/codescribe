> **Proposal — not binding.** This is an integration fragment for the future
> `docs/INTERFACE.md`. The [active glass ADR](ADR/2026-11-08-WINDOW_GLASS_OWNERSHIP.md)
> remains authoritative until the documentation migration is admitted.
> [Review and migration notes](GLASS_REVIEW_AND_MIGRATION.md) preserve the rule map,
> open acceptance items and migration targets.

## Glass, chrome, and surfaces

x9bus uses native macOS materials to create a calm, coherent interface with
optical depth. Glass carries navigation and controls; reading surfaces support
sustained attention. The two layers must remain distinct in purpose and belong
to one considered window composition.

These rules apply to Agent, Settings, onboarding, and the overlay in mini,
MIDI, and expanded forms. Other consumers of the shared surfaces inherit the
same ownership, accessibility, and verification requirements. Membership in
this family does not make every card, form, or conversation a glass surface.

### Material character

Use public AppKit and SwiftUI materials for their intended roles. Prefer
standard navigation, controls, toolbars, and scroll-edge behaviour when they
meet the product requirements. A custom composition needs an explicit unmet
requirement, an explanation of why the standard component is insufficient,
and a controlled comparison. A particular view class or hierarchy is never
the visual goal.

Chrome glass must remain a live optical material. Colours, shapes, and moving
content remain perceptible through its blur, diffusion, and refraction.
Letters visible behind glass are not a defect by themselves. Foreground
information and controls must remain readable and usable without erasing the
scene into a uniform milky field.

A static blur, reduced window opacity, a stack of translucent rectangles, or
the presence of a glass API does not establish this result. Transparent gaps
with sharp, untreated background content do not provide the required material.
Desktop sampling and the treatment of content scrolling inside the window
are separate behaviours; verify both.

Use semantic materials and the design system's colour roles. Let macOS adapt
them to appearance, activation, contrast, and the scene. A sidebar, header,
and reading canvas need a harmonious temperature, depth, and tone, rather
than identical RGB values or a fixed colour under every backdrop.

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
header, duplicate material, or alternate renderer beside it. A temporary
preview of a hidden source is not permission for overlapping permanent owners.

### Window composition and joins

Agent and Settings have one header level. Glass spans the detail area from
the sidebar boundary to the right window edge, with the real branding, view
identity, and relevant actions composed in that band. Separate oval islands,
uncovered spaces between groups, duplicate identity, and an added title row
do not satisfy the requirement.

Collapsing the sidebar must preserve coherent material coverage around the
native controls as well as their input reachability. An exclusion needed for
clicks does not justify a visual hole. Sidebar expansion, minimum and normal
window widths, window movement and display changes, and supported fullscreen
entry, toolbar reveal, and exit must preserve the composition and safe areas.
Native controls, search, and actions must remain visible and reachable. As the
window narrows, the header sheds whole secondary elements in a fixed order
instead of clipping or truncating them: the caption leaves first, then an
action may compact to its icon while staying operable, and the view title
leaves last. An element is shown whole or not at all. Shedding never removes
an action or a native control, and the full composition returns when the width
does.

Reading canvases must not extend into chrome sampling regions. Preserve their
bottom coverage and the readable area below native chrome when establishing
a window minimum. Opening a card, narrowing a window, or restoring a saved
size must not clip the composer or other essential content below the window.

Natural optical rims and subtle system separation are allowed. The small
coloured native rim is not a defect to eliminate. This does not approve a
painted rainbow border, accidental notch, uncovered strip, heavy artificial
edge, or activation-sensitive discontinuity. Investigate the owner of an
unexpected boundary before changing it.

Header height, material bleed, clip geometry, and accessory placement are
implementation choices. They may change through an evidenced repair that
preserves the result, native controls, and reading boundaries. Do not turn
one construction's point values into permanent design requirements.

### Reading comfort and the glass boundary

Conversations, code, settings, and explanatory text need quiet, neutral
surfaces. Use the shared sheet and reading-surface policies, including the
user's appearance-specific shade. Keep text, message bubbles, forms, and
cards in the content layer; do not add a glass effect to each item to create
family resemblance.

A reading veil belongs to its reading-surface owner and stays inside that
surface's bounds. Its presence is not permission to put a veil behind chrome
or increase opacity to conceal a join. The neutral Context card and opaque
accessibility canvases likewise retain their separate purposes.

Onboarding retains its whole-window glass appearance as a deliberate, limited
exception to the separation of glass chrome from reading content. Content
readability is a condition of this exception. Navigation and actions remain
distinguishable from the reading column, with comfortable foreground text
throughout the flow and the same accessibility requirements as other surfaces.
The exception applies to the wizard's shared backdrop; it does not authorise
glass on every card, form, or step, or establish a general rule for large
reading areas. Changing this material boundary requires an explicit product
decision and the corresponding readability and accessibility evidence;
neither silent glass removal nor an added opaque cover is authorised by a
general preference for content materials.

### Continuity through presentation changes

The same header retains its material character when content opens and when
the overlay changes mini → expanded → MIDI. At unchanged settings, opening
the body must not turn the header into a conspicuously different grey or cream
plate. Compare under the same scene, activation, appearance, and effective
tint. Native adaptation can change individual pixels; pixel equality across
different scenes is not required.

Preserve the distinction between live chrome and quiet content throughout the
transition and at rest. Do not equalise modes by making them opaque, extending
reading backing under the header, or weakening reading comfort. Geometry,
corner joins, foreground placement, and material coverage must remain coherent
during the transition, not only after it settles.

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

Require text contrast of at least 4.5:1, measured against the rendered
effective material in the scenes listed under change acceptance. When a scene
fails, repair the foreground: its semantic colour, weight, size, placement, or
the system's own vibrancy treatment. Do not reach the ratio by increasing veil
or tint opacity, adding backing, or flattening the glass; those remain
forbidden seam and tone covers.

If text over live glass still falls below the applicable threshold in a
contrasting scene after the foreground has been repaired, record the scene,
the measured ratio and the element as an open result and bring it to the
Founder. In normal live-glass presentation, this documented residual result
does not by itself trigger automatic STOP and does not close acceptance. It
is neither an automatic pass nor a reason to remove the material. Under
Increase Contrast and Reduce Transparency the opaque policy applies and the
applicable thresholds must hold, subject only to the existing system-secondary
product exception stated below; glass supplies no additional exception.

The reduced 3:1
threshold applies only to large-scale text: at least 18 pt, or at least 14 pt
when bold. Bold text below 14 pt still requires 4.5:1; weight alone does not
qualify for the lower threshold. These size and contrast criteria follow
[WCAG 2.2, Contrast (Minimum)](https://www.w3.org/WAI/WCAG22/Understanding/contrast-minimum.html).
Meaningful icons and indicators require 3:1.

The existing x9bus exception for system secondary text using
`secondaryLabelColor`, which can fall below 4.5:1 on light surfaces, is a
product exception, not a WCAG exemption or a claim of conformance. It does
not waive contrast for custom muted ink or permit essential information to
become unreadable. Evaluate foreground contrast against the rendered effective
material in both appearances, activation states, relevant accessibility
policies, and contrasting scenes. A ratio between palette constants cannot
certify text over moving glass.

Passive material and decorative edges must not intercept clicks, keyboard
focus, selection, scrolling, dragging, or resizing. Native controls retain
their real implementation. Foreground actions stay usable at minimum width,
with the sidebar open or closed. A hover must not take keyboard focus; visual
window activation alone is not evidence of where keyboard input goes.

Preserve visible keyboard focus, native focus behaviour including Full Keyboard
Access, meaningful accessible names and states, and logical reading order.
Verify changed controls with keyboard-only operation, VoiceOver, and supported
Accessibility Inspector checks. An accessibility-tree entry or a successful
hit test does not prove that the action works. Record tool limitations and
leave the corresponding direct checks open until performed.

### Resizing and rendering cost

During expanded-overlay edge resizing, show a frozen image of the full
foreground content. Capture once per gesture and reuse it. Keep glyphs at
their original size; clip rather than stretch text or reflow Markdown at
pointer frequency. The source window retains its layout until the gesture
commits.

The backdrop follows the preview bounds, including newly exposed space. The
header keeps its own live chrome and appearance policy, ending at the body
join; the reading material and veil remain below it. The frozen foreground
must not carry an old-sized opaque canvas, old rounded corners, or accumulated
pixels from earlier preview frames.

Release commits the final geometry and lays out the real content once.
Cancellation restores the original geometry, visibility, opacity, and input
state. Consecutive gestures must leave no stale preview or duplicate header.
Detached groups keep their separate header-only feedback; divider gestures
keep their existing deferred-layout contract. Both mechanics are specified in
[Overlay presentation — resize feedback and performance boundary](OVERLAY_PRESENTATION.md#resize-feedback-and-performance-boundary-2026-11-08).

Preserve scoped observation, coalesced projections, covered-conversation
rendering gates, and hidden/occluded animation gates. Covered glass controls
must not remain visibly floating over replacement content. Do not restore
expensive live Markdown reflow, per-frame UI work, or hidden decorative
animation to repair a visual defect. Idle UI schedules no decorative animation;
native material adaptation remains live.

Smoothness is part of the visible result. Still frames, capture counts, and
geometry tests do not establish latency or frame pacing. Compare actual
gestures and retain a profile when needed; unequal manual gestures are not
a matched performance benchmark. A reported lag remains unresolved until
the relevant running path is checked.

### Repair boundaries and change acceptance

Repair the cause of a seam, gap, tone jump, or unreadable foreground. Inspect
surface ownership, backing, coordinates, clipping, safe areas, and sampling.
Do not conceal the defect by:

- adding an opaque wash, stripe, or backing above or below chrome glass;
- bleeding a reading canvas into chrome, including a small negative padding
  or offset used to cover a seam;
- increasing veil or tint opacity, adding duplicate material, or drawing a
  synthetic border or shadow merely to hide the discontinuity;
- removing glass, suppressing all background letters, or disabling native
  adaptation to make captures match;
- selecting, hiding, or modifying private system views.

Do not remove or suppress a system window background as a purported repair
before establishing its role and the effect of its removal. Diagnostic
experiments are not product mechanisms. Material bleed beyond a legitimate
clip is different from painted masking, but still requires proof of coverage,
native-control reachability, and the intended optical result.

The prohibition on seam masking is an x9bus product rule. It does not claim
that Apple forbids every dimming layer in every context. Approved reading
surfaces, the neutral Context card, and accessibility policies are preserved;
none is a precedent for covering ordinary chrome.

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
accessibility policies, developer tint, trigger, owner, proposed mechanism,
and a before/after comparison capable of disproving it. Keep structural test
results separate from optical, interaction, accessibility, and performance
results. State untested OS/API branches, skipped cases, and remaining failures.

Use real desktop/compositor evidence for scene sampling. A single-window
capture can omit backdrop contribution or contain transparency displayed as
black by an image viewer. Distinguish it from a desktop capture and a fixture
render; none alone proves current optical behaviour or smoothness.

**Stop admission of the affected change** if it violates these rules, relies
on a cover instead of a causal repair, or claims acceptance without the
relevant evidence. The documented residual contrast scene in normal live-glass
presentation, escalated under [Accessibility, foreground, and input](#accessibility-foreground-and-input),
is an open acceptance result rather than automatic STOP on that fact alone.
This does not permit masking, missing measurements, an accessibility-policy
violation or an unsupported acceptance claim. All other STOP conditions remain.
An unexplained image requires investigation. It does not
establish a cause or automatically implicate the newest change. Assess
unrelated parts of a mixed patch separately.

The Founder evaluates the visual result; engineering, interaction,
accessibility, and performance verification remain the implementer's
responsibility. A casual reaction, screenshot, experiment, or agent proposal
does not amend the design contract. A product change requires an explicit
Founder decision; current code does not supply that authorisation by itself.

### Platform references

Apple distinguishes Liquid Glass for navigation and controls from standard
materials in the content layer: [Materials](https://developer.apple.com/design/human-interface-guidelines/materials).
Its adoption guidance favours system components and minimising interfering
custom backgrounds: [Adopting Liquid Glass](https://developer.apple.com/documentation/technologyoverviews/adopting-liquid-glass)
and [Toolbars](https://developer.apple.com/design/human-interface-guidelines/toolbars).
Foreground and assistive verification follow
[Accessibility](https://developer.apple.com/design/human-interface-guidelines/accessibility).
The continuous header, frozen full-content resize feedback, and prohibition
on opaque seam patches are x9bus product requirements.
