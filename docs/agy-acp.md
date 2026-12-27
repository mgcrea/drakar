# Driving Antigravity (`agy`) over ACP

Findings from probes run on 2026-11-27 against `agy 1.5.18` (`/Users/olivier/.local/bin/agy`)
running its built-in Agent Client Protocol (ACP) stdio server (`agy acp`). The Antigravity
counterpart of [claude-stream-json.md](claude-stream-json.md) and
[codex-app-server.md](codex-app-server.md).

## Verdict

- **`agy acp` speaks standard JSON-RPC 2.0 over stdio.** One JSON object per line in both
  directions, always carrying `"jsonrpc": "2.0"`. stderr is diagnostic logging, not protocol.
- **The whole interactive loop works from outside** (verified 2026-11-27): `initialize`,
  `session/new`, `session/resume`, `session/load`, `session/close`, `session/list`,
  `session/prompt` (text and base64 images), `session/cancel`, `session/set_mode`,
  `session/set_config_option` (`model`, `thought_level`), and `session/request_permission`.
- **Native modes, models, thinking levels, diffs, slash commands, and context usage are all
  on the wire.** `session/new` returns `models`, `modes` (`default`, `accept-edits`, `auto`,
  `plan`), and `configOptions` (`model`, `thought_level`, `mode`), followed by
  `available_commands_update` (slash commands and skills) and `usage_update` (`used`, `size`).
- **One process per session**, matching `claude` and `codex app-server`. Closing stdin ends
  the process cleanly (exit 0).

## Spawning (verified)

```sh
agy acp
```

- Located on the login shell's `PATH`, then `~/.local/bin/agy`, `/opt/homebrew/bin/agy`, and
  `/usr/local/bin/agy`.
- Uses the user's installed `agy` configuration and authentication under
  `~/.gemini/antigravity-cli/`.
- Drakar does not pass `--dangerously-skip-permissions`: switching to and from Bypass mode
  works mid-session by auto-approving `session/request_permission` requests in `AgySession`
  while Bypass is active.

## Framing and handshake (verified)

```jsonc
>> {"jsonrpc":"2.0","id":1,"method":"initialize","params":{
     "protocolVersion":1,
     "clientCapabilities":{"fs":{"readTextFile":false,"writeTextFile":false},"terminal":false},
     "clientInfo":{"name":"drakar","version":"…"}}}
<< {"jsonrpc":"2.0","id":1,"result":{"protocolVersion":1,
     "agentCapabilities":{"loadSession":true,"promptCapabilities":{"image":true,"audio":false,"embeddedContext":true},
       "sessionCapabilities":{"resume":{},"close":{},"load":{},"list":{},"additionalDirectories":{}}},
     "agentInfo":{"name":"Antigravity ACP Server","version":"1.5.18"},
     "authMethods":[…]}}
```

- Client request ids are integers starting at 1; server request ids (`session/request_permission`)
  are strings (`"1"`, `"2"`, …). Keep the two namespaces separate.

### Forking

Antigravity 1.5.31 advertises `sessionCapabilities.fork`. Send `session/fork` with
`sessionId`, `cwd`, and `mcpServers` and require a distinct session ID before sending
the first prompt. Grok 1.0.112's `grok agent stdio` returns JSON-RPC -32601 for
`session/fork`. Its interactive CLI's `--fork-session` flag does not apply to ACP.

## Sessions (verified)

- **Start**: `session/new {"cwd": "/path", "mcpServers": []}` returns `{sessionId, models, modes, configOptions}`.
- **Resume (no replay)**: `session/resume {"sessionId": "…", "cwd": "/path", "mcpServers": []}`
  attaches to an existing conversation without replaying history.
- **Load (with history replay)**: `session/load {"sessionId": "…", "cwd": "/path", "mcpServers": []}`
  emits `session/update` notifications (`user_message_chunk`, `tool_call`, `agent_message_chunk`,
  `session_info_update`, `usage_update`, `available_commands_update`) and then responds with the
  session metadata. Drakar uses this in a short-lived `AgyOneShot` to restore history.
  `AgyTranslator.history`, Grok Build's too, ends every turn as completed whatever happened, as
  Codex's does (`codex-app-server.md`, the usage limit): don't read success from it.
- **Close**: `session/close {"sessionId": "…"}` → `{}`.

## Prompts, streaming, and cancellation (verified)

