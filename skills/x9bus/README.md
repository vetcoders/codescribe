# x9bus

Connect a named chat agent to the X9Bus transcript bus and prove delivery
into the conversation. The authoritative contract and version are in
[SKILL.md](SKILL.md).

Invoke `/x9bus` in the current chat. This foundation skill has no worker
launcher. A successful attachment includes a fresh voice-triggered reply;
a running tail process is insufficient.

The source package lives in the X9Bus checkout at `skills/x9bus/`.
The app packages it under `Contents/Resources/agent-bridge/skills/x9bus/`;
the product setup installs provider copies as `x9bus` (for example
`~/.claude/skills/x9bus/`). A `codescribe` skill folder beside it belongs to
Codescribe.app; X9Bus never creates, updates or removes it. Author the source
and synchronize the intended installed copy. Do not claim a signed app update
from editing a local skill. Vibecrafted is the authoring-standard reference,
not a presumed second owner of this package.

See [FLOW.md](FLOW.md) and [examples](examples/example-prompt.md).

First app launch and `make install-app` install the bundled runtime and expose
`x9bus` and `x9say` in `~/.local/bin`. Existing managed client skills update
with the app; choose new clients in Settings → Agent. An unowned skill is kept.
If this shell does not include `~/.local/bin` on PATH, use those two stable full
paths. No private checkout or hook script is required.

On a host with no window — SSH, a worker session — name the clients on the
command line instead of in Settings:

```bash
/Applications/X9Bus.app/Contents/MacOS/X9Bus \
  --install-agent-bridge --agent-clients claude-code,codex
```

Valid names are `agents`, `claude-code` and `codex`; the flag replaces the
selection exactly as the Settings panel does. See `docs/INSTALLATION.md`.

To install only helpers and update already selected skills from source, run
`make install-bus`. It uses the same Swift installer without building,
restarting or replacing the app. Reattach the current session afterward; an
existing follower retains its loaded code until reattachment.

`x9bus --version` and `x9say --version` report the helper version plus the
installed source commit slug, for example `0.16.0+g1ae953e1`. `.dirty` marks a
payload staged from uncommitted source. The signed manifest retains the full
commit; it is not inferred from the running app's version.

`x9bus` and `x9say` are the primary names. `cs-bus` and `cs-say` remain
compatibility aliases for agents and client configurations that already use
them.

```bash
x9bus --attach --channel 2 --name lena --provider codex --session <thread-id> --voice eve
x9say "Jestem na szynie." --provider codex --session <thread-id>
x9bus --status --provider codex --session <thread-id>
```

Every provider requires an output-notifying `x9bus --watch` monitor. Its default
bell carries the complete message without a preview limit. Keep it active and
renew notification windows during tasks. Immediately ACK each complete owned
message received by this conversation; that withdraws its exact Codex queue
submission before work begins. Codex also uses a compact full-text queue copy
to wake later turns. Check queued copies with `--read-pending` before acting,
ACK fresh IDs, drain to zero and check once more. Use `--read-delivery` only for
original acoustic details. `--watch --full` is for receipt diagnostics. Printed
stdout alone does not prove conversation receipt.
