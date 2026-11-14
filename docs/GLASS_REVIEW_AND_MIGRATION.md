# Glass review and migration

> Supporting review and migration record, not a design contract.
> [GLASS_AND_SURFACES.md](GLASS_AND_SURFACES.md) is a non-binding proposal for
> the future `INTERFACE.md`. The [active ADR](ADR/2026-11-08-WINDOW_GLASS_OWNERSHIP.md)
> remains authoritative until migration is admitted.

This record gives the proposal's verification and migration material a home
in the repository. It does not claim that the running UI has passed optical,
interaction, accessibility or performance acceptance. Application code and the
active ADR are unchanged by this documentation review.

## Rule map

Use this map when resolving G-number references or moving their requirements.
The proposal preserves their content without continuing the old numbering.

| Existing rule                              | Proposal section                                                                                                                                                                            |
| ------------------------------------------ | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| G1 — live optical glass                    | [Material character](GLASS_AND_SURFACES.md#material-character) and [Accessibility, foreground, and input](GLASS_AND_SURFACES.md#accessibility-foreground-and-input)                         |
| G2 — coherent window composition           | [Window composition and joins](GLASS_AND_SURFACES.md#window-composition-and-joins)                                                                                                          |
| G3 — one owner per surface and role        | [Surface roles and ownership](GLASS_AND_SURFACES.md#surface-roles-and-ownership) and [Reading comfort and the glass boundary](GLASS_AND_SURFACES.md#reading-comfort-and-the-glass-boundary) |
| G4 — causal repair, no opaque masking      | [Repair boundaries and change acceptance](GLASS_AND_SURFACES.md#repair-boundaries-and-change-acceptance)                                                                                    |
| G5 — continuity between presentation modes | [Continuity through presentation changes](GLASS_AND_SURFACES.md#continuity-through-presentation-changes)                                                                                    |
| G6 — accessibility and interaction         | [Accessibility, foreground, and input](GLASS_AND_SURFACES.md#accessibility-foreground-and-input)                                                                                            |
| G7 — resize and hidden-window performance  | [Resizing and rendering cost](GLASS_AND_SURFACES.md#resizing-and-rendering-cost)                                                                                                            |
| STOP / change admission                    | [Repair boundaries and change acceptance](GLASS_AND_SURFACES.md#repair-boundaries-and-change-acceptance), including the Founder-approved handling of a documented residual contrast scene   |

The approved residual-contrast handling is limited to normal live-glass
presentation after foreground repair, measurement and escalation to the Founder.
It neither passes that scene nor closes acceptance. Masking, unsupported
acceptance claims and other STOP conditions remain prohibited. The existing
system-secondary product exception remains explicit; it is not WCAG conformance.

## Carried-forward open acceptance

The [ADR's open-acceptance list](ADR/2026-11-08-WINDOW_GLASS_OWNERSHIP.md#open-acceptance-at-the-documentation-checkpoint)
contains five items. They are retained here so migration cannot silently discard
them. These are historical reports or evidence gaps awaiting the relevant
verification, not a claim that every issue reproduces on the current build.
A design decision and runtime acceptance are separate records.

| Item carried forward                                          | What remains to be established                                                                                                                                                                                                                 |
| ------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Native sidebar button in Agent and Settings                   | Actual pointer operation of the repaired route, native controls and fullscreen reveal/exit. Keyboard success or a coordinate/hit-test assertion alone does not close it.                                                                       |
| Transparent region around native controls / lower header band | Live compositor appearance and the responsible coverage/backing owner, especially with the sidebar collapsed. A single-window PNG does not establish black paint or blame the Context card.                                                    |
| Header tone change mini → expanded → MIDI                     | Material continuity through the transition and at rest under the same scene, activation, appearance and effective tint. No opaque tone compensation is accepted.                                                                               |
| Resize latency and transition quality                         | Actual growth/shrink/release/cancel and consecutive gestures, with motion or profiling evidence for a performance claim. Structural single-capture coverage does not close reported lag.                                                       |
| Onboarding readability and accessibility                      | Foreground readability, rendered contrast, assistive interaction and Reduce Motion behaviour. The limited whole-window-backdrop exception is already approved; this item concerns verification of its conditions, not reopening that decision. |

Do not mark an item closed solely because a proposal, test name or source comment
exists. Keep the relevant build and evidence when acceptance is performed. The
small natural coloured rim is an accepted characteristic and must not be folded
into the separately reported notch, seam or uncovered-region items.

## Targeted source checks for this review

The source baseline for these checks is `c6af4e6bec95ed1a45fd3d8626ff3baba0b54222`.
The original full source review used `main` at
`a47093cc1a8ebbb3e558fbb72c00e163bc1c2312`. Source inspection is not a new test
run or runtime receipt.

- Header narrowing: [AgentHeaderBar](../macos/Codescribe/Screens/AgentChat/AgentHeaderBar.swift#L6-L65)
  orders full, without-caption, compact-Context and without-identity layouts.
  The [header-density test](../macos/CodescribeTests/AgentWindowChromeTests.swift#L774-L829)
  checks that order and the title's minimum width using stand-in views. It does
  not click the real compact Context button. The actual Context button retains
  its action and accessibility label when compacted.
- Opaque accessibility: [OverlayCanvasSurface](../macos/Codescribe/Screens/Overlay/OverlayCanvasSurface.swift#L149-L151)
  removes the sampling view from its hierarchy. [CSSidebarMaterial](../macos/Codescribe/DesignSystem/CSSidebarMaterial.swift#L75-L85)
  switches to the window background colour. The proposal's requirement to remove
  sampling rather than hide it is retained unchanged.
- Detached groups and divider gestures: [Overlay presentation](OVERLAY_PRESENTATION.md#resize-feedback-and-performance-boundary-2026-11-08)
  specifies header-only feedback for grouped detached cards, and a guide-only
  divider gesture with width committed on release. These are technical contracts,
  separate from the expanded overlay's frozen full-content feedback.

## Migration targets and order

The English proposal is ready for review as a fragment; adding it to this PR
is not the migration itself. Before removing the old ADR, carry forward this
rule map and all five open-acceptance items, move the admitted rules to the
future `INTERFACE.md`, and update references in the same cut.

| Existing owner or reference                                    | Migration action                                                                                                                                                                                          |
| -------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| [AGENTS.md](../AGENTS.md)                                      | Point the active glass route and STOP references at the admitted interface section. Remove the temporary proposal designation only when admission actually occurs.                                        |
| [DESIGN_SYSTEM.md](DESIGN_SYSTEM.md)                           | Keep colour/token ownership; replace duplicate glass rules and the old ADR link with interface navigation. Preserve the approved onboarding exception and correct size-dependent contrast criteria.       |
| [OVERLAY_PRESENTATION.md](OVERLAY_PRESENTATION.md)             | Update visual-owner routing. Keep capture ownership, source-layout invariance, detached-group and divider mechanics with their technical owner; remove only duplicated design rules and obsolete history. |
| [ARCHITECTURE.md](ARCHITECTURE.md)                             | Keep current technical ownership and independent material/input bounds; update the design-contract link.                                                                                                  |
| [ADR index](ADR/README.md)                                     | Preserve the meaning of NO-6 and STOP through the new route; reconcile the retired ADR and handoff entries.                                                                                               |
| [GLASS_INTEGRATION_HANDOFF.md](GLASS_INTEGRATION_HANDOFF.md)   | Retire only after confirming that it is no longer the continuation point and its needed information has an owner. Reconcile incoming links at the same time.                                              |
| [Swift test documentation](../macos/CodescribeTests/README.md) | Update the textual reference to the optical-acceptance matrix. Test source and existing evidence are not deleted as part of the documentation migration.                                                  |
| [Old glass ADR](ADR/2026-11-08-WINDOW_GLASS_OWNERSHIP.md)      | Retire only after rules, open acceptance and all incoming references have been accounted for. Do not leave two active glass contracts.                                                                    |

Check literal G1–G7 and old-path references as well as Markdown links. A
same-named rule in an unrelated test is not automatically a glass reference.
Historical PR descriptions remain historical; the map above supplies their
relationship to the new section names. Validate local files and anchors on the
final migration HEAD. No old document is deleted by this review.