- **Prompt**: `session/prompt {"sessionId": "…", "prompt": [ContentBlock]}` stays pending for
  the whole turn and resolves with `{"stopReason": "end_turn" | "cancelled" | "refusal" | …, "usage": {…}}`.
  - Text block: `{"type": "text", "text": "…"}`.
  - Image block: `{"type": "image", "mimeType": "image/png", "data": "<base64>"}` (verified with a 1×1 red PNG).
  - No PDF block: PDFs are refused at intake (`acceptsPDF: false`); text attachments go inline as `<attachment name="…">`.
- **Streaming notifications** (`method: "session/update"`, `params: {sessionId, update}`):
  - `agent_thought_chunk`: `{content: {type: "text", text}}`
  - `agent_message_chunk`: `{content: {type: "text", text}}`
  - `tool_call` / `tool_call_update`: `{toolCallId, name, args, rawInput, rawOutput, status: "in_progress" | "pending" | "completed" | "failed", kind: "read" | "edit" | "execute" | "search" | "fetch" | "other", title, locations, content}`
    - File edits (`edit_file`, `write_file`) carry `content: [{"type": "diff", "path": "…", "oldText"?: "…", "newText": "…"}]`.
    - Shell commands (`run_command`) carry `rawOutput: {"output": "…", "exit_code": 0}` and text content blocks.
  - `usage_update`: `{used, size}` (context window gauge).
  - `session_info_update`: `{title}` (AI-generated session title).
  - `available_commands_update`: `{availableCommands: [{name, description, input?: {hint}}]}`.
  - `config_option_update`: `{configOptions: […]}`.
  - `current_mode_update`: `{currentModeId}`.
