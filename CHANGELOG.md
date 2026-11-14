# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## Unreleased

No changes recorded yet.

## [0.18.1] - 2026-11-14

Source changes in preparation; validation and distribution have separate receipts.

### Added

- Composer: the readline chords a terminal user reaches for work in both composers, the Agent Chat window and the Intercom card. **Ctrl+J** breaks the line without sending (like Shift+Return), **Ctrl+U** deletes back to the start of the line, **Ctrl+W** deletes the word before the caret, **Option+B** / **Option+F** move the caret a word back / forward and **Option+D** deletes the word after it, **Ctrl+\_** undoes typing. macOS already answered Ctrl+A/E/F/B/N/P/D/H/K/Y/T/O and Option+Delete in every text field; these seven were unbound (Option+B/F/D typed ∫ ƒ ∂). Each chord runs the system text-editing command, so undo, selection and input methods behave as before; composing text (IME) is never interrupted, and Polish Pro diacritics (Option+A/C/E/L/N/O/S/Z/X) are untouched.

### Changed

- Cloud mode: a live transcription address that belongs to a provider (`wss://api.x.ai/v1/stt`) arms the live lane with an empty **Live transcription** key. The signed-in provider account, or the provider's own key, is resolved when the connection opens, as the socket already did; the recording-start check no longer demands a second key in the lane row. A loopback address needs no key either. An address on any other host still needs its key, and without one the take reports `live_key_missing`.
- Overlay: a recording that no recognizer listened to no longer ends as **No speech detected**. The take carries the reason of its recording-start decision as a code (`no_recognizer:live_key_missing`, `no_recognizer:live_endpoint_missing`, …) and the overlay says what is missing and where to add it — **Settings › Providers › Cloud transcription** for a key or an address, **Settings › Dictation** for consent. A live connection that was armed and then lost reports `layer1_lane_lost:<detail>`; a refused sign-in (`auth`) and an address without a live protocol (`unsupported`) get their own sentences. Polish translations included. The archive row and the bus phase of such a take are unchanged (`no_speech`).
- Overlay: while the dictation overlay is being resized, its preview keeps live header glass that ends where the canvas begins; before, the header band of a resizing overlay was fully transparent.
- Agent window: the header drops its secondary elements step by step as the window narrows, instead of clipping the title.
- Transcription readiness: when a take cannot be turned into text (for example the microphone calibration is missing or expired while the word ledger is enabled), the app says so instead of recording in silence. The menu bar item shows a monochrome warning symbol beside the app mark from app start, also during a recording, in the menu bar's own light or dark text colour; the tray shows one row naming the cause, and clicking it opens **Settings › Audio** at the readiness section; the overlay shows a short notice when such a take starts. Dictation still records. A voice message to an Agent channel is refused before the microphone opens, with **Message not sent**. The archive refusal sentence and the String Catalog are back in step with the build.
- Agent bridge: X9Bus installs its bus skill as **`x9bus`** (`~/.claude/skills/x9bus`, `~/.codex/skills/x9bus`, `~/.agents/skills/x9bus`), so agents list and invoke it as `/x9bus`. The bundled plugin and its marketplaces are named `x9bus` too (`/plugin install x9bus@x9bus`, `/extensions install x9bus`, `codex plugin add x9bus@x9bus-local`), and the plugin's OMP command is `/x9bus NAME CHANNEL [VOICE]`. The `codescribe` skill and plugin names belong to Codescribe.app: X9Bus no longer creates, updates or removes a `codescribe` skill folder, including one an earlier X9Bus build installed, and the DMG payload check refuses a bundle that ships one. `make install-bus` moves an existing selection to the `x9bus` folders; the bridge root `~/.codescribe/agent-bridge`, its receipt, the `.codescribe-managed.json` marker and the `codescribe_*` MCP tool names are unchanged.
- Permissions in setup and Settings › General: each row reads as name, status and action. The in-app request is **Allow access** in both places (VoiceOver keeps the permission's name), and the actions keep their width so long Polish names wrap instead of squeezing them. Accessibility, Screen Recording and Full Disk Access say **No access** instead of **Denied**, because their checks only prove that this copy of Codescribe has no access, not that you refused; Microphone, Speech Recognition, Input Monitoring and Spotify control keep **Denied** for a refusal macOS recorded. The hint after a request is grey with an info sign and says that Codescribe has no access yet and that macOS may apply a grant only after a reopen, without promising it; only a refusal macOS will not ask about again stays red with a warning sign. Setup adds that statuses update when you return to its window. Smoke review 2026-11-09; integrated from the x9eval candidates.
- Agent window, Context card: the **Context** button shows its keyboard focus again; Escape no longer closes the card while a field is composing text and ignores Command, Option and Control chords; VoiceOver's escape gesture closes it; a keyboard or VoiceOver close returns focus to the button in the same window; in full screen the card stays bound to the Agent window rather than the toolbar's own window; a click beside a card that scrolls in a short window closes it; long labels and values wrap instead of truncating; a new conversation shows zero messages, and a saved one shows no count until its history has loaded. Integrated from the x9eval candidates.
- Agent window: **Context** opens a compact card under the header instead of a 260 pt column beside the conversation. The card shows the message count, the last update, queued turns when there are any, and **Tool settings**; the title, model and live status stay in the header only. The conversation keeps its full width, the window no longer widens when Context opens, and the card closes with Escape, a click elsewhere or the button. It starts closed whenever the Agent window is shown again and is no longer remembered between launches.
- Agent Chat: conversations can execute independently. Each conversation keeps its own FIFO queue and Stop target; accepted messages retain their provider, model and reasoning choice through queueing and restart recovery. The rail, header and context panel use the conversation's live execution state.
- Google conversations resume after screenshot attachments have been saved and reloaded. Image-context validation still rejects changed or missing assets.
- Dictation: Notes Mode saves a note independently of Safe / Comfort / Off. Deferred insertion retains the latest nonempty transcript for the current app process until another deferred payload replaces it; the 120-second expiry is gone. Automatic paste and Insert retain the attempted text because posting Cmd+V is not confirmation that the destination accepted it.
- Open Agent channels share one recognition session and capture archive. Each channel receives the speech within its own participation intervals, and closing one participant keeps the others' capture alive until their own work settles.
- Correction and Smart preserve accepted live formatting at Stop. An unavailable or stale fragment keeps its own committed text instead of discarding the accepted formatting from the rest of the take.
- Long Agent turns reclaim context space by pruning older tool results and, when needed, building an anchored summary view.
- Overlay composer: the send hold happens in the app. Enter keeps a typed message in its conversation for the hold (the agent send hold setting, 10 s by default) as a held bubble with Cancel/Edit and Send now, and nothing reaches the helper, the Transcript Bus, a follower or the agent before the deadline or Send now; the helper then publishes it with a zero hold, never a second one. Cancel/Edit during the hold means zero publications; once the message is handed over it answers "This message is already being sent." instead of promising a withdrawal. Send now and the deadline publish once even when they meet. A slow or refused publication never blocks typing: the next Enter starts its own hold, and a refused message returns to its composer after anything typed since, with the helper's reason. A held message is written to `overlay-held-sends.v1.json` (mode 0600, beside the composer drafts) before its draft clears; a relaunch never sends it, it goes back to its composer for review, and one interrupted during the handover says it may already have reached the agent. Held messages count as composing for the idle restart. All, a single agent, Sync and a send from the inbox are covered. Maciej's proposal (2026-11-08 09:13Z): what happens in the UI stays in the UI until the hold ends; brief by Lena.
- Transcript Bus: a spoken message to All on channel 0 needs at least three words. A sealed voice take whose complete text has one or two words (`Dziękuję!`, `Dzień dobry`) is not delivered: no held or pending message, no follower message, no native wake and no seal hook. Its previews leave the agent's mailbox with it, so open-mic interjections no longer pile up toward the 256-message cap or come back on resume, and `--once` finds nothing to deliver. Unicode letters and digits count, a word keeps its internal hyphens and apostrophes, and punctuation and `<unclear>` tags do not count. Typed messages, agent-to-agent replies, channels 1–9, a message to one named agent, ordinary dictation and voice messages with attachments deliver as before; a live draft may still grow to three words. A preview already printed by a `--watch` monitor before the take closed stays printed; it never wakes `--until-event`. The transcript keeps the words. Maciej's request (2026-11-08); source by Lena, tests by Klaudiusz.
- Overlay bar: an agent's hover card is four lines. The first has the agent's presence dot, its number and name, and when it was last there: **now** while it is connected, otherwise how long ago its session last checked in (**5 min ago**, **2 h ago**, **yesterday 23:19**, then the date), followed by the channel 0 antenna (crossed when the agent does not hear it), the moon under Do not disturb and the number of unread replies. Below it are the provider and project, your last message with its time and receipt (Read, Delivered, …), and the agent's last reply with its time and one line of its text. The separate presence, channel 0, message, audio and unread rows and the keyboard shortcut are gone from the card; the shortcut stays in the pill's right-click menu.
- Bus window: the folded agents rail is narrower (about 66 pt from the divider to the window's edge, was about 87), its show-list button (`sidebar.right`) stands in the top-right corner on the pills' trailing edge instead of centred over them, and the pills stand a little looser (a 34 pt pitch, was 30).
- Overlay bar: an agent's hover card never cuts its text with an ellipsis. It grows to fit its longest line, up to 320 pt; a longer line, such as the time a gone agent was last heard, wraps to a second line, and a provider and project too long to stand beside the agent's name go under it, whole.
- Bus window: one fold button (`sidebar.right`) in the top-right corner of the agents list, in the empty band between the window header and the first row, hides the list to the rail of pills, and the same button at the top of the rail, just above the pills, shows it again; in the list it takes no row and no room from the rows, so the list does not move. The divider still folds and unfolds it too.
- Agent and Settings: keep the opaque reading background below the titlebar, so it no longer extends behind the header glass while the conversation and settings retain their reading canvas.

- Expanded overlay and Bus resizing retains a single frozen image of the content instead of an empty panel. Text is clipped without scaling during the gesture; Markdown still lays out only after release, and cancellation restores the original window.

- Agent and Settings: use one continuous native glass header and the system-owned sidebar material. The conversation retains its reading canvas. The additional titlebar separator is disabled; active/inactive optical integration remains under review.
- Developer builds: Lab offers independent native **Glass tint** controls for onboarding, mini/MIDI and the Bus header. These controls do not change Agent/Settings or add an opaque veil.

- Overlay and Bus window: the card that previews an agent's last messages shows the agent's presence dot between its number and its name, as in the agents list under ✦ and the roster's rows; channel 0 and your inbox keep their plain title.
- Overlay and Bus window: an agent that stops reading shows its "!" once its oldest unread message is 10 minutes old, without waiting for another change on the bus.
- Overlay: the list under the Agents button (✦) is as wide as its widest row needs. Your inbox's row no longer keeps room for the antenna and moon it does not show, so a long inbox name above short agent names leaves no empty space on the right; the unread dots still stand in one column at the right edge.
- Overlay: the list under the Agents button (✦) no longer has a row for channel 0 (**Shared**) in any mode; channel 0 is on the bar. Your inbox still leads the list, above the agents.
- `cs-bus --provider` accepts only an ASCII client id (`[A-Za-z0-9][A-Za-z0-9-]{0,63}`, lower-cased); other tokens are rejected with one message.
- Overlay bar: the microphone icon on the quiet-input warning is a deeper shade of the same orange in the light look, so it stands out from the light sheets (at least 3:1); the dark look is unchanged.
- Settings › Shortcuts: the shared channel's name keeps at most 24 characters; a longer name, typed or edited into settings.json, is cut there.
- Overlay: an agent's reply that was played aloud to the end counts as read, so its unread dot and count go away; a reply whose playback was interrupted, failed or refused stays unread.
- Agents roster: the preview of a conversation with unread replies is bold until you open it.
- Overlay bar and agents roster: error and warning messages are written in the regular text colour; the red or orange stays on the icon before them (a warning's triangle with a dark "!"), so the message is readable on the light sheets. A row that is connecting reads in the text colour beside its spinner.
- Overlay bar: the orange "Finishing…" caption no longer appears while a take is processed; it overlapped the agent pills. VoiceOver still reads the take's state.
- Overlay bar: the right-click menu puts position in one list with one checkmark: **Free motion** and the six places under **Anchor**. Choosing a place pins the overlay there and turns Free motion off; choosing Free motion unchecks the place, and choosing it again puts the overlay back on the last chosen place. The **Fixed position** item and the **Place** submenu are gone. Before, no position showed a checkmark and Free motion looked as if it did nothing.
- Overlay bar: an agent's hover card says more of its state in the same width: since when a stalled agent has not read ("Not reading for 12 min") or when a gone agent was last heard, the newest message with its direction, time and fate (Read, Delivered, Spoken), and whether the microphone is open on its channel or its voice is muted.
- Overlay mini: while an agent's reply plays aloud, the Agents button (✦) turns violet and blinks gently, since mini has no agent pills to show it; with Reduce Motion it is violet without blinking. The expanded bar is unchanged.
- Overlay bar: the unread dot on an agent's pill is smaller and sits on the pill's edge with a narrow gap in the bar's colour around it, like the system's badges, instead of a large dot stuck to the corner. Its colour is unchanged.
- Overlay bar and agents roster: secondary text (times, descriptions, message previews, row states, hints, the take timer and the take's detail lines) is in the regular text colour instead of the system grey, which was hard to read on the light sheets; the delivered and read marks beside an agent's name are in the text colour too, the heavier stroke still meaning read. Icons at rest stay grey.
- Overlay bar: an agent that has stopped reading its messages shows the green dot with the bold "!" on its hover card, as in the agents list and the Bus window, instead of the "zzz" that means Do not disturb.
- Overlay: an agent whose session is gone is greyed out more lightly on the bar, in the agents list under ✦ and in the Bus window (65 % opacity, half its colour, instead of 45 % and fully grey), so it still reads as gone without making the live agents look bold beside it.
- Overlay and Bus window: the channel 0 antenna in the agents list under ✦, the Bus window's agent rows and the fiszki is no longer violet. While the agent hears the channel it is in the regular ink, while it does not the crossed antenna is grey, as on the hover card; violet is kept for a voice on the bus (an agent speaking, your voice to an agent). The moon is unchanged.
- Overlay bar: an agent's hover card names channel 0 by its name instead of "In channel 0" / "Not in channel 0" in violet. While the agent hears the channel the line is the antenna and the name (by default **Shared**, PL **Wspólny**) in the regular ink; while it does not, the crossed antenna and the name in grey; Do not disturb keeps the moon, beside the crossed antenna when the agent is also off the channel. VoiceOver reads "Hears: Shared (channel 0)" or "Does not hear: Shared (channel 0)".
- Overlay bar: an agent's hover card shows the same presence dot as the agents list under ✦ and the Bus window: green while the agent is online, violet and blinking while its reply plays aloud (violet without blinking under Reduce Motion), a grey ring when its session is gone and a grey "?" without data. Before, the dot before **Online** was black or white and never showed that the agent was speaking.
- Bus: channel 0 has a name. By default it is **Shared** (PL **Wspólny**), shown under or beside its 0 on the bar like an agent's name (a tight bar shows **Wsp.** in Polish), and the same name heads its conversation, its row in the agents list and in the Bus window, and its hover card. Settings › Hotkeys › **Fn and Agent channels** has a **Shared channel name** field with **Restore default**; the name is kept across restarts and an empty field brings back the default. The channel's number and how it reaches agents do not change.
- Overlay bar: while an agent's reply plays aloud, its dot turns violet and blinks gently like the listening cursor, before its name in the agents list under ✦, the Bus window and the Intercom, and before its digit on the bar; when the reply ends it is green again. With Reduce Motion the dot stays violet without blinking.
- Overlay bar: a take wears its mode's colour, terracotta while you dictate and the agent violet while you speak to an agent, on the brand dot, the recording control, the waveform and the open channels' pills; at rest the dot and the microphone stay grey. The recording control is the microphone before a take and the Stop square during any take, also while you speak to an agent, where it closes the open channels. Its Stop is no longer red: red is kept for errors and orange for transcribing.
- Overlay bar: the transcription control is the system `text.quote` symbol (quotation lines) in mini, the bar, the window and the right-click menu alike, instead of the ✍︎ writing hand. While the window shows the transcription the control is marked like the pin, with the neutral wash, instead of terracotta.
- Colours: the app uses the macOS system colours, one meaning each. Surfaces, text and outlines follow the system window, label and separator colours (light, dark and increased contrast included); orange marks processing and warnings, red errors, green success (a connected agent's presence dot, a recognized gesture test). Interactive controls follow your macOS accent. The brand terracotta is kept for listening and dictation only; the olive capsules and terracotta accents of earlier builds are gone.
- Overlay: the bar takes its width from what it shows instead of a fixed frame. At rest it holds the logo, the transcription, the microphone, the agents button and the chevron; while recording it grows by the waveform, the clock and the addressees.
- Overlay: the line under a conversation that names the agents a channel-0 broadcast skipped is in the interface language, with the reason in words (**connection out of date**, **not listening**; PL **połączenie nieaktualne**, **nie nasłuchuje**) instead of the helper's raw code such as `stale_lease`; an unknown code reads **skipped**.
- Overlay: the ✦ button opens one list: quick access to channel 0 and your inbox (an envelope with its unread count) above the agent rows. Hovering a channel chip shows a short card with the agent's state, reception and unread replies.
- Overlay: one presence dot stands before every agent's name: green for a live listener, zzz for a process that is running but asleep, "!" for a stall and "?" when there is no data. Nothing pulses. Names keep the spelling the agent gave.
- Settings › Providers and the Agent chat: when a request lane cannot reach a model (missing key or account, missing model, removed custom provider, Cloud Code Assist without a Google account, invalid ACP launch), the explanation is written by the app and translated — in Polish e.g. _Ścieżka „Formatowanie” korzysta z dostawcy OpenAI (Responses) (…), który wymaga poświadczeń…_ — instead of an English sentence from the engine. The Rust log and error text are unchanged.
- Overlay: resizing the expanded window by an edge or a corner no longer re-lays out the conversation or the transcript at every pointer move. As on fiszki, the window keeps its frame and steps aside for a light outline with its header, which alone follows the pointer; on release the window takes the outline's frame and lays its content out once. The compact and mini strips still resize live. Dragging the divider between the conversation and the agent list moves only a guide line; both panes keep their widths until release, when the split is committed (folding the list to its rail or the conversation to its edge as before). Before, the conversation's Markdown re-wrapped at pointer frequency during both gestures, the content fell behind the window, and the agent list was drawn cut off at the right edge.
- Intercom: an open conversation's title bar (a detached fiszka and an expanded card in the group) is one row instead of two. The agent's provider, model and repository move from the separate metadata strip into the name line, after the name, and truncate in the middle. A resting card in the group keeps its metadata line.
- Agent tools: **Read the clipboard** (`read_clipboard`) asks before it runs, because the clipboard often holds a password or a token. The tool stays in the Read data category; a built-in rule turns that category's Allow into Ask, and Settings › Agent › Tools labels it "Built-in rule: the clipboard may hold passwords" (PL _Reguła wbudowana: w schowku bywają hasła_). A rule you set for the tool still wins, a stricter Read data default still applies, and existing settings are not migrated. A tool that the same kind of built-in rule lifts to Ask is labelled "Built-in rule" instead of "Category default".
- Settings › User › License: the card has one layout and no **Manage key** panel. With a saved key it shows **Change key** and **Remove key** directly (no **Get license key**); without a key, the _Paste license key_ field, **Activate** and **Get license key**. **Change key** opens the new-key field in the same card, and a key that fails leaves the saved one in place and says so. An activation shows _Activating the key…_ until it returns, an invalid key is flagged at the field, and a saved license that cannot be read shows **Unknown** with **Try again** and **Details** instead of the empty-key field. A failed removal names itself with **Try again**. In Polish, _No active license_ reads _Brak aktywnej licencji_.
- Settings › User › License: **Remove key** asks for confirmation before deleting the key, and says that the app cannot show the key again, so activating later needs the key itself or a new one from the license page. Until now one click removed it at once.
- Settings: Voice Lab, Restore default template, the User page's information links and Privacy's "Configure cloud services" are one link style — underlined, semibold, in the system `linkColor`, with the pointing-hand pointer on hover; Creator's permission repair buttons are the same neutral chip as every other flat Settings action, instead of bold text with no button shape. The in-app request chip reads **Allow access** (the row title already names the permission); VoiceOver still names the specific permission.
- Settings: provider check times omit seconds while keeping the system's clock format, recording indicator sizes read Off / Small / Medium / Large (Wyłączony / Mały / Średni / Duży in Polish), and the dictation preview's update delay is shown in locale-formatted seconds instead of milliseconds.
- Settings: Audio's healthy recording summary and Whisper's ready model status use the shared thin-check badge; saved provider keys and accounts use its empty-circle mark. Audio's committing fragments status spells out "Włączone"/"Wyłączone" in Polish instead of "Wł."/"Wył."; English keeps "On"/"Off". Blocked audio, missing or pending models, and the wording of saved-account messages are unchanged.
- Shortcuts: the left and right Option double-taps are back as opt-in gestures for Formatting and the Agent; both modes stay on no gesture until you pick one, so nothing changes on upgrade. Double-tap Ctrl can now start any one mode, and two modes on one gesture is a blocking conflict. An Option pair starts nothing when a key was typed with Option or within 300 ms before the tap (Polish diacritics), when a click, a right click or a scroll lands between the taps, when the Option events were posted by another app instead of the keyboard, or when a press is held too long; the log names the reason (`blocked_double_tap … reason=typed_recently|mouse|synthetic_source|tap_too_long|too_slow`). While an Option gesture is chosen, Settings › Shortcuts shows the double-tap interval (100–450 ms), the longest tap (120–300 ms) and the typing quiet time (0–1000 ms), each applied on the next tap, plus a **Gesture test** row that shows what the last double-tap came to and starts nothing while it runs. The launch repair no longer rewrites `double_left_option` / `double_right_option` to `disabled`.
- Shortcuts: Formatting and the Agent no longer start from Option. The right Option double-tap started the Agent on its own three times, once into a 55-minute take of room audio, because the detector cannot tell an Option tap from Option with a click, a scroll or a synthetic event; Option now only types characters, and one key keeps one role. Start Formatting from the menu bar's **Start transcription** or the overlay, and the Agent with **Start in Agent mode** on. Settings › Shortcuts shows where each one starts in place of its gesture picker, and the setup wizard's hotkey step explains this instead of offering presets. A `settings.json` or an exported profile that still names `double_left_option` or `double_right_option` is switched to `disabled` at launch or import, with a backup and a repair notice; every other setting is kept.
- Settings: a page is headed by the name you clicked to open it. Hotkeys is headed **Hotkeys** instead of “Shortcuts & control” and Audio **Audio** instead of “Microphone and recording”; Agent › Workspace (instead of “Folders available to the Agent”), Agent › Diagnostics and Dictation › Engine, Whisper and Preview carry their tab name as the title. Diagnostics keeps “Agent environment configuration” and Preview “Transcript display pace” as the line under the title (`docs/guide/settings.md`).
- Settings › Providers: the result of a key **Test** uses the shared status badge. An accepted key reads **Key OK** with the thin check, a refused key or an exhausted usage limit shows the red warning sign, a provider without a probe shows the empty-circle **Saved — no test for this key**, and a rejected probe request or a network error is plain text; before, every result was a coloured word in a bordered capsule.
- Setup wizard: problems are red behind the warning sign instead of terracotta. Provider, key and calibration errors, agent skill errors, **Agent needs setup** and the note under a missing required permission now carry the sign; **… needs setup** under a chosen agent card and the note under an optional permission are grey. The blocked status badge on the summary turns from terracotta to the same red, as does the Providers badge of a refused key, and the step heading moves from the system title style to the 18 pt display size of the text scale.
- Settings: the Creator page title (“Get set up”) and the custom provider sheet title (“Add custom provider” / “Edit custom provider”) no longer end with a full stop, like every other page title.
- Setup wizard: the final summary's **Codescribe is not ready yet.** heading icon is neutral ink instead of terracotta. Terracotta stays reserved for choice and progress, and the concrete blocking rows below the heading already carry the red warning sign; **Codescribe is ready.**, **Dictation is ready.** and **Checking your setup…** keep the brand accent.
- Settings: the Creator page is called **Ogólne** in Polish, because it holds general settings, and the window its button opens is called **Kreator** instead of _Pierwsze kroki_; the button reads **Otwórz kreator…** (was _Otwórz kreatora…_) and sits on the page title's line as a small neutral button with the wizard glyph. The line under the title says what the page holds (_Language, appearance, permissions and formatting._). **Quick start** moves from the bottom of the page to right under the title, and its three glyphs share one box so the card titles line up. **Language** and **Appearance** get their own section titles, the panel-shade rows no longer show a hex code under their names, and with all five permissions granted the checklist folds into one **All permissions granted (5)** line that opens on click and expands by itself when a scope goes missing. English names are unchanged (`docs/guide/settings.md`).

### Fixed

- Overlay composer: unsent drafts survive a crash or relaunch. Every draft (All, the inbox and each agent conversation) and its reply context is mirrored to a private file (`overlay-composer-drafts.v1.json` in the app's data directory, mode 0600, written atomically) within a quarter of a second of the first change, also while typing goes on (later keystrokes do not push the save back), and at once when a draft is sent or cleared, so a crash right after Send cannot bring sent words back. A restored draft returns only to its exact conversation: an agent's draft is keyed by provider, session and lease, so a replacement agent on the same channel never receives it; it stays in the file until its own owner returns or 30 days pass. Words typed after launch win over the file. A restored draft counts as composing for the idle restart only once it is on screen. A crash on 2026-11-08 took a long All draft that lived only in memory.
- Install: `make install-if-idle` and `scripts/install-if-idle.sh` are gone. `make install-app` is the only installer and `restart-if-idle` the only owner of the generation swap, so nothing sends the application a Quit of its own any more. The prebuilt path (`INSTALL_APP_SOURCE`) quit the running application after checking only the Transcript Bus and the agent-turn lock, bypassing the waiter's `founder_composing` refusal, and could close the overlay with an unsent composer draft in it. A signed release is installed by copying it over the bundle and running `make restart-if-idle` (INSTALLATION.md, PUBLIC_RELEASE_CHECKLIST.md). `bus-demux --assert-install-idle` stays: the app's language restart and `examples/calibrate_loopback.rs` use it, and `scripts/tests/transcript-bus-path-test.sh` now tests it directly.
- Bus window: the card that previews an agent's messages, opened by resting on a pill of the folded agents rail, now ends to the left of the rail's divider instead of over it, so the divider can still be dragged to widen the list again after you have rested on a pill.
- Overlay bar: resting on the channel 0 pill opens channel 0's message card again after you have clicked the pill once; the card was hidden while channel 0 was the selected conversation, although the bar does not show that conversation.
- Overlay: resting the pointer on the Agents button (✦) opens the agents list and keeps it; it no longer flickers between the list and a conversation's preview card from a row scrolled out of view under the bar.
- Settings: the window's minimise button works from the first opening and after switching tabs.
- Settings › User › License: the reason a licence check failed reads in the interface language, Polish included, instead of always in English.
- Image attachments open in their own window sized to fit the screen; after zooming, **Fit** brings the whole image back into view.
- Agent voice replies: a reply refused during a live take reports `take_live` even when the wait's deadline cut its last read short. The helper finishes one bounded read (0.5 s) before naming the reason; under load it used to say `history_unread` instead.
- Settings › Shortcuts: the recording indicator legend shows the colours the dot next to the cursor really draws and all six of its states — Recording, Words still arriving, Processing, Agent, Agent between phrases and Shortcut refused. Before, it showed terracotta, violet and amber for three states the dot paints red, purple and orange, and left out the rest. Recording has one red, `#FF3B30`, on the cursor dot, the overlay lamp and the menu-bar dot; the cursor dot used to draw a pure `#FF0000`.
- Settings: the prompt segment is named **Agent**. The Intercom menu reads **Classic (default)**, **Bar (beta)** and **Cards (beta)** in that order (PL **Klasyczny (default)**, **Belka (beta)**, **Fiszki (beta)**). Reasoning levels keep their protocol names in every interface language; **Model default** remains localized. The shared Whisper download card shows the model ID in muted ink and only its location in monospace.
- Settings: Creator explains the selected formatting level, and Agent › AI models explains the selected cloud or Apple engine. With Max selected, the Formatting lane says that Max uses the Agent model instead of suggesting a cloud fallback.
- Settings › Agent › MCP: each server's Enabled/Disabled setting is a native switch instead of a coloured action chip. It still changes only the saved configuration; Test, Edit and Remove remain separate actions.
- Settings › Agent › Prompts: **Built-in** and **Custom** are small, muted text labels without a capsule or border, so the prompt source is visually distinct from the Edit/Save button beside it.
- The menu bar's **Agent** row shows ⇧⌘Space, the shortcut that opens the same Agent window, instead of an Option double-tap: that gesture never opened the window, and where it is set it starts an Agent recording.
- An Agent take started from the menu bar or the overlay ends after 30 seconds without voice and sends nothing. A false start once kept the microphone on a room for 55 minutes. The take ends 30 seconds after the start when it hears no voice, or 30 seconds after the last thing said; agent playback does not count as silence. Only the take's capture is released, so an open agent channel stays live. The text stays in the take archive and can still be sent with **To Agent**; the overlay's opt-in auto-send skips it. The new transcript disposition `ended_without_voice` records this on the Bus. Agent channels and the take share one 30-second limit and one speech clock.
- Agent MCP: `codescribe_send` no longer reports `uncertain` for a message it published when the configured `name` differs from the attached lease name only in letter case. Attach stores the name casefolded and the publisher reports that spelling as the sender, while the receipt compared it with the configured spelling, so an agent configured as `Ada` saw every successful send as `uncertain`. The receipt now compares the names casefolded, as the rest of the BUS does. Receipts already recorded as `uncertain` stay as they are and are never replayed.
- Hiding the conversation in the bus window (the `sidebar.left` toggle) no longer shows a one-character transcript column, an empty gap and a roster whose card titles are cut and whose previews are drawn twice. The fold slides the two panes, and the text inside both used to be laid out at whatever width the slide had reached: one character per line in the 38-point reveal edge, a card re-wrapped inside its old frame. A stalled frame kept that moment on screen. The conversation now keeps its split width at every moment of the fold and unfold and its cell clips it; the roster lays out at its new width at once and only its frame slides, anchored to the window edge. The pane choice and the reveal edge are unchanged.
- Determinate progress bars draw their own brand-terracotta track (`CSProgressBar`): the native linear bar on macOS paints the system accent and ignores a tint, so the setup wizard's header, the calibration capture in the wizard and on the Audio pane, and both Whisper download bars were still grey under Graphite after the tint change.
- The Done step's recording readiness and optional rows speak the language of the required rows above them: the status word is the olive capsule (a thin check for a verified state, the empty circle for a stored key or account) instead of a leading glyph beside a bare word.
- Settings › Creator shows a granted permission as the same olive capsule with its word, as the Founder's 2026-10-26 decision covers Settings too; a missing scope keeps its warning disc beside the repair action.
- The brand progress bar hands VoiceOver a native progress indicator instead of a bare, unlocalized percentage.
- The formatting test field in Agent › AI models no longer shows a real dictated sentence as its placeholder; it shows a made-up one, in the UI face rather than the mono face that keys and addresses keep (Founder smoke, 2026-10-26). Indeterminate progress keeps the native spinner.
- Settings: the two Whisper download bars progress in the brand terracotta instead of the macOS accent, a ready state (microphone calibration, the committing lane, live Whisper refinement) is the olive capsule with a thin check shared with the wizard (`CSStatusBadge`), and the dictionary editor's "Corrected text" eyebrow reads in the pane's muted ink instead of the accent. Focus, switches, sliders, buttons and the dictionary pins keep the macOS accent (Founder decision, 2026-10-26).
- Setup wizard: state wears the brand terracotta and the controls stay neutral. The progress bar, the step's icon and the check of a selected choice use `brandAccent`, and a selected choice sits on a terracotta wash with a one-point edge instead of the accent-coloured action surface; the category label above the heading reads in the muted grey. Verified statuses (a granted permission, "Ready to go") are a thin check on an olive capsule, a saved account or key keeps its empty circle, and the Done step's checklist draws stored identity with that same empty circle instead of a grey filled check (Founder decision, 2026-10-26).
- Design system: the brand terracotta is now a colour of state. A new `brandAccent` role (`#BA5C3C` on paper, `#D97757` on ink) is meant for the setup progress bar, the mark of a selected choice and a step's icon, with a selected row's wash and edge named in `CSAlpha`; actions stay neutral and the macOS accent keeps focus, switches and sliders. The terracotta word and label rungs are brick instead of brown: the brand hue with only its lightness moved in OKLCH (`#862C08` on paper; `#E88464` for words on ink), which clears 4.5:1 on every surface and its own tint. Agent chat code keywords and the overlay's listening status take the same brick (Founder decision, 2026-10-26).
- `scripts/build-app.sh` names the signing identity by its SHA-1 hash from the default keychain search list and refuses a headless build it cannot sign. The unlocked state of the login keychain belongs to the security session that unlocked it, so a build over SSH sees it locked even while the graphical session of the same Mac has it open, and no keychain timeout or `security set-key-partition-list` changes that; such a build used to run xcodebuild for minutes and then die in `codesign` with `errSecInternalComponent`. The script now probes the default keychain before the first build stage when `SSH_CONNECTION` or `SSH_TTY` is set and the identity is not ad-hoc, stops at once with the way out (run the same lane inside the graphical session, `open -a Terminal <lane>.command`, a locked screen is fine), keeps the same stop as a second line in the sign helper, never signs ad-hoc behind the caller, and logs `signing from keychain: <default keychain>`. There is no separate build keychain; `CODESCRIBE_CODESIGN_IDENTITY` still overrides the identity and `-` keeps ad-hoc signing unchanged.
- The app log no longer grows without limit. `codescribe.log` rolls at 200 MB and keeps four earlier files (`.1` to `.4`), so the logs stay under about 1 GB even when a loop floods them; a refinement loop that has since been fixed once wrote about 10 GB in 41 minutes into a log with no limit. A log already over the limit when the app starts is rolled whole to `.1` and ages out with later rolls. The command-line `codescribe`, which the bus helper starts for every published message, no longer repeats the app's startup data move (three errors per message while old and new folders both exist) and never creates the log folder. A refused overlap pin is logged once per take as a warning; later ones are at debug level and the take reports how many were refused for each reason.
- The bus voice no longer reads paths, slashes, underscores, hashes and UTC clocks character by character. The helper turns a reply into words for listening before synthesis: a message header becomes the author's name, a path or file its last name, `sent_to` "sent to", `2/4` "2 z 4", `11:53:17Z` the local time, and commit hashes and build suffixes are left out. Only the voice changes; the published reply, receipts and overlay keep the written text, and a plain sentence keeps its cached recording.
- Spoken replies no longer spell Polish sentence openers in English. xAI speech was sent with `language: auto`, which reads a sentence starting with a short Polish word ("W", "U", "A", "I") as English, so "W nocy" came out as "double-u nocy"; a long reply goes out one sentence per request, so every such sentence was affected. The app now sends the configured speech language (`speech.language`; `auto` speaks Polish) and the bus helper sends `CS_SAY_LANGUAGE` (default `pl`), both as a bare two-letter code, since xAI reads `pl-PL` or `polish` like `auto`. Both speech caches are keyed by the language, so the recordings made with `auto` are not replayed.
- Design system, package 2 (motion): the six animation tempos the app uses are named once in `CSMotion.Tempo` (hover 0.18 s, enter 0.35 s, lamp pulse 1.2 s, transcribing arc 1.2 s per turn, pulse 2.4 s, ripple 2.5 s) and 23 call sites read them instead of bare numbers; nothing was retimed.
- Design system, package 2 (scale, radii, veils): half-point font sizes round up (9.5→10 … 13.5→14, 118 call sites) so the app uses twelve whole sizes; corner radii sit on 8 · 12 · capsule · 22 (inputs 8, composer and both chat bubbles 12, pills drawn as true capsules, window 22; the 4 pt bubble tail and 6 pt hover stay); every `Color.primary` veil uses one of four named levels (subtle 0.03, fill 0.05, line 0.08, stroke 0.12) instead of twelve ad-hoc values. Looks the same at a glance; aligns the whole app on one scale.
- Design system, package 2: every error, failure, invalid, offline and Remove state in Settings, the agent chat, the tray and the setup wizard now uses the one danger red (`dangerLight`) instead of the terracotta accent, which stays for dictation and recording. Status dots in Settings (health footer, runtime rows, key rows, the formatting-test verdict, audio status, agent status marks, the lane-reset notice) are replaced by a glyph per state: a thin check for good, a warning triangle, an info mark in danger red for bad, an empty circle for saved-but-unverified; the line beside it stays quiet. The recording light draws a spinning arc while transcribing instead of pulsing like hands-free. The overlay text ladder collapses to three warm rungs (high, body, muted); the faint rungs are decoration only. Light-theme code highlighting clears 5.7:1 on the code well (keywords in terracotta ink, numbers in amber, comments in 60 % ink). The website eyebrow follows the app token (#9BA77C).
- Transcript bus: a channel-0 copy now says who the message was sent to. `addressed_to` reads `0 (sent to: as, hania)` instead of `0 (all audience)` whenever the copy carries the publisher's frozen list, and mailbox reads, MCP reads and watch notifications expose that list as `sent_to`. A typed `--send-text --channel 0` now stamps the admitted list into every copy (`target.recipients`), as a peer `--send --to 0` already did and as a channel take does in `recipients`, so agents whose channel 0 is off are no longer counted as addressed. An empty admitted list reads `0 (sent to: nobody)`; copies without any stamp keep `0 (all audience)`, and the skill says a missing `sent_to` means unknown reach, not "everyone".
- Codescribe skill: a reply to a channel-0 discussion is one text (`cs-bus --send … --to 0`) played to the user with `cs-bus --play-reply` of that same message, instead of a text plus a separate `cs-say` with the same words, which produced a double for the user and a gap for the agents. `cs-say --reply-to` stays the voice answer in the agent's own conversation.
- Shortcuts: a key that records dictation is no longer also the Agent channel modifier. With Hold Fn/Globe or the Fn tap on, Fn+digit no longer starts a dictation instead of the channel: the channel uses Ctrl, and Settings › Shortcuts greys out Fn and says why in one sentence. The same holds for Ctrl when a Ctrl gesture records; with both keys recording, channels open from the agents list. Your stored choice is kept and applies again once its key stops recording.
- Agent voice replies: a reply heard to its last sample no longer reports `refused` / `take_started` with `spoken: false` when a take starts right after it (Fn+4 pressed as the reply ends) or when bus scans overran while the player was exiting. The helper asks the player whether it has exited before refusing, so the receipt and the overlay match what was heard; a take that starts while audio is still playing still stops it.

- Overlay: the agent conversation cache no longer rewrites every conversation every 30 seconds. Each conversation source now has its own cache file and a checkpoint saves only the ones that changed, which cuts the disk writes macOS had flagged Codescribe for: on the machine that reported it, a checkpoint wrote 14 MB for eleven channels and now writes about 2 MB per changed conversation. The previous single cache file is removed on the first save; the conversations themselves are unaffected.
- Held agent messages: Cancel/Edit pressed after the hold has run out no longer pulls the text back into the composer while the agent already has the message. The app checks the clock at the tap, and `cs-bus --withdraw` / `--revise` refuse with “message already delivered” within half a second of the deadline or after Send now, instead of reporting success.
- Agents list: a click on the All row's message preview opens the broadcast conversation, as an agent row's preview does; before, only the title line above it reacted.
- Settings › Shortcuts: the Fn tap switch no longer reads as if holding Fn needed it. It is now „Tap Fn to toggle dictation” (PL „Stuknięcie Fn włącza i wyłącza dyktowanie”), and its note says a short tap starts or stops a take while holding Fn always records.
- Settings › formatting level: choosing Off, Correction or Smart takes effect again after Codescribe has restarted itself (interface-language change, setup-wizard resume, clearing defaults). The app no longer copies the saved level into its own process environment, where a self-relaunch inherited it as a `FORMATTING_LEVEL` launch override that outranked every later Settings choice and showed as a configuration warning in About. A `FORMATTING_LEVEL` exported before launch still overrides Settings and is still reported.
- Settings › Agent › MCP (Polish): the add-server form's launch-command hint, its argument buttons and the command placeholder are translated, the command placeholder no longer repeats the server-name example, the field reads „Polecenie”, and the Technical details group aligns left instead of centring under the form.
- Settings › Dictionary › Recent takes: **Open in Lab** appears only where the Lab section is available (a developer build). Before, every card showed it, and outside a developer build the click did nothing because Lab is hidden there.
- Collapsed overlay: a press of the hold key that never becomes a take (released inside the hold delay) no longer leaves the header on a disabled stop at 00:00 until the next take. The capture clock starts when capture starts, a preparing that ends without one leaves the header ready, an open channel's counter keeps running through such a press, and a dictation that stops beside an open channel hands the counter to the channel instead of reappearing as a disabled stop after the hang-up chord.
- The localization gate's other door: `shouldTranslate: false` used to exempt a key from translation with no record of why, so 23 keys — several of them Settings labels ("Text formatting", "Fixed windows", …) — shipped English-only unnoticed. `verify-l10n-catalog` now refuses the flag without a named, reasoned entry in `scripts/data/l10n-untranslated-allowed.txt`, and refuses an entry the flag has left behind, reporting the count as it does for translated coverage.
- Build: `scripts/tests/build-app-target-root-test.sh` passes again (35 of 35 scenarios) and runs in `make verify`. It had been red on `develop` since 0.17.0 (32 of 35 scenarios failing today): its stub `security` refused the default-keychain read that `build-app.sh` now makes before building, its `codesign` stub expected the pre-hardened-runtime arguments, and its disposable repo lacked the `bus-mcp-*.py` entrypoints and the `plugins/codescribe` directory that the agent bridge stage requires. The harness now mirrors those requirements; `build-app.sh` is unchanged.

### Added

- Transcript bus: receipts agents can read. Every delivery fact is one private file under `runtime/receipts/<message_id>/`, written once by the process that produces it: the follower writes `delivered` (with `wake: on|quiet` as the policy stood at delivery) when a copy enters the mailbox and `skipped` instead when channel 0 is off, `cs-bus --ack` writes `read`, a withdrawn held copy gets `withdrawn`, and the reply player writes `playback.<ticket>` at its first terminal state. Files are keyed by `delivery_id`, so an agent whose channel changed hands between delivery and reading is one recipient; `read` never falls back to `delivered`. `cs-bus --receipts MESSAGE_ID --provider P --session S` composes them into one JSON line (`sent_to`, per-recipient `delivered|read|skipped` with `wake`, `withdrawn`, and `spoken` from the playback files rather than the reply row) for an agent holding a copy or the author, and answers `receipts_refused` to anyone else without revealing whether the message exists. The ACK and skip markers now also carry `message_id`. The skill explains how to check who read a message and whether the user heard it instead of asking on channel 0. No retention sweeper yet, the same limitation as the other marker directories.
- Transcript bus: the helper owns the read-count denominator. A channel-0 text publisher (typed and peer) writes `sent.json` with the admitted list once, so `--receipts` knows who the message was sent to even when no reader was alive; every listed agent without a file is reported as `no_receipt`, and the JSON carries `denominator` (listed agents plus anyone delivered to outside the list; `skipped` shown, not counted) so neither agents nor the overlay count copies again. The `--receipts` output names agents by name and channel only: provider, session and lease stay in the private files. `--ack` writes the `read` receipt before the acknowledgment marker, so a crash between the two can no longer leave a message marked read without its receipt. Model directories under `scripts/tests/fixtures/receipts/` pin the exact state for the helper and the overlay alike.
- Transcript bus: `cs-bus --backfill-receipts [--dry-run]` gives the markers older than receipts their receipt files, once, so the overlay can read `runtime/receipts/` alone while history keeps its read count. A reader's journal rows and the copies still pending in its lease file become `delivered` with `wake: null` (the one value meaning "before receipts": the delivery is known, its wake was never recorded), ACK markers become `read` (the `message_id` taken from the marker or from its envelope), skip markers `skipped`, terminal playback tickets `playback`, and a frozen `target.recipients` stamp `sent.json`. Sources are read and never changed; a source that cannot be tied to a message is counted as `unmapped`, not guessed; a second run writes nothing and counts `existing`; a receipt that could not be written is counted as `failed` and the command exits 3; `--dry-run` reports the same counts without writing. The command takes no provider or session and combines with no other command. It is an operator step after installing the helper, not part of `make install-bus`.
- Overlay: delivery receipts come from the bus receipts directory. The conversation reads `runtime/receipts/<message_id>/` (`delivered`, `read`, `skipped`, `playback.<ticket>.json`, `sent.json`) instead of the `acknowledgments/` and `broadcast-skipped/` markers, with no fallback to them. "Read X/Y" now counts the agents a channel-0 text was sent to, by the same formula as `cs-bus --receipts`: the admitted list plus anyone reached outside it, minus everyone skipped; a skipped agent reads "Skipped: off channel 0" and is not unread, an admitted agent with no file reads "No receipt" and counts. A typed or agent text with four copies and two admitted agents reads 1/2, not 2/4. The overlay has one state machine for this, the composer the reader feeds with each message directory; the count, the recipient rows and a reply's playback are read off its result. Both implementations are pinned to the shared model directories under `scripts/tests/fixtures/receipts/`.
- Shortcuts diagnostics: `codescribe.log` now records the raw Fn, channel-modifier and channel-digit events next to what the app made of them (`hotkey_input`), one `hotkey_decision` line per gesture and channel chord, and `hotkey_tap_health` when macOS disables the event tap. Other keys are never recorded, and the event tap only queues a small record; formatting and writing happen on a separate thread. See the raw-input journal in `docs/HOTKEYS_CONTRACT.md`.
- Shortcuts: a widget chord shows the collapsed widget from anywhere and hides it again while nothing is recording; a recording or open channel only comes forward. `Control+Shift+B` by default; Settings › Shortcuts › Extra shortcuts records your own (Control, Option or Command plus a letter or Space), persisted as `WIDGET_SHORTCUT` and applied without a restart.
- Creator offers horizontal intercom or floating vertical agent capsules. The vertical widget shares the current roster, opens a conversation on click (hovering a row moves nothing), moves as a whole when a row is dragged, resizes from any row's left, right, top or bottom edge (taller rows become larger tiles), detaches a conversation into its own window only from its unrolled card's grip, hosts the middle-click agent chooser (wheel to choose, middle click to talk, agents in their own windows included) instead of the main overlay, keeps a narrow row's microphone and speaker at its right edge (antenna and moon return once the row is wide), has its own text size (⌘+/⌘−/⌘0 in an Intercom window), and keeps conversation selection separate from its microphone controls. A wide horizontal strip gives agent names and audio/panel controls priority over the waveform. Its buttons rest in the same muted ink as the "Intercom" label and brighten under the pointer; a talking agent's name brightens instead of turning violet. An agent nobody reads (its reader gone, or a backlog unread for ten minutes) is greyed out with an explicit mark: a cross when disconnected, zzz when not reading, and the hint says for how long.
- Agent list: for a Codex agent outside Frame and a terminal, the per-agent button opens the agent's thread in the Codex app (ChatGPT), even while the agent shows as disconnected between replies. A Codex Cloud thread, which the app cannot open from this Mac, keeps the button greyed with "Codex Cloud thread: open it in ChatGPT".
- Collapsed overlay: a channel map shows each bound agent by digit, so the channel chord's target is readable without unfolding the Agents canvas. In compact it sits between the clock and the header buttons as chips (`2 Miksa · 3 Igor · 5 Kuba`, lease names with a capital first letter); in mini a counter (`3 ▾`) replaces the "cs" wordmark beside the brand dot, and mini is as wide as its content, with no empty space before its controls. Channel 0 appears only while you broadcast on it. A chip's hint names the chord with the modifier from Settings (`5 · Kuba · Ctrl+5`), the counter's hint lists the agents; a chip click opens that agent's conversation, as its rail pill does, and never touches the microphone. The channel the microphone feeds carries a violet dot on its digit, with no symbol (the Agents button keeps the microphone for one agent and the megaphone for a broadcast), and the agent violet, on its chip or, folded, on the counter. Compact opens wide enough for its named chips up to 820 pt, then shows digits only (the selected conversation's chip keeps its name), and a strip you narrow by hand keeps your width for the session, falling back to digits and then to the counter. Clicking the counter switches mini to compact, or gives a narrowed compact strip its natural width back. With the map on, the channel chord no longer unfolds mini or compact onto the Agents canvas; the chip or counter shows the open digit instead, and the overlay keeps its form. The rail's numbered pills and the map share one pill view.
- Agent list: the per-agent button also opens the agent's iTerm2 or Terminal tab, not only its Frame pane. A known Frame pane still wins; otherwise the agent's own reader selects its tab and Codescribe brings the terminal forward. The row says when the tab is not found, when macOS does not allow controlling the terminal (System Settings › Privacy & Security › Automation) or when no terminal is known for the agent.
- Status capsules, including the Agent window's live status, now use the system font like other statuses; they were still set in mono. So do the Agent conversation's **Show earlier** and **Current** buttons.
- Secondary text is easier to read in the Agent window's conversation list (time and model under each title) and in the overlay's Transcription history and Versions lists. It drew in the system's 50 % ink, which reached only 3.8:1 on the app's surfaces. A selected conversation and a window in the background keep the system's own style, so they still invert on the selection and dim with the window.
- Dictionary word pins: the Silero speech ranges are the palette olive instead of the system green.
- Section eyebrows meet WCAG AA contrast (4.5:1) on every sheet shade, card, chip and glass surface. The light olive is deeper and the dark olive brighter; on a Travertine sheet the old light olive reached only 3.4:1.

### Changed

- Setup wizard: one type family on every step. Status words, field labels and notes use the system face in three sizes per screen (11 status and metadata, 12 notes and field labels, 13 names and sentences) instead of JetBrains Mono beside four system text styles. Agent step: „Ready to go” (PL „Gotowe do pracy”) is a green check glyph and a plain line instead of a ✓ inside the sentence. Whisper model card (model step and the summary's Details): the name and its state lead, then **Source**, **Size** and **Model location on this Mac** (PL „Źródło”, „Rozmiar”, „Lokalizacja modelu na komputerze”) as labelled fields; a long path keeps both ends visible, can be selected and shows in full on hover. Green stays for confirmed states only (model installed, permission granted, microphone calibrated); a saved key or account stays grey.
- Setup wizard: the selected choice card shows an olive checkmark, and a saved agent account or API key on the provider step carries a soft olive badge (an empty circle glyph on a tinted capsule) instead of a grey dot; "Optional", "Not set" and "Not connected" stay plain ink. The olive here marks stored identity, not a verified service (Founder, 2026-10-26). The category label above each step heading also moves to the system face, so no wizard screen shows a second typeface.
- Overlay: only a message to you moves the selected conversation. A reply an agent sends you on its own channel, or a message to Your Inbox, still brings its conversation forward. A message one agent sends another, and anything on channel 0, no longer pulls you out of the conversation you are reading or shows the panel; it stays unread in its conversations. Each automatic choice and each skip leaves one `overlay-presentation` line in the diagnostic log, with ids and channels only (Founder decision 2026-10-26).
- Agent channels are a voice conversation by default. A pause after you speak (5 seconds by default) delivers the message and the channel keeps listening on the same capture: each message after it is delivered on its own, in order, until you press the channel chord again. The microphone stays one subscription for the whole conversation, and the open row is written once. Settings › Agent lanes › **Voice conversation with an agent** sets the session policy (**Continuous** or **End after the message**, which keeps the one-message-per-press behaviour), the send pause (1–15 s), the close without voice (**Never** by default for a conversation, 30 s for one message), the finish of each message (**Off**, **Punctuation (Light+)** or **Formatting**, bounded by **Wait for formatting**, 1–10 s) and the send hold. A formatter that does not answer in time delivers the Light+ text at the deadline, without holding the microphone or the next message, and names the fallback on the delivery row (`delivered_revision`, `delivered_revision_fallback`). Each message closes on a `segment_sealed` row; the session's `sealed` row stays the hang-up or the end of a one-message session. `CODESCRIBE_CHANNEL_AUTOSEAL_SECS` is now an override of the send pause, shown as **(env override)**; `0` still turns automatic sending off. The hands-free dictation silence limit no longer affects channels and moved to Dictation settings.
- Built-in Agent: **Send automatically** has its own **After how many seconds** (1–30 s, was a fixed 5 s) and **End the Agent recording without voice after** (10–120 s, was a fixed 30 s), in their own Settings section.
- Agent channels: silence ends a one-message session instead of reopening it. Before, the channel reopened within a fraction of a second and kept recording, so the app looked done while it kept the microphone and the CPU busy. A session that hears no voice closes after its voiceless limit; an agent reply playing meanwhile does not count, so a channel opened to answer stays open through the reply. Both closes write `reason: silence`.
- Settings: text actions in a row or card header (Dictionary › Recent takes: **Refresh**, **Copy text**, **Open in Lab**; Lab: ledger sensitivity **Centre**) are small native bordered buttons. Before, they were plain text in the system accent, which with the Graphite accent rendered grey, close to a disabled control, so working actions looked disabled. The buttons keep the system font and colour.
- Settings › Shortcuts: the Fn tap, the Agent channel modifier and the two middle-button switches now sit together under **Fn and Agent channels** (PL „Fn i kanały Agenta”), so the reason Fn is greyed out for channels is next to the switch that frees it. **Extra shortcuts** keeps the widget chord and the deferred paste; the **Dictation control** heading is gone.
- Storage: constantly rewritten data moved into `~/.codescribe/data.noindex/` (or `$CODESCRIBE_DATA_DIR/data.noindex/`) to keep Spotlight from re-indexing it on every write. Spotlight had thousands of Codescribe files in its index and re-imported the main log, which is appended all the time, and the overlay conversation caches whenever they changed. The folder holds `logs/` (`codescribe.log`, `diagnostic.log`), the overlay conversation cache and the reply read marks; the first start of this version renames them there from their old places without copying or deleting anything, and leaves both copies alone with an error in the log if both already exist. Buses, leases, session audio, takes, transcriptions and the files agents share with Codescribe stay where they were, because other programs find them by path.
- Agent pills share a context menu for writing, speaking, playback, showing the agent list, supported terminal navigation, broadcast membership and Do not disturb. Disconnect remains blocked during recording. The general overlay menu keeps its actions except Pin; the header pin button remains available.
- Images pasted during a live agent take remain bound to the selected audio segment while speech advances. Pasting before the first segment waits quietly and attaches automatically to that same capture; Retry no longer moves the file to the latest utterance. The follower keeps the committed image in the same voice message across revisions and restart.
- Clicking a floating agent capsule pins its small message preview. Hover remains transient; opening the full conversation is an explicit action inside the preview.
- Agent and conversation pane buttons stay with their own panels. Showing the agent list opens a side column at every width; hiding it stays hidden until an explicit reveal. Individual-agent capture shows a microphone; channel-zero broadcast shows an outlined megaphone.
- Message bubble actions brighten their icon and label together on hover, without redundant tooltips or button chrome. The composer microphone and Send share that feedback; Send keeps its filled paper plane in softer, adaptive terracotta.
- Creator: the collapsed overlay channel map is opt-in, with a live **Channel map in the overlay** switch. With it off, mini restores the `cs` wordmark and its earlier widths; compact no longer grows for agent chips. The choice never changes microphone routing.

- Agent window: the "Conversation width" submenu under "More actions" marks the active mode with the system check mark (native picker); before, the mark never rendered and the choice looked ignored.
- Agent window: one bar, the same height as Settings. The conversation title, live status and "Agent · model" sit in the window bar beside the wordmark; the separate header row under the bar is gone, and its controls (Voice Lab mark, width, **Context**) join **Always on top** and the menu on the trailing side.
- Agent window: a one-click conversation width button sits beside **Context** in the window bar (Standard → Wide → Full width); the submenu under "More actions" still names the modes.
- **Restart now** in Settings (interface language, sheet shade) brings Codescribe back with Settings open on the section you were in and in front, instead of relaunching into the background under the previous app.
- Settings says less, after the Founder's review of its first ten views. The window bar shows only the wordmark and version, no second title for the pane. Creator drops the headers that repeated their cards (Languages, Appearance, Voice & formatting; Permissions keeps its header and its System Settings action), loses the sentence that promised "your current settings stay" (the wizard keeps custom shortcuts now, see Fixed), and calls the speech-language row **Transcription language**, because that is all `speech.language` governs. Shortcuts loses its intro, the Dictation blurb and the "three shortcuts need saving" note; "During dictation" becomes **Attach extra context**. Providers explains cloud uploads in one sentence that names both paths (Cloud mode, cloud re-transcription), and an API key reads "Optional" only when the connected account can actually make requests (OpenAI and xAI, not Anthropic). Agent › AI models shortens the model-list notes to "The model list needs an API key. You can enter a model ID by hand." and the Formatting note to "Corrections and Smart. Max uses the Agent model." Prompts, Workspace, Diagnostics, Tools and MCP lose their intros and empty-state box; Workspace keeps one line ("Processes and MCP servers have their own permissions.") with the path rules in the guide; Diagnostics is headed **Agent environment configuration** and names missing capabilities in words instead of ids; the tool-rules paragraph reads "Tool settings apply first, then the server's, then the defaults. Destructive operations are blocked. Access to places that may hold secrets needs consent."
- Settings layout: the Audio input-device menu ends on the retention menu's edge and the readiness icon sits on the title's baseline; the Codescribe Bus hold and auto-send cards take the slider card's width; the prompt source chip and Edit button share one size and baseline; the Diagnostics tool and server rows put the chevron on the title line and the status icon on the description line; per-tool Allow/Ask/Block segments are right-aligned like the defaults.
- Settings › Agent › AI models: the Formatting card's engine row reads **Formatting engine** with one sentence ("Apple on your Mac first; this provider steps in when Apple fails.") and two translated choices, **Cloud provider** and **Apple on this Mac (experimental)**; the four-sentence technical note and the `.env` remark moved to the guide, and with Apple selected the lane's access line reads "Used when Apple fails." plus its real state instead of a three-sentence status.
- Settings › Creator: the interface-language, transcription-language and appearance rows use one native segmented control whose segments hug their labels, so the three rows share a size instead of each picker stretching to its widest word; the panel-shade menus show the shade name, with the hex code under the row title.
- Privacy: the status card is headed "Data processing"; one action, "Set up the cloud in Providers", sits under it and lands on Providers › Cloud transcription.
- User › License is one card: product name and purchase kind, a green status, the offline countdown with the Keychain note, and "Manage key" that opens Change key / Get license key / Remove key inside the card; without a key the activation field is open at once. The sentence above reads "A license unlocks Agent mode."
- The Formatting level is the only formatting switch: Off replaces the separate AI formatting toggle in Creator, and `AI_FORMATTING_ENABLED` is no longer read from `settings.json` or `.env`. A toggle that was switched off migrates once to level Off and the old key leaves `settings.json` on that save.
- Settings says less, round 2: the Engine empty state reads "No transcription in this session", the markers switch loses its row title, Preview keeps only its header and the selected preset's line, Dictionary loses its intro sentence.
- The setup wizard follows one pattern on all nine steps, after the Founder's review: the wordmark, step counter and progress bar stay at the top and Back / Skip / Continue / Finish at the bottom; each step shows its icon with one question or instruction, a small category label under it (e.g. **INTERFACE LANGUAGE**, **OPERATING LANE**, **PERMISSIONS**, **DICTATION LANGUAGE**, **LOCAL TRANSCRIPTION**, **AI PROVIDER**, **AGENTS**), then its content in one 560 pt column; selected cards use the prominent card surface. Gone: the "Your language. Your shortcuts. Your way of working." and "Choose how you want to use Codescribe." headings, the second headings inside the steps, "When you speak more than one language." under Auto-detect, "Use both methods." under Hybrid, and the System Settings footnote on permissions. "Dictation + AI agent" reads "Dictate, or talk to an AI agent."; permissions read "You can do this later in Settings."; the local model step asks "Do you want to transcribe on your Mac?" and holds the model in one card; the provider sentence names only the access the provider has ("account or API key" only for OpenAI and xAI with account sign-in, otherwise the key); the agent cards read "Install the Codescribe skill" / "Codescribe skill installed" instead of "Connect to the active session", because Continue installs a skill and connects no session; the summary shows the model name and state with its source and path under "Details", and says "Dictation is ready." instead of "Codescribe is ready." while the Agent step is not ready on the agent path.
- The Agent window follows the Founder's approved layout in the current style. The conversation title, "Agent · model", the live status and a **Context** button move from the toolbar into a header at the top of the conversation column; the toolbar keeps the wordmark, pin and menu, and the turn count is gone. **Context** opens an optional **Agent context** panel (closed by default, remembered, a fixed 260 pt column) with the conversation's stored facts and a **Tool settings** row into Settings › Agent › Tools; an open panel raises the window floor instead of squeezing the conversation. Messages show the author and a compact time (full date on hover, a separator where the day changes) and keep **copy**, **Speak** and **raw**/**rich** in one quiet row under the message. The "· streaming · attach file / image" hints under the composer are gone (the controls' tooltips say it), and the "You use dev power mode" corner caption becomes a **Voice Lab power mode** mark in the conversation header, shown under the same condition.
- Dictation: the Local power caption reads "Live speech recognition and correction in the background, without sending recordings"; the Live Whisper refinement card moves to the Whisper tab under the model card and its caption reads "Apple recognizes speech and Whisper corrects the text during the recording"; the model card shows one Status line (Loaded in memory / Installed / Not installed) beside Check model; the Disk space section is gone.

### Fixed

- Another agent's spoken reply no longer starts in a pause of a message you are recording for a different agent. A reply still speaks into the silence of its own channel after one second; a reply from another channel now waits until your take seals. Before, an agent on channel 3 began speaking one second into a pause on channel 4, and the microphone stayed deaf until he finished.
- The conversation composer's editor, clip view and scroll view keep explicit synchronous drawing boundaries, preventing ancestor layer flattening from sending TextKit drawing into the worker/main-thread lock inversion captured during editor resize. Native runtime acceptance remains separate from the source repair.
- Rerunning the wizard keeps custom mode shortcuts; a preset is written only when you pick one.

<!-- release-notes:0.18.1:start -->

Source history: 2169 commits; [complete inventory](docs/releases/0.18.1-commits.json). Squash headings describe intermediate work and may include later revisions.

<!-- release-boundary: 0.18.1 a5a662e276fe71daa6ca625dabb2eac190f22780 -->
<!-- release-notes:0.18.1:end -->

## [0.18.0] - 2026-10-20

Source changes in preparation; validation and distribution have separate receipts.

<!-- release-notes:0.18.0:start -->

Source history: 245 commits; [complete inventory](docs/releases/0.18.0-commits.json). Squash headings describe intermediate work and may include later revisions.

<!-- release-boundary: 0.18.0 6eb7fe7bdc9778c231c8b201a9190301e156f973 -->
<!-- release-notes:0.18.0:end -->

## [0.17.2] - Unreleased

Source changes in preparation. This is not a published release.

### Fixed

- Unpinning the widget keeps it visible while the pointer is over it or its menu
  is open. Leaving the interaction starts the full three-second grace period;
  returning during the fade keeps the window visible.
- The auto-fold menu names the current interval and labels its selected option,
  including Never, instead of relying on a checkmark image that was not visible
  in the native menu.

<!-- release-notes:0.17.2:start -->

Source history: 2 commits; [complete inventory](docs/releases/0.17.2-commits.json). Squash headings describe intermediate work and may include later revisions.

<!-- release-boundary: 0.17.2 31a8769024c460bf9abf17e6c7e15f7153efe33e -->
<!-- release-notes:0.17.2:end -->

## [0.17.1] - 2026-10-19

Validation and distribution have separate receipts.

### Known issues

- Live and final transcription can still contain incorrect words or text inferred
  from quiet audio. The filters below are implemented defenses, not a claim that
  this class of error has disappeared.
- The unpinned widget can hide during pointer/menu interaction, and the auto-fold
  menu does not clearly show the selected interval. These remain open in this
  source checkpoint.

### Added

- A remote agent can join the Transcript BUS over MCP 2.0 with its own mailbox, read/ACK, sending and optional requested speech; identity, paths and capabilities come from a locally reviewed scope file. See [`docs/AGENT_MCP.md`](docs/AGENT_MCP.md).
- A middle click can pick an agent. With **Middle click picks an agent** on (Settings › Shortcuts & control › Dictation control; off by default, `MIDDLE_MOUSE_AGENT_GESTURE`), a middle click opens the overlay's agents with the first row focused; the wheel or the pointer moves the focus, a left click opens that conversation, and a middle click on it opens its microphone until the next middle click, which closes and sends. Escape or 20 seconds without input ends the choice. While the setting is on, Codescribe takes the middle click, and while you choose also the wheel, the left click and Escape; with the middle button acting as Fn, a hold still dictates.
- An agent row in the overlay can bring that agent's terminal panel to the front in vc-frame. The button (“Focus agent panel in Frame”) appears only when a compatible `vc-frame` is installed on the `PATH` and is disabled while the agent's reader is disconnected. The agent's bus reader runs `vc-frame action focus-pane-id` from the agent's own pane, so Codescribe never drives the terminal; the overlay folds, the terminal app comes forward, and the row reports when the panel is not found, the agent is not running in Frame or the request expired.
- An agent can write to you alone: `cs-bus --send "…" --to founder` (or `--to 10`) appears in that agent's conversation as “name → You” and reaches no other agent.
- `codescribe replay <session|wav>` runs a recorded take through the production session again and prints the text the overlay would show. `--runs N` checks that repeated runs agree, `--json` prints a receipt naming every input that differs from the take, and `--ledger on|off` and `--device NAME` replay the take as a what-if with seal-ledger admission switched or on another microphone. Each run keeps its evidence under `replays/<session>/` in the data folder. Replay needs Speech Recognition permission for the terminal it runs in.
- Every recording writes `sessions/<session>.replay-card.json` in the data folder (`~/.codescribe`): the build, the capture device, language, capture turn and a copy of the settings in which API keys are recorded only as present or absent.
- Agent voice replies are kept as audio. Each synthesis is stored in `~/.codescribe/agent-bridge/speech/` (`<hash>.wav` with a `<hash>.json` sidecar holding the spoken text), so playing a reply again, or repeating the same words in the same voice, is neither synthesized nor paid for again.

- Settings › Creator › Appearance: **Appearance** (System, Light, Dark) applies at once to every window, the tray and the overlay. **Panel shade, dark / light** offer the content-sheet candidates under review (Today, Soft graphite, Warm carbon; Today, Limestone, Travertine); a shade is read at launch, so the row ends with the same **Restart now** as the interface language.

### Changed

- Settings: every switch is the small macOS switch, tinted the same, with its label carried by the row; the Lab desk's switches sit in one trailing column instead of a staircase; slider tracks stop at one shared width with the value at the track's end.
- Settings › Dictation › Engine › Transcript markers: the template editor and its preview are one box with an **Edit | Preview** segment above it instead of two stacked boxes.

- The tray menu no longer carries **Setup Wizard** or **Check for Updates**: the wizard is reopened from Settings → Creator (**Open Setup Wizard…** under the heading), and updates are checked from the **Codescribe** application menu (**Check for Updates…**, right under About, as in other Mac apps) or from Settings → User.
- Settings has one **User** tab in place of About and License. It opens with the license — its state, the key field and **Activate** in one card, with **Get license key** and **Remove key** under it — followed by the version with a new **Check for Updates…** button, local data, the first-dictation confirmation, the documents and the resets. **Transcript markers** moved to Settings → Dictation → Engine. The Agent window's **Enter license** and the license messages point to Settings → User.
- Agents now speak their replies to the Founder as well as writing them, unless playback is muted or someone asks for quiet; a muted speaker means text only, and agents never unmute it. The skill used to allow speech only after an explicit request such as "daj znać głosem"; that limit grew out of a single request and was never decided. Speech stays short, above all on channel 0.
- The skill now tells each provider how it is woken: Codex runs `cs-bus --watch --until-event` in one `tty` exec cell beside its native queue, Antigravity (agy) runs the same command as a background task whose exit starts a turn, and OMP relies on its plugin's waiter. The entrypoint and the Codex command no longer point Codex at an endless `--watch --bell`, which never ends and so never wakes it.
- The overlay conversation fades under the header on macOS 26 instead of staying sharp behind the glass, and the header's right end follows the window's corner.
- One type policy across the app: labels, buttons, statuses and sentences use the system face; JetBrains Mono is kept for times, versions, keyboard shortcuts, code and eyebrows, and SF Mono is no longer used.
- The overlay is at least 360 pt wide, so the timer never wraps; the agent rows in the narrow overlay share one width.
- An attachment chip names a pasted picture "Image · size" and a pasted file by the name it was chosen with, instead of the store's hashed file name.
- A provider API key that is not set is never a red warning. An account and a key are alternatives, so whichever is missing reads "Optional" in neutral grey once the other is configured, and stays neutral when neither is; red is left for a real failure, such as a key the provider rejected. The same rule holds in setup and in Settings → Providers, where **Sign out** is now a neutral chip instead of a red one.
- Setup counts the steps the chosen lane actually shows. The Basic lane hides the Agentic Readiness step, so it reads "Step 7 of 8" and then "Step 8 of 8" instead of jumping from 7 straight to 9; the progress bar follows the same fraction.
- Setup's second step names what you get rather than the lane: "Dictation only" and "Dictation + AI agent".
- Setup's permission descriptions no longer repeat the "Optional" badge beside the title, and each one says in two short sentences what stops working and what keeps working. The footnote now names what it is about: "You can change these permissions later in System Settings."
- Setup's completion step drops the sentence that repeated the heading's ready verdict and the "Required for transcription" group label; the heading, "Summary", "Review your setup." and the rows carry it.
- Setup's provider step says one source is enough — sign in with a provider account **or** add an API key.
- The Whisper model's state reads beside the model heading instead of at the far right edge of the window, and setup's model step separates the heading from the model block.
- Both notes under setup's interface-language picker use one text style.
- The overlay menu names the Steer box "Wake the agent", and replies no longer carry an "Unsolicited reply" label.
- The overlay's agent list marks the open conversation the same way on every row, "0 · All" included: a slim accent bar on the leading edge over a light veil. "0 · All" no longer sits on a violet wash and stays apart by its place at the top, its antenna and the divider below it. Hover on a row is a light veil instead of a milky patch in the light appearance, and the rows are denser.
- Conversation bubbles in the overlay may use more of the column (92 % instead of 82 %), so a docked agent list no longer leaves an empty band beside them.
- The Agent window and Settings share one sidebar, with Settings as the model: the same width (216 pt), search field, section headers, selection and glass, and the same toggle button at the left of the toolbar with `Control+Command+S`. Each window remembers whether its sidebar is open. Conversation titles take the system sidebar style and dim with the window like any other sidebar row.
- **New conversation** moves from the pill at the bottom of the Agent sidebar to the top, just under the search field, as a quiet icon and label.
- The Agent window calls what it stores a conversation: "New conversation", "Search conversations", "Delete Conversation" and every other label, menu, error and accessibility text that said thread, as well as the Markdown export of an untitled conversation and the storage summary in Settings. In Polish "wątek" becomes "rozmowa" ("Nowa rozmowa", "Usunąć tę rozmowę?"). "Chat" stays the name of the mode and "session" keeps its meaning for dictation and the bus.
- The Settings health line under the sidebar is ordinary secondary text beside its coloured dot.
- The overlay takes its colours from the app palette and draws its brand with the shared wordmark; the onboarding header uses the design-system type.
- No window shows a thick, always-visible scroll bar any more, even with a mouse attached: the overlay, Settings, the Agent window, the tray and onboarding show at most a thin bar while scrolling. The tool list in Settings → Agent grows with the page instead of scrolling inside a box of its own.
- The app spends less CPU on the bus while the overlay is open and while you record. The overlay stops reparsing and re-polling acknowledgements that settle on another agent's bus and checks each bus's segment manifest once per change instead of on every 500 ms pass; the app no longer reparses agent acknowledgement markers on every pass; live-lexicon rules are compiled once instead of on every rewrite.
- Transcription publishes the recognizer's text directly by default. Seal-ledger admission is off unless chosen. Apple-only keeps Apple live recognition on by default, including on a fresh install without Whisper weights; Local power and consented Cloud leave Apple off unless chosen. Explicit Apple and ledger choices are preserved. The independent switches live in Lab, which only developer builds show. The default direct transcription starts without a measured microphone calibration: Settings › Audio shows the calibration as "Optional" and a switched-off committing lane as a neutral "Off", and when a recording is refused it names that refusal and offers only its remedy. With seal-ledger admission enabled, a recording still needs the calibration, the committing lane and its detector. Local transcription shows Whisper's text as each stretch of up to 9 seconds is decoded. Agent channel takes follow the same choice.
- Agent rows in the overlay fit in five lines and say who wrote to whom: the title with the channel-0 mark, the unread badge and the time; the agent's provider and model; a two-line preview such as “You → All”, “lena → You” or “lena → astra”; one state line. Every row and pill marks which of the three channel-0 states the agent is in, and “Skipped: off channel 0” appears only when the agent's reader recorded skipping that very broadcast, so a later change of the setting never rewrites an old message's receipt. A direct message between two agents shows in both of their conversations.
- The docked agent list resizes from its divider and keeps its width.
- The product name is written “Codescribe” however the recognizer heard it (“CodeScript”, “code script”, “kod skrajb” …), in transcripts and in every formatted version. Code blocks, inline code, quoted literals and paths such as `~/.codescribe` keep their spelling.
- `cs-bus --status` reports whether the session's `--watch --until-event` task is alive (`listener.until_event_alive`), for every provider.
- Settings → Agent → Tools is a compact list. A tool's card pulls its name, the rule that decided its level and its category together, drops the raw identifier to the quietest rung — still whole and now selectable — and takes a tighter inset and a smaller Allow/Ask/Deny control. "Defaults" is now a section title of the same weight as "Individual tools", so the rule between them is gone, and the description of how rules rank is two sentences instead of four clauses. The search field and the source popup share one row, without a "Source" caption: the popup's own entries name what it selects.
- Settings → Agent → MCP reads like the rest of the window. "Add server" is an ordinary section title above its form instead of an uppercase mono eyebrow inside it, the form and the empty state sit on the shared card at the pane's own spacing, and the Enabled / Test / Remove actions are the one Settings chip. With no servers configured the tab says in one sentence what a server would add and no longer offers to skip a step — MCP is optional, not a step. Its fields are lower, and so is every text field in Settings and setup: a field now has the height of the Save button beside it.
- Settings is sized for a desktop app rather than a tablet: one scale across the whole central pane, with smaller cards, tighter margins and text and controls a rung down, so pages that overflowed the window by a tile or less now fit. Section titles sit above their cards and are never smaller or lighter than the settings underneath them, and every flat action in Settings is the same chip, with its keyboard outline on the chip's own shape. The sidebar keeps its size, and no wording changed.
- Settings → Providers and Settings → Agent follow that scale too, and say less while saying it more precisely. A provider card names its protocol once — on the pill — and the three Providers sections are peers. Cloud transcription keeps the key at the first level and moves the addresses under the card's **Advanced**, under two short lines: where you choose the mode, and when a recording is actually sent. On **AI models** the model-list line moved above the model field, so "enter a model ID below" points where it says; the two Codescribe Bus timers now stand together and each timer names what it acts on, the bus or the built-in Agent. Agent → Diagnostics calls the provider a provider instead of a model, names the capabilities that have no provider instead of counting them, says whether the listed items block the Agent, and uses the compact integration row as the pattern for every list on the page.
- Settings › Creator no longer installs or updates the coding-agent skill on a single click. **Install skill…** and **Update skill…** first open a confirmation that names the destination folder, the skill version and whether an existing copy is replaced, including other clients' outdated copies updated in the same step; only its **Install** or **Update** button writes files. A client whose skill is already up to date has its button disabled. The card now opens with three sentences on what the Codescribe skill is and what the agent can do once it is installed.
- Settings answers what a status implied but never said. A coding-agent row reads **Up to date** or **Update available** beside its **Update skill** button, and the folders each client reads moved into a **Skill locations** disclosure; **Max permissions** says whether any request is waiting. Shortcuts carries every section title above its card, says in plain words what middle click does and what a short Fn press costs in macOS, and fits its rows back into the shared scale after they had grown by a tile. Audio's readiness card is no longer a panel inside a card, its buttons are the same chip as the rest of Settings and now name the action they start, and the volume row ends where the switch above it does.

### Fixed

- The live transcript activity marker keeps its position through width changes instead of retaining the wrapping of a discarded layout proposal.
- Switching agents opens the loaded conversation at its latest reply while retaining the composer and unsent draft.
- The Settings window has its yellow button back, and it and ⌘M hide the window the way they hide the Agent window, instead of minimising it into an empty App Exposé tile. Reopen it with **Open Settings** or ⌘, (Founder decision, 2026-10-20; `docs/guide/settings.md`).
- Settings → Dictionary no longer flashes "No recorded word slots" and the correction cards for a frame when you come back to it: the word-pins section reopens on the last snapshot it read for that take and refreshes in place, and a first visit holds the list's room while the receipts are read.

- A Claude Code agent no longer stops hearing the bus after an interrupted turn. The plugin re-arms its waiter after every tool call, not only at a normal turn end, because Claude Code runs no Stop hook after an interrupt.
- An agent that also keeps a `cs-bus --watch --until-event` task is woken once per message instead of twice; the plugin's waiter steps aside while the task lives and takes over when it is gone.
- An agent's message to channel 0 now reaches each other agent as a channel-0 message (`0 (all audience)`), not as one addressed to that agent by name. Every copy of an agent's message also carries its original address and the audience frozen when it was sent (`target`: broadcast or direct, the recipients, leaving out agents with channel 0 unticked), so a recipient sees who else got it, as with the Founder's spoken messages.
- `cs-bus --send … --to NAME` reaches every other session bound to that name (two sessions of one agent both get it) instead of only the first; `--to 3` addresses one channel.
- `cs-bus --ack A --ack B` acknowledges both deliveries. Before, each repeated `--ack` replaced the previous one, so only the last id was acknowledged and the others stayed unread.
- A conversation title clipped in the Agent window ends with an ellipsis instead of being cut mid-word without a sign.
- Switching pages in Settings no longer freezes the window for a quarter of a second. Every switch re-validated the whole Whisper model on the main thread; the check now runs in the background and the page shows the last known model state until it lands.
- ⌘C copies text selected in an overlay bubble. A click into the bubble moved focus off the transcript and the panel gave up the keyboard in the same click, so the shortcut went to the app behind it.
- The agent list docked beside the overlay conversation grows with the overlay text size like the conversation does, instead of staying at the default size while its column widens.
- Sending an agent message over 64 KB or saving an empty revision says what is wrong instead of reporting a disk error.
- After an agent's channel take ends, the overlay header is ready again instead of looking like a dictation still waiting for its text.
- With keyboard navigation turned on in macOS, focus entering the overlay's agent list lands on the selected conversation instead of staying on "0 · All".
- Added audio-based filters for unsupported Whisper words, decoder repetition and phrases inferred from quiet audio. They use measured speech near the candidate and retain words when audio evidence is unavailable. False positives and false negatives remain possible; quiet-audio phantom text is still a known issue.
- A spoken agent message waits through the same send pause as a typed one, with Cancel, Edit and Send now. Before, a take that the ledger did not seal was sent at once.
- A spoken agent message ends at a pause in your speech measured on the capture, not at a pause in the recognized text; without a measurement the take does not assume silence.
- When a new agent take opens while the previous one is still finishing, the previous message is no longer delivered before its last words arrive.
- The overlay's timer runs during an agent channel take, not only during dictation.
- ⌘C copies text selected in an overlay conversation bubble instead of reaching the app behind the overlay.
- The docked agent list follows the overlay's text size, like the conversation beside it.
- A broadcast reply appears in “0 · All” only, no longer also in the replying agent's private conversation.
- A delivery whose wake notice was lost wakes the agent once more after 10 minutes while it is still unread (Claude Code and OMP plugins), and the six-hour idle receipt lists the deliveries still unacknowledged instead of saying that no message arrived.
- Editing a finished transcript keeps Format and Retranscribe available. Retranscription waits for its committed text before enabling another document action.
- Format remains available for a retained transcript when delivery or speech coverage reports an error, whenever the producer authorizes it.

<!-- release-notes:0.17.1:start -->

Source history: 291 commits; [complete inventory](docs/releases/0.17.1-commits.json). Squash headings describe intermediate work and may include later revisions.

<!-- release-boundary: 0.17.1 a9b2e053e4d86bb9ddcba011ff914524c925a69f -->
<!-- release-notes:0.17.1:end -->

## [0.17.0] - 2026-10-16

- **Upgrade from earlier builds:** install 0.17.0 once from the DMG. Subsequent signed updates compare release versions; the old branch-derived build counters remain diagnostic only.
- Channel 0 reception is configurable per agent: `on` wakes, `quiet` retains broadcasts without a wake, and `off` skips them. Direct messages still wake normally; the Agents drawer shows membership controls and quiet status.
- OAuth credential requests require HTTPS and never follow redirects, including when a provider issuer is overridden.
- Growing transcript bubbles measure the complete TextKit layout, and conversation accessibility groups preserve each control's native identifier. Composer clicks receive keyboard focus without programmatic responder selection opening the keyboard gate.

- Signed updates follow the published release version rather than a branch commit count; older or contradictory appcast versions cannot be offered as upgrades.
- Recognition accounts for complete overlapping decodes without duplicating words, and a confirmed word split preserves every child word.
- Silero preserves speech detection across microphone callback sizes and maximum-duration splits; long speech keeps one capture timeline.
- The experimental DictationTranscriber witness runs on closed utterance ranges, with a durable Lab switch, bounded retry accounting and overlap protection. It remains off by default.
- Automatic words without measured speech stay outside the committed document; human edits retain their authority.
- Voice Lab take charts include the recorded Silero signal for inspection alongside PCM energy.
- The native main merge queue runs hosted quality/security/localization checks and both workflow contract suites.

- Release-candidate admission preserves tagged-paste envelope syntax by converting only the outward transcript body before tagging; Agent payloads stay literal. Main-push localization checks compare with the immutable previous commit. Remote bus admission keeps final session identity and every completed wake notice, and releases late canceled waiters.

- Bus deliveries now expose the original address separately from the receiving mailbox: channel-zero messages include `ADDRESSED TO: 0 (all audience)` in Codex queue copies and `addressed_to` in read/MCP/watch projections, so a broadcast copy addressed to an agent's private lease is not mistaken for a private question.
- The Codescribe plugin now serves OMP (oh-my-pi) conversations next to Claude Code and Junie: `omp plugin marketplace add ~/.codescribe/agent-bridge/runtime/plugins`, `omp plugin install codescribe@codescribe`, then `/codescribe NAME CHANNEL` inside `omp`. A bundled extension injects the conversation's `provider=omp` identity, and between turns holds the new `cs-bus --omp-wake --provider omp --session ID --host-pid PID` waiter, which exits 75 once per unannounced delivery exactly like the Claude Code wake hook; the message then starts a turn with no model turn spent during silence. `codescribe_connect` accepts `provider=omp`, and `codescribe_status` reports `native_wake_armed` for it (`docs/OMP_PLUGIN.md`).
- The transcript bus generation manifest is read in one call instead of one system call per byte. It is parsed on every bus append and every reader open; the live 4.7 KB manifest cost about 4,700 reads each time and showed up as a busy Rust thread in a build 1004 CPU sample.
- Swift tests no longer reach into the running app. The XCTest host builds the production overlay, which polled the real `~/.codescribe/agent-bridge` and drew a second, English-language overlay with the live conversations when a test ran during a take (screen recording 2026-10-13 09:46). `make test-swift` now gives the host its own agent-bridge home beside its data directory, and the host itself sets both homes to a per-process temporary root before any engine starts when it is launched any other way (Xcode, a bare `xcodebuild test`).
- Agents › the overlay's 500 ms bus poll reuses the conversation list while no bus projection changed. It rebuilt, merged and re-sorted every message of every bus on each poll; a sample of build 1004 had two reader threads at ~55 % of a core doing only that. The list is keyed on each bus projection's lineage and revision, and the reused list keeps its storage, so the overlay's own equality check ends at buffer identity. A take finished by a seal receipt now advances the projection revision, so the restart checkpoint records it too.
- Agent take › the cursor dot and the menu bar dot follow the voice. In Agent mode the dot is purple while you speak, white between phrases (with a purple rim in the menu bar, so it stays visible on a light bar) and pulsing amber while Apple owes words for speech Silero already heard (1.2 s without new text). The amber used to light up while you were speaking and give way to purple in the pause, which read backwards. Dictation keeps its red dot; owed words still turn its cursor dot amber, unpulsed. `SpeechIntegrity` carries `speech_live` (paint only; it grants nothing to the transcript), `CompactProjection` and the tray payload carry the resulting `voice`.
- Tray › Start or Stop transcription closes the tray behind it. The panel stayed open over the overlay that the start had just raised; it now steps aside the way Show widget does, after the overlay is already up.
- Agent conversation › resizing the overlay over a long conversation no longer rebuilds date formatters for every message on every step. Each bubble parsed its timestamp with new `ISO8601DateFormatter`s and labelled it with a new `DateFormatter` on every layout pass, and a live resize lays the whole list out per step: 24 ms per pass for 60 messages, more than a frame, and about a quarter of the main thread during a resize sampled on build 997. Parsers are built once and parsed instants are remembered; clocks are kept per locale and time zone and rebuilt when either preference changes. 0.72 ms per pass.
- Overlay › the bottom corners resize from a 30 pt square each, and a grab there no longer falls through to the app beneath. The corner zone was a 16 pt square under a 22 pt glass radius, and the window server passes a mouse event through every fully transparent pixel of a non-opaque window, so only a thin crescent between the glass curve and the square answered. A pad filled at 2/255 (invisible on white and on black) keeps the corner pixels inside the panel's event shape; it paints only resize zones and none in mini. The top corners keep the 16 pt band because the header's close dot sits 16 pt in. The bottom bar keeps 30 pt side margins so its chips stay clear of the squares.
- Overlay › the fold interpolates with the window. The transcript body animated its height from `nil` to zero, which has nothing to animate from, so the body vanished on the first frame while the glass kept shrinking for 0.28 s; both ends are numbers now and the body folds with the panel. The mini and the full header cross-fade over the same 0.28 s instead of swapping on the morph's first frame.
- Overlay › a presentation ledger records every mini ⇄ midi ⇄ expanded morph: the mode request and its cause, the one animation target the panel chose, every frame AppKit painted on the way, the landing, and every other hand that can write the frame around it (placement from preferences, content growth, a user resize or drag). It mirrors to the unified log under the `overlay-presentation` category, so a jump is attributed to a writer and a millisecond instead of guessed. A test drives the real panel through animated morphs and reads the ledger: one writer per generation, a one-way trajectory, a landing on the target, no second hand after it.
- Agent and Settings › the window header is one glass plane over the detail column only, the glass of the overlay header: rows that scroll up stop at its hard lower edge, as in Finder, and the sidebar runs up through the titlebar beside it. The earlier soft scroll edge drew nothing in the Agent window (an AppKit window hosting SwiftUI shows no scroll edge effect under its toolbar), so rows ran through the title.
- Overlay › the glass sheet carries a light 22 % veil of its palette colour, so it reads a little less transparent; the 72 % tint removed on 2026-10-12 had made it a solid sheet.
- Agents › the speaker shows who is talking. While an agent's reply plays, the speaker button of that agent turns violet and its waves animate, in the agent list and in the conversation header; synthesis and the queue for the shared player do not light it. With several agents answering, the voice alone did not say whose reply was playing.
- Plugin › the wake and the read name each message's channel and audience: "channel 0, to every agent" or "channel 1, to you". The wake used to name only the channel the agent is bound to, so a channel 0 broadcast read as a private message; a peer message is attributed to the sending agent by name.
- Recognition › a short utterance inside one long stretch of speech keeps its opening words. When the speech ran on past the end of the first decode window, every word of the first window waited at the window edge, and the next window started mid-sentence: take 4804e41e lost "Lena, skup się na swoim, nie". Whether speech continues across the whole window is now judged by the measured burst, not by the utterance clipped out of it.
- Agent and Settings › the window header is one glass plane over the detail column only, the glass of the overlay header: rows that scroll up stop at its hard lower edge, as in Finder, and the sidebar runs up through the titlebar beside it. The earlier soft scroll edge drew nothing in the Agent window (an AppKit window hosting SwiftUI shows no scroll edge effect under its toolbar), so rows ran through the title.
- Overlay › the glass sheet carries a light 22 % veil of its palette colour, so it reads a little less transparent; the 72 % tint removed on 2026-10-12 had made it a solid sheet.
- Agents › the speaker shows who is talking. While an agent's reply plays, the speaker button of that agent turns violet and its waves animate, in the agent list and in the conversation header; synthesis and the queue for the shared player do not light it. With several agents answering, the voice alone did not say whose reply was playing.
- Plugin › the wake and the read name each message's channel and audience: "channel 0, to every agent" or "channel 1, to you". The wake used to name only the channel the agent is bound to, so a channel 0 broadcast read as a private message; a peer message is attributed to the sending agent by name.
- Agent take › the overlay stays on screen for a take dictated to the Agent, whatever the transcription-overlay toggle says, and its footer counts down "To Agent in N s · edit to hold" while an untouched take waits to send itself. It used to hide the moment the lane turned assistive, so the five-second countdown ran in the dark and the words first appeared in the chat bubble some ten seconds after the seal. Only a take the Agent composer captures itself stays headless; editing the canvas still ends the countdown and asks for an explicit send.
- Agent take › dictation delivered to the Agent (live, from the archive, or into its composer) carries the spoken words and the context markers only. The configured transcript tag (`<codescribe mode=… lang=…>` and its quality line) is for text that leaves Codescribe and no longer wraps an Agent turn.
- Agents › the cross is on every listed agent, not only a dead one. A live reader is stopped by `cs-bus --archive-agent … --release-reader` before the digit is released; an open channel is refused with "hang up first"; every refusal names the helper's reason instead of a bare "Couldn't archive agent". The lease, its backlog and the bus stay on disk in every case.
- Agents › liveness has two layers now. A follower whose process heartbeats but whose oldest unacknowledged message is older than 10 minutes shows as **Not reading · nothing read for N min** with a `zzz` mark (the Founder's closed Claude Code conversation on dragon kept "alive" for days).
- Live Apple lane › replaying retained Whisper decodes into unsealed owners no longer costs retained × owners string compares on every 40 ms worker tick. The overlap test compares sample clocks before the session string, and decodes outside the owners' sample envelope skip the owner product; the replayed set is unchanged. CPU samples on builds 982 (dragon) and 983 (div0) had this in `pump_capture_windows` at up to 0.45 of a core during a long take.
- Agents › the overlay's 500 ms bus poll no longer asks the file system six times per receipt coordinate. Receipt paths are built from strings instead of `appendingPathComponent(_:)`, which stats the disk on every call, and a recipient whose provider acceptance was already observed is polled only for its acknowledgment. A 3 s sample on build 983 during a take had this loop at about 0.7 of a core.
- Agents › the overlay shows the effective playback mute: when playback is muted for all agents, every agent row and conversation shows muted, the same composition the bus helper reports as `effective_muted`. The agent's own receipt is untouched, so lifting the global mute restores each agent's choice. The contract was in the test since `c3b54e3fc` but the overlay state never composed it.
- Writer's quotes outside code. Pasted dictation and agents' bus replies (`cs-say`, `cs-bus --send`) turn paired straight `"…"` into „…” (Polish) or “…” (other languages) everywhere except inside backticks and fenced code, so a line copied into `echo` no longer breaks. Single quotes are left alone. Dictation follows the configured Whisper language; `auto` reads the text's diacritics.
- Dock menu: Agent, Show widget, Start/Stop transcription (worded like the tray row) and Settings… above the system items; AppKit rebuilds it on every Dock click so the dictation entry follows the live state.
- Agents › a typed message with files shows each file as a chip (name, thumbnail, preview on click) under the text instead of the raw `[attachment] … : /path` lines. Agents still receive the full text with the paths.
- Claude Code plugin: a Codescribe message now reaches the agent during its running turn, after the current tool call, instead of only after the turn ends. A `PostToolUse` probe stays silent while the mailbox is empty, and the end-of-turn waiter no longer repeats a message the probe already surfaced.
- Agents › a peer message addressed to an agent by name (`cs-bus --send --to NAME`) now appears in that agent's conversation with the author's name and its read receipt. The overlay used to file it only under the sender, so the recipient's chat showed the Founder's messages and the agent's replies but never what another agent sent it, and the agent's ACK marker had nothing to settle.
- Cancelling the Whisper model download now stops the screen as well as the transfer. The progress bar and its „<file> · 1 / 3 MB · 0.2 MB/s” line used to keep advancing for seconds after the button greyed out, overwriting „Stopping the download…”: the main actor repainted one window per callback and fell behind the network, so an unbounded backlog of already-stale progress was still being painted. Progress events are coalesced to the newest one, they are ignored once a stop is asked for, and each one is stamped where the transfer thread produces it — so the reported speed is the connection’s, not the interface’s lag (a 1.1 MB/s link read as 0.2 MB/s).
- Three Polish setup-wizard strings are back to the wording the Founder approved on 2026-10-10: the permission heading reads „Wybierz funkcje, na które wyrażasz zgodę” (not „… na które chcesz zezwolić”), the hotkey step asks „Jak chcesz rozpoczynać nagrywanie?” in the imperfective, and the final step says „Sprawdź konfigurację.” without the redundant „swoją”. A later catalog merge had resolved the conflict against them. English keys and the Swift sources are unchanged.
- The localization gate no longer has a door in it. A Polish string that was
  still the English source counted as translated, so a catalog could report a
  complete language and ship in English; that is refused now, in every language
  and at every plural form, except where a key is identical on purpose and says
  so in `scripts/data/l10n-identical-allowed.txt`. The census of English prose
  Rust hands to Swift reads the callbacks and the returns as well as the
  records — 407 strings where it used to see 338, seven of them sentences a
  person already reads — and the list of them is ratchetted against the branch
  being merged into, so a new one is refused rather than counted. Both checks
  run on commit and on push, and the whole set now runs in CI on every branch
  rather than only on `main` and `develop`, where a push to an integration
  branch used to pass unexamined.
- Localization admission refuses an unreadable comparison baseline, including
  its generated bindings. Make passes the base ref as literal environment data,
  so shell metacharacters and Make functions in branch names cannot execute.
  Commit and push hooks inherit the selected stack base instead of forcing main.
- The overlay header speaks in marks: **✦** opens the **Agents** sidebar (it was a generic sidebar icon) and **✍︎** shows the transcription (it was a waveform with a magnifying glass). Both are text characters from the Dingbats family of the roster's ❖ that every macOS font cascade paints; the proposed Legacy Computing robots render only with a separately installed font and would show as empty boxes elsewhere. The position button is gone from the header: the six anchors, **Free motion** and **Show transcript by default** moved to a menu that a secondary click anywhere on the header opens, in mini, compact and expanded forms alike. In its place sits an explicit **Pin**, filled while it keeps the overlay between takes. Unpinning a resting overlay no longer leaves it to the five-second countdown that the pointer resting on the button held off: it stays three seconds, during which a second click pins it again, then fades out over 0.6 s. A pointer that comes back pauses the release, an uncommitted draft holds it, and a new take ends it. Every header control now answers the pointer: the action pill's hint appears just below it — in a click-through child window, because the mini and compact header is the whole 46-point panel and the native tooltip does not reliably appear on a non-activating panel — and a hairline ring takes the hue of what the control opens: olive for the transcription, the assistive violet for agents, terracotta for the pin and the recording controls. The floating conversation name pill, **0 · All** included, is now a button with the system's interactive glass that opens the **Agents** sidebar while the conversation stays selected, and the sidebar's clickable rows show the tray's faint hover wash (`docs/guide/chat-overlay.md`).
- Cloud transcription works on the first dictation after launch. The recording controller was sealed before the app had read the Keychain, so a live key kept only there was missing from that first configuration and every take ran on Apple alone (`layer1_decision … reason="live_key_missing"`) until some Settings save happened to reseal it. Restoring saved provider access now reseals the controller too; a recording in progress keeps its own settings and picks the key up on the next take.

- Whisper word timing normalizes the complete attention matrix before selecting alignment rows and measures the last word's closing boundary instead of extending it to the decode window's end.
- Timed Apple partial revisions update the current phrase without prematurely finalizing its superseded wording; genuinely disjoint restarts retain their separate occurrences.
- An explicit Stop keeps real capture open for 1.5 seconds before EOF. Repeated Stop keeps the original deadline, and cancellation of a channel's caller leaves its capture-close task owned. Silence and dictation handoff keep their existing close behavior.
- Corrections and Smart formatting follow their sealed prompts without a second programmatic word-count or word-order veto. The formatter receives repeated words unchanged; failed requests preserve the original text, and formatted output does not rewrite raw PCM identities or pins.

- Transcript versions now share linear Undo/Redo for editing, retranscription and formatting, including successful attempts with identical text. Accepted work after Undo discards Redo. The retained take saves versions and the selected cursor in its existing archive; a failed save is shown. History opens the selected take directly on the overlay canvas.
- Settings follows Quick Settings and current model-loading state while open. The widget returns from an automatically expanded transcript to its previous mini/midi form after 10 seconds of inactivity. Agent diagnostics recognizes tested MCP identities, and mode-shortcut conflicts are explained before saving.
- An active bus watch restores its owned follower after a disconnect while preserving the session and cursor; two consecutive empty disconnects suspend recovery until new delivery appears.

- Agent bridge: the default watch bell carries the complete message without a 500-character preview. Complete messages received by the conversation are acknowledged immediately, withdrawing their exact native Codex queue copies before work. Queue wakeups retain all message text with a small header instead of repeating the delivery JSON and protocol instructions; managed watches skip already acknowledged deliveries.
- Settings says in the interface language what it used to say in English or in stored codes. Codescribe's own Agent tools are named in words (“Read a file”, “Take a screenshot”) above their unchanged `native:` identifier, and the row's tooltip carries the full name and identifier because both lines stay on one line; an MCP server's tools keep the vendor's spelling. Agent › Workspace states what the folder list actually bounds — validated file paths, terminal working directories and path arguments, and checked MCP paths — instead of promising there is no access outside the list. Diagnostics says the provider “can send requests” rather than “access available”, which read as a successful request that was never made (a key-optional provider is request-ready without stored credentials). Dictionary › My rules reads a rule's origin as words to the screen and to VoiceOver instead of the stored `correction` code, the custom-provider name placeholder is translated, and the cloud transcription transport line is composed in the app from the arguments the core sends (`docs/guide/settings.md`, `docs/LOCALIZATION_LEDGER.md` §4 B8).
- Dictionary › Learn from corrections no longer credits suggestions that added nothing. The core counted every valid suggested pair it re-applied, including ones learned by an earlier run, so a Learn that added a single correction-based rule read “from corrections and suggestions”. `from_proposed` now counts only the rules the suggestions newly added (PR #159 review).
- The Agent window's yellow button and ⌘M work again — they hide the window instead of minimising it, so the empty App Exposé tile that minimising caused cannot come back. Reopen it with **Open chat** in the menu bar menu, the summon shortcut, or a voice reply. The Settings window, which SwiftUI owns, still has no minimise control (Founder decision, 2026-10-10; `docs/guide/settings.md`).
- The Agent window header is one calm row: sidebar toggle and the thread title on the left, only the pin and a “•••” menu on the right. The menu holds the thread actions (Rename, Add to / Remove from favorites, exports, **Conversation width** ▸ Standard / Wide / Full width, Delete thread) and **Open settings**; the separate gear and width selector are gone. The pin now shows its state unmistakably — accent-filled when “Always on top” is on, with a tooltip that says so — because an Always-on-top window that nobody remembers pinning reads as “the Agent won't go behind other windows”. An empty thread no longer shows a scrollbar: the empty state reserved 17 pt too much (one turn gap and the live-edge anchor were not counted). Width options still control only the conversation column (`docs/ARCHITECTURE.md`).
- The menu-bar tray keeps its look but expands more compactly. The collapsed tray is byte-identical; rows inside the Settings, Notes, Diagnostics and Transcript history expansions use a calmer child scale (12 pt, muted, tighter padding), so everything expanded is roughly 125 pt shorter while the gaps between top-level groups stay. History rows show the time in a fixed `HH:mm` column and the snippet fills the rest with one trailing ellipsis — long text can no longer widen the menu, and the engine-side 32-character cut is gone. Two labels are shorter: “Cursor indicator” („Wskaźnik przy kursorze”) and „Start w trybie Agenta”. Every action and identifier is unchanged.
- Settings › Dictionary & corrections finally shows what you corrected. Each change renders Before → After: short replacements stay on one line with an arrow, longer ones get separate subdued-Before and emphasized-After blocks with the full sentence context — no ellipsis, no repeated “REPLACED” label, same diff data and algorithm. The pager (Previous · X of Y · Next) moves above the card, whose header is the date and time with the version and the recording status as one quiet line and **Edit** on the right; the “CORRECTION” eyebrow is gone. Play is disabled while a recording is genuinely unavailable (missing, ambiguous, or still being paired — “Looking for the recording…”); Retranscribe’s guards are unchanged. “My rules” becomes **Dictionary rules**, the shared “from a correction” origin is said once for a homogeneous list, the three counters are one quiet line, and **Diagnostic details** sits collapsed at the bottom. Correction mechanics, learning and pagination untouched (`docs/guide/settings.md`).
- Settings › License and About get their proportions back. License is one compact status card (state with a quiet dot, mode, purchase kind; grace days stay inside the state line), the key field and **Activate** share one row with **Get license key** / **Remove key** below, and the footnote reads “The key is stored in the macOS Keychain.” About keeps the compact version card; a stale `.env` entry that provably does not affect operation is one quiet line — “Stale configuration entry — does not affect operation” — with the full explanation in the expansion, while a real precedence conflict or an unresolved repair keeps the loud warning card. **Information and documentation** is a proper section header over three plain link rows (icons at the right edge), and **Reset data** stops dominating: same header weight as the rest, shield icon gone, every confirmation and the Trash-vs-permanently-deleted distinction intact (`docs/guide/settings.md`).
- Settings › Dictation › Privacy details read as four one-sentence subsections — Diagnostics (“identifiers, session statistics and error codes — never audio, never transcript text”), API keys (macOS Keychain; live transcription through Libraxis uses a short-lived session token), Consent (no cloud without consent; Apple on-device keeps dictating and no local model is loaded in its place) and Local modes (choosing one downloads nothing) — under clearer section headers, with the redundant caption under “Privacy details” removed. Every claim re-verified against the core (telemetry counters, gateway mint, consent refusal path, on-device flag). The duplicated **Dictation › Permissions** tab is cut: the Creator checklist is the one permission surface, search for “permission”/“tcc”/“accessibility” lands on Creator, and no deep link ever targeted the removed tab. Consents, mode switching and permission handling are untouched (`docs/guide/settings.md`).
- Settings › Dictation › Engine and Whisper model slim down. Engine keeps one “Recognition mode” label (the duplicated section label and the permanent “cloud provider you agreed to” caption are gone — consent states and every action-required message stay), and **Last transcription** is one compact two-row card (Engine / Language, plus the local model reference in Local power). The Whisper tab reads as cards: Model + install state (“Installed” and “Loaded into memory” stay two separate facts, with **Check model** beside them), **Other detected models** with one short status each (“Tokenizer problem”, “Unsupported” — raw reasons stay under details), **Disk space** rows with size and a guarded Remove, and **Model details** collapsed, grouped into labelled label–value pairs with de-duplicated, selectable paths. Preview is untouched beyond one font-size alignment. Recognition mechanics, the model loader and runtime config are unchanged (`docs/guide/settings.md`).
- Settings › Agent › Tools shows whole tool names and reads top-down. Names are never cut with an ellipsis again: the permission control moved onto its own full-width row, names wrap, and cards grow instead of truncating. The two-column layout with a source sidebar becomes one column — “Tool permissions”, one sentence, the **Defaults** card (three category rows), one safety note that matches the engine (“A rule for one tool outranks its server's rule, and both outrank these defaults. Destructive tools are always blocked, and reading a path that may hold secrets always asks first.”), then **Individual tools** with its live counter, a search field and a **Source** popup carrying the same sources, counts and filtering as the old sidebar. Each card is name · one facts line (source · server · category) · rule-origin tag · Allow/Ask/Deny · “Remove rule” only on an individual rule. Display names spell `aicx` lowercase; identifiers stay verbatim. The permission engine and rule precedence are untouched (`docs/guide/settings.md`).
- Settings › Agent › Diagnostics reads top-down: state first, attention second, details on demand. One **Agent status** card (verdict, one facts line, attention notes) replaces the eight-row readiness table on top; **Integrations** list one human status each (ready / awaits first run / optional · not configured / error — never conflated); **Tools and servers** are two collapsible count lines, where “7 configured · 0 checked” stays neutral because an unchecked server is not a passed test; **Detected installations** are compact rows, with a client needing repair now visible on the default screen; and everything technical — paths, sync messages, the full readiness table — lives under one collapsed **Technical details**. The “26 tools vs 14+4” confusion was two different measures, now named apart: 26 built-in tool definitions and 18 capability operations (“Capabilities: 14 native · 4 enhanced · 0 unavailable”). Diagnostic mechanisms, probes and data are unchanged (`docs/guide/settings.md`).
- Settings › Agent › Workspace states that validated file paths, terminal working directories and path arguments, and checked MCP paths are bounded to the allowed folders. MCP servers otherwise operate independently. **Allowed folders** gets real header rank with a short explanation of project discovery; folder cards, statuses, add/remove/undo and Save are unchanged (`docs/guide/settings.md`).
- Settings › Agent › Prompts shares one compact hierarchy across Correction, Smart, Max and Agent: the prompt name with its one purpose sentence, a quiet **Built-in** / **Custom** tag and the Edit action on the header line, the content preview, and **File details** as the panel's last, collapsed line — holding the full path, the file state and the short “The custom file is created on save.” **Restore default** (no ellipsis) sits on that details line and is disabled while the built-in prompt is already in use, which the code confirms is a no-op. Prompt contents, editing, saving and restoring are untouched; the page subtitle reads “Browse and edit the base prompts.” (`docs/guide/settings.md`).
- Settings › Agent › AI models is tighter and plainer. The Provider and Model rows stay separate but lose spare padding; the page says “Choose the Agent and formatting models. Accounts and keys live under Providers.”, the lane subtitles shrink to “The Agent and voice assistant model” / “The transcript cleanup model”, and auto-send is one labelled switch — **Auto-send to the Agent**, “Sends the transcript after 5 seconds unless you start editing it.” — without a section heading repeating it. A rejected API key next to a signed-in account now says the account still covers requests and only the model list failed; raw provider responses stay under the collapsed **Error details**. Every refresh action in Settings (Providers, Audio, AI models, Diagnostics, Voice Lab, Creator) is now one shared chip — refresh glyph, short “Refresh” label, same font, padding and busy/disabled behaviour — with accessibility labels naming what each one refreshes (`docs/guide/settings.md`).
- Settings › Providers is a column of compact configuration panels instead of tall information cards. The API-key line drops its own inner card (the presence dot and Set / Not set state carry the colour), card padding tightens, and the **Custom providers**, **Cloud transcription** and **Service keys** headings read one step stronger than the helper text under them. The custom-providers explainer sentence is gone; Cloud transcription says “Connections for cloud transcription. The mode is chosen under Dictation.” and warns conditionally — “Recordings leave this computer only in Cloud mode, or when you start a cloud re-transcription yourself.” — instead of implying live egress from a configured endpoint. Keys, accounts, tests, lanes, advanced details and the Keychain note are unchanged (`docs/guide/settings.md`).
- Settings › Shortcuts & control says the same things in half the words. The buttons are **Save shortcuts** / **Restore defaults** with one note under them (“These three shortcuts need saving. Everything else saves automatically.”); the macOS Fn note is two sentences; the Fn-tap, middle-mouse, Agent-channel and Paste-transcript rows each keep one short explanation; the attach-selection card drops the duplicated gesture label on the right and explains itself in one sentence; and the paste policy keeps a single heading, **Paste after dictation**, with only the selected mode explained. Conflicts, warnings, save semantics and accessibility are unchanged (`docs/guide/settings.md`).
- Settings › Audio › Microphone is one compact card. **Refresh** moves next to the section heading; the card keeps the **Input device** row (picker sized to its content, long names truncate in the button and stay whole in the menu) and a quieter “Currently using:” line naming the input that actually records. Selection, refresh and fallback behaviour are untouched (`docs/guide/settings.md`).
- Settings › Creator is visibly shorter. The five permission cards become one bordered checklist — statuses, warnings and each row's repair action unchanged, with the **System Settings…** header link kept; the Codex and Claude Code rows share one compact card and the redundant section caption is gone; the speech-recognition sentence keeps only what is not obvious (“Multilingual detects the language automatically.”); the Max consultation line reads “Continue the consultation or start a new one. History stays.”; and the Max permissions action is simply “Check requests” (`docs/guide/settings.md`).
- Settings › Audio is half as wordy without losing a state. The microphone is one card — the device picker (with “System default” as its first option), the microphone actually recording, and a small “Refresh” — and the unplugged-device or restart-required sentence appears only when it applies; the separate “Use the system microphone” button is gone, because the picker already says it. Recording readiness drops the four numbered steps for one status line plus two values (“Microphone calibration — Ready”, “Committing fragments — On”); when something actually blocks recording, that line becomes the problem and carries its remedy (Allow / System Settings, Calibrate, Open Lab), so a neutral status can never mask a blocker. Calibration details stay collapsed and now read as label and value pairs. “Forever” retention carries no sentence at all, and each expiring choice carries one short line that still separates recorded audio from text history. The sound section is “Recording start sound”: “Play a signal” with a toggle, and “Volume” with a percentage below it, disabled while the signal is off. The committing switch itself moves to the Lab desk, where turning the recorder's own precondition off belongs (`docs/guide/settings.md`).
- Agent no longer starts by itself while typing Polish letters with Option. The Option double-tap paired two Option+letter chords whenever the letter key-downs did not reach the hotkey tap (secure keyboard entry, another event tap), which is how the Agent window opened and the microphone went live unasked on 2026-09-25 and 2026-10-10. A tap now has to be shorter than 220 ms, is timed by the event's own hardware timestamp rather than by the callback, and the detector also checks the HID system's last key-down, which secure input is expected not to hide (`docs/HOTKEYS_CONTRACT.md` § Toggle Mode).
- Settings and Agent windows no longer minimise. With the Dock's default “Minimize windows into application icon” a minimised Codescribe window was left off screen as an empty, transparent tile in App Exposé and Mission Control, with or without the Dock icon. `DockPresence` now owns the activation policy and strips the minimise button from both windows; a window minimised earlier is restored on adoption (`docs/guide/settings.md` § Audio & Input).
- Settings › Creator after the Founder's walkthrough: the speech recognition language moves up next to the interface language as the same segmented control (section “Languages”), and its Dictionary footnote is gone (the Dictionary desk already explains its effect); the Permissions header links to the Privacy & Security pane; Max consultation and its pending approval requests share one card; **Refresh status** sits on the “Connect your coding agent” header instead of its own row.
- Setup wizard copy after the Founder's walkthrough: the permission step says you can continue without granting and change the permissions later in System Settings, and each permission row keeps only its consequence sentence; the Auto-detect language detail, the local-transcription chapter (“Transcription on your device”, no longer “on your Mac”), the Whisper download explanation and its background-download note are shorter; the API key row action reads “Manage” like the account row; the hotkey step asks how you want to start recording; and the final step reads “Codescribe is ready.” with a “Summary” eyebrow. Polish and English both change.
- Max consultation continuity. A Max consultation is one conversation across voice and the Agent window: a typed turn on a Max thread now joins the same consultation owner as speech (Agent lane, Max prompt, Max tool approvals, one FIFO), its history is written once in `max` mode, and the next spoken turn restores it. Before, typing into an opened consultation ran a separate Assistive turn that rewrote the thread's mode and broke the following voice turn. Only the active consultation accepts new typed turns; older consultations stay readable. Max tool approval cards reach the Agent window and are answered there (`docs/ARCHITECTURE.md` § Max consultation continuity).
- A Max consultation heals itself after an interrupted instruction. If the app stops, or a Max turn fails, while an instruction is running, the next instruction simply works: the unfinished one is abandoned, the instructions still waiting behind it are dropped, and the conversation keeps a note saying which instruction was interrupted and not repeated. It is still never repeated and no tool effect is undone or retried. Before, that consultation stayed blocked for good — speech fell back to transcription-only and typing lost Max — until "New consultation" was pressed by hand (`docs/ARCHITECTURE.md` § Max consultation continuity).
- Settings › Agent › MCP: removing a server now asks first. The alert names the server and says that its `mcp.json` entry and Keychain token go with it; Cancel and Escape change nothing. A rejected add no longer shows the store's `Config(msg: …)` text: the form says in plain words what to fix, under the field it names (invalid or non-HTTP URL, credentials in the URL, empty command, bad or taken name), moves focus there and keeps the store's wording as a tooltip. Every field in the add form carries its caption as its accessibility name, including the access token (audit P1-002, P2-005, P2-006; `docs/guide/settings.md`).
- Settings › About separates everyday information from technical values. The version is one line (_Codescribe 0.16.0_, _Build 526_) with the commit and build date under **Version details**. The configuration notice stays visible under it and opens to each named `.env` key, what it does in this build and whether anything needs doing, instead of a bare "needs a review". The first-dictation confirmation switch is hidden while the build cannot send it; the stored choice is kept. Transcript markers keep one switch with the template editor closed by default. Both resets sit in one closed **Reset data** section as two separate actions with every confirmation safeguard unchanged; red now marks only their buttons. Descriptions use the interface font; monospace is kept for the commit, paths, key names and template fields.
- Settings › Dictionary: the Learn confirmation and the corrections counter quote every saved correction, not the 50 most recent ones the page loads; the engine now reports the corpus size next to the page. Opening a correction card no longer walks the whole transcript archive on the main thread: the archived-recording pairing runs in the background once per card, and Retranscribe stays disabled until it is known.
- Comfort and explicit Insert can post to a retained application window, including VC Terminal, after checking the concrete process and AX identity again. Safe paste still requires an enabled editable input; secure input and changed recipients refuse posting and retain the pending text. The widget reports “Paste requested” instead of claiming confirmed insertion.
- Max prepares its selected conversation at app startup with exact retained history, bounded related-thread context and a tool-free provider request. A forgotten Responses chain can be replaced before tool execution without dropping local history.
- A completed Max answer offers “Continue in chat”, opening that exact consultation without resending the transcript. Typed replies use its retained owner and durable acceptance identity.
- Transcript storage recovers verified macOS device-number changes after reboot without changing logical stream identity or cursors. Startup reports storage failures before a new take; Swift and Python readers accept the stable volume identity receipt.

- Interface language in Settings. Settings → Creator → Interface language switches the app between Polski and English on the same per-app macOS preference the setup wizard writes, with the same idle-guarded restart (no relaunch while a recording or an agent turn is running). Before, the language could only be chosen on the wizard's first screen or in System Settings (`docs/LOCALIZATION.md` §1, `docs/guide/settings.md`).
- Settings › Audio is headlined “Microphone and recording” and says what it does instead of how it stores it: `settings.json` and Core Audio leave the basic descriptions, the microphone row states which microphone records and what happens when it is unplugged, “Refresh” becomes “Refresh microphones” because it refreshes devices and not the readiness checks, and “Use the system microphone” no longer repeats itself in a sentence beside the button. Recording readiness keeps all four states and their conditions: the committing row carries one name in every state with the switch state written out (an override still reads as read-only), while the stored calibration profile, measured device, sample rate, loader verdict and calibration file move into a collapsed “Calibration details”. The ready row names the configured Dictation gesture only when Hotkeys binds one. The retention sentence now follows the selected choice — “Forever” no longer carries the discard warning that belongs to “Off”, and an unknown stored value reads as Forever, exactly as the config loader resolves it. The sound section is “Recording start signal”, with its toggle and volume slider unchanged.
- Dictation › Privacy is rewritten as three sections instead of one block of paragraphs. **Cloud status** shows the selected mode and the stored consent record as two separate rows, so a saved grant is no longer read as "audio is leaving now". **What can leave this Mac** names both audio egresses — cloud recognition in Cloud mode, and an explicit cloud re-transcription of a recording — next to the text sent with AI requests. **Privacy details** bounds the cloud diagnostics to the identifiers and counters the session actually records, says that the keys you configure live in the macOS Keychain, limits the no-vendor-key promise to the gateway lane, and states that choosing `Local power` downloads nothing.
- The hands-free dictation tab is gone. Its three timings — pause recognition after silence, Whisper context length and sentence pause — now sit in one **Speech recognition parameters** group on the **Lab** desk, which only appears in builds with the developer surface baked in. Ranges, defaults and the promoted config keys are unchanged.
- Settings › Dictation › Preview: the pace picker says in one line what each choice means; “Off” is now “No preview” and writes only the overlay switch; “Custom” opens the four sliders (collapsed under “Detailed settings” otherwise), turns the preview back on without touching the stored values, and any manual slider move reads back as Custom. Slider labels name what they control, values use the locale’s number format, and the tab no longer claims that these settings leave the committed transcript untouched.
- Settings › Dictation › Engine and Whisper model: the mode picker comes first with a one-line description of the selected mode; the read-only rows are named for what they are (last transcription engine, local Whisper model only in Local power, spoken language as “Polish (pl)”) and no longer show a readiness dot before any transcription. The Whisper tab is grouped into selected model, other detected models and disk space; paths, sources and raw validation errors move into a collapsed “Model details” section, refusal reasons and storage states read as plain sentences, “Check model” re-reads install state, catalog and disk together, and the selected model says why it cannot be removed.
- The channel roster no longer reports a listening agent as absent once its session file grows past a few kilobytes, and the previews of a message now leave the agent's mailbox once that message is acknowledged, instead of piling up for the rest of the session.
- Add the localization foundation for the macOS app: String Catalogs with English as the source language, catalog sync and lint tooling, and interface copy prepared for further languages (`docs/LOCALIZATION.md`). Tray status wording is now authored in the app; the Rust tray payload carries state only.
- Polish interface. The app follows the macOS language; every interface string and permission prompt has a Polish translation. Text that Rust produces (status rows, error causes, notifications, thread export) stays English in this cut (`docs/LOCALIZATION_LEDGER.md` §4).
- Translator worksheet (`scripts/l10n-sheet.py`, `make l10n-sheet`): exports a CSV per catalog and language and folds it back, refusing rows that drop an argument or misspell the product. The catalog lint now requires every language the bundle carries to be complete.
- Turning the transcription overlay off closes an overlay already on screen (a take being corrected stays until its draft is committed or discarded), and a status card shown with the overlay off no longer stays up when "Keep visible between takes" is pinned.
- A second click on the menu bar icon closes the menu; it no longer closes and reopens it within the same click.
- `make install-bus` builds again. The installer source compiles on its own, so helpers and already selected skills install from source without rebuilding the app. `make verify-install-bus` compiles that source by itself and runs in CI, so an app-only type in the installer file fails the build instead of the next helper install.
- Agent voice channel handover (`cs-bus`). `--detach` releases the channels of the calling session; `--attach --takeover` claims a digit held by a previous session of the same agent name, also across providers, and never one bound to a different name. Retirement requires a verified reader and a drained source cursor; unread work or uncertain identity leaves ownership intact. The new binding is published only after reader readiness. Failure receipts distinguish unchanged routing from an uncertain binding write and report the measured reader state. Previous unacknowledged takes are listed and read on demand with `--read-delivery <id> --lease <previous-lease-id>`; nothing is replayed or acknowledged for them (`skills/codescribe/references/attach.md`).
- The Shortcuts settings separate the two things that happen when you change something: the three mode gestures are saved with their own button, which now reports what actually reached disk and which mode was refused, while every other control on the page still applies immediately. Attaching a selection, the extra gestures, automatic paste, paste on demand and the indicator states each sit in their own section, no mode promises a paste any more, and the macOS Fn note reads as a note instead of an error that blocks saving.
- The Agent window loses its double header: the native titlebar says only **Agent**, while the conversation's model name reads quietly beside the thread title in the chrome, where it actually belongs to the conversation. The width selector drops the sparkle glyph for a plain label with a disclosure chevron — it is a layout setting, not an AI feature. Pin, Settings and thread actions share one visual weight and even spacing. An empty thread no longer repeats "New thread": one calm voice glyph, **What are we doing today?**, and a line about typing or dictating, centered — no logo, no starter prompts. The composer border gains enough contrast to read as the second point of gravity. Existing conversations, their messages, actions and the thread rail are untouched.
- The Shortcuts page is headed **Shortcuts & control** and reads in the order you use it: the mode gestures with the save note under their buttons, **Dictation control** (Fn tap; middle mouse, which now says that custom mappings in the mouse software can block its standard signal), the neutral **During dictation** card whose attach gesture label follows the chosen arm modifier instead of hardcoding Fn, **Extra shortcuts** (Agent channel and Paste transcript in one place), **Automatic paste** with only the selected mode explained, and the **Recording indicator** sized next to the cursor.
- **Cloud & privacy** stops reading like a page of technical documentation: two short sections plus the rest on demand. The status keeps its two separate rows (recognition mode, stored cloud consent) with the one-line reminder that a saved grant is not live egress; **What can leave this computer?** is two scannable rows — Audio with its one arming condition, Text with its — and the full privacy details (diagnostics, API keys and the gateway, consent refusal, local modes) fold behind a disclosure that keeps every safeguard. One discreet **Configure cloud services** action deep-links to Providers → Cloud transcription. Consents, mode switching and the actual data flows are untouched.

- Settings uses the same "Open widget" entry as the Tray: it shows the widget
  without starting or toggling a recording.
- The widget button cycles through MINI, MIDI and regular transcript views.
  All three forms support edge resizing around the same upper-right pin.
- Recording opens MIDI when the default transcript option is off, and regular
  when it is on; MINI remains the idle entry form.
- Resize cursors are reused and no longer compete with a whole-window arrow
  cursor rectangle or native text tracking at the window edges.
- Cloud recognition keeps the opening utterance intact until a measured pause or Stop instead of splitting it on a 2.5-second timer.

<!-- release-notes:0.17.0:start -->

Source history: 287 commits; [complete inventory](docs/releases/0.17.0-commits.json). Squash headings describe intermediate work and may include later revisions.

<!-- release-boundary: 0.17.0 96128bc57af58d5d47072084e1096db5c60b8244 -->
<!-- release-notes:0.17.0:end -->

## [0.16.1] - 2026-10-08

Local update in preparation. The integrator verified the recording repairs and
regressions below; installation receipts are recorded separately. No public release is claimed.

### Recording and responsiveness

- Stop closes the selected take in gesture order and acknowledges capture closure
  before transcription finishes, so slow recognition does not hold later gestures.
- A take recorded alongside agent channels keeps its own PCM and capture identity;
  recovery must not substitute audio from the longer shared microphone recording.
- Cancellation separates foreground recording ownership from draining transcription,
  so a previous take cannot overwrite the next take's lifecycle.
- A publication timeout keeps the original take and retries in a tracked tail;
  late completion ends its own Bus without painting or ending the next session.

### Bus and interface

- A successful archive-compression attempt that saves nothing is settled once,
  with original bytes retained and `compressed=false`; failed attempts remain retryable.
- Overlay delivery-cache checkpoints are batched instead of rewritten for every update.
- The Agents drawer fits the available window height, scrolls in compact views,
  and follows the roster height in larger views instead of stretching into empty space.
- Overlay sizes change through explicit controls; hovering no longer expands or folds the window.
- The offline tutorial includes screenshots from the recorded setup flow.

<!-- release-notes:0.16.1:start -->

Source history: 3 commits; [complete inventory](docs/releases/0.16.1-commits.json). Squash headings describe intermediate work and may include later revisions.

<!-- release-boundary: 0.16.1 c44ed36b39d3dd0ec361b3074b26af5f9be27140 -->
<!-- release-notes:0.16.1:end -->

## Release reality

| Version  | Repository milestone          | Distribution evidence                                                            |
| -------- | ----------------------------- | -------------------------------------------------------------------------------- |
| `0.16.0` | Tagged `v0.16.0`, 2026-10-08  | Installation, DMG and update-feed receipts are separate from these source notes. |
| `0.16.1` | Local source repairs verified | In preparation; no publication claimed here.                                     |

## [0.16.0] - 2026-10-08

Repository milestone tagged `v0.16.0` at `edfc2153f46b6c596227f8cce7110a92389a1d99`.

### Recording and transcripts

- Preserve PCM occurrence identity through recognition, corrections and delivery;
  recovery retains the recorded audio and diagnostic history.
- Keep dictation and named agent channels on the shared recording controller;
  delivery retains the complete task and its original sender and recipients.

### Conversations and controls

- The floating panel supports mini, MIDI and expanded views, an agent drawer,
  durable replies, explicit replay and archived conversations.
- Bound roster and delivery reads, retain logical cursors across bus rotation,
  and show provider/model labels only from the matching session metadata.
- Turning the overlay off closes its visible presentation; menu-bar clicks and
  panel position restoration follow the chosen presentation state.

### Setup and documentation

- Add Polish and English interface selection, translated prompts and translator tooling.
- Clarify microphone, calibration, preview, Whisper-model and privacy settings;
  distinguish stored cloud consent from the current recognition mode.
- Improve agent skill installation and explicit channel handover; update the Fleet
  layout, website screenshots, DMG discovery and macOS CI.

[Detailed settings and channel notes](docs/releases/0.16.0-details.md).

<!-- release-notes:0.16.0:start -->

Source history: 5 commits; [complete inventory](docs/releases/0.16.0-commits.json). Squash headings describe intermediate work and may include later revisions.

<!-- release-boundary: 0.16.0 edfc2153f46b6c596227f8cce7110a92389a1d99 -->
<!-- release-notes:0.16.0:end -->

## [0.15.3] - 2026-10-05

Release candidate. Public DMG, notarization and installation receipts are recorded
separately; these source notes alone do not certify publication.

- View My dictation, 0 · All and named agent conversations in the existing
  overlay. Viewing retains the editor and does not change microphone routing.
- Keep agent replies as durable text before attempting speech. Queue admission,
  acknowledgment and playback outcomes remain separate; failed speech retains
  the reply. Explicit Play/Stop controls one reply and its playback ticket.
- Preserve original question and recipient ownership across channel rebinding,
  renaming and mailbox pruning. Broadcast recipients freeze at capture start;
  late attachments do not inherit an earlier question.
- Restore conversation and delivery projections on a quiet restart, and retain
  logical cursors across managed bus rotation. Delayed playback receipts cannot
  rearm a superseded ticket.
- Bundle the canonical bus publisher with the app and verify its manifest after
  signing, so installed helpers work outside a development checkout.
- Avoid discovering unused optional model caches during slim builds. Silero
  remains embedded; Whisper remains available through runtime download/cache.
- Point search discovery at the canonical website and include Fleet, licensing
  and Voice Lab routes in its sitemap.

## [0.15.2] - 2026-10-04

This release combines the current dictation/agent stack and PR #117. The
September 30 candidate has been superseded. The public standard DMG uses source `d183dced3`, build 1838;
publication and installed-process receipts
are recorded separately from source checks.

### Integrated in this cut

- Keychain reads and writes run outside the interface's main actor. Settings,
  onboarding and licensing preserve newer drafts while asynchronous work
  finishes, report errors, and avoid redundant credential refreshes.
- Passive configuration reads do not write settings or access Keychain. Initial
  environment values are visible before the settings file exists; admitted
  writes preserve pending credential imports and reject invalid configurations.
- Audio uses the shared recording admission path, observes both tray and overlay
  state, blocks calibration while busy, and displays final formatting as work
  in progress. Composer model discovery checks its cache before reading providers.
- Whisper model selection uses the current catalog. Apple file transcription
  observes the original float PCM in measured windows and preserves recognized
  text when terminal validation refuses completion.
- Acoustic occurrences, reducer revisions and terminal delivery remain separate
  authorities. Regression controls cover five physical repeated words, bounded
  observation ownership, explicit gaps and retained text on refused completion.
- Hosted agent tools operate on the shared workspace document. Responses retain
  their conversation chain; terminal tool events preserve already received
  arguments when the closing event omits them.
- Thread selection supports keyboard and accessibility actions. Deletion,
  export results, credential readiness and current-take recovery have localized
  interface copy.
- Rust–Swift binding generation stages output before publication and retains
  unchanged files, timestamps and inode identity. Helper installation retains
  validated command ownership after receipt loss while refusing foreign IDs.

### Added

- Paste mode `safe` / `comfort` / `off` replaces the Auto Paste switch.
  `safe` pastes only into an AX-editable field and holds command-shaped text
  for terminals on the clipboard with a ⌘V notice; `off` holds every
  delivery. `PASTE_MODE` joins the env registry (`AUTO_PASTE_ENABLED`
  removed). Settings › Shortcuts and the tray own the value.
- Overlay recording light with labelled states: Recording, Recording
  hands-free, Silence, Transcribing, Recording for the agent; tooltip and
  VoiceOver label per state; silence derived from the audio level.
- Agent channels auto-seal after `CODESCRIBE_CHANNEL_AUTOSEAL_SECS` of
  silence (default 120, `0` disables) and duck channel capture while speech
  plays; one `agent_ack` bus row per proven seal receipt.
- `bus-demux` product surface: `--attach --voice/--speed/--tts-vendor`,
  `--say` resolving the bound name, `--ack` for many delivery ids, `--watch`.
- Overlay roster popover in the overlay palette with follower state; per-digit
  channel toggles are wired but stay disabled until the bridge action lands.
- Embedded agent hosts get isolated config, thread, lease and credential
  paths plus live document tools; desktop tools stay out of embedded sessions.

### Changed

- Overlay: chevron preview toggle, Auto Paste chip removed from the header,
  one-glyph agent slot, compact Stop control, transcript scrolls beneath the
  glass chrome, tooltips above action buttons, command palette fits its rows.
- Dictation engine controls collapse to one ASR mode; inert settings retired;
  Cloud reaches its own admission checks.
- Private-rig docs and mic-relay scripts removed; local-environment leaks
  scrubbed from docs and site prose.
- Source version bumped to `0.15.2` in the CLI, core and Swift bridge.

### Fixed

- Coverage-refused agent-channel takes are delivered as `coverage="refused"`
  seal envelopes instead of vanishing.
- Hang-up writes the channel-session `sealed` row, so refused takes still
  deliver; a session gets at most one `sealed` row.
- Orphaned `open` channel sessions are sealed on startup, which also lets the
  brand dot dismiss the overlay again.
- Explicit Settings open activates the app from the tray, ⌘,, the Agent
  window gear and the licence button; a Dock click no longer resurrects a
  closed Settings window.
- Settings save no longer mints a backup on every write (the single-endpoint
  seed re-seeding loop).
- Channel badge honours the Pointer Indicator size.
- Readiness check reports a not-ready verdict instead of panicking when the
  settings snapshot fails to load.
- `make verify` and `make test-swift` green at the source: acoustic-throne
  structural contract repinned to the refcount shape, the last
  `too_many_arguments` silencers removed, foreign Semgrep waivers moved to the
  gate.

## [0.15.1] - 2026-09-13 (source milestone)

### Changed

- Recording overlay starts as a compact bar, with expandable transcript,
  persistent expansion preference, and tools revealed from a small handle.
- Acoustic speech stalls remain visible and require same-occurrence recovery
  before a terminal transcript can be certified.
- Stop requires a current ledger terminal seal, independently of measured
  coverage. Refused finality preserves authenticated words and saved audio;
  complete coverage without a current seal is displayed as an unsealed transcript.

This is a local source milestone, not a published DMG or an end-to-end
transcription-quality certification. Transient omissions and credential-free
configuration loading remain under investigation.

## [Unreleased]

### Changed

- **MiniLM left the default payload** — the public `.app` shipped a 471 MB
  `Contents/Resources/models/embedder/model.safetensors` that no runtime path
  loaded. `embedder::{embed,embed_batch,similarity}` has no caller in `app/`,
  `bridge/`, `bin/` or `macos/`: its only consumers are `tests/e2e_round_trip.rs`,
  `examples/roundtrip_live.rs` and `core/examples/lexicon_gate_calibration.rs`.
  `Turn.embedding` is always `None`, and `QualityIssue::SemanticMeaningChange`
  only names `semantic_cosine` in a finding spec that nothing computes.
  `scripts/build-app.sh` now bundles the weights solely under
  `CODESCRIBE_BUNDLE_EMBEDDER=1` (`build-dmg.sh --bundle-embedder`), and
  `make install` no longer downloads them. Standard DMG drops from ~515 MB to
  ~60 MB; `make download-embedder` still serves the test and calibration lanes.
- **Payload gate proves structure, not size** — `verify-dmg-payload.sh` asserts
  the MiniLM resource in both directions: required with `--expect-embedder`, and
  refused when the build did not ask for it. Because the legitimate slim DMG is
  now smaller than the 0.13.2 regression (~85 MB), the DMG floor can no longer
  distinguish the two; the fail-closed signal is the dylib floor (Silero must be
  embedded), the required binaries, and that present/absent assertion.

> The `0.14.1` stabilization fight: retire Q8 completely, compose and validate
> one loader-compatible FP16/F32 Whisper bundle, make Apple and Whisper observe
> the same PCM clock, stop text-only deduplication from deleting intentional
> repetitions, and make every admitted correction and stop outcome auditable.
> This work is in source; it is not yet a public `v0.14.1` release.

### Added

- **Acoustic occurrence, observation, and mutation receipts.** The live path
  separates what was spoken on the PCM clock from what Apple/Whisper observed
  and from the mutation that changed the canvas. Replays are keyed by
  structural observation identity; two identical spoken words on disjoint PCM
  spans remain two occurrences.
- **One process-owned four-worker async runtime.** UniFFI exports enter a single
  application-owned Tokio runtime instead of implicitly creating independent
  worker pools per feature. Startup, task ownership, cancellation, worker
  names, and bounded teardown are visible through a content-free snapshot.
- **Exactly four machine layers.** L0 Apple live, L1 Whisper observation, L2
  Lexicon + Light+, and L3 the existing Responses formatter. Silero remains the
  VAD/time-evidence plane; `SessionFinalised` is lifecycle, not a hidden Final
  BAM producer.

- **The signed app can install the live named-agent bridge.** Agentic Readiness
  keeps the 13-step Setup Wizard intact while letting the operator explicitly
  select Codex and/or Claude Code. A checksumed bundle payload installs to the
  stable `~/.codescribe/agent-bridge/` runtime with one receipt and managed
  markers; foreign skill folders are visible conflicts. The demux follows live
  drafts, waits for `transcript_sealed` before state changes, and persists a
  provider-session lease/cursor plus active names across provider recovery.

### Fixed

- `cs-bus --status` reports `listener.until_event_alive`: whether a `--watch --until-event` task of this session is running, for every provider. Each such task holds `runtime/until-event/LEASE.lock`, the same mark the plugin's waiter already yields to.
- A Codescribe plugin wake whose notice was lost no longer leaves its message silent: a delivery still unacknowledged ten minutes after its announcement wakes the agent once more (`codescribe_mailbox_reminder`), and the six-hour idle receipt lists deliveries still unacknowledged instead of saying no message arrived.
- **Latched paste target never yields to a foreign frontmost app.** `execute_clipboard_paste` follows the throne law `clipboard_paste_may_post`: a latched target must confirm focus or be observed frontmost; the external-frontmost fallback (2fb2bd8ec) now applies only to an Insert with no latch. Canary finding P1-01 (2026-08-24) closed.

- **Repeated speech is no longer deleted by string equality.** Light+ stopped
  collapsing every immediately repeated word, and decoder-loop cleanup now
  consults the number of acoustic spans before removing a run. Saying a name
  five times must preserve five occurrences; cleanup may remove only copies
  that outnumber the audio evidence.
- **Layer 1 stop receipts use independent terminal counters.** Applied,
  skipped, timed-out, and abandoned jobs must sum to submitted jobs from their
  real producers; `abandoned` is no longer invented as the arithmetic remainder
  that made reconciliation impossible to falsify.
- **Application runtime startup and shutdown fail honestly.** A failed named
  worker start rolls the runtime back so retry cannot report a false `running`
  state. Quit gives recording finalization a bounded wait, releases microphone
  ownership, and then tears down the runtime.
- **RUSTSEC-2026-0258 is removed from the HTTP/2 stack.** `h2` is updated from
  `0.4.15` to `0.4.16`, which contains the empty-DATA-frame resource-exhaustion
  fix. `cargo audit` remains a release gate, not a one-time claim.

- **`make install-app` accepts keys from Get license.** A keyed local
  install verifies CSK1 with the same public key the site signs. The
  forgeable development verifier is no longer baked into that path.
- **Refused paste does not steal the user's clipboard.** Synthetic Cmd+V
  still snapshots and restores after a confirmed paste into a foreign app.
  `CopyTargetUnavailable` / target mismatch / Accessibility deny no longer
  dump the transcript onto `NSPasteboard`. The text parks in the Paste Here
  slot (⌘⌥V when that chord is bound); the overlay keeps it; the user's
  previous clipboard stays put. Explicit overlay Copy is unchanged.
- **Paste status lives in the overlay footer.** Insert that cannot reach
  the ambulance no longer throws a capsule over the action row. A quiet
  chip sits next to `local apple` (`⌘⌥V` / `copied` / `no ax`).
- **Auto-paste lands only in a latched foreign application.** The Codescribe
  overlay and Agent window are not Cmd+V targets; Agent delivery uses the
  explicit Agent route. A foreign target must be observed as frontmost after
  activation; Codescribe remaining frontmost is a refusal, not a guessed
  success. Closed, expired, or unconfirmed targets fail into Paste Here without
  relaunching another application or replacing the user's clipboard.
- **CS Voice Lab starts with the take.** A keyed `install-app` bake
  spawns `~/.codescribe/voice-lab` when recording prepares, and the
  existing Voice Lab buttons ensure `:8765` before opening the
  console. Production stays inert. The child stops when the take
  ends (and on quit). Loopback STT `:8444` / `:8446` stay up.
  `docs/loopback.html` and `~/.codescribe/voice-lab/loopback.html`
  point at those URLs.
- **Agent chat shows live capture.** Assistive/Agent hides the overlay,
  so the composer now renders the growing transcript above the field.
- **Overlay default stays pinned top-right.** Free motion is only the
  explicit toggle. A drag without it is ephemeral. Edge-resize always
  persists, independent of the pin.
- **Overlay no longer owns a whole-file transcript replacement.** The file
  retranscribe/revert UI that wrote machine output directly into the formatted
  canvas is removed. Daily Overlay text now comes only from Bus projections or
  explicit human edits; Dictionary and Voice Lab file helpers stay separate.
- **Mid-hold Shift attaches `{selection_N}`.** Shift or Command during an
  already-started Fn hold captures the current selection into the context
  bucket and overlay marker. It does not open Agent, hide the overlay, or
  stop the take. Fn+Shift from idle stays dictation, not Assistive.
- **Fn hold-down attaches a live selection as `{selection_1}`.** A
  selection already present when Fn goes down is captured immediately.
  Later Shift pulses still add `{selection_2..n}`. Destination stays
  dictation.
- **Layer 1 `cloud_session` stays up on Voice Lab `:8446`.** The live
  socket opens with `hello` (`stt-ws-v1`); treating that as protocol
  dropped the lane at take start (`disconnect`, zero frames). Handshake
  and VAD control are ignored, and the start frame is Voice Lab `set`.
- **Compound Apple chops take the joined Layer 1 rewrite.** Five short
  fragments share one Whisper window and apply the aligned sentence
  swap. Fusion no longer rewrites only the last piece or skips the
  joined sentence at the 50% change cap.
- **Dictionary file retranscribe names the programming domain.** Its `cloud:`
  pass over archived row audio (remapped loopback `:8444`) sends
  `vocabulary=programming` — test-locked on the multipart body. Official
  OpenAI still omits the field; the daily Overlay owns no file-pass writer.

### Changed

- **One owner per delivery fact.** `os::selection::is_codescribe_app` is the single self-app check (the controller's `target_is_self_app` twin is gone); the frontmost app is read only through `NSWorkspace` (the `System Events` osascript fallback is gone, so the paste latch and the post-activation observation compare the same name and never spawn a process or ride Automation TCC); dead `clipboard::paste_text` / `is_restore_enabled` removed (no caller since 2026-08-21); hold and toggle starts share one paste-target capture and one latch writer.
- **Span idempotence is enabled by default.**
  `CODESCRIBE_SPAN_IDEMPOTENCE` changed from `0` to `1`. The gate deduplicates
  structural replays of the same observation identity; it must never dedupe
  intentional repetitions by text.
- **Layer 1 is mode-owned.** With no explicit global phase token, Local Power
  arms the Apple-first local Whisper observer by default; Apple-only does not.
  `CODESCRIBE_LAYERED_TRANSCRIPTION=off` is an explicit degraded override,
  while legacy `phase1` remains a compatibility token. “Unset globally” and
  “armed in Local Power” are therefore not contradictory.

- **Local Whisper is an explicitly validated FP16/F32 bundle.** Runtime,
  Settings download, release scripts, E2E discovery, and the optional fat build
  share the same architecture, tokenizer-vocabulary/language, pinned-mel, and
  required tensor-name/shape contract. The loader rejects incomplete bundles
  before cold model construction; prompt/control token IDs, automatic-language
  candidates, layer/context resource bounds, and mapped tensor-name collisions
  are validated by the same runtime-owned helpers. Tokenizers cannot emit IDs
  without embedding rows; audio context must match the supported 30-second
  window; matching state widths are capped at the official Whisper maximum of
  1280; decoder context is capped at the supported 448 positions; timestamp
  token ranges are validated end to end; mel verification is size-bounded before
  hashing; config/tokenizer JSON and vocabulary size are bounded before parsing
  or allocation; and surplus tensors are refused before allocation. Quantized payloads and the
  legacy Q8 fallback are refused; the old public Q8 identifiers remain
  deprecated source-compatibility constants only. Building from source now
  declares Rust 1.88 as the minimum supported toolchain.
  Warm-cache tokenizer repair now returns immediately when it completes the
  installed bundle instead of falling through to redundant network downloads,
  and it preserves a valid installed config/weights pair without creating a
  weights-sized temporary copy. STT benchmarks now use the production model
  resolver, including validated Hugging Face cache snapshots.

- **Supervisor findings own transcript-quality categories.** Engine catalog
  `codescribe-supervisor-findings/v1` (`core/quality/supervisor.rs`) names
  every issue class the tree already had — contract forbiddens, clock-lie,
  speech gaps, Teacher attention, confidence flags, delivery gates, Whisper
  residue, and the Voice Lab lies (HQ-as-document, omitted
  `vocabulary=programming`, live overlay paired with last_session.wav).
  Voice Lab three-judge emits those findings. WER stays a footnote of
  proposal agreement, not accuracy.

- **Layer 1 applies aligned same-utterance wording.** When live Apple and
  the Whisper window share most words, Layer 1 now substitutes those
  spans instead of discarding the repair at the 50% change cap. Unrelated
  dumps and pause-tail inserts still skip.
- **Layer 1 Whisper windows join about five Apple segments.** Short
  fragments wait for a sentence-sized window (or a pause) before the
  background swap, instead of each breath becoming its own failed
  repair.
- **Cloud STT names the programming domain.** Loopback and Libraxis file
  and live requests send `vocabulary=programming`. Official OpenAI file
  audio omits the field. The client does not classify audio to pick a
  dictionary. Overlay Format is not that compare — HQ is Whisper file vs
  raw.
- **Dev-power corner mark.** A keyed local install paints a small
  “You use dev power mode” caption in the bottom-right of overlay, Agent
  chat, and Settings. Production DMGs stay unmarked.

### Candidate closure and next steps before public `v0.14.1`

Candidate `3deadbdf` has completed the local source and distribution gates:
`make check`, `make verify`, `make test-swift`, `cargo audit`, public-tree and
history privacy review, Developer ID signing, Apple notarization, stapling, and
`verify-dmg`. The accepted slim artifact is
`Codescribe_0.14.1-20260822-3deadbdf8.dmg`; this is still not a GitHub Release.

- Keep the competing PR #82 acoustic ledger out of this release candidate.
  After release, port its occurrence/observation/receipt model only through a
  dedicated cut with the five-`Iwo` conservation fixture and left-, right-,
  and multi-owner overlap falsifiers. Shared contract ancestry is not runtime
  integration.
- Close or explicitly retain the small deferred set: two missing
  `TAIL_PATCH_APPLY_REFUSED` branch tests, a host probe for Swift-to-Rust task
  cancellation, a user-visible hotkey/TCC recovery notice, and an Agent Bridge
  manifest cache only if measured Settings latency justifies it. Silero fusion
  stays diagnostic and OFF until its enclosing-range semantics pass live A/B.
- When the Transcript Bus is idle, install the exact stapled `.app` from that
  DMG and run the installed-app microphone/delivery smoke plus the available
  host corpus/acceptance probes. Packaging proof is not installed-runtime proof.
- Keep the functional OAuth client registration as a reviewed public
  identifier unless it is replaced atomically; never treat it as a leaked
  session token and silently break sign-in.
- Publish the tag, appcast, and GitHub Release only after explicit operator
  approval and the installed-app smoke. Until then `v0.13.3` remains Latest.

## [0.14.1] - 2026-08-18

> Patch: everyday-stable 0.14.x. Same slim public SKU as 0.14.0, plus the two
> Settings/auth probes that were still lying on a daily machine, and one
> command that installs the notarized .app instead of re-signing it. This was a
> source/daily-build milestone, not a published GitHub Release.

### Fixed

- **STT Test is a file probe.** Settings Test no longer POSTs to a live
  socket. Known live sockets map to `/v1/audio/transcriptions`.
- **ChatGPT sign-in no longer requires Responses write.** OAuth persists
  identity after exchange. `api.responses.write` stays a lane Test, so
  Codex public tokens can sign in.
- **STT remapper test names loopback explicitly** so `make check` Semgrep
  does not treat a templated live-socket URL as an open WebSocket.
- **Overlay copy stays evidence-only in the quality-chain test.** Isolated
  `make verify` no longer greened that path by reading a leftover host
  lexicon. Voice Lab finalize is still the teach gesture.

### Changed

- **`make release-stable`** is the everyday cut: slim sign + notarize +
  `verify-dmg`, then install that stapled Developer ID `.app` to
  `/Applications` without re-signing. `make install-app` remains the
  local-release path.
- **`make release-full` is fail-closed.** Whisper embed no longer falls
  back to a slim dylib when the HF snapshot is weights-only. It uses the
  composed `~/.codescribe/models` tree from `make download-model`.
- `SITE_VERSION` stays `0.13.3` until a published GitHub release.

## [0.14.0] - 2026-08-17

> Minor: developer Lab surface, Dictionary helper file-pass, bus word pins,
> and a 30-minute Whisper idle. Production DMG still has no Lab menu. This was
> a source/daily-build milestone; no `v0.14.0` tag or GitHub Release exists.

### Added

- **One Transcript Bus and one delivery throne.** The presentation reducer
  became transcript authority for overlay, paste, history, Agent capture, and
  diagnostic followers. Delivery follows explicit operator intent rather than
  whichever application happens to own OS focus.
- **PCM-clock word pins and energy evidence.** Transcript spans carry their
  capture clock and energy so later observers can prove which audio they are
  talking about instead of matching only strings.

- **Developer Lab on a keyed local install.** A public `git clone && make`
  stays Lab-off. Production DMG refuses the bit.
- **Lab mode overlay-off.** Developer veto hides the daily HUD without
  flipping the tray "Transcription Overlay" toggle. Leftover UserDefaults
  cannot hide overlay on a production bundle.
- **Dictionary helper Retranscribe.** Follows Settings `asr_mode`:
  `local_power` → `hq:` candle file pass, `cloud` → `cloud:` file pass,
  `apple_only` disabled. Missing archive refuses — never `last_session.wav`.
- **Voice Lab on the website** (`/voice/lab`). Teacher + Seal Atlas as a
  Codescribe module, not a sidecar: same `teach()` triangle as
  `codescribe-teacher`, idle until Run; Atlas HTML loads only on demand.
- **Overlay stays the canvas.** Assistive hold/toggle stays on the live
  overlay (composer mic is the only Agent-owned capture). Action row whispers
  at rest. Retranscribe runs Full HQ / Cloud on `last_session.wav`. Forest
  glass drinks the desktop; the panel stays non-key until you click FINAL.

### Changed

- **Release signing preserves the user's Keychain domain.** The release lane
  snapshots/restores the exact search list and default keychain, never borrows
  a temporary build keychain as the user's lasting default, and diagnoses
  stale/deleted keychain paths before signing.
- **Cloud and local live observations are explicit lanes.** Apple remains the
  instant canvas; local or provider Layer 1 can contribute bounded evidence,
  while file Retranscribe remains a separate operator action.

- **Whisper idle is 30 minutes after the last finished decode**, not 60
  seconds from load. The running process only picks this up after
  `install-app` + relaunch.
- **Settings matches the live STT contract.** Dictation owns the ASR mode
  picker (`apple_only` / `local_power` / `cloud`) and writes
  `CODESCRIBE_ASR_MODE` plus explicit Cloud consent. Final pass is no longer
  an engine control. Active STT is the last serving take (`local_apple` →
  Apple). `STT_ENDPOINT` is the live WSS socket on Dictation. Retranscribe
  toasts the real error, including a missing `last_session.wav`.
- **Quality HTML is Seal Atlas.** `codescribe-corpus` writes
  `quality/seal-atlas.{profile}.html` as the report (handshake in
  `docs/quality-reports/CONTRACT.md`). Qube scores move to
  `quality/qube.{profile}.html` and stay a footnote. Gold take 01 remains
  `docs/quality-reports/seal-atlas.take01.html`.

## [0.13.3] - 2026-08-13

> The agent-stability and STT-truth-layer wave: one dictation pipeline with an
> editable transcript as the source of truth, a hardened agent substrate
> (native tools, workspace-roots sandbox, permission gateway), licensing (CSK1),
> Sparkle 2 signed updates, consent-gated analytics, and a fail-closed release
> lane. Rolls up PR #65 (operator feedback wave 9) and PR #68, plus the
> tail-patch wave that made the live Whisper correction lane actually deliver.

### Added

- **Unified dictation pipeline** (#65) — hold-to-dictate and toggle modes share
  one capture-to-editable-transcript path; any user edit to the transcript
  cancels assistive auto-send, and delivery goes through a deferred-insert slot
  with an exact-target paste guard and a visible clipboard fallback instead of
  writing the clipboard immediately.
- **Native agent substrate** — `read_file`/`list_directory`/`search_files`/
  `write_file`/`apply_patch`/`move_path` as native tools bounded by persisted
  workspace roots (canonicalized, symlink-aware, fail-closed on empty roots),
  so the agent works without the IntelliJ connector; oversized tool output
  spills to disk instead of flooding the thread.
- **Agent chat surface** — durable FIFO turn queue with shell-first lazy
  bootstrap, recoverable sidebar with queued-message rows, queued messages are
  editable and recallable, reasoning summaries are exposed, rich-formatted text
  is selectable, and the arbitrary 25-iteration agent loop cap became an
  explicit loop guard.
- **Licensing (CSK1)** — Ed25519 offline-tolerant license validation in core,
  Keychain-backed storage with a Settings UI, a soft gate on the paid Agentic
  lane (Basic stays free), and a fail-closed production key contract at build
  time.
- **Sparkle 2 signed updates** — in-app updates with a signed-appcast pipeline;
  release automation injects the Sparkle key and publishes a single-variant
  appcast.
- **Consented funnel analytics** (default **off**) — a single activation ping
  gated on explicit opt-in; the endpoint ships empty.
- **Settings capability matrix** — one surface listing every agent tool with
  origin, risk class, and the effective allow/ask/deny resolution from the
  permission gateway.
- **Site trust pages** — privacy/security/imprint pages with footer and in-app
  links.

### Changed

- **Whisper residency is bounded and observable** — the normal idle-weight TTL
  is now 60 seconds (one minute), while `CODESCRIBE_WHISPER_IDLE_UNLOAD_SECS=0`
  remains the explicit power-user keep-warm override. INFO lifecycle events now
  expose the effective TTL plus load/unload/reclaim counts and durations without
  logging audio or transcript content. Host `vmmap` reclaim remains a release
  acceptance measurement, not a unit-test claim.
- **Engine warnings are classed** — only `transcription_failed` reaches the UI
  as a user-terminal error; routine quality receipts (overlap normalization,
  under-commit, VAD degradation, backpressure) are log-only. Guarded by
  `warning_is_user_terminal` in the pipeline contracts and a bridge-side test.
- **Assistive capture ownership** — assistive capture and agent-window controls
  unified under one owner; the capture contract is documented in `AGENTS.md`.
- **Hold dictation is always raw** (#65) — the detector-level force-AI chord on
  hold (Ctrl+Option) was removed with the unified pipeline: a plain hold now
  pastes the raw transcript regardless of the Auto-Format toggle. AI formatting
  lives in toggle sessions, the double-Option force chord, and the assistive
  lanes. Previously this change shipped undocumented, so Ctrl+Option hold users
  saw an unexplained drop in delivered-text formatting.
- **Release lane is fail-closed** — DMG payload verification gate in the
  release workflow (a DMG missing its model payload aborts the release),
  single version truth across Cargo/site/appcast, 404-proof Pages deploys, and
  a secrets runbook.

### Fixed

- **Live Whisper tail patches finally land** — the correction lane compared
  tokens character-for-character, so the Apple+lexicon canvas (casing,
  punctuation) never matched Whisper's bare lowercase and every healthy
  sentence read as wholesale divergence (a month of 116 counted, 0 applied
  corrections). Tokens now align on words via a casefolded, edge-punctuation-
  stripped key (diacritics stay significant); matched tokens keep the canvas
  casing and substitutions carry the canvas trailing punctuation. A
  substitution-shaped small-edit floor (≤3 tokens) stops the relative
  change-ratio gate from starving short utterances. Measured after the fix:
  147 applied / 99 skipped across 12 sessions in one night.
- **Tail-patch lane is observable per session** — every finalisation logs a
  `tail_patch_session_receipt applied=X skipped=Y` INFO row, and a session
  that rejected every patch (≥3 skips, 0 applied) raises a
  `tail_patch_lane_starved` WARN instead of dying silently.
- **Quality receipts no longer kill the dictation UI** — a routine engine
  warning during recording used to paint "Dictation stopped", reset the UI
  without stopping the engine, and leave an orphaned live microphone stream
  (hot mic at tray Idle). Receipts stay off the error channel, and the error
  handler now always stops the recorder before reporting failure.
- **Explicit To Agent delivers even after the session context expires** — the
  runtime thread is re-created instead of dropping the user's dictated turn.
- **Overlay Insert no longer pastes back into Codescribe itself** — the overlay
  is a non-activating panel that can hold the caret (editable FINAL) while
  another app stays frontmost, so the synthetic Cmd+V followed OUR key window
  and the transcript landed in the overlay instead of the target (reported
  live against alacritty). The Insert action now runs a caret-truth guard: when
  a Codescribe text view is first responder, it degrades to copying the tagged
  transcript (`<codescribe mode="dictation" ...>`) to the clipboard and says so
  in a toast. A second, controller-side guard degrades the same way when the
  paste target never took focus back (activation failure / Automation TCC
  denial) instead of pasting blind, and the bridge now reports the honest
  delivery outcome (`Pasted` / `CopiedToClipboard`) to the UI.
- **Dictionary corrections read raw STT truth again** — the corrections view
  compares against the raw transcript instead of post-formatting output, so the
  lexicon learns from what the engine actually heard.
- **Unbound-key sentinel no longer reads as Fn** (#66) — an unset hotkey could
  match the Fn detector and trigger recording.
- **Legacy sessions render without window collapse** — old thread payloads
  hydrate into the chat window instead of collapsing it.
- **Oversized bubbles leave the selection overlay** — very large messages no
  longer trap the text-selection layer.
- **CI compiles again on self-hosted runners** — the Rust workflow put the
  actual rustup toolchain bin on `PATH` instead of a proxy-less `CARGO_HOME`,
  so Clippy + Tests prove the workspace for real.

### Security

- **Secret-path approval escalation** — a read-level Allow (default or
  operator rule) no longer silently covers credential-bearing paths: `.env*`,
  `mcp.json` (and backups), `tool_grants.json`, key material (`.pem`, `.p12`,
  `id_rsa*`, keychain DBs) and `~/.ssh`/`~/.aws`-style directories now always
  raise an approval card showing the exact path.
- **`mcp.json` written `0o600`** — the Settings MCP store now creates its
  atomic-write temp file owner-only before any byte lands (parity with the
  secret-migration writer), and a mutation tightens a pre-existing
  world-readable config.
- **Terminal policy fail-closed** — shell control/expansion operators blocked,
  interpreters and command launchers denylisted, relative and `~` argv path
  tokens sanitized and root-checked (review P1-05).

## [0.13.0] - 2026-07-19

> Voice→agent delivery stabilization (assistive history continuity, AI titles
> for voice threads, one delivery gateway), overlay reform with reversible
> formatting levels, the agent-surface wave (summon, stop, cancel), a Settings
> information-architecture reorganization, and release hygiene.

### Fixed — voice→agent delivery (night shift 2026-07-19)

- **Assistive conversations no longer lose history between turns** (`e0f2a3a`) — the agent runtime used to drop its thread identity and in-memory history whenever it recovered from a degraded state, so the next voice turn silently started a brand-new session (`messages=1` on the wire) and the previous exchange was orphaned. Thread identity now lives above the runtime, and recovery rehydrates persisted history back into the session (explicit `rehydrated` / `rehydrate_empty` / `rehydrate_failed` logs) instead of minting a fresh thread.
- **Voice threads now get AI-generated titles** (`75d986c`) — first-turn title generation used to fire only for composer-typed messages; dictated threads fell back to a raw text slug (visibly broken for prompts starting with boilerplate). The same out-of-band stateless title coordinator now serves both sources with identical race/cancellation semantics, and never re-sends the conversation itself.
- **Thread rail bucketing symptom** ("today 23:59" listed under _Older_) resolved by the identity fix above — turns land in the thread the rail is watching, so `updated_at` refreshes correctly. The section calculator itself was verified correct and left untouched.

### Changed — architecture and Settings IA

- **One canonical thread-delivery gateway** (`a59c466`) — voice and composer persistence were two independent implementations (duplicate upsert/title/summary/timestamp logic in the app controller and the FFI bridge). They are now a single `ThreadDeliveryGateway` in core returning a measured delivery receipt; ~400 lines of duplicated logic removed, custom-vs-generated title semantics and cancellation behavior preserved under tests.
- **Settings tabs reorganized around clear ownership** (`49f2bdc`) — **Dictation** (formerly Engine: STT engine, layered transcription, preview timing moved in from Voice Lab, hands-free silence moved in from Audio) · **Audio** (input hardware and sound feedback only) · **Dictionary** (formerly Voice Lab: the text lexicon — recent corrections and learned rules, no audio/timing settings) · **Providers** (LLM lanes, API keys, agent status, MCP, workspace roots). Settings keys on disk are unchanged — relocated controls read and write the same `settings.json` entries as before.

### Added — overlay reform and agent surface (2026-07-18 wave)

- **Formatting levels as runtime truth** (`ef50b28`) — Off → Correction → Smart → Max with per-level prompts editable in Settings → Prompts.
- **Overlay controls** (`241c549`) — durable Auto Paste toggle, one-shot Format menu, and an explicit **To Agent** action in the transcription overlay.
- **Reversible formatting** (`9552c13`) — one-slot exact-bytes **Revert** with a 5-second re-arm window; quality learning is evidence-only on Smart/Max.
- **Tray parity** (`65bd4f4`, `0755522`) — Auto Paste and cycling Auto Format directly in the tray menu, reading and writing persisted settings truth.
- **Agent summon** (`79f48cb`) — a global hotkey summons the idle agent window.
- **Composer stop + safe voice cancel** (`21e6214`, `f743cf3`) — active agent responses can be stopped mid-stream; voice-assistive turns cancel without corrupting the session.
- **First-turn AI thread titles, composer path** (`d7aba0e`, `4118784`) — stateless generation contract plus orchestration after the first exchange.
- **Exactly-once auto-paste** (`b63809f`) — delivery hardened with fence-window duplicate suppression.
- **Livelier waveform meter** (`662ad1f`) — tighter dB window (−55…−25 dBFS) with a perceptual response curve, so ordinary speech visibly moves the bars.
- Astro site transplanted into the working branch; legacy landing retired (`b4bbfe5`).

### Added

- **API key liveness probe in Settings → Keys** (PR #50) — per-key **Test** button runs a background probe and shows a result chip (`Key OK` / `Invalid key` / `No credits (check billing)` / `Network error` / `Not set` / `Unsupported`). LLM keys are probed with a minimal generation request rather than an auth-only endpoint, so exhausted billing (`insufficient_quota`) is distinguished from an invalid key.
- **Guided MCP onboarding + reset app data** (PR #52) — fresh installs with no `mcp.json` now get a short explainer with **Set up MCP servers** (deep-links into Settings → Engine) and **Skip for now**, instead of a dead-end wall; Settings → Engine gains a danger-zone **Reset app data…** action with a two-step destructive confirmation and an opt-in checkbox to also remove API keys from the Keychain.

### Changed

- **Public release hygiene** — release packaging, repository metadata, and public-facing docs aligned; `v0.12.3` shipped as a notarized DMG on GitHub Releases (2026-07-18) with the site install page pointing at `releases/latest`.
- **Dual DMG release variants** — release automation now builds a standard notarized DMG with embedded Silero + embedder and runtime Whisper cache/download, plus a `_full` notarized DMG with Whisper embedded.
- **Memory footprint** — idle RAM cut from ~5 GB (peak ~10 GB) to ~0.8 GB. The Whisper and MiniLM embedder models now unload from GPU/host memory after a period of inactivity and reload transparently on next use (`CODESCRIBE_WHISPER_IDLE_UNLOAD_SECS`, `CODESCRIBE_EMBEDDER_IDLE_UNLOAD_SECS`, default 300s, 0 disables).

### Fixed

- **Legacy fallback threads persisted on AI failure** (PR #51) — when the AI runtime is unavailable, the legacy assistive fallback no longer persists a conversation thread for `Failed`/`Skipped` attempts (previously created repeated "AI Failed" junk threads cluttering the history rail); `Applied`/`AiNoop` outcomes are still persisted as before.
- **MCP setup prompt never appeared** (PR #53) — `probe_mcp_status` now reports a `configured` flag so onboarding can tell "no `mcp.json`" apart from "servers configured," fixing the guided MCP setup prompt from PR #52 that was dead code because the row-count check was always true.
- **MCP setup deep-link did nothing** (PR #54) — the onboarding "Set up MCP servers" action now opens Settings via the SwiftUI `openSettings` environment action instead of a dead AppKit `showSettingsWindow:` selector that has no responder in this accessory (LSUIElement) app.
- **Silero VAD reload leak** — the Silero ONNX session is now compiled once and shared process-wide instead of being rebuilt per recording (which leaked native ORT memory over long sessions).
- **Allocator retention** — freed transient buffers are returned to the OS after each recording (`malloc_zone_pressure_relief` on macOS) instead of inflating the resident footprint across a session.

## [0.12.3] - 2026-07-16

> Audit-close patch line for lane-truth configuration, Settings parity, and the assistive/chat render contract.

### Added

- **U1 canonical lane-truth snapshot** (`860e490`) — `LaneTruthSnapshot` is exposed over UniFFI as the single source of provider/endpoint/model/credential truth; the duplicate Swift-side resolver (hardcoded model ids) was removed.
- **U3 Composer Cmd+V** (`fb9f2ff`, `31a64c3`) — pasting into the agent composer now stages Finder images, screenshots, and text as attachments (pure `pasteDisposition` routing, window/focus-scoped NSEvent monitor).
- **U4 Settings truth surface** (`bbfb72f`) — the rail no longer renders inert fake buttons, the footer computes `healthy/degraded/offline/unknown` from live signals (with a jump to the failing section), and User became a real local-first panel.
- **U5 chat stream cost cut + Latest pill** (`d2b73e1`) — per-delta-tick Markdown re-parse eliminated (measured 4555 µs → 0.1 µs per tick on a 20k stream), scroll signature 137 µs → 2.3 µs, plus a floating "↓ Latest" pill and a per-bubble raw↔rich toggle. Streaming and final bubbles share the same **raw-default** render policy (C2b).
- **U7 Voice Lab on the quality loop** (`2f7f920`) — live recent overlay corrections and custom-lexicon entries (read via new bridge surfaces, never raw file reads from Swift) plus preview-timing presets (Smooth 1038/10.6/5/8.0 as recommended default, Snappy, Relaxed, Off, Custom with tolerant detection).
- **U8 Audio panel** (`1d6c386`) — live input-device enumeration with honest runtime resolution (saved wish vs. live device shown explicitly), silence/feedback controls mapped only to keys the runtime consumes, dedicated unset-based reset; the rail has no `comingSoon` placeholders left.
- **D4 ThreadRail sections and metadata** (`0709f4b`) — Today/Yesterday/This week/Older grouping (search filters first, then grouping) and a nil-safe `relative time · model · tokens` meta line; the thread index gained the needed fields additively via a versioned rebuild.
- **D6 overlay Paste + failure marker** (`c207ac9`) — the formatted overlay gained a [Paste] action that delivers the user-edited text to the previous app through the single controller delivery path (tagging included), and formatting failures set a discrete state marker while copy/paste/send keep clean text.
- **U12 recoverable reset safety** (`5ea8502`) — full app-data reset moved to **User → Danger zone**, requires typing `RESET`, previews the affected recordings/threads/bytes, moves data to **Trash**, and writes an external append-only audit log. MCP recovery is now a separate **Clear MCP configuration…** action that moves only `mcp.json` to Trash.

### Changed

- **U2 optional-override mutation contract** (`43e50ad`) — single and batch settings writes share one `apply_optional_override` helper, so batch saves can no longer persist `Some("")` and silently blank promoted lane keys; reset means unset.
- **U10 lane-truth documentation rebuilt** (`2df8493`) — `docs/lane-truth.md` (lanes, precedence, key-optional locals, reset=unset, endpoint normalization, probe vs. agent-gate diagnostics), `docs/ENV_REGISTRY.toml` lane coverage, secret-safe examples across docs, and this 0.12.3 changelog entry.
- **U16 env templates = registry truth** (`7666d94`) — `.env.example` and `.env.debug.example` now mirror `docs/ENV_REGISTRY.toml` exactly (183 keys, commented, grouped, `<your-key>` placeholders only); template-only ghost keys were removed and live keys missing from the registry were added.
- **U13 Settings rail labels + layout** (`6a00398`, `5415e7e`) — rail labels now read **Hotkeys** and **Providers** (user-facing strings only; internal identifiers unchanged), and the navigation stack is flush-top instead of floating in unused vertical space.
- **Overlay CloseDot** (`5415e7e`) — the orange wordmark dot is now a dedicated close control with a traffic-light hover state, the existing close path, and an accessible label; the shared decorative wordmark remains non-interactive elsewhere.

### Fixed

- **U14 MCP resilience — SIGPIPE root cause** (`a35a64b`) — a dead-at-exec MCP server could kill the whole app silently: writing `shutdown` to the dead child's stdin raised SIGPIPE, which is ignored in Rust binaries but fatal (and unreported by ReportCrash) inside the Swift-hosted dylib. Fixed with per-fd `F_SETNOSIGPIPE`, a `try_wait` guard before farewell writes, a dedicated 5 s `initialize` timeout, and parallel per-server discovery isolation; a falsification test reproduces the death (signal 13) without the fix.
- **U15 tray toggle truth** (`c98201c`) — after writing `transcription_overlay_enabled`, the tray re-reads the bridge/settings source of truth so its On/Off label cannot remain on an optimistic stale value.
- **U15 OpenAI restored-image guard** (`5f49f56`) — byte-less `tool_result` images now warn-skip instead of serializing an empty data URI or image reference.
- **U11 model-discovery cancellation** (`66e123f`) — a new discovery generation now aborts the previous in-flight HTTP fetch per provider (proven by an `expect(0)` mock: the cancelled request never reaches the wire) and a stale generation can no longer overwrite the cache.
- **D8 Anthropic image-asset parity** (`41c14de`) — tool-result images restored with `data_omitted` warn-skip instead of silently serializing (with a text fallback keeping the block valid); ImageAsset bytes load from disk at request time only, matching the OpenAI provider contract.
- **U6 quality-chain proof** (`ad4b06d`, tests only) — a hermetic end-to-end test proves the operator promise at engine level: an overlay edit becomes a `QualityRecord`, a lexicon candidate, a custom-lexicon commit, and a corrected next transcript.
- **D-01 hands-off toggle ADR annotation** — `HOTKEYS_CONTRACT.md` records that commit `37f137e` reverted the 2026-05-28 force-RAW toggle decision and restored Settings-driven default routing when no explicit hotkey override exists.

## [0.12.2] - 2026-06-22

> Public-readiness patch line for the assistive/dictation stack. This release keeps the `0.12.x` product shape but hardens the user-visible paths that made private builds feel finished while public releases lagged behind.

### Added

- **Tray startup readiness** — the tray now surfaces startup readiness instead of silently appearing idle while core runtime checks are still settling.
- **Pending follow-up preservation** — voice follow-ups survive finalization instead of being dropped as the recording state clears.

### Changed

- **Voice chat drawer I/O** — card disk operations moved off the main thread to reduce AppKit stalls in the assistant drawer.
- **Onboarding focus behavior** — onboarding stays visible without relying on always-on-top window behavior, and it refreshes when permission state drifts.

### Fixed

- **Assistive message duplication** — the first assistant message renders once instead of double-sending or double-rendering.
- **Raw recording final-pass truth** — raw stops require the correct final-pass behavior instead of silently mixing paths.
- **Dictation lexicon** — preserves Loctree/Vibecrafted vocabulary during dictation cleanup.
- **Settings shortcut copy** — removed fake shortcut customization affordances that did not map to runtime behavior.

## [0.12.1] - 2026-06-13

> Patch release for the editable overlay and assistive transcript handoff.

### Added

- **Editable dictation overlay output** — overlay results can be edited before downstream actions.
- **Audio archive as m4a blobs** — recordings can be retained in a smaller archive format.
- **Native `transcribe_audio` agent tool** — assistant tooling can transcribe an audio file through the same core STT path.

### Fixed

- **Toggle-to-voice-chat handoff** — finalized utterances append into the voice chat session instead of losing most of the spoken session.
- **Overlay button routing** — each overlay action maps to its own command path.
- **Drawer/settings layout clipping** — drawer rows and settings sections were tightened to avoid clipped content.

## [0.12.0] - 2026-06-12

> Minor release for public-source licensing, MCP bridge work, and the modern assistive UI surface.

### Added

- **Stdio MCP tool bridge** — Codescribe can load configured MCP tools and report MCP status honestly.
- **Thread search agent tool** — assistant tooling can search saved thread history.
- **Creator taxonomy shell and preview timing presets** — settings gained richer controls for creator workflows and live-preview cadence.

### Changed

- **License** — relicensed the public codescribe release surface from Apache-2.0 to FSL-1.1-ALv2 to support public availability while protecting against commercial repackaging; each version converts to Apache-2.0 after 2 years.
- **Voice chat UI** — modernized drawer rows, preserved raw markdown bubbles by default, and reduced streaming render cost.
- **UI module shape** — decomposed large settings, voice chat, onboarding, overlay, pipeline, hotkey, and shared-helper surfaces into responsibility modules.

### Fixed

- **Screenshot/asset safety** — agent screenshots are stored as bounded image assets instead of oversized inline payloads.
- **Overlay editability** — format results remain editable and pasteable through the overlay action contract.

## [0.11.2] - 2026-05-28

> Stabilization line for the hands-off transcript path and assistive runtime.

### Added

- **Thermal STT governor** — local transcription can back off under thermal pressure.
- **Build hash telemetry** — About/version surfaces include a short build hash for support and release diagnosis.

### Fixed

- **Hands-off continuous session** — toggle dictation is one continuous session: append utterances, retain audio, and send one assistant message.
- **Toggle-stop watchdog** — added protection against stuck toggle-stop states.
- **Chat overlay input stability** — restored interactive overlay behavior after floating-window focus regressions.
- **Agent stream and SSE robustness** — improved event parsing, retry behavior, and chain reset diagnostics.

## [0.10.0] - 2026-05-06

> Minor release. Embedded VAD contract hardened (zero-IO production path), legacy path-based VAD API hidden, several deprecated transcription/quality surfaces removed. Includes onboarding TOCTOU fix and AppKit overlay teardown contract completion.

### Breaking changes

- **Removed deprecated transcription helpers** — `transcribe_long`, `transcribe_long_with_language`, and the `transcribe_file(&Path, Option<&str>) -> Result<String>` shape are gone. Callers must migrate to the typed `TranscriptionVerdict` surface.
- **Removed `pub const DEFAULT_MODEL` from `core/stt/whisper/singleton.rs`** — re-exported from `core::config::models` instead. Update imports accordingly.
- **Removed `QualityLoopConfig`, `QualityDaemonState`, and `mark_daemon_unavailable`** from the quality public surface. Replaced by the `qube_lifecycle` subsystem.
- **Renamed quality daemon state type** — `read_daemon_state` and `write_daemon_state` now return `QubeDaemonState` instead of `QualityDaemonState`.
- **Hidden legacy path-based VAD loaders** — `SileroVad::new(&Path, ...)` and `AccumulatingVad::with_config(&Path, ...)` are now `#[doc(hidden)]`. Embedded path is canonical via `AccumulatingVad::new(sample_rate)`. The path-based shape is retained only for dev/test overrides.

### Added

- **Embedded Silero VAD as production default** — `RecorderVad` now goes through `AccumulatingVad::new(sample_rate)` (embedded blob via `commit_from_memory`), eliminating the disk-path fallthrough that disabled auto-silence on fresh machines. Regression-locked by new unit test `embedded_vad_loads_without_disk_file`.
- **`TranscriptionVerdict` typed truth surface** — replaces ad-hoc `Result<String>` shape across the transcription boundary; carries confidence flags and adjudication state explicitly.
- **`qube_lifecycle` subsystem** — supersedes the removed `QualityLoopConfig`/`QualityDaemonState` surface with a coherent state machine for daemon lifecycle (start/stop/health probes).

### Fixed

- **TOCTOU lock in onboarding** — replaced check-then-create file lock with `flock(2)` to prevent racing first-run setups across simultaneously launched codescribe instances.
- **NSGlassEffectView retain balance** — UI overlay now autoreleases the glass effect view to balance its explicit retain on construction; prevents a steady leak of glass overlays under heavy use on macOS 26+.
- **ObjC release contract on overlay teardown** — completed the `release` pairing for all overlay subviews so teardown does not leak under ARC-incompatible call paths.

## [v0.9.2] – 2026-04-18

> Patch release. Big-ticket items (typed transcription flags, toggle final-pass adjudication, short-text formatting truth guard) hardened from `0.9.1`. L2 config loader rewrite landed in `0.9.2`; the follow-up parity work in `0.9.3` certifies the already-green loader tests and corrects the shipped changelog narrative.

### Added

- **Typed transcription flags + toggle adjudication** ([091dd67](https://github.com/vetcoders/codescribe/commit/091dd67)) — `TranscriptionConfidenceFlag` enum extended; `Vec<String>` confidence flags converted to typed `Vec<TranscriptionConfidenceFlag>` across `RecordingTruthVerdict` boundary. Toggle mode now adjudicates session truth via the same final-pass pipeline as hold mode (no more 80% speech loss in long toggle sessions). Closes Marbles_truth_plan **L9** + research **Q10/LIE A/Q7**.
- **`final-pass` env toggle for runtime experimentation** ([42a09e7](https://github.com/vetcoders/codescribe/commit/42a09e7)) — `CODESCRIBE_LOCAL_STT_FINAL_PASS=0|1` (default `1`) lets ops disable the saved-WAV adjudicator without rebuild. `Vec::contains` cleanup on flag iteration.
- **Centralized env handling + embedded-Whisper documentation** ([fb30db2](https://github.com/vetcoders/codescribe/commit/fb30db2)) — env-var loading consolidated in one path; README + `.env.example` updated to declare embedded-first Whisper as canonical and `CODESCRIBE_NO_EMBED=1` as opt-out.

### Changed

- **Config loader rewrite** ([0a9bd99](https://github.com/vetcoders/codescribe/commit/0a9bd99)) — `core/config/{loader,migrate,mod}.rs` substantively refactored to enforce priority `settings.json > promoted env > defaults`. Lays infrastructure for upcoming Settings Creator. **Test parity** (verified `0.9.3`): both `test_load_prefers_settings_json_over_promoted_env_file_values` and `test_runtime_env_does_not_persist_into_settings_during_migration` pass on this commit. The L1 marble that flagged them was already converged by `0a9bd99` (inject_file_env_for_runtime skips promoted keys) and `43d67d1` (migrate_if_needed early-returns when `.env` snapshot is absent or empty); the CHANGELOG-as-shipped lagged the actual fix state. Functional impact: none.
- **Sort + collapsible match hygiene** (clippy) — `sort_by(|a,b| b.x.cmp(&a.x))` → `sort_by_key(|b| std::cmp::Reverse(b.x))` across `core/agent/thread_index.rs`, `core/quality/qube_daemon.rs`, `app/ui/shared/helpers.rs`, `app/ui/voice_chat/api.rs`. Collapsible `match` → guard pattern in `core/agent/thread_index.rs`, `app/controller/helpers.rs`, `app/ui/voice_chat/api.rs`. Zero behavior change, idiomatic Rust 2024.

### Fixed

- **Short-text formatting truth guard** ([ab9a9c6](https://github.com/vetcoders/codescribe/commit/ab9a9c6) — L1 marble) — non-assistive AI formatting now hard-skips only inputs `<10` chars; `AiNoop` detection narrowed to whitespace-only echoes. Punctuation and capitalization changes are preserved as legitimate formatting work. Short `FormattedTranscript` outputs in the 10–23 char band re-entered the controller quality gate (previously bypassed). Closes regression in `e2e_prompts_and_history`.

### Internal

- **Marbles convergence loops** — L1 codex marble closed `0.9.2` short-text quality gate gap. Config loader parity is now certified green; `0.9.3` closes the documentation lag and adds defense-in-depth regression coverage.
- **Build pipeline parity** — `release-codescribe` (embedded models) + `release-qube` (`CODESCRIBE_NO_EMBED=1`, isolated `target-noembed/`) split preserved from `0.9.1`. DMG slim ~1.3 GB (vs `0.9.0` legacy ~3.7 GB).

## [v0.9.1] – 2026-04-16

> Patch release. **Critical Silero VAD fix for fresh-machine deployments** + DMG size optimization via build-pipeline split.

### Fixed

- **Silero VAD embedded path** ([8b0e278](https://github.com/vetcoders/codescribe/commit/8b0e278)) — Silero ONNX model was embedded in the binary via `include_bytes!`, but runtime called `Session::commit_from_file(path)` against `~/.codescribe/models/silero_vad.onnx` which doesn't exist on fresh machines. Result: every recording on freshly-installed `0.9.0` DMG returned `vad_no_speech_detected`, regardless of audio content. Fix: new `SileroVad::new_embedded(config)` and `AccumulatingVad::with_config_embedded` use `Session::builder().commit_from_memory(embedded::MODEL)` (ort 2.0.0-rc.11 API). `core/audio/chunker.rs::init_silero_vad` rewired to embedded path; legacy `SileroVad::new(model_path, ...)` kept as dev/test override only. Verified empirically against a real-device `Sesja 1` recording (53-char Polish transcript with 57% speech detected vs prior 0% speech under `0.9.0`).

### Changed

- **Slim DMG via build-pipeline split** — `Makefile` target `release` split into `release-codescribe` (embedded Whisper + MiniLM + Silero) and `release-qube` (`CODESCRIBE_NO_EMBED=1`, isolated `target-noembed/` directory). `qube-daemon` and `qube-report` binaries shrank from ~1.3 GB each (each had its own `include_bytes!()` baked-in models — Cargo doesn't deduplicate `__DATA` segments across workspace binaries) to **24 MB each**, resolving runtime models from HF cache instead. Bundle dropped from **4.0 GB → 1.4 GB**, signed+notarized DMG from **3.7 GB → 1.2 GB** (~67% reduction). `qube-*` binaries continue to function as vetcoders-internal CLI tools without per-binary model embedding overhead.
- **`.gitignore`** — added `target-noembed/` (build-pipeline-split workspace artifact directory).

### Internal

- **Notarytool credentials profile** documented — `xcrun notarytool store-credentials VSNotary --apple-id ... --team-id MW223P3NPX --password ...` is the required one-time setup for signed DMG release pipeline.

## [v0.9.0] – 2026-04-16 (PR #26 — `feat/the-intents-engine`)

> Version bumped from `0.8.1` → `0.9.0` to truthfully signal the breaking changes below (SemVer pre-1.0 minor bump). Release tag remains on this PR.

### Breaking

- **CLI binaries renamed** – `codescribe-quality` → `qube-report`, `codescribe-loop` → `qube-daemon`. External launchd plists, cron entries, and shell scripts must be updated. Install targets (`make install`, `make bundle`) now ship the renamed binaries.
- **Public API removals in `codescribe-core`** – `stt::whisper::singleton::transcribe_file(path, language) -> Result<String>` was removed outright. `pub const DEFAULT_MODEL` is preserved as a re-export from `config::models`. Callers migrate to `stt::whisper::singleton::transcribe_file_verdict(path, language, FileTranscriptionOptions)` returning `TranscriptionVerdict`.
- **Quality daemon state type** – `QualityDaemonState` renamed to `QubeDaemonState` across the public surface.

### Added

- **Truth-surface adjudication** – New `RecordingTruthVerdict`, `RecordingTranscriptSource`, `RecordingFallbackClass`, `FinalPassVerdict`, `VadVerdict` structs replace silent degradation with explicit verdicts. Controller and overlay now render truth flags (`truth_review_trigger`, `truth_display_status`, `push_truth_flag`).
- **File transcription verdict-first** – `transcribe_file_verdict` exposes provenance (embedded vs. runtime, VAD sparkline preservation, final-pass artifact rejection).
- **Assistive preview mode + context cache** – Double-tap Right Option now engages assistive mode with a preview window and LLM context chaining.
- **Veterinary seed + lexicon variants** – Expanded Polish veterinary corpus assets in `core/assets/`.
- **Qube protocol CLI alignment** – `qube-report` / `qube-daemon` binaries and `QUBE_DAEMON_AUTOSTART` settings flag.

### Changed

- **Runtime model resolution hardened** – `resolve_runtime_whisper_model_path` clarifies precedence (`CODESCRIBE_MODEL_PATH` → bundled Resources → `../../models` → `~/.codescribe/models` → HF cache) and `canonicalize_or_self` now logs a warning on canonicalization failure instead of silently swallowing the error.
- **Embedded-first Whisper remains canonical** – Release builds embed the Whisper payload by default; runtime resolution is the opt-in fallback (`CODESCRIBE_NO_EMBED=1` or missing model). README updated to reflect this truth.
- **Settings JSON migrations** – `qube_daemon_autostart` promoted to the v2 `system` section; legacy settings continue to load via alias.
- **Overlay live-preview stability** – New `CODESCRIBE_OVERLAY_STABLE_PREVIEW` env flag gates stable-word-boundary trimming in live mode (default off).

### Fixed

- **Overlay unit tests isolated** – `test_overlay_visible_text_live_mode_defaults_to_exact_text` / `..._decision_mode_uses_exact_text` now use `#[serial]` + a scoped `OverlayStablePreviewEnvGuard` so sibling tests cannot pollute `CODESCRIBE_OVERLAY_STABLE_PREVIEW`.
- **`rustls-webpki` bumped to 0.103.12** – Addresses RUSTSEC-2026-0098 and RUSTSEC-2026-0099 (name-constraint handling for URI names / wildcard certificates).
- **Env-mutation `unsafe` blocks in `core/config/loader.rs` / `core/config/models.rs`** now carry `// SAFETY:` justifications documenting the single-threaded init invariant per Rust 2024 norms.
- **Quality daemon autostart surface** – The settings toggle label/description now tells users truthfully that the tray app does not spawn the daemon; external `qube-daemon --daemon` is required.

### Internal

- **Tray handler** – Notification text now points users to `qube-daemon --daemon` when no quality report is available.
- **Historical ADRs annotated** – `docs/ADR/2026-01-*` and `docs/future/FEASIBILITY_ANALYSIS.md` now carry historical-snapshot disclaimers explaining path drift after the `ui/` refactor and CLI rename.

## [v0.7.14] – 2026-02-07

### Added

- **Settings window (Bootstrap)** with tiered config (settings.json) + Keychain-backed API keys.
- **Fn-first hotkeys** (Globe/Fn as default hold modifier) with Shift/Cmd modifiers for Chat/Selection.
- **Configurable double‑tap interval** and **toggle silence auto‑send** (hands‑off UX).
- **MiniLM embedder** (paraphrase‑multilingual‑MiniLM‑L12‑v2) embedded by default for lightweight semantic gating.
- **Model caching in `make install-app`** (Whisper + embedder auto‑download if missing).

### Changed

- **Default hotkeys** → Hold `Fn` + double‑tap `Option` (left=normal, right=assistive).
- **Buffered streaming default** for smoother live transcription display.
- **Token limits default to 0** (API decides) to avoid truncation.

### Fixed

- **UTF‑8 slicing panic** in streaming overlap (diacritics/emoji safe).
- **Toggle streaming append** now keeps a single bubble per session (no spam bubbles).
- **Overlay header controls** restored on top of split view.
- **Bootstrap deadlocks** removed by shortening lock scopes during UI build.

## [v0.7.2-dev] – 2026-01-20

### Added

- **Hands-off Chat Overlay** – Full chat interface in overlay with history, user/assistant roles, and input field.
- **Persistence** – Chat history is preserved between sessions; messages do not disappear on close.
- **Auto-send Toggle** – UI checkbox to control automatic sending vs. draft mode.
- **Improved VAD** – 5s timeout for hands-off mode to allow for pauses; short silences (1-2s) are ignored.
- **Tray Actions** – Added "Show Chat Overlay" and "Copy Last to Clipboard" to tray menu.
- **UI Improvements** – Input field at top, reversed message flow (newest first), selectable text for copying.

### Fixed

- **Quality Gates** – Resolved `cargo check` and `make check` warnings; improved code quality.
- **Reliability** – Fixed issue where overlay would reset state unexpectedly.

## [v0.7.0] – 2026-01-17

### Added

- **Strict Embedded Policy** – Whisper model is always embedded into release binary. Zero external model files, zero exceptions.
- **IPC server** – New IPC server and message types for stable runtime integration.
- **Quality loop** – Automated transcription quality assessment loop.
- **Quality report** – Batch quality report generator with WER/CER metrics.
- **Stream postprocess** – Semantic gating and stream cleanup in live pipeline.
- **New CLI tools** – `codescribe-quality`, `codescribe-loop` for quality management.
- **serial_test** – E2E test serialization to reduce race conditions.

### Changed

- **Version unification** – Consistent versioning across the project.
- **Security hardening** – `cap-std` and file operation restrictions to allowed paths only.

### Fixed

- SSE formatting and final text collection fixes.

## [v0.6.3] – 2026-01-16

### Added

- **New hotkey architecture** – Each hotkey now determines the processing mode:
  - **Ctrl Hold** = ALWAYS RAW (fast dictation, no AI processing, ignores AI toggle)
  - **Double Option** = respects AI_FORMATTING_ENABLED toggle setting
  - **Ctrl+Shift Hold** = ALWAYS Assistive (AI assistant mode)
- **Triple-tap Option** – Quick toggle for AI Formatting (shows toast notification)
- **Shift upgrade mid-hold** – Adding Shift during Ctrl hold upgrades to Assistive mode
- **KURIER/ASYSTENT prompt system** – Adaptive system prompts that detect user intent:
  - KURIER: Pass-through mode for dictation (zero commentary)
  - KURIER+REDAGUJ: Dictation with light editing on explicit request
  - ASYSTENT: Full AI assistant mode for questions/help
- **SSE streaming by default** – OpenAI/Libraxis endpoints now use SSE streaming for
  immediate handshake and no timeout issues

### Changed

- **Timeout increased to 90s** – GPT-5.x with longer inputs needs more time
- **Token limits removed** – All token limits set to 0 (API decides). Tokens are cheap,
  lost notes are not.
- **force_raw_mode flag** – New controller state flag for explicit RAW mode override

### Fixed

- **Timeout issues with GPT-5.2** – Streaming mode eliminates 30s timeout failures

## [v0.6.2] – 2026-01-16

### Added

- **Whisper Live (streaming transcription)** – Local transcription now happens _during recording_.
  Audio from the CPAL callback is chunked and processed in the background, so on `stop()` we only
  finalize the last chunk for near-instant time-to-paste.
- **StreamingRecorder** – New streaming capture/transcription pipeline built around a non-blocking
  channel from the audio callback, plus overlap + deduplication between chunks.
- **DMG packaging improvements (embedded-only)** – Release packaging is now aligned with the
  embedded-model strategy (no bundling `Resources/models/*` that would duplicate ~900MB).

### Changed

- **Docs & pitch** – Documentation and README now highlight the core differentiator: embedded Whisper
  - live streaming transcription.

## [v0.6.1] – 2026-01-14

### Added

- **Model embedded in binary** – Release builds now include the Whisper model directly via
  `include_bytes!`, eliminating runtime model loading and disk I/O. Binary size ~888MB with
  model welded in. Debug builds still use external model path.
- **Provider separation** – New `LLM_{FORMATTING,ASSISTIVE}_{ENDPOINT,MODEL,API_KEY}` convention
  allows different LLM providers for formatting (Ctrl hold) vs assistive mode (Ctrl+Shift hold).
- **Keep Audio toggle** – Added "Keep Audio" option to History submenu for enabling/disabling
  paired `.wav` + `.txt` storage on the fly.
- **Slug in filenames** – Transcription and audio files now include first 3 words as slug for
  easier identification: `2026-01-14_12-30-00_hello-world-test.txt`.
- **Whisper singleton API** – `whisper::singleton::init()` and `transcribe()` for shared model
  instance with automatic embedded vs external path resolution.

### Changed

- **Responses API optimization** – Instructions are now sent only on first request; subsequent
  requests rely on `previous_response_id` to preserve context, reducing payload size.
- **Build safety** – Release builds now hard-fail when model is missing. Dev-only: set
  `CODESCRIBE_NO_EMBED=1` to build without embedding (binary will require `CODESCRIBE_MODEL_PATH`
  at runtime).
- **Language enum** – Removed `Auto` variant from `Language` enum; use explicit language codes.
- **Tray menu restructure** – Reorganized submenus for History, Modes, and Settings.
- **Environment schema** – Updated `.env.example` with complete configuration reference including
  provider separation, audio settings, and debug options.

### Fixed

- **Clippy warnings** – Resolved unused imports, dead code, and type complexity warnings.
- **E2E tests** – Fixed `LLM_HOST` → `LLM_ENDPOINT` migration in all test files.
- **Borrow checker** – Fixed move-after-borrow in AI formatting trace logging.

## [v0.6.0] – 2026-01-13

### Added

- **Native desktop UI (Tauri + Leptos)** – Introduced the (now legacy) Tauri frontend with a
  three-tab interface (Voice Lab, Teacher, Settings). ([a275ae8](https://github.com/vetcoders/codescribe/commit/a275ae8),
  [7aa0754](https://github.com/vetcoders/codescribe/commit/7aa0754))
- **Pure Rust local Whisper STT (Metal GPU)** – Added local Whisper inference via
  `candle-transformers` (Metal acceleration), with long-audio chunking + language detection.
  ([268f5d0](https://github.com/vetcoders/codescribe/commit/268f5d0),
  [69ed294](https://github.com/vetcoders/codescribe/commit/69ed294))
- **Whisper decoding controls** – Added `DecodingParams` (mlx_whisper-compatible) including
  n-gram blocking and streaming callback support. ([69574fb](https://github.com/vetcoders/codescribe/commit/69574fb),
  [cc0d8aa](https://github.com/vetcoders/codescribe/commit/cc0d8aa))
- **CLI transcription + E2E pipeline tests** – Added file transcription flows and a comprehensive
  end-to-end pipeline test suite. ([d7bdb4b](https://github.com/vetcoders/codescribe/commit/d7bdb4b),
  [d46c62c](https://github.com/vetcoders/codescribe/commit/d46c62c))
- **Config convenience** – Added `--config` flag to open/create the config file. ([535270c](https://github.com/vetcoders/codescribe/commit/535270c))
- **UX updates** – Added badge modes + Dock icon behavior and tightened environment/API key
  requirements. ([7946c17](https://github.com/vetcoders/codescribe/commit/7946c17))

### Changed

- **License** – Switched the project license to Apache 2.0 and added release scripts/docs.
  ([e0e7ec1](https://github.com/vetcoders/codescribe/commit/e0e7ec1))
- **Backend architecture** – Removed the Python backend and updated the Rust CI pipeline to match.
  ([5c65481](https://github.com/vetcoders/codescribe/commit/5c65481))
- **AI formatting pipeline** – Improved configuration, workflows, and Harmony support; refined
  formatting behavior and defaults. ([e11400c](https://github.com/vetcoders/codescribe/commit/e11400c),
  [8a3157f](https://github.com/vetcoders/codescribe/commit/8a3157f),
  [d46c62c](https://github.com/vetcoders/codescribe/commit/d46c62c))
- **Tray menu + local STT integration** – Refactored tray menu plumbing while integrating the local
  Whisper engine and improving related behavior. ([16021b1](https://github.com/vetcoders/codescribe/commit/16021b1))
- **Local model packaging/loading** – Bundled a default model and updated model loading logic.
  ([13378fe](https://github.com/vetcoders/codescribe/commit/13378fe))
- **Cloud/STT provider work** – Refactored lab assets and migrated cloud provider integration.
  ([8392cb9](https://github.com/vetcoders/codescribe/commit/8392cb9))
- **Configuration consolidation** – Deduplicated configuration to a single source of truth.
  ([217a336](https://github.com/vetcoders/codescribe/commit/217a336))
- **Error handling/refactors** – Refactored Whisper engine imports and adopted `anyhow`.
  ([b9ac5d9](https://github.com/vetcoders/codescribe/commit/b9ac5d9))
- **Repository maintenance** – Restructured the repo and added conversation session tracking.
  ([07fe69f](https://github.com/vetcoders/codescribe/commit/07fe69f))
- **Developer ergonomics** – Applied `cargo fmt`-driven formatting fixes.
  ([f8e04ef](https://github.com/vetcoders/codescribe/commit/f8e04ef))

### Fixed

- **Stability** – Handled poisoned mutexes via `into_inner()` fallback to avoid cascading failures
  after panics. ([b7591ab](https://github.com/vetcoders/codescribe/commit/b7591ab))
- **Backend cleanup** – Ensured backend processes are killed on all known ports.
  ([417b002](https://github.com/vetcoders/codescribe/commit/417b002))

### Removed

- **Cleanup** – Removed unused and deprecated code to keep the build clean.
  ([68469dc](https://github.com/vetcoders/codescribe/commit/68469dc))

### Changed (Internal)

- **Foundations** – Landed the initial Rust-based architecture groundwork.
  ([5a17c3a](https://github.com/vetcoders/codescribe/commit/5a17c3a))

## v0.4.3 – 2025-11-21

- Internal updates.

## v0.4.1 – 2025-11-11

- Internal updates.

## v0.4.0 – 2025-11-11

- **License clarification** – Switched from MIT to BSD 4-Clause.
- **Configurator hardening** – `hardware_detector.py` cross-platform improvements.
- **First-run portability** – Onboarding config improvements.
- **Backend & API hardening** – Robustness improvements.
- **Tooling & packaging** – Packaging script enhancements.
- **CI & types** – Type checking and CI improvements.
- **Menu robustness** – Tray menu stability fixes.

[unreleased]: https://github.com/vetcoders/codescribe/compare/v0.13.0...HEAD
[0.13.0]: https://github.com/vetcoders/codescribe/compare/v0.12.3...v0.13.0
[0.12.3]: https://github.com/vetcoders/codescribe/compare/v0.12.2...v0.12.3
[0.12.2]: https://github.com/vetcoders/codescribe/compare/v0.12.1...v0.12.2
[0.12.1]: https://github.com/vetcoders/codescribe/compare/v0.12.0...v0.12.1
[0.12.0]: https://github.com/vetcoders/codescribe/compare/v0.11.2...v0.12.0
[0.11.2]: https://github.com/vetcoders/codescribe/compare/v0.10.0...v0.11.2
[0.10.0]: https://github.com/vetcoders/codescribe/compare/v0.9.2...v0.10.0
[v0.9.2]: https://github.com/vetcoders/codescribe/compare/v0.9.1...v0.9.2
[v0.9.1]: https://github.com/vetcoders/codescribe/compare/v0.9.0...v0.9.1
[v0.9.0]: https://github.com/vetcoders/codescribe/compare/v0.8.0...v0.9.0
[v0.7.14]: https://github.com/vetcoders/codescribe/compare/v0.7.2-dev...v0.7.14
[v0.7.2-dev]: https://github.com/vetcoders/codescribe/compare/v0.7.0...v0.7.2-dev
[v0.7.0]: https://github.com/vetcoders/codescribe/compare/v0.6.3...v0.7.0
[v0.6.3]: https://github.com/vetcoders/codescribe/compare/v0.6.2...v0.6.3
[v0.6.2]: https://github.com/vetcoders/codescribe/compare/v0.6.1...v0.6.2
[v0.6.1]: https://github.com/vetcoders/codescribe/compare/v0.6.0...v0.6.1
[v0.6.0]: https://github.com/vetcoders/codescribe/compare/19e05ad...v0.6.0
