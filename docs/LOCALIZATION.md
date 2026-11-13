# Localization Contract

> How the macOS app carries more than one interface language.
>
> Created by Vetcoders (c)2026

---

## 1. Model

- **English is the source and development language.** Every piece of interface
  copy is authored in English in Swift. The English text is the lookup key.
- **Every other language is a column in a String Catalog**, never a branch in
  code. Adding a language adds translations to the catalogs and nothing else.
- **The interface language defaults to macOS** (system language, or the per-app
  language in System Settings › General › Language & Region). The first setup
  screen and Settings › Creator › Interface language both offer Polski and
  English. The choice writes `AppleLanguages` only to Codescribe's application
  preference domain, the same per-app language preference used by macOS. It
  never changes global language preferences or reads a UI language from
  `settings.json`. One value type, `InterfaceLanguagePreference`
  (`macos/Codescribe/Core/InterfaceLanguage.swift`), owns the key, the domain
  and the resolution for both surfaces; neither view model touches
  `UserDefaults` directly.
- The wizard applies the selected locale immediately to SwiftUI and resolves
  its Foundation copy through `LocalizedStringResource` with that locale.
  `String(localized:locale:)` alone would only change interpolation formatting,
  not the language of the lookup. The persisted preference applies to the rest
  of the application through the first step’s explicit “Restart and continue”
  action. The host checks the canonical bus idle predicate and agent-turn lease,
  saves the next step, and requests normal AppDelegate termination. LaunchServices
  reopens the same bundle only after the old PID exits; setup resumes even when
  the wizard was opened manually. A busy or unreadable runtime retains the picker
  and shows a retry message. Selecting the running language needs no restart.
  Settings uses the same host restart (`AppDelegate.restartForInterfaceLanguage`)
  with a plain relaunch intent: the choice is saved the moment it is picked, the
  row shows “Restart now” while the saved choice differs from the running
  language, and the relaunched app comes back with the tray in the new language
  without reopening Settings or the wizard. The restart explanation, the button
  and the busy or unavailable messages are rendered in the chosen language
  (`LocalizedStringResource(locale:)` on `InterfaceLanguage.locale`), so the row
  already reads the way the app will after the relaunch; the row never
  relaunches on its own.
  The initial step occupies resume slot zero. Setup has nine semantic chapters;
  Rust writes v3 resume markers and maps v2 and bare markers into the matching
  chapter. All permissions share chapter two; the optional local-model chapter
  follows the dictation-language choice. The resume slot is not the number the
  “Step N of M” header shows: that counter and the progress bar run over the
  chapters the chosen lane actually displays, so the Basic lane — which hides
  Agentic Readiness — counts to eight and the Agentic lane to nine.
- The dictation language (`CsLanguage`, `WHISPER_LANGUAGE`) is an STT setting.
  It is unrelated to the interface language and must stay unrelated.

Scope of this contract: the macOS app (`macos/Codescribe`). The website, the
docs, the CLI and model prompts are separate surfaces with their own rules.

### Files

| File                                                            | Role                                                                      |
| --------------------------------------------------------------- | ------------------------------------------------------------------------- |
| `macos/Codescribe/Resources/Localization/Localizable.xcstrings` | The one table for all interface copy. Keys are extracted from Swift.      |
| `macos/Codescribe/Resources/Localization/InfoPlist.xcstrings`   | System permission prompts (`NS…UsageDescription`). Keys are hand-kept.    |
| `macos/project.yml`                                             | `developmentLanguage: en`, extraction build settings, test language.      |
| `scripts/l10n-sync.sh`                                          | Folds compiler-extracted strings into `Localizable.xcstrings`.            |
| `scripts/l10n-build.sh`                                         | Compiles Debug Swift extraction without a Rust build or executable link.  |
| `scripts/l10n-lint.py`                                          | Static catalog checks (no build needed).                                  |
| `scripts/l10n-sheet.py`                                         | Translator worksheet: catalog → CSV per language → catalog.               |
| `scripts/l10n-bridge-census.py`                                 | Gate: every `String` crossing the UniFFI bridge is classified data/prose. |
| `scripts/data/l10n-bridge-fields.txt`                           | That classification; the `prose` lines are the seams still in Rust.       |
| `scripts/data/cldr/plurals.json`                                | Unicode CLDR plural rules: the plural forms each language owes.           |
| `docs/LOCALIZATION_LEDGER.md`                                   | Inventory: classes of copy, where they live, open decisions.              |

One table on purpose. Splitting copy across tables forces `tableName:` onto
every call site and buys nothing at this size.

---

## 2. Build integration

The Xcode project is generated by XcodeGen and never committed, and every build
runs from the command line. Two consequences shape the pipeline:

