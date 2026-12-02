# STT contract — capture, recognition, admission and formatting

> Historical source checkpoint: 2026-10-11, `b282dc14cc5a79bcb2732a79e01f7138602257e5`.
> Engine sources match build 798; later UI and closed Junie changes are retained.
> Start with [ENGINE_MAP.md](ENGINE_MAP.md) for the stage map,
> source owners, mode differences, Stop sequence and dated acceptance limits.
> [THE_ENGINE_CONTRACT.md](THE_ENGINE_CONTRACT.md) owns the product invariants;
> this file describes runtime wiring. A source checkpoint is not native quality acceptance.

## Forward publication ownership (2026-10-29)

`CaptureWindowPlan` owns both decoder coordinates and publication coordinates.
The normal live grid decodes nine seconds every three seconds. The first frame
publishes `[0, 6s)`; later frames publish their middle three seconds. A word's
original sample midpoint selects its single publication band. The final frame
extends publication to actual capture EOF. If that frame already returned while
recording, Stop admits only its retained unpublished tail; it does not launch
another lexical decode. Direct mode with disjoint decoder frames publishes each
whole frame, including its short EOF frame.

The full returned word evidence remains bound to the provider request separately
from the selected publication pins. Extra lexical-trial scheduling is removed
from native capture. An owned Whisper publication cannot relabel or retime a
previously measured Whisper word, including through resegmentation or
retokenization. Independent DictationTranscriber evidence retains its existing
authority. A phrase-grain Whisper result cannot replace existing word slots.

Complete original words outside a frame's publication band may corroborate an
already owned, uniquely addressed word through its existing lexical component.
They do not publish, retime, replace or discharge coverage debt. Distinct complete
decoder windows agreeing with a retained word prevent a lone contradictory DT
label from replacing that word; replaying one window supplies no additional
witness. The lexical decision records this refusal before document commit as a
resolved selection of the retained word, with the replacement unaccepted. It
does not leave that word in dispute or require a new trial to close it.

Nonpublication context is marked on each hypothesis. That provenance survives
group assembly and projection: any context-only member makes the assembled
witness context-only. It cannot corroborate a replacement, confirm a trial,
supply publication-band rights or count as a dictionary witness. Complete
context agreeing with a DT candidate still prevents treating that candidate as
uncorroborated against the retained consensus; the DT's ordinary independent
word authority must decide its admission. Published evidence of the same PCM
frame retains its rights when later context arrives. Ordinary publication may
promote context metadata but never creates a second independent witness.

A provisional single-token Apple utterance label has no independently measured
word identity. Authentic complete words in the owning band may refine it without requiring speech
between those words to be silent. Its unpublished remainder remains explicit
ledger recovery debt. Full decoder context, an empty answer, or a refused answer
cannot clear this publication debt or authorize a terminal seal. Later accepted
publication bands or an authorized complete measured DT recovery settle it.
Measured words, negation, human edits and sealed text retain their protections.

Before sealing, one final exact DT pin may propose a different partition of
adjacent Whisper slots in one measured speech component. Each join requires
persisted capture-hop evidence of continuous ungated voice. The operation retains
all source slots and source ranges, and leaves the DT pin unchanged. Measured
speech outside that pin stays explicit debt and prevents sealing. Missing or
quiet boundary evidence, repeated source labels, polarity changes, human edits,
separate acoustic anchors and sealed owners do not obtain this authority.

Voice Lab displays the session-linked committed reducer document separately from
timed word pins. Missing word timestamps do not imply an empty transcript. A
committed empty document and an unavailable document remain distinct; no word
timings are invented to fill the lane.

The dated descriptions below describe earlier source generations. In particular,
their live lexical-trial scheduling is superseded by this section. Source and
synthetic geometry checks do not constitute native recognition-quality acceptance.

## Historical runtime summary (2026-10-11)

