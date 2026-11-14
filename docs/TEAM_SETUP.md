# Codescribe - Team Setup (Rust Core + SwiftUI App)

## Quick Start

### 1. Prerequisites

- macOS 26+ (Apple Silicon ARM64 only)
- Rust 1.94+ (the workspace MSRV)

### 2. Build & Run (Native App)

```bash
# Clone
git clone git@github.com:vetcoders/Codescribe.git
cd codescribe

# Build and install the SwiftUI app over the Rust UniFFI core
make app PROFILE=local-release
make install-app
/usr/bin/open "/Applications/x9bus.app"
```

### 3. Development Mode

```bash
# Build and launch the debug app bundle
make app PROFILE=debug
/usr/bin/open "$PWD/macos/build/Build/Products/Debug/x9bus.app"
```

Native dev/test launches must open the **app bundle through LaunchServices**.
`make start` also uses LaunchServices but selects by app name first; use the
explicit path above when choosing Debug or a particular build. Directly
executing `x9bus.app/Contents/MacOS/x9bus` from a terminal or agent
host is unsupported: TCC may attribute Speech Recognition to that host and
abort even though the app bundle contains the usage description.

Debug uses `app.vetcoders.x9bus.dev`; Release uses
`app.vetcoders.x9bus`. Grant permissions separately for the app being
tested. For an isolated manual profile, follow
[Installation: supported native launch context](./INSTALLATION.md#supported-native-launch-context)
and its `open --env` example. Opening an already running app does not change
its environment, and `CODESCRIBE_DATA_DIR` does not isolate TCC permissions.
Do not reset TCC or change the host's permissions to make a direct launch work.

## Permissions Required

Grant in: System Settings > Privacy & Security

1. **Microphone** - for audio recording
2. **Accessibility** - for global hotkeys
3. **Input Monitoring** - for hotkey capture
4. **Speech Recognition** - for the SFSpeechRecognizer path; allow from the
   app's setup/launch prompt, or use System Settings if already denied. See
   [Speech Recognition TCC](./SPEECH_RECOGNITION_TCC.md) for backend scope and
   native acceptance evidence. XCTest startup alone does not verify this path.

## Hotkeys

| Key                                      | Action                                         | AI Mode                 |
| ---------------------------------------- | ---------------------------------------------- | ----------------------- |
| Hold **Fn**                              | Record → paste raw transcript                  | ALWAYS RAW (no AI)      |
| **Shift** during a Fn hold (default arm) | Attaches the live selection as `{selection_N}` | Raw (destination stays) |
| **Cmd** during a Fn hold (arm alt)       | Same, when Cmd is selected in Settings         | Raw (destination stays) |
| Menu bar **Start transcription**         | Hands‑free toggle (Formatting)                 | Respects level          |
| Menu bar, **Start in Agent mode** on     | Hands‑free toggle (Agent)                      | Assistive               |

The Option double-taps are opt-in for Formatting and the Agent (off by default).
Fn+Shift from idle is plain dictation.

### Mode Behavior

- **RAW mode (Fn)**: Fast dictation. RAW mode preserves decoded text, including intentional repetition, for occurrence-aware downstream adjudication.
  Ignores the FORMATTING_LEVEL setting.
- **Toggle mode (Double Option)**: Respects the Formatting level. Any level other than Off
  sends to AI for formatting; Off pastes raw.
- **Assistive arm (default Fn+Shift; optional Cmd in Settings)**: Sends voice to the agent.
  Without a selection this is voice-chat (spoken text, agent persona). With a selection it
  is act-on-selection (assistive skeleton + `assistive.txt`).

## Model

**Runtime Whisper policy**: `whisper-large-v3-turbo` (`openai/whisper-large-v3-turbo` in the Hugging Face cache; fp16 only, q8 refused)
**Runtime Embedder**: `paraphrase-multilingual-MiniLM-L12-v2` (signed app resource or HF cache, for semantic gating)

- `core/build.rs` keeps Whisper and MiniLM out of normal Cargo artifacts; explicit
  `CODESCRIBE_EMBED_WHISPER=1` / `CODESCRIBE_EMBED_EMBEDDER=1` builds are fat debug/offline paths.
- Runtime fallback resolves Whisper from exactly one shared contract in `core/config/models.rs`:
  `CODESCRIBE_MODEL_PATH` → configured local model path/alias → configured HF repo snapshot →
  default HF cache snapshot → default turbo model in `~/.x9bus/models`.
- A model is ready only after config parsing, tokenizer parsing plus required Whisper control
  tokens, full safetensors structural/dtype validation and, for an MLX bundle, the pinned mel
  checksum (a Transformers bundle uses the pinned filterbank in the binary). The download writes
  the Hugging Face hub layout: each file is checked against the size and, for the weights, the
  SHA-256 the repository announces before it becomes a blob, and the snapshot is linked only
  after every file has arrived.
- `make install-app` / `scripts/ensure-models.sh` are the easiest way to warm the expected cache paths.
  Release/setup preflight calls the same runtime-owned bundle validator before it skips a download;
  a directory with merely the expected filenames is repaired or rejected rather than embedded.
  The fat-build selector shares the complete runtime bundle validator and embeds the first valid
  supported weights filename, so malformed config/tokenizer/mel assets or a stale invalid primary
  cannot shadow a valid alternative. It embeds either layout: a Transformers bundle with the
  pinned filterbank and its `generation_config.json`, an MLX bundle with its own `mel_filters.npz`.
  An explicit local `CODESCRIBE_EMBED_MODEL` must exist and pass that validator; it is never
  reinterpreted as a Hugging Face repository id.

**Developer note:**
If runtime lookup cannot find the model, point `CODESCRIBE_MODEL_PATH` at a valid Whisper directory.

## Qube CLI Utilities

The app path is the SwiftUI bundle. Every terminal surface now hangs off one
entry point:

```bash
codescribe --help          # transcribe · bus · lexicon · report · daemon · teach · corpus
```

`codescribe <subcommand>` is the single authoritative surface for these jobs.
The four standalone binaries (`qube-report`, `qube-daemon`,
`codescribe-teacher`, `codescribe-corpus`) have been removed. Use `codescribe report`, `codescribe daemon`, `codescribe teach` and `codescribe corpus`.

## Quality & Tools

```bash
# Batch quality report
codescribe report --help

# Quality daemon
codescribe daemon --help

# Custom pronunciation lexicon: what is in it, replay, recover
codescribe lexicon show

# Transcript bus: size, composition, retention
codescribe bus status
```

## Configuration

File: `~/.x9bus/.env`

```env
USE_LOCAL_STT=1

# Whisper
WHISPER_LANGUAGE=auto

# AI formatting (optional) - OpenAI Responses by default; off = raw transcript
FORMATTING_LEVEL=correction

# Each lane picks a provider and a model. The endpoint is the provider's own;
# keys live in Settings › Providers (Keychain), env is only a fallback
# (LLM_OPENAI_API_KEY, LLM_XAI_API_KEY, LLM_ANTHROPIC_API_KEY).

# Formatting mode - used by cleanup/formatting paths
LLM_FORMATTING_PROVIDER=openai-responses   # openai-responses | anthropic-messages | xai-responses
LLM_FORMATTING_MODEL=gpt-4.1

# Assistive mode - dictation-driven agent
LLM_ASSISTIVE_PROVIDER=openai-responses
LLM_ASSISTIVE_MODEL=gpt-5.5

# Retired, ignored with one warning: LLM_ENDPOINT, LLM_MODEL, LLM_*_ENDPOINT,
# LLM_API_KEY, LLM_FORMATTING_API_KEY, LLM_ASSISTIVE_API_KEY.
```

### Custom Prompts

Prompts are loaded from `~/.x9bus/prompts/` at each request (no restart needed):

- `formatting.txt` - System prompt for formatting mode (punctuation, structure)
- `assistive.txt` - System prompt for assistive mode (KURIER/ASYSTENT logic)

Edit these files to customize AI behavior. Changes take effect immediately.

## Quality Assurance

### Local (recommended)

```bash
# Install pre-commit hooks (runs check/fmt on commit, clippy/semgrep on push)
make hooks

# Manual quality gate
make check       # fmt + clippy + unit tests

# E2E tests with real API
make test-sse    # SSE streaming tests (requires ~/.x9bus/.env)
```

### CI (GitHub Actions)

**Note:** Full build requires macOS + Swift 6.0 (CoreML, Metal). GitHub runners have Swift 5.10, so CI only runs:

- **Format check** (`cargo fmt --check`) on Linux
- **Semgrep** security scan on Linux

Clippy and tests run **locally** via pre-commit hooks or `make check`.

For full CI, configure a self-hosted macOS runner (a high-RAM Apple Silicon workstation recommended).

## Troubleshooting

### App doesn't start

- Check Console.app for crash logs
- If building locally: ensure the model exists in `models/` (for embedding at build time)

### Hotkeys don't work

- Grant Accessibility permission
- Grant Input Monitoring permission
- Restart app after granting

### No transcription

- Check `USE_LOCAL_STT=1` in config
- If using local STT: confirm the app is using the embedded engine (default in release builds)

---

_Created by Vetcoders (c)2026_