1. **Catalogs are ordinary resources.** They sit under the target's source root,
   so XcodeGen adds them to the Resources phase and `xcodebuild` compiles them
   into `Contents/Resources/<lang>.lproj/` — one directory per language present
   in the catalog. No language list is maintained in `project.yml`.
2. **Nothing updates the catalog automatically.** Xcode's "sync on build" is an
   IDE feature. From the CLI the Swift compiler only emits one `.stringsdata`
   file per source (`SWIFT_EMIT_LOC_STRINGS`); `scripts/l10n-sync.sh` is what
   merges them into the catalog.

### Commands

```sh
make app                 # or any Debug build: emits .stringsdata into macos/build
make l10n-sync           # fold extracted keys into Localizable.xcstrings
make verify-l10n-sync    # fail if the catalog differs from what the build extracted
make verify-l10n-catalog # static catalog lint; part of `make check`
make verify-l10n-bridge  # bridge census: no unclassified String crosses UniFFI; part of `make check`
make l10n-sheet L10N_LANG=pl   # export the translator worksheet (CSV=... imports it back)
```

For localization alone, use the cheaper compiler lane instead of `make app`:

```sh
export L10N_DERIVED="$PWD/macos/build/l10n"
make l10n-build
make l10n-sync
make verify-l10n-sync
make verify-l10n-catalog
# Commit the catalog with the Swift changes.
```

`l10n-build` uses XcodeGen and the **existing Codescribe scheme**, its checked-in
Swift/C bindings, package dependencies, bridging header and Debug settings.
It compiles one host architecture with `SWIFT_EMIT_LOC_STRINGS=YES`.
`MACH_O_TYPE=staticlib`, empty `OTHER_LDFLAGS` and `ENABLE_DEBUG_DYLIB=NO` archive
the Swift objects instead of linking an executable against Rust. It builds no
Rust library or STT sidecar, signs nothing and produces no runnable application.
Keep its DerivedData separate from the normal app build. A cold runner still
resolves/builds the existing Swift packages.

The current app requires Xcode 27 / the macOS 27 SDK (`LanguageModelError` in
Foundation Models). The required CI job runs on the GitHub-hosted `xcode-27`
image with that toolchain; Rust-only jobs use `macos-latest`. An older Xcode
that cannot compile the app fails the gate; it never skips localization checks.

The archive lane and ordinary Debug compilation were compared on 2026-10-05
at `27a130fb6`: all 128 app Swift sources produced identical `.stringsdata`.
Plain `swiftc -typecheck` emitted none; Xcode localization export and `analyze`
also attempted executable links, so neither removes the Rust prerequisite.

The catalog tracks the **Debug** build. Debug is a superset of Release (it also
compiles `#if DEBUG` code), so every string that ships has a row.

`l10n-sync` refuses to run when any Swift source is newer than its last compile,
because the extraction data describes the last build, not the working tree.
The compile time of a source is the newest of its `.stringsdata`, `.o`,
`.swiftdeps`, `.d` and `.dia` intermediates: a comment-only edit rewrites only
the last two, and the extraction it leaves in place is still current.
It matches the compiler's absolute source paths to current files by filesystem
identity (device/inode, as in `samefile`), so case differences on APFS and
worktree symlink aliases do not invalidate a build. Another worktree's files
cannot supply extraction for this one merely by sharing names or contents.
Ambiguous identities among current source paths fail closed; missing sources
and source replacement during the check still require a rebuild.

`build-app.sh` generates UniFFI bindings in a temporary directory, normalizes
Swift/C output there, and installs each generated file (including the modulemap)
only when its bytes differ from the current file. Identical output keeps its
source mtime, so Xcode can reuse objects and extraction data without a false
freshness refusal. New or changed output receives a new mtime and still requires
compilation before `l10n-sync` accepts it. A generator or normalization failure
publishes no staged files; the temporary directory is cleaned on exit.

### What the catalog cannot see

The catalog lists the strings the Swift compiler extracts. Copy that Rust
composes and hands across the bridge as a finished `String` (ledger §4) is
invisible to it, so it is invisible to the worksheet and ships in English in
every language. `make verify-l10n-bridge` (`scripts/l10n-bridge-census.py`)
keeps that set from growing.

Rust's text crosses in four shapes, and the census reads all four. Direction
decides which half of a signature it looks at, because only the half travelling
from Rust can arrive in English — UniFFI writes an object interface as
`protocol XProtocol` beside `open class X` and a callback as `protocol X`
beside `open class XImpl`, so the suffix is the direction:

| shape    | what carries Rust's words                                       | named                               |
| -------- | --------------------------------------------------------------- | ----------------------------------- |
| record   | `public struct Cs*` field, `public enum Cs*` case payload       | `Record.field`, `Enum.case.payload` |
| callback | an argument of `public protocol Cs*` — Rust calls Swift         | `Protocol.func.argument`            |
| object   | a `-> String` of `public protocol *Protocol` — Swift calls Rust | `Object.func()`                     |
| free     | a `-> String` of a top-level `public func`                      | `func()`                            |

What Swift passes down and what Swift hands back from a callback are the app's
own strings and are not the gate's business.

Every such `String` must be classified in
`scripts/data/l10n-bridge-fields.txt` as `data` (identifier, path, wire value,
vendor or model name, transcript or thread content, a code Swift switches on)
or `prose` (a sentence a person reads as it arrives). A new one fails the gate
until the cut that adds it classifies it, and a line the bindings dropped fails
too, so the `prose` lines stay the true burn-down list.

**The list is ratchetted.** Classifying a new field `prose` used to be enough to
pass — the gate printed the larger number and exited zero. `L10N_BASE` (default
`origin/main`; CI passes the pull request's base) names the ref the census reads
the same two files out of with `git show`, and a new `prose` line is refused.
One arrival is forgiven: a seam the base's own **bindings already carried** and
its classification never named is debt the census has only just learned to see,
so a cut that widens the census can write it down. It is printed as _newly
visible_. A field the base did not carry is new, and a field the base called
`data` is a reclassification; both are refused. Neither answer is something a
commit message can assert — both come from the base ref. If either base file is
unreadable, the gate refuses with a diagnostic; a missing comparison is never
success. An empty `L10N_BASE` also refuses. For a census-only report, call the
Python CLI directly without `--base`.

Make exports the literal `L10N_BASE` to the CLI's `--base-env` argument. It does
not expand Make functions or interpolate the ref into shell code. Hooks inherit
the caller's selected merge target; for this release stack use
`L10N_BASE=origin/feat/humanize-codescribe-assets make check`.

The rule for new work is the ledger's: Rust sends a code and arguments, Swift
owns the sentence.

### A translation may not be the English source

Coverage is a gate on the _state_ of a unit, not on its words, and a `pl` unit
whose value is the English source satisfied it: the state said somebody had
handled the string, the count said the language was complete, and the string
shipped in English. That was the one way an untranslated string could pass the
gate that exists to catch it.

`verify-l10n-catalog` refuses it, in any language but the source, at every
plural form and substitution leaf, holding a unit against the English words at
the same variation path. Two strings escape. One that carries no letter at all
(`%@`, `%lld`, `100%%`) is the same everywhere and proves nothing. A key listed
in `scripts/data/l10n-identical-allowed.txt` is identical on purpose — unit
symbols, product and endpoint names, key names, and the words Polish borrows
unchanged — and every line there carries its reason. A key added to that file
because translating it looked like work is the gate defeating itself; the lint
names the identical keys, the file says which of them are deliberate.

After changing interface copy: build, `make l10n-sync`, commit the catalog with
the code. A key that disappears from code is dropped from the catalog when it
has no translations, and marked `stale` when it has — `verify-l10n-catalog`
fails on stale rows so a translation is never orphaned silently.

### Before the push: hooks

`.pre-commit-config.yaml` carries `verify-l10n-catalog` and
`verify-l10n-bridge` (inheriting `L10N_BASE`, default `origin/main`) at both the `pre-commit`
and the `pre-push` stage; `make hooks` installs them. Both read files and exit
in about a tenth of a second, so they are `always_run` rather than filtered by
path: a Swift string, a Rust field, a catalog edit and a classification line
live in four different places, and a hook that fires for only some of them
protects none of them. `verify-l10n-sync` is deliberately absent — it needs a
real Debug build and belongs to CI.

### Every branch: the localization workflow

`.github/workflows/l10n.yml` ("Localization gate") runs the whole localization
set on **every branch** (`push: branches: ['**']`) and on **every pull
request**, whatever its base, on the `xcode-27` image. It exists because
`rust.yml` filters both triggers to `[main, develop]`: a push to an integration
branch — the branch several cuts land on before anybody opens a pull request —
ran no localization check at all, and the first gate to see an English string
was the pull request into `main`, by which time the branch was the shape under
review. A gate a branch can route around is a convention.

Its one extra step fetches the base the prose ratchet measures against
(`origin/<base_ref>` for a pull request, immutable `github.event.before` for a
push to `main`, and `origin/main` for another branch push), because
`actions/checkout` fetches one ref. A failed fetch fails the job; the census
also refuses either unreadable base file.

The steps duplicate `rust.yml`'s on a pull request into `main`. That is
deliberate: the existing required status keeps its name and its teeth, and
nothing in the new workflow is load-bearing for it.

### Required PR gate

`.github/workflows/rust.yml` runs `make l10n-build`, **`make verify-l10n-sync`**
and **`make verify-l10n-catalog`**, **`make verify-l10n-bridge`** and
**`make test-l10n-sync`** unconditionally inside **`Clippy + Tests`**
on every PR to `main` or `develop`. It uses a fresh per-run Debug DerivedData directory,
never cached `.stringsdata`, and never invokes the catalog-writing sync command.
It also refuses catalog changes left by the compiler lane, so a toolchain that
starts syncing on build cannot silently check an automatically repaired file.
Missing tools, compilation failures, missing/outdated extraction, catalog drift
and catalog lint errors all fail the job. Catalog lint requires full coverage
of every bundled language; CI never passes `--allow-partial`. The sync controls
use the real Swift compiler and prove both acceptance and fail-closed refusal.
`--check` compares the entire catalog
as JSON, so formatting or an EOF newline alone does not count as drift.

GitHub ruleset **`main porotection`** (ID **20429200**) already requires
**`Clippy + Tests`** from GitHub Actions (integration ID **15368**) for `main`,
`develop` and the integration branch `feat/onboarding-language-picker`.
Localization failures therefore fail the existing required status; no separate
optional job or additional ruleset entry is needed. Do not move these steps
into an optional job, add path filters/skip conditions, or swallow their failures.
This takes effect when the workflow change is published; local/YAML validation
does not prove GitHub merge refusal. A real negative-control PR requires explicit
Founder authorization and must use normal merge rules without bypass.

The integration-branch scope is temporary: once that branch is incorporated into
`main`, remove `feat/onboarding-language-picker` from both workflow filters and
the ruleset's `ref_name.include` list. Extending a ruleset applies its existing
review/deletion/force-push rules too. The workflow change must be present in the
integration branch before its stacked PRs can execute the new localization steps;
requiring an older check with the same name is not proof of localization coverage.

---

## 3. Authoring rules

The single invariant: **a string that reaches the screen, VoiceOver or a tooltip
is born localized at the place where it is written as a literal.**

### Product glossary — English / Polish

Founder decision 2026-10-06. These are the preferred terms throughout the UI,
including buttons, settings, history, messages, help and accessibility copy.

| Meaning                                                   | English                      | Polish                                  |
| --------------------------------------------------------- | ---------------------------- | --------------------------------------- |
| Basic operating mode                                      | Basic mode                   | Tryb podstawowy                         |
| Agent operating mode                                      | Agent mode                   | Tryb agentowy                           |
| Mode-row value: basic mode (License section)              | Basic                        | Podstawowy                              |
| Mode-row value: agent mode (License section)              | Agent                        | Agentowy                                |
| License-row value: lifetime agent offer (License section) | Agent · one-time purchase    | Agent · zakup jednorazowy               |
| Converting audio to text                                  | transcription                | transkrypcja                            |
| The resulting text                                        | transcript                   | transkrypt                              |
| Command to convert audio to text                          | Transcribe                   | Transkrybuj                             |
| Agent window's stored chat object                         | conversation                 | rozmowa                                 |
| Account used by the Agent                                 | Agent account                | Konto Agenta                            |
| Conversation width                                        | Standard / Wide / Full width | Standardowa / Szeroka / Pełna szerokość |
| Channel 0 (default name)                                  | Shared                       | Wspólny (short "Wsp.")                  |
| A message reached the agent                               | Delivered                    | Dostarczono                             |
| The agent confirmed receipt of a message                  | Acknowledged                 | Potwierdzono                            |

Founder decision 2026-10-18: the Agent window's stored chat object — what code
calls a thread — is named "conversation" / "rozmowa" everywhere a user reads
it: buttons, search, menus, errors and accessibility copy (New thread → New
conversation, Delete Thread → Delete Conversation, Nowy wątek → Nowa rozmowa,
and so on). Mind the grammar: "wątek" is masculine and "rozmowa" is feminine,
so every adjective and pronoun takes the new gender
("Usunąć ten wątek?" → "Usunąć tę rozmowę?"). "chat" stays the name of the mode
("Voice chat", "Continue in chat"); "session" / "sesja" stays reserved for
dictation, the app session and bus agent sessions — neither is renamed by this
decision. Code identifiers (`threadID`, `ThreadRail`, `ChatThread`,
`search_threads`) are unaffected (R6).

Mode names and license status describe different things. Do not call Basic
mode "Unlicensed" / "Bez licencji", or Agent mode "Agent" / "Agentic".
The one exception is the Mode row of Settings › User › License: its label
already says "Mode" / "Tryb", so the value is the short form — Basic / Agent in
English, Podstawowy / Agentowy in Polish. In Polish the mode is never "Agent": that
word is the name of the offer ("Agent · zakup jednorazowy").
These display names do not rename persisted identifiers or bridge enums (R6).

Do not use "recording", "dictation" or "speech" ("nagranie", "dyktowanie",
"dyktando", "mowa") as umbrella names for transcription. Exceptions must
describe the actual object or operation: an audio recording is "nagranie",
audio capture is "nagrywanie", and actual speech is "mowa", for example in
speech detection. Do not call an audio file a transcript.

English source copy and every shipped translation change together in the same
cut; the glossary is not a Polish-only substitution list.

A confirmed message reads "Acknowledged" / "Potwierdzono", not "Read" /
"Przeczytano": the word states that the agent confirmed receipt and nothing
about what it did with the message.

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

### Keep only useful copy

Keep only copy that helps a user act, understand a state or make a decision.
Remove repeated explanations, implementation details and future-service plans;
show exceptional instructions and diagnostics when needed. Keep meaningful
limits, action consequences, actionable errors and accessibility copy.
Generic AI agents and external coding agents keep lowercase
(`agent AI`, `agent`, `agentów`). An account used by Codescribe's Agent is an
**Agent account** / **Konto Agenta**; API-key presence is a separate status.
Onboarding copy changes ship together in English, Polish and the corresponding
view. Each step presents one question or choice and at most one sentence of
explanation; connection diagnostics belong in Settings › Agent.

### R1 — Literals passed straight to SwiftUI are already localized

`Text("Save")`, `Button("Cancel")`, `Label("History", systemImage: …)`,
`Toggle("…", isOn:)`, `Picker("…", selection:)`, `TextField("…", text:)`,
`Section("…")`, `Menu("…")`, `Window("…", id:)`, `.help("…")`, `.alert("…", …)`,
`.navigationTitle("…")`, `.accessibilityLabel("…")`, `.accessibilityHint("…")`,
`.accessibilityValue("…")` take a `LocalizedStringKey`. Leave them as they are.

Interpolation works: `Text("Remove \(name)?")` becomes the key `Remove %@?`.

### R2 — Everything else is wrapped in `String(localized:)`

A literal that is not handed directly to one of the APIs above is a plain
`String` and is shown verbatim. That covers:

- stored and computed properties (`var title: String { "Audio" }`),
- enum display names, static tables, default parameter values,
- arguments of our own components (`TrayRow(title: "Quit")`),
- messages assigned to state (`errorMessage = "…"`),
- AppKit (`window.title = "Agent"`, `panel.prompt = "…"`),
- a ternary that mixes a literal with a variable
  (`Text(isSet ? "set" : unsetLabel)` is a `String`, not a key).

Write `String(localized: "Audio")`. Types stay `String`; nothing else changes.

A view component may instead take `LocalizedStringKey` (as SwiftUI's own
controls do) when every call site passes a literal and the component only
renders the value through `Text` / `Label` / accessibility modifiers.

### R3 — Things that are not copy are marked verbatim

Extraction is type-driven, so `Text("·")` lands in the catalog as a string to
translate. Symbols, punctuation, separators, key caps (`⌘`, `Fn`), the wordmark,
file paths, URLs, environment variable names, model and vendor identifiers,
sample values, and glue such as `"\(a) · \(b)"` use `Text(verbatim:)` — or a
non-literal `String` for other APIs.

Copy that only a developer build shows — the Lab pane, the rows behind
`DeveloperSurface`, the samples in `DesignGallery` — is different: it is
ordinary English and is extracted like any other. Its keys carry
`shouldTranslate: false` in the catalog, so no translation is owed for them and
the lint does not count them. The mark belongs to keys no shipped screen uses;
remove it when one starts to.

The flag used to be free: nothing recorded why a key was exempt, so it could
cover a user-visible string that simply had nobody translate it, as 23 keys
did. A key marked `shouldTranslate: false` must also be named in
`scripts/data/l10n-untranslated-allowed.txt`, with the reason, in the same
one-key-per-line shape as `l10n-identical-allowed.txt` (`#` starts a comment;
`EMPTY_KEY_MARKER`, written `(empty string)`, stands for the one key that is
itself empty, since a blank line there is a separator, not a key).
`verify-l10n-catalog` refuses a flag with no entry, and refuses an entry whose
flag is gone — a stale allowance hides the next unlisted flag exactly as well
as no gate at all — and reports the count as `untranslated by flag: N (allow-listed)` next to the translated/untranslated counts.

### R4 — Plurals are one string, resolved by the catalog

Never choose a noun form in code. Write the count and the plural noun once:

```swift
String(localized: "\(count) recordings")     // key: "%lld recordings"
```

and give the key plural variations in the catalog. Each language owes the forms
Unicode CLDR lists for it: `one` / `other` for English, `one` / `few` / `many` /
`other` for Polish, six for Arabic, `other` alone for Japanese. The same applies
to a count followed by an adjective or verb (`"\(n) configured"`).

A sentence with several counts stays one key. In the catalog its text names a
substitution per count (`%#@threads@`), and each substitution carries its own
argument number and plural forms. A substitution name is internal: `threads`
kept its name when the visible words became conversations.

```text
key   Moves %lld Agent conversations and %lld Agent files to Trash.
en    Moves %#@threads@ and %#@files@ to Trash.
        threads (arg 1): one "%arg Agent conversation" · other "%arg Agent conversations"
        files   (arg 2): one "%arg Agent file"         · other "%arg Agent files"
```

English needs variations only where the singular differs. A language whose
forms differ where English does not (`%lld configured`) adds its own variations
to the same key; nothing changes in code.

Arguments keep their number and type in every form and every language. A
translation that changes the order numbers each argument (`%2$lld plików — %1$@`
for `%@ has %lld files`); numbered and unnumbered arguments are never mixed in
one string. A plural form may spell out the count that selects it
(`One recording`) and leave nothing else out; once the count is gone, the
arguments that remain carry their numbers (`One file in %2$@`), because an
unnumbered one would be read as argument 1. A string varied as a whole has
exactly one integer argument; with more, each count gets a substitution. Inside
a substitution the count is `%arg` and any other argument carries its number.
A substitution always has plural forms; outside a plural form its count cannot
be left out. `make verify-l10n-catalog` enforces all of this.

### R5 — One sentence, one string

Do not assemble a sentence from separately localized fragments, and do not
append a localized suffix to a localized prefix. Word order differs between
languages. Use one string with placeholders:

```swift
String(localized: "Couldn't apply “\(title)”: \(reason)")
```

Styled runs inside one sentence use Markdown in the key or
`AttributedString(localized:)`, not `Text + Text`.

### R6 — Identity and display stay separate

A value that is compared, persisted, sent across FFI, used as a dictionary key,
written to the Transcript Bus, logged or matched in tests is identity and is
never localized. When the same value is also shown, give it a display property:

```swift
enum Preset: String { case fast, balanced }           // identity (rawValue)
extension Preset {
  var displayName: String {                            // display
    switch self {
    case .fast: String(localized: "Fast")
    case .balanced: String(localized: "Balanced")
    }
  }
}
```

Never show `rawValue`, never branch on displayed text, never strip a prefix off
a displayed string to get at its meaning.

### R7 — Translator comments where context is missing

Add `comment:` when the English alone is ambiguous: single words (`"set"` —
adjective or verb?), fragments, labels that share wording with another control,
and every placeholder whose content is not obvious. The comment is a
`StaticString`: it cannot interpolate, so describe placeholders in words.

```swift
Text("set", comment: "Status chip: this key has a stored value")
String(localized: "\(name) lane", comment: "The placeholder is a provider name, e.g. OpenAI")
```

Two controls that share English text but need different translations get
explicit keys:

```swift
String(localized: "providers.key.state.set", defaultValue: "set", comment: "…")
```

For such a key the English is the `defaultValue:` in code. The catalog shows it
in the English column, but the build does not compile source-language rows, so
editing that column changes nothing: change the English in Swift.

`l10n-sync` prints a notice when one key is used with different comments. That
is the list of candidates for explicit keys; whether two uses need different
words is a translation decision (ledger §5).

### R8 — Dates, numbers and case go through the system

Use `FormatStyle` / `DateFormatter` styles and `Text(value, format:)` rather
than hand-built patterns, and `.textCase(.uppercase)` rather than
`.uppercased()` on copy.

An integer interpolated into localized copy is formatted for the locale
(`5,000 recordings`). That is right for a count. A number that is an identifier
— a port, a year, a build number — is interpolated as text
(`"\(String(port))"`) so it is never grouped.

### R9 — Layout must survive longer text

Translations run 15–30 % longer than English. Prefer flexible widths; where a
fixed width or `lineLimit(1)` is structural (overlay, tray), make sure the text
truncates or scales rather than clipping.

### R10 — Search aliases are two lists

Settings search matches extra terms beyond the visible title
(`settingsSearchTerms(fixed:localized:)`). Names nobody translates — products,
protocols, file names — are a fixed list in code and match in every language.
The words people would type are one catalog row per surface
(`settings.search.section.audio`), comma-separated, owned by the translator.

---

## 4. What is never localized

- Logs (`Logger`, `tracing`), diagnostics, receipts, report files.
- Machine contracts: Transcript Bus events, `settings.json` keys, environment
  variables, tool names, URL schemes, bundle identifiers.
- Prompts and prompt markers sent to models (`AssistivePromptPresentation`,
  `core/config/prompts.rs`, `core/prompts/`).
- User and model content: transcripts, thread titles the user typed, messages.
- Proper names: Codescribe, Whisper, Claude Code, Codex, vendor and model names.
- CLI output (`bin/`, `app/cli/`) — a separate surface.

---

## 5. Text that originates in Rust

Rust composes some user-visible English (error messages, status rows, agent
status lines) and hands it across UniFFI as finished sentences. Swift can
only show that text verbatim. The current seams, the reason each cannot be
localized on the Swift side alone, and the recommended contract change are
recorded in `docs/LOCALIZATION_LEDGER.md` § "Rust ↔ Swift boundary".

The rule for new bridge surface: **Rust sends a code and arguments; Swift owns
the sentence.**

---

## 6. Adding a language

1. Export the worksheet: `scripts/l10n-sheet.py export <lang> <dir>` writes one
   CSV per catalog with a row for every string a person has to write — a plural
   key becomes one row per form the language owes, a sentence with several
   counts its main row plus one row per form of every substitution. Keys marked
   `shouldTranslate: false` are left out. With a Debug build present the
   `where` column names the screens that use each key. Translations the
   catalog already holds are filled in, so the worksheet of a translated
   language is a revision sheet in which new copy is the empty rows.
2. Translate in the CSV (a spreadsheet is fine; export it back as CSV). Only
   the translation column and `notes` are the translator's.
3. Import: `scripts/l10n-sheet.py import <lang> <csv>...`. A key is imported
   whole or not at all; a row that does not read the arguments of the English
   source (R4) or carries the retired spelling `CodeScribe` is refused and its key left
   untouched. `--check` reports without writing. Exit status 1 means something
   was refused or is still untranslated. The catalogs are written in the byte
   layout `xcstringstool` uses, so a later `l10n-sync` shows no spurious diff.
4. `make verify-l10n-catalog`. The lint requires every language either catalog
   carries to be complete in both; `--allow-partial` turns that into a report
   while a language is being built up on a branch.
5. Build. The bundle gains `<lang>.lproj`; Sparkle's own translation for that
   language activates with it.
6. Run the app under that language without changing the system setting:
   `open -a X9Bus --args -AppleLanguages '(pl)'`.

After the import the catalog is the source of the translation; the worksheet is
transport. New English copy added later shows up as untranslated rows in the
next export, and until they are translated `make check` fails on coverage.

### Drafts and review rounds

Coverage is a gate on every cut, so the cut that adds English copy also adds
its translation — written by the developer or the agent, not by the reviewer.
Such a translation is imported with `scripts/l10n-sheet.py import <lang> <csv> --draft` (`make l10n-sheet L10N_LANG=pl CSV=… DRAFT=1`) and stored in state
`needs_review`. The lint counts `needs_review` as covered and reports it
("N awaiting review"; `--report` lists the keys), so the build is green and the
app ships the draft until a reviewer has seen it.

The reviewer never reads the whole catalog again. `scripts/l10n-sheet.py export <lang> <dir> --pending` (`make l10n-sheet L10N_LANG=pl PENDING=1`) writes only
the keys still owed: untranslated ones (empty translation cell) and drafts
(translation filled in, context starting with "Draft —"). The reviewer corrects
or confirms the rows and the file is imported without `--draft`: every key it
holds becomes `translated`, and the next pending export is empty. That closes
a review round; keys the reviewer did not touch are confirmed by the import,
so a round is closed only when the whole pending sheet has been read.

Editing the catalog JSON by hand with `"state": "translated"` skips the review;
drafts written by hand or by a script should carry `"state": "needs_review"`.

A draft is allowed to be rough. It is not allowed to be English: a unit whose
value is the English source is refused in either covered state (see "A
translation may not be the English source"). Leaving the source text in place
under `needs_review` is not a draft, it is the absence of one, and it is exactly
what made a complete-looking catalog ship in English.

### How a review round is run

The catalog in the repository is the only source of the translation. There is
no translation platform, no shared spreadsheet that holds the truth, and no
scheduled sync: a round is a pull request, and the worksheet exists only for
the minutes between export and import. (A hosted platform was tried on a copy
of the catalogs in October 2026 and rejected: its export could not carry the
`needs_review` state back, and a string changed on both sides was overwritten
without notice.)

A round goes like this:

1. The cut that adds or changes English copy adds the draft of every language
   the bundle carries (`--draft`). Coverage stays green; the draft is marked.
2. The reviewer reads the app, not the file: run the Debug or installed build
   under the language (`open -a X9Bus --args -AppleLanguages '(pl)'`) and
   go through the screens the pending export names in its `where` column.
3. Corrections are given in whatever form is fastest — a sentence in chat, a
   voice note, a screenshot with the wrong word circled, an edited pending
   CSV. The developer or the agent turns them into the catalog change and
   imports it without `--draft`; only a change that came from the reviewer is
   imported as `translated`. A draft the agent wrote stays `needs_review`
   until the reviewer has seen the screen it is on.
4. The cut is reviewed like any other: lint, sync, Swift tests, and a look at
   the screens whose layout the longer text could break (R9).

A finding that is not a wrong word is still handled in the same round, routed
by what it is: wrong English copy is fixed in the source and in every
language together; text that reaches the screen from Rust is first moved into
the localizable layer (section 5) and only then translated; a clipped or
wrapped label is a view change, not a translation; a label that lies about
what a control does is a product bug. Nothing is parked in a document: the
round is closed when every finding is in the catalog, in the code, or
rejected with a reason in the pull request.

The tooling names no language but the English source, so none of it changes
when a language is added. The plural forms a language owes are read from
`scripts/data/cldr/plurals.json`, the cardinal rules Unicode CLDR publishes for
every language. A code with a script or a region (`zh-Hans`, `pt-BR`) takes the
rules of the longest prefix CLDR knows. The catalog compiler accepts a language
with plural forms missing; the lint is what refuses it. A language code CLDR has
no rules for is refused as soon as it has plural forms, never held to `other`
alone. The file is a byte-for-byte copy of one cldr-json release (`NOTICE` names
it): to pick up a newer CLDR, replace the file and update the release in
`NOTICE` and the checksum in `scripts/tests/test_l10n_lint.py`; never edit it by
hand.

A language is declared by having translations. Do not add an empty language: a
bundle that claims a language it does not carry gives a mixed interface (system
dialogs and Sparkle switch, app copy stays English).

The lint refuses a language with no translations and a language that is partly
translated, in either catalog: a bundle that carries a language carries all of
it, so a translated interface never shows English in some rows. The only way to
hold a partial translation in the tree is `scripts/l10n-lint.py --allow-partial`,
which reports the coverage instead; `make check` never passes that flag.

---

## 7. Tests

`make test-l10n-sync` uses the real Swift compiler and `xcstringstool` in a
temporary tree. A synchronized catalog passes; adding or changing SwiftUI copy
without sync fails. Missing, malformed or outdated extraction fails closed,
case/worktree aliases preserve physical identity and freshness checks, and
foreign or ambiguous source identities fail closed. Every check asserts that
catalog bytes stay unchanged. No test copy is
written into the app. The required CI job runs these controls; missing macOS
or Xcode fails rather than skipping them.

On macOS, `scripts/tests/test_generate_swift_bindings.py` verifies that unchanged
normalized outputs retain bytes, inode and nanosecond mtime, changed files are
published, and failed generation or normalization leaves existing bindings
untouched. It runs in `make verify`; other hosts skip this macOS producer test.

The test scheme pins the interface language to English, so assertions on
interface copy stay stable on any host and after more languages are added.
`LocalizationFoundationTests` proves the pipeline end to end on the built app:
the bundle declares English, the permission prompts come from their catalog,
plural variations and per-count substitutions select the right form, and an
identifier key resolves to its English text.

`scripts/tests/test_l10n_lint.py` holds the catalog lint to its word: swapped
argument types, an argument dropped or added in a plural form, mixed numbering
and a substitution without plural forms are refused; a valid reordering and the
shipped catalogs pass. Languages the app does not carry yet are held to their
own plural forms (Arabic, Japanese, French, Russian, Czech, Hebrew), a regional
code to those of its language, and an unknown code is refused. A language the
bundle carries must be complete in both catalogs; the retired spelling
`CodeScribe` is refused in any string. It runs in `make verify`. The current
product name, x9bus, is not this lint's: `make verify-naming`
(`docs/NAMING.md`) owns its spelling and reads the catalogs too.

`scripts/tests/test_l10n_sheet.py` holds the worksheet to its word: an export
writes one row per plural form and per substitution form, an import of a filled
worksheet passes the lint, `--check` writes nothing, a plural with one empty
form stays untranslated, a dropped argument, a substitution form written with
`%@` and the spelling `CodeScribe` are refused, rows for a key that left the
catalog are ignored with a note, and the written catalogs match the shipped
layout byte for byte. It runs in `make verify`.

Tests that assert interface copy assert the English a person reads, including
plural forms and grouped numbers. Tests that scan Swift source for a literal
break when that literal is rewrapped; keep them pointed at the current spelling.