- `RecordingController` owns capture; `StreamingRecorder` fans one physical
  stream out to registered subscribers. Dictation and Agent channels do not
  allocate independent microphones. A dictation take has its own transcription
  session, ledger and lifecycle. All open Agent channels share one channel
  subscriber, one transcription session, one ledger and one archive; each
  channel message receives only the occurrences inside its own sample-clock
  interval (`core/audio/channel_demux.rs`, see TRANSCRIPT_BUS.md "Shared channel
  recognition and participation intervals").
- Apple supplies fast observations. Rust retains the open phrase; Swift partial
  revisions do not manufacture finals. Timed Apple phrase ends may qualify an
  existing owner at a measured, calibrated Silero valley. Neither string
  changes nor an empty partial prove a new physical phrase.
- Cloud's live transport follows the capture owner's silence commits from the
  first PCM frame; elapsed wall time and event polling never flush an open
  utterance. Stop commits the remaining audio with `end`. This preserves the
  first utterance's acoustic context instead of cutting it every 2.5 seconds
  before the first silence decision. Provider completion and ledger admission
  remain separate requirements; removing those cuts is not a quality verdict.
- `CaptureWindowPlan` schedules **9-second windows every 3 seconds** on the
  original capture clock, with a clipped last window at EOF. That is 6 seconds
  of overlap between full windows, not the earlier 4-second/1-second design.
  Bounded lexical trials use the same provider and accounting corridor.
- The first Whisper word boundary uses a predictive-attention onset estimate
  instead of forced frame zero. This is not a measured Silero speech edge.
  Missing or rejected alignment remains phrase-grain evidence, never uniformly
  divided synthetic word timing.
- The ledger owns PCM occurrence identity and mutation authority; the reducer
  owns the document; Bus and Swift observe its committed projection. The
  `d64804be` coarse-prefix guard was withdrawn by `d983b328` after native
  quality feedback: it is not current admission policy. Its prefix and suffix
  loss probes remain documented evidence, not solved quality claims.
- Explicit Stop retains the selected subscriber's **real PCM for 1.5 seconds**
  before EOF. Recognizer-final waiting and useful-refinement drain have separate
  budgets. This is not a fixed 1.5-second bound on complete delivery, nor proof
  that the last word will be admitted.
- `AgentChannel` disarms per-occurrence LLM formatting. Its optional message
  formatter is bounded by `agent_channel.format_wait_sec`; missing authority,
  timeout or refusal delivers Light+ from the committed message. Each seat
  finishes independently. Intermediate Raw still projects to the HUD and
  in-process consumers, while channel buses retain their quiet start/terminal,
  manual-edit and coverage publication contract, including shared captures.
  `HandsFree` may format sealed fragments live; `SingleTurn` composer capture
  formats once at terminal processing.
  Smart/Correction use the text formatter; Max uses grouped Agent consultation.
- Formatter lexical and structural choices are governed by the selected sealed
  prompt. There is no word-count/order veto or pre-provider repetition cleanup.
  Source/revision checks still prevent applying a result to the wrong document.
- `format_on_device` tries the host formatter first; failure or missing host
  registration can route to the configured cloud lane. It is **not** a
  local-only privacy guarantee. No available engine means original text plus a
  failure disposition, not a fabricated successful result.

The dated sections below retain narrower implementation and historical evidence.
An old machine diagnosis or UNRUN worker checkpoint is not current runtime status.

> Historical origin: operator truth map · 2026-07-24 · branch `feat/operator-feedback-wave9`
> Goal: every UI/hotkey entry is one line to one handler; settings truth is one place.
> **Operator lock: Apple STT is MUST-HAVE for live.** Whisper is never the primary live engine.
> **Superseded on Whisper's role (2026-07-26, `AGENTS.md` — THE ONE RULE):** the target shape is
> Whisper transcribing **partials on the go** to fill canvas gaps — NOT final-pass-only.
> Lexicon substitution is the FINAL automated layer, after Whisper.
>
> **Status (2026-08-25):** `StreamingRecorder` is the sole allocator of live
> capture epochs: a checked next value is committed only after the device opens,
> and a new operator-session bind resets the counter. The Apple progressive path
> receives that explicit epoch. `AcousticLedger` alone qualifies occurrences,
> admits observations, refuses structural replay, and seals; equal text is never
> occurrence identity. `PresentationEmitter` / `TranscriptReducer` reduce the
> resulting ledger events before Transcript Bus and Swift observe them.
> In-process, sidecar, and remote tail providers share that identity seam. The
> VAD/scheduler identity cone and file-tail text-overlap compatibility cone are
> removed. Offline one-file replay seams use caller-domain epoch `1`. Legacy
> `FINAL_PASS_MODE` no longer owns any normal-stop inference.
> C11 makes `publish_revision` the sole committed Bus writer: raw final,
> correction, replacement, annotation, and preview events cannot write product
> text. A terminal ledger seal closes Bus truth only after an **authenticated**
> acoustic observation reports measured speech-span coverage complete within the
> 250 ms edge tolerance; measured silence qualifies, missing, foreign, invalid
> or partial measurement does not (§3.z).
> Planning report: internal plan `stt-apple-must-have` (operator artifact store, 2026-07-24).

### Bounded lexical trials and Stop authority (2026-10-10)

`CaptureWindowPlan` owns both the regular 9-second / 3-second grid and an
additional live lexical witness. A conflict normally needs two distinct complete
Whisper frames, retained source PCM, and an unsealed owner behind the admission
horizon. An incomplete Apple label may instead request that witness after one
complete Whisper frame in the publication band, with the same negation context.
This only requests new evidence: the returned trial must still independently
corroborate a retained label through ordinary admission. It grants no mutation
from context quality alone. One trial per nine seconds of capture may use at most
nine seconds of PCM, with up to three seconds of context on either side of its
source lineage.

It uses the existing provider queue and submission/completion identity. It does
not advance the grid or count a retained decode as fresh corroboration. Failed,
unavailable, or budget-refused work leaves an explicit unresolved disposition.
No new lexical trial is launched after Stop; existing accepted work drains under
the same deadline. Context quality ranks acoustic context, not lexical certainty.

A direct Whisper correction of a disagreeing CloudLive word is outside the
Apple/Whisper adjudication pair, so it must independently meet the same measured
decode-context floor before Whisper's higher producer rank may replace the
label. The direct word-grain check runs before resegmentation as well as
ordinary admission, including incomplete incumbents; coarse phrase partitions
retain their own existing authority. Context quality uses the decoder's original
word span before owner clipping; a smaller projected slot cannot improve it.
Resolved components containing a CloudLive word enforce the same floor for every
original output when labels or word multiplicity change, including overlap-only
jitter and mixed-producer partitions. Wholly coarse components retain their own
refinement authority; source authority remains a prerequisite to this context
check.
The component refuses the entire proposed partition if any output lacks context.
Missing decode bounds grant no direct word
correction authority. Same-label evidence, first placement, and ManualHuman
protection retain their existing admission paths; this rule creates no replay,
sweep, or additional recovery debt.

Independent measured word pins cannot be contracted by repeated ASR agreement.
Their identities and source ranges survive rejected many-to-one candidates;
legal one-to-one corrections and coarse phrase refinement remain available.

### Partial Cloud answers and coarse source accounting (2026-10-16 source cut)

A partial Cloud word answer cannot retire an entire unsealed coarse source
when neither measured speech coverage nor the returned decoder scope accounts
for that source. The ledger keeps the source and the returned alternative,
and requires text recovery for the uncovered range. A later complete answer
still enters the existing refinement path; retaining a partial answer does not
make the held label permanent. Existing Whisper partial-word admission remains
unchanged. This policy governs source accounting, not whether a Cloud label is
linguistically correct, and does not authorize rewriting sealed or human text.

### DictationTranscriber witness (2026-10-14 source cut; per-utterance trigger 2026-10-15)

Arming has one owner: `audio.dictation_witness_armed` in `settings.json`
(Voice Lab), with `CODESCRIBE_APPLE_DICTATION_TRANSCRIBER` kept as the
documented power-user override that wins when present. Both are resolved once
by the immutable settings snapshot; the session never re-reads either source
mid-take. The bridge child verifies its own lane env, which the Rust side sets
explicitly on the spawned command for a DT request.

The witness runs in the background after each committed utterance seal: for
unsealed recovery-pending owners and material uncovered speech gaps on already
closed PCM, one DT decode over the retained capture window plus up to 3 s of
context per side, at most 30 s of PCM and 30 s wall clock per request, at most
one request in flight per session, and at most two asks per target range per
session. At Stop, the same targeting runs once more over whatever debt
remains, bounded by 4 requests and 90 s per take; live returns that already
landed are drained first. The bridge request pins
`backend = dictation_transcriber`; a return from any other backend is refused,
and an unarmed lane, missing archive, error or timeout leaves the debt
unresolved with an explicit warning. Witness PCM is sliced from the retained
capture archive; returned segment times are translated back onto the capture
clock by the exact window offset, never a fresh origin.

Witness evidence is a new ledger producer, `AppleDictation`, ranked below
Whisper and above CloudLive: it inserts words into ranges no complete source
holds and never overrides a held Whisper word. A candidate pin whose PCM
intersects any committed word slot of the same capture is retained as refused
evidence (`replayed_range_identity`), never minted as a new occurrence — the
witness speaks only for PCM no admitted word already owns. Single-word
segments enter as measured word pins; multi-word segments stay phrase-grain.
Segments wholly contained in a material gap qualify their PCM through the same
`QualifyFinalPassGap` corridor a retained Whisper final pass uses, with the
frontier scheduled for the producer that actually returned. DT omission of a
word is not acoustic absence: an empty witness return accounts no scope and
confirms no silence. DT evidence accounts returned decode scope like Whisper
and CloudLive, so a witness return can settle `live_edge_cut_pending` debt and
clear `TextRecoveryPending`; the recomputed coverage receipt, never the
witness text itself, decides the terminal seal. The whole-take DT text is not
admitted as a document and settled history is not reopened.

Live capture keeps one recorder and one PCM axis: witness decodes read only
the retained archive of already sealed ranges, the live lexical-trial lane
keeps its existing Whisper provider, and the trial
budgets in this section do not fund the terminal witness.

Stop's automatic Light+ pass may append terminal punctuation only. Earlier
casing, commas and whitespace keep their existing bytes, including when the last
owner spans a long take or its live shaping cache is incomplete. Explicit human
formatting remains a separate action. The main overlay field projects the
committed document throughout capture and terminal review; unresolved recognizer
words and ledger coverage are reviewed in Voice Lab, not in the overlay (Maciej,
2026-10-19). This projection change neither admits those words nor certifies
delivery coverage or restored recognition quality. Untimed Apple
partial revisions never inherit PCM identity from word indexes or token counts.

### File observations and Apple backend identity (2026-10-02)

`transcribe` with `whole_file` returns a recognizer observation, not a ledger seal
or a certificate that all speech was recognized. Successful analyzer EOF and
SFSpeech task completion are processing events. `validateAppleFileResult`
checks provided timestamps and any reported processing duration; it never
requires a word in every interval. Empty recognition may be an observation;
only capture-matched PCM speech evidence can assess omitted speech.

The Apple file selector prefers installed SpeechTranscriber, then explicitly
armed and installed DictationTranscriber, then on-device SFSpeech URL recognition.
`CODESCRIBE_APPLE_DICTATION_TRANSCRIBER=1` enables DT in that file selection;
`--apple` alone does not force DT. Live `stream` uses SFSpeech buffer recognition,
not DT. The personal `stt --dt` oracle calls the native DT file API directly.
Do not compare these paths under one unnamed “Apple” backend.

The live bridge shutdown closes stdin, collects final events, then terminates
and reaps a remaining child before joining its stdout reader. A blocking reader
must not defeat the flush deadline. This process-level bound does not prove
that every pending Whisper observation reached delivery.

Explicit overlay HQ and Cloud file actions resolve one immutable settings
generation at button dispatch. Both pass `speech.language` through to STT:
Polish sends `pl`, English sends `en`, and Auto leaves language detection enabled.
HQ resolves settings without opening Keychain; Cloud uses the File lane from
that same generation. This is the selected language at button dispatch, not a
historical language receipt saved with an older take. A requested language is
returned in `CsTranscription.language`; Auto returns `und` because this result
type does not carry the decoder's detected language. A language hint does not
certify recognition quality or authorize invented words on noise.

---

## Agent speech synthesis (2026-09-08)

Assistant turns expose an always-visible Speak action and the same action in
its context menu; Stop cancels playback and pending synthesis. The assistive
lane selects OpenAI or xAI. Other providers report that no speech endpoint
exists; no alternate provider is silently chosen. Account OAuth wins over
API keys, including when refresh fails. Availability is a local configuration
check, not proof of server-side permissions.

`core/llm/speech.rs` is independent of the disabled CSM engine. It requests
24 kHz mono PCM16, decodes signed samples, splits text at vendor character
caps, and caches audio under `~/.codescribe/cache/tts/<sha256>.pcm`. The hash
covers vendor, model, voice, speed, text and PCM rate, and for xAI the
language; files are atomically published with owner-only permissions. No
credentials or text enter filenames. xAI requests carry the configured speech
language (`speech.language`, `WHISPER_LANGUAGE`) as a bare code through
`tts_language`, never `auto`: transcription may detect, synthesis may not,
so `auto` speaks `pl` (`DEFAULT_TTS_LANGUAGE`) and logs that once. With
`auto`, xAI spells a sentence that opens with a short Polish word ("W nocy"
read as "double-u nocy"); keying the cache by the language also retires
those recordings. OpenAI speech has no language parameter and keeps its keys.
`SPEECH_TTS_*` options are defined in `ENV_REGISTRY.toml`. xAI accepts speed
0.7–1.5; OpenAI accepts 0.25–4.0. xAI's default response is raw audio; its JSON
base64 envelope is also supported. The UI labels the voice as AI-generated.

Wire references: [OpenAI speech](https://developers.openai.com/api/reference/resources/audio/subresources/speech/methods/create),
[xAI speech](https://docs.x.ai/developers/model-capabilities/audio/text-to-speech).

## Vendor speech transports (2026-09-08)

The file lane accepts OpenAI `https://api.openai.com/v1/audio/transcriptions`
and xAI `https://api.x.ai/v1/stt`. File upload and remote tail requests resolve
signed-in vendor OAuth first; an OAuth refresh failure is an error, never a
reason to switch to an API key. Without a signed-in account, the explicit lane
key or vendor key supplies bearer authentication. Settings loading and lane
resolution remain snapshot-only; credentials are resolved at request time.
OpenAI defaults to `gpt-4o-mini-transcribe` when `WHISPER_MODEL` is unset and
requests JSON. xAI sends file and language without an unsupported model or
response-format field. Both responses supply `text`.

The existing `GatewayWebSocketTransport` has an xAI wire adapter for
`wss://api.x.ai/v1/stt`: query-based PCM configuration, a required
`transcript.created` readiness event, raw PCM frames, and `audio.done` followed
by the required `transcript.done`. Chunk finals remain provisional until
`speech_final`; terminal cumulative text is not republished as another
occurrence. OpenAI live STT is unsupported by this adapter.

**Integration boundary:** `asr_session::layer1_decision` constructs the live
provider after Cloud consent and endpoint/key admission. Configuration and a
handshake probe alone do not prove a real capture round trip. Apple retains
the live canvas; Cloud supplies the selected Layer 1 session.

Wire reference: [xAI speech-to-text](https://docs.x.ai/developers/model-capabilities/audio/speech-to-text).

## 0. Your machine right now (why it failed) — _historical diagnosis_

| Layer                                          | What you had                | Effect                             |
| ---------------------------------------------- | --------------------------- | ---------------------------------- |
| `settings.json` → `speech.engine`              | **`{}` empty**              | No durable `stt_engine`            |
| `~/.codescribe/.env` → `CODESCRIBE_STT_ENGINE` | **`auto`**                  | Env **won** over empty settings    |
| Runtime `selected_engine()`                    | `auto` → Apple if bridge OK | Live STT = Apple                   |
| Live path                                      | `run_apple_live_only`       | **No Whisper mid-live** on failure |

```text
Apple STT live path failed … (Candle Whisper fallback disabled for live)
Recording stopped before a transcript was available.
```

**Not rocket science:** auto picked Apple; Apple failed mid-take; live refuses Whisper.

### Current engine contract (2026-09-25 source cut)

| Layer                 | Rule                                                                                                     |
| --------------------- | -------------------------------------------------------------------------------------------------------- |
| Empty `speech.engine` | ASR mode resolver derives the mode from existing local/cloud intent; otherwise Apple only                |
| Settings UI write     | ASR mode persists in `settings.json`; no engine or layered side writes                                   |
| Record start          | **`preflight_apple_live_ready()`** when engine is Apple — refuse before REC if Speech/bridge not ready   |
| Live vs final         | Cloud/Apple-only live fails closed without local weights; explicit HQ/local Retranscribe may use Whisper |

---

## 1. What `settings.json` should contain (STT-relevant)

**Path (only this file for UI-promoted settings):**
`~/Library/Application Support/Codescribe/settings.json`

**Schema v3 — speech.engine keys that actually matter:**

| JSON path                     | Internal field          | Wire / env            | Values                                 | Required for “simple works”? |
| ----------------------------- | ----------------------- | --------------------- | -------------------------------------- | ---------------------------- |
| `speech.language`             | `whisper_language`      | `WHISPER_LANGUAGE`    | `pl`, `en`, …                          | Yes (you have `pl` ✓)        |
| `speech.engine.asr_mode`      | `asr_mode`              | `CODESCRIBE_ASR_MODE` | `apple_only` / `local_power` / `cloud` | Sole engine control          |
| `speech.engine.whisper_model` | `whisper_model`         | `WHISPER_MODEL`       | model id                               | For local refinement         |
| `speech.engine.mode`          | maps to `use_local_stt` | older key             | `local_whisper` / `cloud_whisper`      | Optional older key           |
| `speech.engine.local_model`   | `local_model`           | path                  | model path                             | Optional                     |
| `speech.formatting.level`     | `formatting_level`      | —                     | `off`/`correction`/`smart`/`max`       | AI format (not STT)          |
| `speech.emission.*`           | buffer/typing           | Voice Lab             | numbers                                | Overlay pacing only          |

STT authentication follows endpoint ownership: `api.openai.com` and
`api.libraxis.cloud` use `Authorization: Bearer`; loopback servers require no
API key; remaining custom endpoints retain the `x-api-key` contract. The key
probe, live socket handshake, and explicit file-pass path use the same
resolver, so Settings cannot disagree with delivery. Settings → Test is the
multipart file probe (`/v1/audio/transcriptions`) for every OpenAI-compatible
host. A stored `wss`/`ws` `…/transcribe` URL is remapped to that file path
first; loopback Voice Lab `:8446` becomes `:8444`. It is not a WebSocket
handshake. The inverse is also explicit: a loopback file URL on `:8444`
(`http(s)://…/v1/audio/transcriptions`) becomes the live socket on `:8446`.
A generic loopback file URL on another port keeps that port.

Transport ownership is equally explicit. Live capture uses a stored Voice Lab
WebSocket (`config` → bounded PCM `chunk` → periodic `flush` → `end`) and
streams its normalized events into `PresentationEmitter`. A public HTTPS
`/v1/audio/transcriptions` URL — OpenAI or Libraxis — is file, not a silent
socket. A complete audio-file multipart request is allowed for Settings → Test
and for an explicit file action (Dictionary or Teacher).

**Recognition vocabulary (2026-09-30, builder only).**
`core/stt/recognizer_vocabulary.rs` builds one source-prioritized list: active
agent names, user dictionary canonical forms, then `ProtectedTerms` (built-ins
plus `<config_dir>/protected_terms.txt`). Each source is sorted deterministically;
Unicode casefold deduplication preserves the highest-priority spelling. The
Apple view holds at most 100 terms and omits empty context. A build receipt logs
retained counts per source at info and the list only at debug.

**T2 Apple A/B (2026-09-30): blocked, Apple live context still OFF.** The
integrator authorized Apple independently of the Whisper evidence: enable only
after 30 valid audio pairs show zero files with word-count loss above 5%, at
most one inserted vocabulary occurrence, and more canonical term hits. The
worktree-built bridge attempted both arms on 30 archived WAVs spanning 18 days;
all 60 requests aborted before returning JSON (`SIGABRT`). A separate probe
reported Speech authorization `not_determined`; TCC is the likely blocker,
not a proven cause of the aborts. Recognition
metrics are unavailable; failed requests do not count as zero insertions or
proof of non-regression. The three Apple live request paths retain `None`.

`scripts/stt-vocabulary-ab.py` is an opt-in replay tool, outside default gates.
It selects even quantiles of `(mtime_ns, filename)` among 10–120 second PCM
WAVs, freezes hashes, alternates arm order, and uses bridge `transcribe_live`
with downloads disabled. It records only names, hashes, vocabulary terms,
counts, timings, and safe process status. Dictation text, bridge diagnostics,
and segments never enter artifacts or stdout. Exact sample replay uses
`--manifest <previous-metrics.json>` and rejects changed audio. Only complete,
nonempty SFSpeech pairs can authorize the flip; incomplete runs exit 2.

The developer app also exposes the **Lab-gated** in-app replay (cut Z):

```bash
open "codescribe://lab/vocabulary-ab?sample=30"
```

Enable the existing Lab mode on a developer/power bundle first. Production
bundles refuse the route. Only `sample` (2–100, default 30) is accepted;
unknown parameters are ignored and duplicate/invalid sample values are refused.
One job runs at a time off the UI thread, using the exact T2 runner embedded in
Rust. The bundled Apple bridge runs as an app descendant under the app's Speech
grant. The runner requires local on-device recognition and disables downloads.
The Lab command `transcribe_vocabulary_lab` requires an existing Speech grant
and forces the SFSpeech buffer engine in both arms, including on locales where
SpeechTranscriber is installed (that engine ignores contextual strings).
It opens no microphone, changes no settings or dictionary, and writes only
`~/.codescribe/lab/vocabulary-ab/<UTC timestamp>.json`. Symlinked output
components are refused. Python 3 at `/usr/bin/python3` and the bundled Apple
bridge are required; unavailable prerequisites refuse the run.

Results retain the T2 schema, sample manifest, bridge/vocabulary SHA256,
canonical terms, counts, safe status, and timings; no transcript, reference
text, segments, or child diagnostics are persisted. Completion emits one
numeric `Vocabulary A/B finished` info event. Inspect `summary.measurement_status`
and all 30 valid pairs before interpreting the metrics. The integrator's
recommendation for the Founder remains: zero files with omission above 5%,
insertion at most 1/30, and more canonical hits. This is a recommendation,
never an automatic configuration change; the Founder decides whether to enable
Apple context. Insertion without paired references remains a proxy.

References pair by exact basename (`.txt` / `.jsonl` with `edited_text`) or an
explicit session/audio ID in corrections. Timestamp proximity is insufficient.
All 207 current correction rows lacked such an ID; none of the selected files
had a matching reference. A new term absent from the baseline and available
reference is conservatively counted as an insertion occurrence; without a
reference this is a proxy, not an acoustic verdict or a WER measurement. Same
basename `.txt` references are explicitly marked as unverified human text.

Repeat from the checkout with an independently authorized built bridge:

```bash
make target/release/codescribe-stt-bridge
mkdir -p target/vocabulary-ab/config
for name in lexicon.custom.jsonl protected_terms.txt; do
  if [ -f "$HOME/.codescribe/$name" ]; then
    cp "$HOME/.codescribe/$name" "target/vocabulary-ab/config/$name"
  fi
done
CODESCRIBE_DATA_DIR="$PWD/target/vocabulary-ab/config" \
  cargo run -q -p codescribe-core --example export_recognizer_vocabulary \
  > target/vocabulary-ab/vocabulary.json
python3 scripts/stt-vocabulary-ab.py \
  --vocabulary target/vocabulary-ab/vocabulary.json \
  --output target/vocabulary-ab/metrics.json
python3 -m unittest discover -s scripts/tests -p test_stt_vocabulary_ab.py
```

The exporter uses the production builder and active-name reader, but requires
copied config outside `~/.codescribe`: the production dictionary loader cleans
temporary files. The runner neither requests authorization nor opens a mic.

**Whisper context remains OFF:** commit `a06370a7` records a live A/B where a
full-file vocabulary prompt deleted roughly half the content.
`stt_initial_prompt_enabled` remains OFF by default, and full-file decoding
stays prompt-free even with window opt-in. With the opt-in on, bounded windows
(L1 tail windows and utterance decodes) that carry no prompt of their own
receive `RecognizerVocabulary::whisper_initial_prompt`: active names and
Dictionary entries in source priority, at most 240 characters; the engine
still caps the prompt by tokenizer-measured tokens. Its WER/insertion A/B is
owed before anyone proposes changing the default.

**Whisper hotword bias (2026-11-16).** Every local Whisper decode — bounded
windows and the file final pass — biases its logits toward the shared
vocabulary (`core/stt/whisper/hotwords.rs`). Each term is a token trie path
with potential `Φ = boost · d / L` (2.5 for agent names and Dictionary entries,
1.5 for protected terms). On each step only the first tokens of terms and the
continuations of the current partial match gain `Φ(child)`; `<|endoftext|>`,
timestamp tokens and masked logits are untouched, so the bias cannot end or
extend a segment by itself, and a text token more than `boost` below the
model's best text candidate is never chosen. Word confidence is measured on
the unbiased logits. The vocabulary snapshot is re-read at most every 10 s.
`CODESCRIBE_WHISPER_HOTWORD_BIAS=0` turns the bias off; the WER/insertion A/B
with it on is owed.

**Domain token (client-owned, 2026-08-18).** Codescribe names the take
`vocabulary=programming` on loopback and Libraxis file/live requests
(multipart field `vocabulary`; JSON alias `request_vocabulary`; live
`session.start` / WS `config`). Official OpenAI file audio omits the field.
Absence means no dictionary bias. The client never classifies audio to pick
`programming` vs another domain. A quality bench that must stay unbiased
sends `off` explicitly — omitting the field is not a silent product default.

**Explicit file passes (2026-08-26).** Dictionary `cloud:` and Teacher uploads
to remapped loopback `:8444` (`/v1/audio/transcriptions`) are product file
takes. They attach `vocabulary=programming` so Polish+tech speech can prefer
`Rust` over `raz`. Dictionary binds the archived row audio; it never invents
`last_session.wav`. Voice Lab and CLI file passes remain diagnostic surfaces.
The daily Overlay has no user-invoked full-file transcription action: it renders
Bus projections and explicit human edits, never raw `transcribeFile` output.
**2026-09-08 amendment:** terminal recovery reads the recorder-owned finalized
archive with validated session, epoch, rate and sample count. It requests local
Whisper evidence from each material uncovered PCM range. Only source-mapped
segments wholly contained in a gap may enter calibrated ledger admission.
Neither a whole-session comparison string nor a request-wide substitute segment
can create coverage. Straddling, coarse or missing timing remains a refusal.
See [the dated one-throne amendment](SEAL_COVERAGE_AMENDMENT_2026-09-08.md).

**Legacy Overlay Format is removed (2026-08-25).** The former raw LLM
replacement / delivery-style path no longer exists. Automatic formatting is
only the occurrence-bound observer described below; HQ compare remains Whisper
file vs raw Apple, never vs formatted text.

**Terminal format command:** the overlay sends only the current session and
reducer revision. Rust reads the current committed document, invokes the one
production formatting policy pipeline, and commits an applied result through
the source-authenticated reducer revision corridor with `formatter` provenance:
a ledger revision when admission is enabled, or the current reducer-minted
direct document capability when it is disabled. Provider
failure, disabled/short-text skip, and unchanged output are refusals: they must
remain visible UI errors and must never become transcript history or Copy-last.

**Dictionary helper (everyone, 2026-08-17):** Settings → Dictionary Retranscribe
is an explicit file surface on the row's archived `<stem>_raw.{m4a,wav,flac}`.
Helper engine follows `speech.engine.asr_mode`: `local_power` → `hq:` (same
candle file pass as `codescribe transcribe --raw`); `cloud` →
`cloud:` file upload. `apple_only` has no helper. The daily transcript is not
overwritten until the user saves a correction. Missing archive must refuse —
never fall back to `last_session.wav`. Lab three-judge / `:8444` is not this
button.

**Minimal durable engine block (Apple live with local refinement):**

```json
{
  "speech": {
    "language": "pl",
    "engine": {
      "asr_mode": "local_power",
      "whisper_model": "whisper-large-v3-turbo"
    }
  }
}
```

## 2. One engine control

Settings writes `CODESCRIBE_ASR_MODE` to `settings.json`; Cloud additionally
requires explicit `CODESCRIBE_CLOUD_CONSENT`. Consent is granted only by an
explicit confirmation that names the effect (CS160-F013): the Engine tab's
Cloud selection opens a `confirmationDialog` stating that dictation audio
will leave the Mac and be sent to the configured cloud speech provider, and
only its Confirm handler (`SettingsViewModel.confirmCloudConsent`) writes
`granted`. Cancel leaves the previous mode and consent untouched. Leaving
Cloud for Local power or Apple only writes `denied` when a grant was
standing, so selecting Cloud again always asks again. The Rust core stays
fail-closed on consent independently of this Swift UI path (`core/config/cloud_asr.rs`).
Apple only has no Layer 1 refiner.
Local Power arms local refinement by default. Cloud uses the live provider
factory and reports `live_endpoint_missing` or `live_key_missing` when unconfigured.
Launch seals the controller before Swift restores provider access, so every
completed `provider_access_snapshot` re-seals the live controller through the one
settings-refresh path: a Keychain-only `STT_LIVE_API_KEY` arms the next idle take
without a settings write or a restart, and an active take keeps its generation.

The router probes Apple runtime and bridge availability directly. The retired
`CODESCRIBE_STT_ENGINE`, `FINAL_PASS_MODE`, and `CODESCRIBE_FINAL_PASS_MODE`
keys have no routing effect and cannot be written through the configuration API.
Repair removes persisted `stt_engine`, `final_pass_mode`, and `layered_transcription`
with named receipts. It does not seed them again or rewrite an unchanged file.

`CODESCRIBE_LAYERED_TRANSCRIPTION` remains an env-only diagnostic override for
Local Power. Unset arms the lane; `off` or invalid input degrades it and Settings
shows “Degraded (env override)” with the key name. Cloud ignores this local knob.
The read-only Live Whisper refinement row shows Ready / Not ready / Degraded
and offers Recheck. `CODESCRIBE_STT_INITIAL_PROMPT_ENABLED` remains env-seedable.

Normal capture ignores retired final-pass routing and never uploads the
completed WAV for seal coverage. Stop uses the finalized owned archive to
recover material uncovered ranges locally. It does not compare or replace the
whole document automatically. A fresh gap request never clips text from a
segment that crosses existing coverage. Local phase and provider selection are
frozen in the recording snapshot; explicit file actions remain separate.

---

## 3. Front entry → backend handler (STT spine)

### 3.1 Hotkeys (start/stop recording)

| Front entry                               | Binding (your settings)              | Bridge / OS                                    | Controller                                                       | Backend                                      |
| ----------------------------------------- | ------------------------------------ | ---------------------------------------------- | ---------------------------------------------------------------- | -------------------------------------------- |
| Hold Fn (dictation)                       | `mode_bindings.dictation = hold_fn`  | `CodescribeHotkeys` + CGEventTap               | `RecordingController::handle_hotkey_event` → `handle_hold_event` | recorder + streaming session + `core/stt::*` |
| Menu bar Start transcription (formatting) | no gesture (`formatting = disabled`) | `CodescribeHotkeys::start_recording`           | toggle + force AI format path                                    | STT same, then `core/llm` formatting         |
| Start in Agent mode (assistive)           | no gesture (`assistive = disabled`)  | `CodescribeHotkeys::start_assistive_recording` | assistive session                                                | STT same, then agent lane                    |

**Explicit Stop** first retains real PCM for the fixed 1.5-second capture grace,
then closes that subscriber's feed. Automatic silence, handoff and cleanup do
not acquire that grace. Stop settles live observers, admits qualified source-mapped
gap occurrences from the owned archive, then recomputes occurrence-union coverage.
A gap over 250 ms blocks terminal truth, and so does coverage the acoustic
observers cannot authenticate (§3.z). Only an authenticated terminal ledger seal
certifies acoustic completeness. A refused seal still closes capture lifecycle
and preserves committed text and owned audio; delivery routing decides its
degraded disposition. A paid formatter does not certify missing speech. Its
scheduling depends on capture intent, and its result is a source-bound
presentation revision, not a new acoustic witness. The deterministic Light+
presentation floor runs during capture (§3.y); Stop's automatic Light+ adds
terminal punctuation without reshaping earlier bytes. The WAV is never uploaded
for this coverage decision.

### 3.z Acoustic evidence availability

Coverage is measured against an **authenticated acoustic observation**, never
against an empty range set. Two observers may supply one, both bound to the
take's session and capture epoch:

- the **capture energy ladder** (`CaptureEnergyOwner`, producer
  `capture_energy`) — written by the capture arm's `CaptureLevelAccumulator`
  and read by the Apple worker thread through the same shared handle;
- the **Silero ingress** (`SileroIngress`, producer `silero_boundaries`) —
  threshold crossings padded by 64 ms, over the extent it actually ingested.

`assess_seal_coverage` yields `complete`, `incomplete`, or `unavailable(reason)`
with reason `not_observed`, `identity_mismatch`, `invalid_measurement` or
`partial_observation`. Only `complete` may certify a terminal seal; the ledger,
the emitter, the recorder and controller recovery all branch on `is_complete()`,
so no non-success outcome falls through a guard that knew one refusal.

Three rules decide what an observer may say:

1. **Measured silence is a measurement.** An observer that ingested a
   contiguous, finite extent and found no speech reports `observed` with an
   empty range set, gets a real `coverage_ratio` of `1.0`, and seals. Nothing
   in the validity rules below costs a quiet take its seal.
2. **Invalid PCM is not silence.** Non-finite samples (NaN and both infinities)
   are substituted with zero before measurement, which makes an unmeasurable
   region indistinguishable from a silent one. An observer that saw any
   non-finite sample therefore reports `invalid_measurement` for the whole take
   rather than certifying the part it could still read — whether the invalid
   region arrives before, after, or between valid regions, and whether it is a
   whole buffer or one sample inside an otherwise valid hop (zero substitution
   has already depressed that hop's RMS). The contiguous extent measured before
   the first invalid sample is carried as a diagnostic, never as a coverage
   extent.
3. **A partial observation cannot certify the rest.** An observer reports how
   much PCM reached _it_, which is not necessarily what the microphone
   produced: a chunk lane that stops forwarding leaves no hole to detect,
   because the extent simply ends early. Coverage selection holds each
   observer's extent against `LiveAudioBuffer::session_sample_end()` — the
   capture owner's own count of samples seen this session, retained or
   evicted — and an extent shorter than the capture becomes `discontinuous`,
   which the ledger adjudicates as `partial_observation`. The ledger separately
   refuses when committed or measured spans reach past the observed extent.

Selection order: the capture writer adjudicates the PCM it wrote, so an
`invalid_measurement` from the capture energy ladder wins outright — no later
observer over the same buffer may certify samples the writer could not read.
Otherwise a Silero observation that measured speech is preferred as the
narrowest honest answer, and the capture energy ladder is the fallback. Padded
fusion ownership windows are never a candidate: they stay open across pauses and
close on the capture cursor, so they measure ownership, not speech.

Calibration keeps its own unbound `CaptureLevelAccumulator`, which produces the
full statistical receipt without writing to any take's ladder.

Every non-complete outcome still releases lifecycle ownership and preserves the
authenticated committed words and the session WAV; refusing a seal is a quality
verdict, not a total failure. See `docs/DELIVERY_ROUTE.md` for the delivery
consequences and `docs/TRANSCRIPT_BUS.md` for the projected wire contract.

### 3.2 Settings UI → config

| Front control                   | UniFFI                                              | Core                                                                 |
| ------------------------------- | --------------------------------------------------- | -------------------------------------------------------------------- |
| Load Settings form              | `CodescribeConfig.load_settings()`                  | one `RuntimeSettingsSnapshot` → `CsSettings::from_runtime_snapshot`  |
| Save knobs                      | `update_config` / `update_config_many`              | `UserSettings::set_*` → write `settings.json`; may seed env          |
| ASR mode picker                 | `CODESCRIBE_ASR_MODE` + `CODESCRIBE_CLOUD_CONSENT`  | Cloud requires `granted`; local override cannot disarm Cloud         |
| Last transcription engine row   | `current_serving_verdict()`                         | last live take (`local_apple` → Apple). No Smart-final-pass suffix   |
| Whisper model status / download | `whisper_model_status` / `download_whisper_model`   | `core/config/models.rs`                                              |
| Audio device                    | `audio_input_snapshot` + config keys                | `UserSettings.audio_input_device` + cpal                             |
| Mic permission                  | `mic_permission_granted` / `request_mic_permission` | `app/os/permissions`                                                 |
| Lane (LLM) truth                | runtime snapshot projection                         | `RuntimeSettingsSnapshot::llm_lanes()` → `RuntimeLlmLanes`           |
| AI execution generation         | next selected runtime snapshot                      | sealed prompts + retry/delay + shared Agent/formatter request timing |

Settings selects from the curated `core/config/models.rs` Whisper catalog
through `set_local_whisper_model`. The default is
`LibraxisAI/whisper-large-v3-turbo-mlx-q8`, alongside the curated Q8/Q4 MLX
and OpenAI FP16 profiles (`LibraxisAI/whisper-large-v3-mlx-q8`,
`LibraxisAI/whisper-large-v3-mlx-GPTQ-Hessian-q4`,
`openai/whisper-large-v3-turbo`, and `openai/whisper-large-v3`). Existing
explicit selections are preserved. Catalog repository matching ignores ASCII
case; HF snapshot discovery already handles differently cased cache directory
names.

Each profile owns its artifact list. The MLX Q4 and Q8 profiles
(`LibraxisAI/*-mlx-*`) download `config.json`, `tokenizer.json`,
`mel_filters.npz`, and `weights.safetensors`; Transformers profiles download
`config.json`, `generation_config.json`, `tokenizer.json`, and
`model.safetensors`. File validation and whole-bundle validation remain
mandatory before promotion, including the pinned mel-filter checksum and
catalog layout/quantization.

Downloads use the Hugging Face hub layout (`blobs/`, `snapshots/<commit>/`,
`refs/main`). `~/.codescribe/models/whisper-large-v3-turbo-mlx-q8` is the
additional default location. Cache contents are shared with other HF clients;
downloads only add. Selected-model status uses the runtime resolver's
precedence without borrowing availability from another default bundle. The
catalog separately reports the resolved/loaded runtime model during a deferred
switch. Status derives source and size from the selected resolved path,
including explicit paths and overrides; embedded payloads do not claim a
Hugging Face repository identity. An explicit non-catalog reference cannot
silently download a different default model.

The Whisper download listener also answers `is_cancelled`, polled between body
chunks: a stopped transfer deletes its own unfinished blob and fails with the
core cancellation marker, so the model stays not installed. Every transfer
writes a file of its own (`<etag>.<pid>-<nanos>-<n>.codescribe-incomplete`,
created with `create_new`) and publishes it by renaming it to `blobs/<etag>`,
so two downloads of one blob never write into or remove each other's file. A
snapshot is linked only after every file has arrived and passed its checks.

`whisper_model_status` validates the whole bundle, tokenizer included, so a
read takes a few hundred milliseconds. `WhisperDownloadStore.refresh()` runs it
off the main actor: a Settings page switch or a setup step shows the last known
state and repaints when the read lands. Refreshes asked for during a read share
it and one read that starts after them, and a read never overwrites the status a
transfer wrote. Setup's Finish waits for a read begun after the click; an explicit
Download click reads synchronously before it claims a transfer.

### 3.3 Dictation overlay / tray

| Front                         | UniFFI                                     | Handler                                                         |
| ----------------------------- | ------------------------------------------ | --------------------------------------------------------------- |
| Committed transcript truth    | `CsTranscriptProjectionEvent`              | ledger receipt → reducer → Transcript Bus → listener projection |
| Ephemeral/raw observations    | `EngineEventWire` IPC diagnostics          | never cross `CsTranscriptionListener`; never delivery writers   |
| PCM sideband evidence         | `EngineEventWire::SidebandEvidence`        | Silero ingress → IPC → bridge diagnostic; reducer no-op         |
| Recording service object      | `CodescribeHotkeys`                        | shared controller recording API                                 |
| Tray status glyphs            | `CodescribeTrayStatus` + listener          | controller tray payload                                         |
| Paste mode / auto-format tray | `set_paste_mode` / `set_auto_format_level` | `UserSettings` + live toggles                                   |

### Ledger admission opt-out

`audio.seal_ledger_enabled` and `audio.apple_live_enabled` are independent
immutable take settings, both defaulting to `false` when absent. Ledger opt-out
uses range-authenticated `DirectTranscript` observations through the existing
reducer and Bus; it never fabricates ledger occurrences or acoustic seals.
Apple preview is optional. Whisper direct windows are disjoint 9-second ranges;
the ledger path retains its overlapping evidence windows.

Opting out of ledger admission does not opt out of measured audio. The take
keeps its single Silero ingress and forwards its owned speech edges to channel
cadence independently of text publication. Before suppressing a direct label,
both Silero and the raw capture measurement must authenticate the same capture
identity and fully cover the requested range with valid contiguous observations.
Silero alone classifies speech: energy above the activity floor can be noise
and cannot rescue a label over measured non-speech. Any intersecting Silero
speech range preserves the recognizer's label, including another language;
missing, partial, foreign or invalid evidence also preserves it. No string
comparison, new threshold, second VAD or word alignment participates.

A terminal direct document can be formatted, explicitly edited, retranscribed,
and navigated through the same revision/history corridor as other committed
documents. A stale or foreign revision is refused without changing history;
late decoder callbacks cannot rewrite a terminal document.

### 3.4 STT engine dispatch (the nit)

| Call site             | When                               | Function / transport                                                                | Engine rule                                                           |
| --------------------- | ---------------------------------- | ----------------------------------------------------------------------------------- | --------------------------------------------------------------------- |
| Live Layer 0          | during recording                   | Apple progressive                                                                   | first PCM-pinned observation; text is revisable by same-span evidence |
| Live Layer 1 typed    | during recording and bounded drain | `CaptureWindowPlan`: 9 s windows / 3 s step, in-process / sidecar / remote provider | exact-PCM evidence enters ledger admission; no direct document writer |
| Live capture epoch    | device open/reopen                 | `StreamingRecorder` checked session-local counter                                   | issued only after successful open; engines only observe it            |
| Explicit Retranscribe | operator action                    | local completed-file decode or cloud multipart                                      | may replace the selected artifact, never the live canvas              |

Physical occurrence identity is exactly
`(session, capture_epoch, sample_start, sample_end)`. Observation identity adds
producer, request, and generation. Provider-specific request metadata may be
richer, but it cannot mint a second physical occurrence. The request range must
contain the target span and any provider payload must echo its admitted PCM
identity. `AcousticLedger::admit` records the decision and
`AcousticLedger::seal` closes the occurrence; `EngineEvent::LedgerMutation` and
`EngineEvent::LedgerSeal` carry those receipts into
`PresentationEmitter` / `TranscriptReducer`, which alone commit the document
projection. Replayed observation identity, invalid ranges, missing identities,
and late automatic completions are refused structurally. Identical words in
disjoint PCM ranges remain distinct occurrences and survive.

Automatic formatting is text processing on the Apple live path, not an
acoustic observer and not a second transcript pass. It never joins an
occurrence frontier: the occurrence seals when its acoustic producers return,
and only then, once a bounded execution permit is held, is its committed label
handed to the formatter, at most once per occurrence. Its sole product route is
`OccurrenceLabelProposal` -> `EngineEvent::OccurrenceLabelProposal` ->
`PresentationEmitter` / `TranscriptReducer`, which records a source-bound
derived version. The compare-and-swap is the source itself: the last
mutation-granting observation, the ledger label and the document entry must
still match, otherwise the version is kept as `stale_source` and never
delivered. A formatter result never admits a ledger observation, relabels Raw,
issues a seal or extends Stop; a slow, failed or absent formatter leaves PCM
finality, terminal coverage and microphone release unchanged. Text jobs the
take accepted outlive its acoustic session: when the session ends, the bounded
queue and in-flight jobs move to one retained owner per take, bounded by two
attempt timeouts, that delivers only to that take's own emitter and is never
awaited by Stop. Settings or lane availability alone do not schedule
formatting. Smart/Correction run on the host formatter first when
`format_on_device` is selected, with configured cloud-lane execution after a
failed or absent host attempt. Max is the Agent and runs through grouped
consultation. These live routes require `HandsFree`; `SingleTurn` suppresses
fragment jobs and formats once at terminal processing, while `AgentChannel` has
no LLM formatting. All formatting engines receive the actual source text and
the selected sealed policy prompt. Lexical editing, repetition handling and
restructuring belong to that prompt, not to post-generation word-count or
word-order guards. Transport, execution budgets and stale-source
compare-and-swap checks remain independent.

`UtteranceFinal` is raw observation/telemetry only. Committed phrase identity
travels through `LedgerMutation` / `LedgerSeal` receipts and the occurrence-
keyed reducer into `TranscriptBus::publish_revision`. Phrase timing remains
`phrase`; the system never divides provider segment time evenly into invented
word pins. The ledger projection orders `(capture_epoch, sample_start, sample_end)` lexicographically and rejects loss, addition, or reorder before
delivery. Preview is overlay-only and is discarded at terminal boundaries.

Active W2-04 Agent leases are read directly as a bounded 120-second snapshot.
Their names are placed first in the existing Whisper context budget and
canonicalized only by exact whole-word matching in Lexicon/Light+. Stale,
malformed, unknown, or colliding leases fail open. There is no phonetic/fuzzy
rewrite: active `Iwo` does not rewrite Polish `piwo`.

Terminal overlay edits remain local drafts until a compare-and-swap intent
names the exact source session and reducer revision. Rust authenticates the
sealed source occurrence set, appends a whole-document receipt with
`provenance=user-edit`, and emits the next terminal projection; Swift never
optimistically replaces the committed render. That `user-edit-*` receipt is
consumed by one quality commit separately from delivery `action`. Three
distinct correction IDs for the same normalized lexical pair expose `1/3`,
`2/3`, `3/3` and promote exactly once. Formatter, machine file passes, replay,
bulk, speech-gap, and delivery actions without that receipt cast no vote.

Dictionary **Teach** is a separate, explicit bulk-promotion command: it mines
eligible correction-store and proposed rows immediately and therefore bypasses
the automatic three-human-correction threshold. The UI must say that plainly;
running Teach is operator authorization, not passive learning.

**Runtime proof:** Settings may show configured readiness, but a take counts as
exercised only when its typed receipt says `armed=true` and `submitted>0`.

The live entry is `transcription_session` with the immutable session snapshot
and `asr_session::layer1_decision`. `apple_only`, `local_power` and `cloud`
select Layer 1 capability; they do not authorize silently replacing failed
live Apple capture with a different primary engine. Explicit file actions have
their own selection. The old `selected_engine()/auto` routing diagram is not
current guidance.

---

### 3.x Acoustic admission (precondition of every take)

Before the controller opens a microphone (`start_toggle_recording`, hold-start
task) it evaluates `controller::admission::evaluate_live_admission` on the
selected settings generation, in this order, and stops at the first blocker:

| Order | Blocker code                                                               | Cause                                                                                                                               | Founder action                                                                                |
| ----- | -------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------- |
| 1     | `admission_microphone_permission_unavailable`                              | macOS microphone permission is denied or not determined                                                                             | System Settings › Privacy & Security › Microphone                                             |
| 2     | `admission_capture_device_unavailable`                                     | cpal cannot resolve the configured/default input                                                                                    | plug/select an input device                                                                   |
| 3     | `admission_calibration_missing` / `_refused` / `_no_profile` / `_unusable` | `energy-calibration.json` absent, tampered, expired/future-dated, internally rollbacked, or not measured on this capture generation | Settings › Audio › **Calibrate microphone** (~10 s of normal speech)                          |
| 4     | `admission_seal_lane_disarmed`                                             | `audio.seal_lane_armed=false`, or the `CODESCRIBE_SILERO_FUSION=0` power-user override → no occurrence can qualify or commit        | enable **Seal lane** in Settings › Audio; if overridden, remove the override or set it to `1` |
| 5     | `admission_seal_vad_unavailable`                                           | Silero ORT session refused to load                                                                                                  | reinstall / check the embedded VAD asset                                                      |

A refusal writes nothing to the Transcript Bus, opens no stream, resets the
session to Idle and reaches the overlay as a typed, passive
`PresentationStatusProjection` with kind `admission_refused`, the blocker code,
explanation and action. The projection shares the existing IPC/listener
transport but cannot impersonate occurrence-authenticated transcript truth.
`CodescribeHotkeys.admissionReadiness()` exposes the same verdict to Settings ›
Audio; `calibrateEnergy(seconds:)` performs the guided measurement through the
real recorder path and stores the profile via
`EnergyCalibrationArtifact::record_profile`. Before a successful call returns,
the controller replaces its immutable runtime-settings generation from that
stored profile; the immediate Settings probe therefore cannot read the prior
generation. Success (with profile version) and failure also publish typed
presentation status. Nothing on this path invents a threshold;
`EnergyCalibration` has no default.

The immutable settings generation owns seal-lane arming. Fresh and legacy
settings without `audio.seal_lane_armed` resolve to the supported production
default `true`. An optional `.env` or process
`CODESCRIBE_SILERO_FUSION` value remains the power-user override and wins in
both directions (`0` and `1`); its presence is reported as `env_override` to
Settings and refusal copy. No pipeline or admission consumer re-reads either
source after the snapshot is sealed.

Calibration validity is part of the one profile authority, not an environment
or Settings override. Schema `codescribe.energy-calibration.v2` stores and
digest-covers policy `monthly-capture-path-v1`: a profile is valid through
exactly 30 days after `measured_at_unix_ms` and expires one millisecond later.
Admission also refuses evidence dated after its injected clock, an artifact
whose `updated_at_unix_ms` predates a contained measurement, and a live capture
path whose SHA-256 generation fingerprint differs. That fingerprint covers the
exact cpal device display name, native sample rate, and native channel count,
so the same display name at a changed rate/channel layout is not the same
calibration generation. Older schemas receive no permissive defaults; the one
remediation for every validity refusal is to re-calibrate.

### 3.y Live Light+ (deterministic presentation during capture)

**W2 publication recovery (2026-09-10): source checkpoint, still isolated.**
Reducer snapshots now bind every public field to a private, in-process publication
digest and validate every current/retained presentation receipt against the live
ledger before Bus or delivery publication. The digest is a reducer capability,
not an acoustic witness, serialized signature or second document authority.
Ledger seals have explicit `Occurrence` / `Terminal` scope with different IDs,
even for one occurrence. Tests remain UNRUN under the compile embargo; generated
bindings, executable validation and installed runtime proof belong to W3/W4.
This source description is not a structural-close or runtime attestation.

Committed utterances become readable while the take is running. Light+ has
separate presentation and acoustic finality gates:

| Gate                               | Scope               | Receipt                                                   | Lifecycle  |
| ---------------------------------- | ------------------- | --------------------------------------------------------- | ---------- |
| Committed label (`LedgerMutation`) | exactly those words | `IncrementalShapingReceipt`; seal reference if one exists | stays open |
| Terminal ledger seal               | the sealed document | explicit terminal seal; optional document Light+ receipt  | finalizing |
| Controller `session_ended`         | capture lifecycle   | no new shaping or acoustic authority                      | ended      |

The live gate is `TranscriptReducer::apply_incremental_shaping`, driven by
`PresentationEmitter::mint_incremental_light_plus`:

- It shapes each committed occurrence with `light_plus::apply_live_span`, using
  the committed text to its left as casing context. An open predecessor does
  not block later words. A gap on the same PCM clock starts a sentence when it
  reaches `LIGHT_PLUS_SENTENCE_PAUSE_SEC`; shorter gaps join the words without
  a period. The final period is added when the document is frozen or finalized.
- The acoustic label stays immutable. The shape lives beside it, keyed by the
  same occurrence, so later speech appends instead of replacing the document —
  a single whole-document override discarded on the next insert is not
  incremental delivery.
- The receipt names the occurrence, its seal when present, the exact source
  label, the sentence-break decision and exact left-context bytes with their
  SHA-256, so a shape can be reproduced and a
  stale one detected. A relabel or earlier insertion invalidates affected shapes,
  including dependent suffix shapes. Earlier receipts remain immutable history;
  a later valid shape receives its own source revision and context provenance.
- A shape that consumed every word (a hesitation-only utterance) is refused: an
  empty presentation may never delete captured speech.
- Duplicates are no-ops. A replayed seal, or a shape that changes nothing, mints
  no second revision and no second receipt.
- The literal contract (Ctrl-hold `force_raw`) skips the live gate exactly as it
  skips the terminal one.
- A live revision publishes through the ordinary committed corridor — Bus
  (`reducer_action: apply_incremental_shaping`, phase `listening`), projection
  callback, delivery buffer — and never through the lifecycle one. It sets no
  terminal flag, no `lifecycle_terminal`, and no delivery disposition.

Stop applies Light+ to the frozen canvas before paste and publishes the exact
paste bytes as a document revision. Finalization closes an unfinished last
sentence even when acoustic terminal coverage is refused. The terminal CAS
source for the paid formatter and a user edit is that same document.
Per-entry Bus and bridge `presentation_receipt` fields carry
both new and retained Light+ provenance; they never use `manual_edit_receipt` or
invent word-to-PCM mapping. A terminal user/formatter document receipt retains
its separate whole-document authority. Duplicate seal delivery produces no
reducer revision, callback or Bus row, and Bus rejects replayed revision IDs.
Tests distinguish one document revision from its N per-entry projection rows.

## 4. Labels vs truth

| Surface                                | Source of truth                             | Not truth           |
| -------------------------------------- | ------------------------------------------- | ------------------- |
| Settings **ASR mode**                  | resolved mode from the runtime snapshot     | Last serving engine |
| Settings **Last transcription engine** | `current_serving_verdict().engine` last run | Preference string   |
| Overlay footer engine chip             | last verdict / controller truth label       | “I wanted Whisper”  |
| Error text                             | actual failing path                         | —                   |

Valid engine labels on verdict: `local_apple`, `local_whisper`, `streaming_whisper`, `cloud_stt`.

---

## 5. Engine selection

Choose Apple only for the Apple canvas without refinement; Local power for
bounded local Whisper refinement; Cloud for consent-gated live audio egress.
The last take supplies the **Last transcription engine** row and the overlay
engine chip; before the first take of a launch the row reads “No transcription
in this app session” and carries no readiness dot. A selection or model
readiness check is not evidence that a particular engine served a take. The
Engine tab shows a model row only in Local power (the saved local selection);
Cloud shows none, because `WHISPER_MODEL` has no runtime consumer.

Normal stop never performs a whole-session file pass. Dictionary Retranscribe
and other explicit file actions retain their own routes.

---

## 6. Full front surface map (non-STT, for completeness)

| Domain                        | Front / UniFFI                 | Backend owner                          |
| ----------------------------- | ------------------------------ | -------------------------------------- |
| Config / keys                 | `CodescribeConfig`             | `core/config/*`, Keychain              |
| Hotkeys                       | `CodescribeHotkeys`            | `app/os/hotkeys`, controller           |
| Recording / STT               | `CodescribeHotkeys`, listeners | controller + `core/stt` + `core/audio` |
| Agent chat                    | `CodescribeAgent`              | `core/agent/*`, LLM lane               |
| Agent delivery (voice→thread) | `CsAgentDeliveryListener`      | `ThreadDeliveryGateway`                |
| Threads                       | `CodescribeThreads`            | `core/agent/thread_*`                  |
| MCP                           | `CodescribeMcpAdmin`           | `core/mcp`                             |
| Quality / lexicon             | `quality_*`, lexicon FFI       | `core/quality`                         |
| Notes                         | `CodescribeNotes`              | notes store                            |
| Tray                          | `CodescribeTrayStatus`         | controller tray                        |

---

## 7. Historical failure premises — not current configuration guidance

The original July investigation used retired engine and final-pass settings.
Do not recreate them to repair a current take. Current selection is the resolved
ASR mode in one immutable runtime snapshot (§2), and the serving verdict is
evidence about an actual take (§4), not the saved preference. Empty settings
resolve through the mode loader; they do not resurrect the old `auto` selector.

---

## 8. Engine controls source checkpoint (2026-09-25)

One ASR mode control replaces the retired engine selector and fixed Final Pass
row. Local readiness and diagnostic override status are read-only projections.
The W1 source checkpoint does not certify build, installation, or live audio;
those remain integrator W3/W4 gates.

---

_Vibecrafted. with AI Agents by Vetcoders (c)2024-2026 LibraxisAI_

## Local Whisper execution settlement (W2 source checkpoint)

Live tail refinement and terminal uncovered-PCM repair share one
`LocalExecutionOwner` per Apple transcription session. It starts native workers
and retains their actual join handles separately from result receivers. Closing
ledger accounting or dropping a result receiver cannot detach inference.
Finished workers are reaped during capture; after the Apple worker closes,
admission is cancelled and all remaining executions are joined before
`SessionFinalised`. The recorder retains its transcription task across a
cancelled Stop caller and still returns the original typed coverage refusal and
WAV when speech could not be authenticated.

The existing five-second useful-refinement drain starts at the worker's local
closure phase. Live requests and every terminal gap share that same absolute
deadline; neither another gap nor a local fallback renews it. This is not a
five-second bound on all of Stop. Key-up does not cancel all refinement, and
ordinary useful terminal repair remains admitted while budget remains.

`LocalExecutionControl` travels through provider selection (including local
fallback), singleton acquisition, VAD boundaries, decoding windows and token
steps. Each independent public file call gets an unlimited control and uses the
same engine implementation. An expired/cancelled waiter polls only its own
control and exits without acquiring or cancelling a foreign engine holder.
The request scope restores the prior prompt and clears model KV caches on
success, error, cancellation and unwind. Cancellation after a native result
returns discards that result as an error; it is not observer success. Existing
session, epoch, request and exact source-PCM containment checks remain the only
route to ledger admission. No text seal or fabricated timing is introduced.

Model resolution/loading, device initialization, native VAD extraction,
resampling/mel construction, individual Candle/Metal encoder/decoder/tensor
operations, cache cleanup and filesystem/native teardown are not preemptible.
The owner waits for a running call to return. Its normal async join retains
handles across awaits; the final Drop fallback cancels and synchronously joins,
which can block the dropping thread. There is no hard release bound, unsafe
thread termination or claim that a timed-out result means released resources.
Native microphone/VAD/archive settlement, Apple-worker lifetime, cloud transport
and formatter acknowledgements remain separate RC obligations.

At the original W2 handoff, barrier, contention, decoder, terminal repair and
WAV preservation tests were authored but UNRUN under the compile embargo.
That historical handoff is not the current gate result. See the dated source,
installation and test limits in [ENGINE_MAP.md](ENGINE_MAP.md#dated-evidence-and-open-work).

## Take truth sidecar is an observer (2026-09-16)

Every file take leaves a `<file>.truth.json` beside its input (`codescribe transcribe`, opt-out `--no-truth`), and the app daily archive writes
`<base>.txt.truth.json` next to the paired `*_raw.{m4a,wav}` + `*_raw.txt`
whenever the caller hands the archive a `TakeTruth`. The sidecar is an
OBSERVER projection of the `TranscriptionVerdict`; no delivery path reads it
back. `codescribe transcribe --inspect` prints the same truth to stderr under
one time axis: the segment block, the 32 ms Silero row, and the energy row.

CLI file comparison can explicitly select `--apple` or `--whisper` (mutually
exclusive). The default remains the product's Whisper file final-pass. Apple
is an explicit comparison lane using the existing file bridge, without a
Whisper fallback; it requires installed locale assets and existing permissions.
This does not change the app's live Relay. With Apple, `--stream` observes the
completed bridge segments once, rather than incremental decoder windows.

`--inspect` (also `--sparkline` / `--power`) adds a PCM RMS sparkline and an
absolute -90..0 dBFS chart over the original file duration. Its RMS/peak summary
uses PCM amplitude relative to digital full scale, independently of the relative
log-mel `energy:` row. Apple inspection runs Silero as an observer only: its
input is neither trimmed nor gated. All diagnostics stay on stderr. For an
isolated comparison, use:

```sh
codescribe transcribe --apple --inspect --raw --no-bus --no-truth recording.wav
codescribe transcribe --whisper --inspect --raw --no-bus --no-truth recording.wav
```

## Pending canvas paint

`TranscriptReducer::read_paint` assembles ephemeral canvas bytes once and records
`CompactProjection.pending_ranges` at the same append boundaries. Each range is
an exclusive-end UTF-16 interval from the existing uncommitted paint provenance.
The vector permits pending evidence between committed fragments; neither a text
prefix nor word equality determines commitment. Text, capture identity, sequence
and ranges cross the compact projection together (`CsPendingRange` in the bridge).

The native canvas dims only these ranges. Settling can restore full ink while
leaving every text byte unchanged. Invalid or partial composed-character ranges
are ignored. Styling does not edit selection, copied text, the transcript document,
Bus events or delivery. Derived presentations and archived/edited text do not
borrow raw paint offsets. Pending paint is independent of acoustic confidence.

The underscore marks active dictation transcription, including preparation and
outstanding finalization. Idle and terminal success, error, no-speech or coverage
refusal remove it; a late event from a retired capture cannot settle a newer one.

## Word confidence (A6, 2026-09-30)

Every word pin may carry **raw per-word acoustic confidence** from the engine
that emitted it: `WordConfidence { source, value, token_count }`
(`core/pipeline/word_confidence.rs`). It is evidence pinned to PCM through
`WordSlot` / `WordEvidenceReceipt`, never a property of the word's text, and
never inferred from absence: `None` means the producer supplied no metric and
is reported as `source_unavailable`, not as a confident word.

Two axes stay separate by construction:

- **Uncertainty** (this section): per-word, from engine metrics only, painted
  as `uncertain_spans` on the reducer projection. Nothing else creates spans.
- **Completeness** (pre-existing): take-level `seal_coverage`, `degraded`,
  `coverage_refused`. A missing seal never creates a span, and spans never
  raise a take-level alarm.

Producers and scales (thresholds are per-source, d2 — the scales are
incomparable):

| Source                     | Metric                                                    | Where produced                                                                                                         |
| -------------------------- | --------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------- |
| `whisper_token_logprob`    | min of the word's own subtoken logprobs (d1)              | `core/stt/whisper/engine.rs` decode loop → `align_captured_words`; `None` when the checkpoint has no `alignment_heads` |
| `apple_segment_confidence` | `SFTranscriptionSegment.confidence` (0…1), `isFinal` only | `core/stt/apple_stt/live_stream.rs`; `0.0` on partials/frozen partials is Apple's "no metric" sentinel → `None`        |
| `vendor_word_probability`  | `words[].probability` (0…1)                               | remote tail `core/stt/tail_provider.rs`, cloud live `core/asr_session/cloud.rs`                                        |

Classification lives in exactly one function
(`WordConfidence::is_uncertain`); Swift never thresholds. Env overrides
(reload: restart, `docs/ENV_REGISTRY.toml`):
`CODESCRIBE_WORD_CONFIDENCE_WHISPER_LOGPROB` (default −1.0),
`CODESCRIBE_WORD_CONFIDENCE_VENDOR_PROBABILITY` (default 0.5),
`CODESCRIBE_WORD_CONFIDENCE_APPLE_CONFIDENCE` (unset by default). **These
defaults are NOT CALIBRATED** — conservative placeholders pending a corpus
run; treat painted words as candidates, not verdicts.

Decisions d1–d11 as taken by this cut (accepted by the cut, not by the
Founder — the audit's recommendation column was adopted unless noted):

| #   | Decision                                         | Taken                                                                                                                                                                                                                                           |
| --- | ------------------------------------------------ | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| d1  | Whisper token aggregation                        | min(subtoken logprobs); one unsure subtoken makes the word unsure                                                                                                                                                                               |
| d2  | Thresholds                                       | per `WordConfidenceSource`, never mixed; defaults marked UNCALIBRATED                                                                                                                                                                           |
| d3  | Span joining                                     | each word its own span; neighbours stay unpainted                                                                                                                                                                                               |
| d4  | Apple without a metric                           | nothing is painted; `0.0`-on-partial and missing attribute both → `None`; Apple threshold unset until measured                                                                                                                                  |
| d5  | Lexicon-rewritten word                           | confidence kept with `surface_rewritten=true`; renderer marks lexicon, not uncertainty                                                                                                                                                          |
| d6  | Shaped (Light+) / consultation / manual revision | no spans — honest absence, range never widened to the whole occurrence                                                                                                                                                                          |
| d7  | Live painting                                    | only Whisper / CloudLive slots paint; Apple confidence travels into the ledger but does not paint live                                                                                                                                          |
| d8  | Style                                            | cut 3 (renderer), not this cut                                                                                                                                                                                                                  |
| d9  | Bus                                              | spans ride the in-memory projection to the bridge only; the Bus JSONL journal stays span-free until thresholds are calibrated (`#[serde(skip)]`)                                                                                                |
| d10 | Delivery                                         | clean bytes, no markers                                                                                                                                                                                                                         |
| d11 | Dead branches                                    | `CsTokenConfidence` removed (text-keyed contract), `highlight.rs` + `CsOverlayHighlight*` + `overlay_highlights_enabled` removed (never wired to Swift; the projection owns spans now), `SkipReasonCode::LowConfidence` removed (never emitted) |

End-to-end path: engine → `TranscriptSegment.confidence` →
`TimedTailSegment.confidence` → `WordPin` → `WordSlot.confidence` →
`WordEvidenceReceipt.confidence` → `TranscriptRevision.uncertain_spans`
(UTF-16 ranges into `rendered_text`, computed by the reducer in the same pass
that renders the document) → `TranscriptBusEvidenceEvent.uncertain_spans`
(in-memory only) → `CsTranscriptProjectionEvent.uncertain_spans` →
`OverlayState.uncertainSpans`. Orange painting is cut 3.