- **Usage limit** (seen live 2026-12-12): a request the servers refuse (HTTP 429,
  `RESOURCE_EXHAUSTED`) is not a JSON-RPC error. The CLI streams it as agent text, `"\n⚠ %s\n"`
  (`⚠ Individual quota reached. Please upgrade your subscription to increase your limits.
  Resets in 4h47m12s.`), and the prompt resolves with `stopReason: "end_turn"`. `AgyTranslator`
  turns such a warning into a usage-limit note (the reset is a Go duration counted from the
  line's arrival) and ignores the `usage_update` until the model speaks again. The reason is
  in `~/.gemini/antigravity-cli/log/acp-server-*.log`, not in the conversation's transcript.
- **Cancel**: notification `{"jsonrpc": "2.0", "method": "session/cancel", "params": {"sessionId": "…"}}`.
  Running tools fail cleanly and `session/prompt` resolves with `stopReason: "cancelled"`.
- **Mid-turn prompts**: queued client-side in `AgySession`, so individual queued messages can
  be cancelled (`cancelsQueued: true`), kept across Esc, or dropped by Stop.

## Modes, models, and thinking level (verified)

- `session/set_mode {"sessionId": "…", "modeId": "default" | "accept-edits" | "plan" | "auto"}` → `{}`.
- `session/set_config_option {"sessionId": "…", "configId": "model" | "thought_level", "value": "…"}`
  → `{"configOptions": […]}` and emits `config_option_update`.
- `configOptions` lists base models (`gemini-4-neon`, `gemini-3.8-flash`, `claude-opus-5-5`, …)
  while `models.availableModels` lists every `(model, effort)` variant (`gemini-4-neon-high`, …).
  Drakar combines both to populate per-model effort pills.

## Permissions (verified)

```jsonc
<< {"jsonrpc":"2.0","id":"2","method":"session/request_permission","params":{
     "sessionId":"…",
     "toolCall":{"toolCallId":"call_…","name":"run_command","status":"pending","kind":"execute",
                 "rawInput":{"CommandLine":"echo ok"}, "content":[…]},
     "options":[{"optionId":"allow","name":"Allow","kind":"allow_once"},
                {"optionId":"deny","name":"Deny","kind":"reject_once"}]}}
>> {"jsonrpc":"2.0","id":"2","result":{"outcome":{"outcome":"selected","optionId":"allow"}}}
```

- Deny (continue turn): select the `reject_once` option.
- Deny with interrupt / Cancel: `{"outcome": {"outcome": "cancelled"}}`.
- Any `allow_always` option is surfaced as a permission suggestion in Drakar's sheet.

## Questions and elicitations (verified)

- Advertising `"elicitation": {"form": {}}` in `initialize` `clientCapabilities` causes `agy acp` to
  deliver `ask_question` calls as `elicitation/create` requests rather than falling back to
  numbered text in chat:
  - First emits `tool_call` (`name: "ask_question"`, `rawInput: {"questions": [{"question": "…", "options": ["…"], "is_multi_select": false}]}`), then `elicitation/create` (`toolCallId`, `mode: "form"`, `requestedSchema` with `q1`, `q1_other`, … where `oneOf` / `items.anyOf` use `"1"`, `"2"`, … as `const` values).
  - Answer with `{"action": "accept", "content": {"q1": "1", "q2": ["1", "2"], "q1_other": "…"}}`
    or decline with `{"action": "decline"}` (or `"cancel"`).
  - On answer, `agy acp` completes the `ask_question` tool call (`status: "completed"`) without
    echoing `rawOutput`; Drakar records the answers on the transcript entry itself.

## Grok folder trust (verified)

Probed 2026-11-29 against `grok 1.0.92` (`grok agent stdio`). Grok loads a folder's AGENTS.md,
its project skills and commands (`.grok/`, `.agents/`, `.claude/`, `.cursor/`), its hooks, MCP
and LSP servers and permission rules only once the folder is trusted
(`~/.grok/trusted_folders.toml`, which `grok --trust` and the TUI's question write). Over ACP
it asks only a client that says it can answer; otherwise it asks nothing and the folder stays
untrusted, `grok inspect` reporting `projectTrusted: false`.

- **Opt in** with `clientCapabilities._meta["x.ai/folderTrust"] = {"interactive": true}` in
  `initialize` (`true` alone, or the key under `initialize`'s own `_meta`, is not enough).
- **The question** comes while `session/new` (and `session/resume`) sets up, before its answer,
  and does not hold it back:

  ```jsonc
  << {"jsonrpc":"2.0","id":"…","method":"_x.ai/folder_trust/request","params":{
       "sessionId":"…","cwd":"/tmp/p","workspace":"/private/tmp/p",
       "configKinds":["instructions","skills","home_hooks"]}}
  >> {"jsonrpc":"2.0","id":"…","result":{"outcome":"trust"}}
  ```

  `trust` trusts the folder and saves it, as `grok --trust` does. Any other outcome
  (`decline`, `deny`, …) declines; a result without `outcome` is undecodable, which also leaves
  the folder untrusted. A decline is not saved: the next session asks again.
- **A grant reaches only sessions opened after it.** The session that asked keeps no AGENTS.md
  and no project skills, though Grok reloads its hooks and servers. A second `session/new` in
  the same process has both. A session resumed later in a fresh process gets the skills but not
  AGENTS.md, which a session keeps as it was created.

Drakar therefore holds the first prompt of a new Grok session while the question is open: on
Trust it closes that session (`session/close`) and opens a new one for the prompt; on Don't
Trust, or Stop, it declines and goes on in the session already open. The question is always
the person's, even in Bypass, and `drakar_answer_permission` refuses it; a reviewer declines it
unasked. A resumed session is not held: trusting there says the next new session loads it,
and the question outlives the turn (`Transcript` keeps it when a turn ends). A question asked
again replaces the earlier one, declined, and a session that fails to open declines its own.

Grok's `x.ai/` extensions are mostly undocumented (its user guide, in `~/.grok/docs/user-guide/`,
names few). What found these, 2026-11-29:

- `grok inspect --json` in a folder says `projectTrusted` and lists the skills that load there.
- `strings` on the binary (`~/.grok/downloads/grok-<version>-macos-aarch64`) gives the method
  and capability names (`x.ai/folder_trust/request`, `x.ai/folderTrust`).
- `grok agent --no-leader --debug-file /tmp/d.log stdio` logs why an answer was refused, naming
  the missing field (`undecodable trust response … missing field outcome`), and what an
  accepted one did.
- Probes leave sessions under `~/.grok/sessions/<url-encoded cwd>/` and grants in
  `~/.grok/trusted_folders.toml`: delete both afterwards.

The closed session stays in `~/.grok/sessions` with no title and `num_messages` at 1 (0 before
`session/close`; one prompt makes it 2 even mid-turn), so `ProviderSessionIndex` leaves out
untitled Grok sessions of at most one message.

## Grok session titles (verified 2026-12-13, grok 1.0.112)

Grok titles a session itself: as the first turn ends it sends
`session/update` `{"sessionUpdate":"session_info_update","title":"…"}`, the same shape as
Antigravity's, so `AgyTranslator` shows it with nothing Grok-specific, and writes it to the
session's `summary.json` as `generated_title`, which `ProviderSessionIndex` reads. Its
`_x.ai/session_notification` also carries `session_summary_generated` (the same text) and, at
each turn end, `last_turn_summary`, which Drakar ignores. A session that never finished a turn
has no title, hence the filter above.
