# Driving Claude Code over stream-json

Findings from a spike run on 2026-10-03 against Claude Code 2.1.284 (CLI) and the VS Code
extension 2.1.287. Written so another agent can pick the protocol up cold, and so the
fixtures in `DrakarKit`'s tests have a record of where they came from.

## Verdict

- **The extension is a UI over the same binary.** It bundles `resources/native-binary`
  and spawns it with exactly the arguments below. Nothing it does over this channel is
  out of reach of another app.
- **The whole loop works from outside:** initialize, send a prompt, stream the answer,
  answer a permission request, receive the result. Verified end to end: a `touch` the CLI
  asked permission for ran after Drakar's `allow`, and the file existed afterwards.
- **None of this is documented as a protocol.** The Agent SDK (TypeScript, Python) wraps
  it, and the extension uses it, so it is stable in practice, but any release can add a
  field or a message type. Decode leniently, keep unknown messages, never crash on one.
- **The binary carries its own schema text.** Each control request and output message is
  a zod schema whose `.describe()` text ships in the binary, often saying what the
  extension's code does not (who may send it, what an older CLI answers):
  `strings -n 20 "$(readlink -f ~/.local/bin/claude)" | grep -F '<subtype>'` (read on
  2.1.325 and 2.1.332, 2026-11-28).

## Spawning

```sh
claude --output-format stream-json --verbose --input-format stream-json \
       --permission-prompt-tool stdio [--include-partial-messages] \
       [--resume=<session-id>] [--model <id>]
```

- `--verbose` is required with `--output-format stream-json`; the extension always passes it.
- `--permission-prompt-tool stdio` turns permission prompts into `can_use_tool` control
  requests on stdout, answered on stdin. Without it a non-interactive session can only
  run what its settings already allow.
- `--include-partial-messages` adds `stream_event` lines (the raw Messages API stream:
  `message_start`, `content_block_start`, `content_block_delta`, …). Without it the UI
  gets each content block whole, after it finished.
- One JSON object per line in both directions. stderr is diagnostics, not protocol.

## Messages the CLI writes (stdout)

Every line has `type`. Observed in the spike, in order of a turn:

| `type` | `subtype` / shape | Notes |
| --- | --- | --- |
| `control_response` | `response.subtype = success`, `response.request_id` | The answer to our `initialize`; carries `commands` (slash commands, skills), models, account. |
| `system` | `init` | `session_id`, `cwd`, `model`, `permissionMode`, `tools`, `mcp_servers`, `slash_commands`, `claude_code_version`, … |
| `system` | `status` (`status: requesting`) | Emitted before each API request. |
| `rate_limit_event` | `rate_limit_info` | `status` (`allowed` / `rejected`), `rateLimitType`, `unifiedWindows.five_hour` / `seven_day`: `utilization` 0–1, `resetsAt` epoch seconds. The account's `.claude.json` caches the same windows as `cachedUsageUtilization` (0–100, ISO-8601 `resets_at`); its whole `utilization` rounds up (69.2 → 70) where the live fraction gives 0.69, so read `utilization_precise`. A model's own weekly limit (Fable's) is only named in the cache: a `weekly_scoped` row of `utilization.limits[]` with `scope_key` `fable` and `percent_precise`. The live event (2.1.353, captured 2026-12-20) has `usageScopes.others` keyed by an opaque id (`264d05e766ec` was Fable) and `claimed` (`utilization`, `resets_at`, `at_limit`) for the scope the request counted toward, which may be a subagent's model, so `AccountUsage` leaves per-model limits to the cache. |
| `stream_event` | `event: {type: message_start \| content_block_start \| content_block_delta \| content_block_stop \| message_delta \| message_stop}` | Only with `--include-partial-messages`. Deltas seen: `text_delta`, `thinking_delta`, `signature_delta`, `input_json_delta`. |
| `assistant` | `message` (an API message) | **Emitted once per content block, not once per message.** A thinking block and a tool_use block of the same turn arrive as two `assistant` lines sharing one `message.id`, each holding only its own block. Merge by `message.id`. |
| `user` | `message.content[]` of `tool_result` | Plus `tool_use_result` with the tool's structured output (Bash: `stdout`, `stderr`, `interrupted`). |
| `control_request` | `request.subtype = can_use_tool` | `tool_name`, `display_name`, `input`, `description`, `permission_suggestions[]`, `blocked_path`. Must be answered or the turn waits forever. Other subtypes: "Lines beside the conversation" below. |
| `result` | `success` (also error subtypes) | `session_id`, `total_cost_usd`, `usage`, `duration_api_ms`, `stop_reason`. Ends a turn, not the process. |

Every line after init carries `session_id` and a `uuid`; model output carries
`parent_tool_use_id`, non-null inside a subagent.

## Messages we write (stdin)

```jsonc
// once, first
{"type":"control_request","request_id":"req_init","request":{"subtype":"initialize","hooks":null}}
// a prompt; content may also be an array of content blocks (images)
{"type":"user","session_id":"","parent_tool_use_id":null,
 "message":{"role":"user","content":"…"}}
// answering can_use_tool
{"type":"control_response","response":{"subtype":"success","request_id":"<theirs>",
 "response":{"behavior":"allow","updatedInput":{…}}}}
//   or {"behavior":"deny","message":"why"}
```

The process stays alive between turns; closing stdin after a `result` ends it cleanly
(exit 0).

**Editor context.** The extension's chat sends what the editor shows as a text block ahead
of the prompt, in the same `content` array (webview 2.1.288, `LC1`): the selection with its
lines counted from 1, or only the open file when nothing is selected.

```text
<ide_selection>The user selected the lines 3 to 5 from /p/main.swift:
<the selected text>

This may or may not be related to the current task.</ide_selection>

<ide_opened_file>The user opened the file /p/main.swift in the IDE. This may or may not be related to the current task.</ide_opened_file>
```

Drakar sends the same (`EditorSelection.promptContext`). Verified on 2026-10-03 with
2.1.288: with `src/main.swift` open and nothing else said, "Which file do I have open in my
editor?" got `main.swift`; without the block the model says it cannot know. The transcript
keeps both blocks, and history shows them as a label on the prompt.

## AskUserQuestion (verified 2026-10-04, 2.1.288)

The tool asks for permission like any other, as a `can_use_tool` request, with one field
more:

```jsonc
{"type":"control_request","request_id":"…","request":{"subtype":"can_use_tool",
 "tool_name":"AskUserQuestion","display_name":"AskUserQuestion",
 "input":{"questions":[{"question":"Which filename would you prefer?","header":"Filename",
   "options":[{"label":"a.txt","description":"Name the file a.txt"},
              {"label":"b.txt","description":"Name the file b.txt"}],
   "multiSelect":false}]},
 "tool_use_id":"toolu_…","requires_user_interaction":true}}
```

- **The answer rides in `updatedInput`**: `allow` with the request's `input` plus
  `"answers": {"<question text>": "<chosen label>"}`. The tool result the model gets is
  `Your questions have been answered: "Which filename would you prefer?"="a.txt". You can
  now continue with these answers in mind.`, and it went on with `a.txt`.
- **A plain `allow`** (the input unchanged) gives the model `The user did not answer the
  questions.`, and it gives up. So a sheet that only offers Allow and Deny cannot answer one:
  the options have to be shown and the picked label sent back.
- **Closing stdin while the request is pending** fails the call with
  `Tool permission request failed: AbortError: Stream closed`.

What the VS Code extension (2.1.289) does with it, read from its webview bundle on
2026-10-05, and what Drakar copies:

- **An option may carry `preview`**, text shown beside the options while it is pointed at:
  Markdown when it holds a fence, monospaced otherwise. 4 of 10 calls in real transcripts
  had one.
- **The result says what was answered twice.** The `tool_result` text is
  `Your questions have been answered: "<q>"="<a>", "<q2>"="<a2>". You can now continue…`
  (newer CLIs: `The user answered: … . Read the answers carefully…`), and the user line
  beside it carries `tool_use_result` (stream) or `toolUseResult` (transcript) as
  `{questions, answers}`. The structured one is read first, the text as a fallback. A
  multi-select answer reads back as its labels by the longest that start it, each followed
  by a comma and a space, the rest typed.
- **Skip is the standard rejection** (`The user doesn't want to proceed with this tool use.
  … STOP what you are doing and wait for the user to tell you how to proceed.`), not a
  bespoke message, so the model waits instead of guessing. Other endings: `The user did not
  answer the questions.` (a plain `allow`), `[Request interrupted by user for tool use]`,
  and, for a process that went away, `Tool permission request failed…` or `[Tool call
  interrupted…`.
- **A question whose process ended before an answer is offered again** when the session is
  reopened (not while another process has it), and the answer goes as a prompt:
  `Answering your earlier question "<q>": <a>`, or for several,
  `Answering your earlier questions:` then a `- "<q>": <a>` line each. The extension reads
  such a prompt back to mark the question answered, and so does Drakar.

## Interrupting (verified 2026-10-03)

```jsonc
{"type":"control_request","request_id":"req_int","request":{"subtype":"interrupt"}}
```

The CLI answers within milliseconds with `control_response` success
(`{"still_queued":[]}`), flushes the block it was writing as an `assistant` line, writes
a user turn whose content is the text `[Request interrupted by user]`, and ends the turn
with a `result` whose `subtype` is `error_during_execution` and `is_error` true. Only
`terminal_reason` says it was an interrupt, not a failure: `aborted_streaming` while the
model was writing, `aborted_tools` while a tool ran (the note is then `[Request interrupted
by user for tool use]`). The CLI's own check counts both as aborted; until 2026-10-12 Drakar
knew only the first, and showed a Stop during a command as a failed turn. The process stays
up and takes the next prompt normally (`terminal_reason: "completed"`). Captured as the
`interrupt-then-turn` fixture.

A plain `interrupt` leaves prompts queued behind the turn alone: the CLI starts the first
once the interrupted turn's `result` is out (`command_lifecycle` `started`). With
`cancel_queued: true` they are `cancelled` before the result. The extension's Esc and its
stop button both send the plain one; Drakar's Esc does too, its Stop (⌘.) cancels. Checked
on 2.1.296 (2026-10-12), captured as the `interrupt-keeps-queue` fixture.

Other control subtypes the extension sends, unverified here:
`set_max_thinking_tokens`, `rewind_files`,
`mcp_toggle`, `get_usage`, and the CLI may send
`control_cancel_request` to withdraw a pending `can_use_tool`.

## Skills and MCP status (verified 2026-10-04, 2.1.288)

A process started with Drakar's arguments answers two control requests before any prompt,
in 1.2 to 1.8 s, and writes no transcript:

- **`initialize`**: the reply's `response.commands` lists every command, each
  `{name, description, argumentHint}`, with `builtin: true` on the CLI's own (58 of 161 on
  the spike's Mac) and `aliases` on some. `argumentHint` is always there; `""` means the
  command takes no arguments. `builtin` covers the skills the CLI bundles too (`simplify`,
  `code-review`, `loop`): nothing tells them from `compact`. Plugin skills are namespaced
  (`superpowers:brainstorming`), and their description starts `(superpowers) `.
- **`mcp_status`**, sent as `{"type":"control_request","request_id":"…","request":
  {"subtype":"mcp_status"}}`: the reply's `response.mcpServers` lists every server, each
  `{name, status, source, scope, config}`, plus `serverInfo` (`name`, `title`, `version`)
  and `tools` (`[{name, annotations: {readOnly, destructive}}]`) once connected, and `error`
  when failed. Statuses seen: `connected`, `needs-auth`, `failed`, `pending`. Sources:
  `user`, `plugin` (scope `dynamic`), `claudeai`.

**`config` is the server's configuration as written, secrets included**: a user server's
`headers.Authorization` came back as `Bearer …` in clear. Drakar never decodes it.

**The process registers as a live session** while it runs: `<config>/sessions/<pid>.json`
appears (`status: idle`, `entrypoint: claude-vscode`, a derived name) and is removed when it
exits after its stdin closes. A process killed outright leaves it behind. Drakar's own lists
skip its children (`LiveSession.read`); Armada shows it as an idle session for a second or two.

Captured as the `capabilities` fixture, trimmed, every secret replaced.

## Reconnecting an MCP server (verified 2026-11-02, 2.1.316)

A server that fails as the process starts stays failed for that process: nothing retries
it. `{"subtype":"mcp_reconnect","serverName":"…"}`, as the extension's `/mcp` Reconnect
sends it, tries again in place, and answers once the attempt is over:

- still failing → error, the server's failure as `error` (`Connection closed`), and
  `mcp_status` lists it `failed` with the same `error`;
- connected → empty success, and `mcp_status` lists it `connected` with its tools;
- a name the process does not know → error `Server not found: <name>`.

The server's tools are the model's from the next prompt on: the turn's `system`/`init`
lists the server `connected` and its `mcp__<server>__*` tools, and the model called one.
Checked against a stdio server that exits until a flag file exists; no fixture.

## `/mcp` typed in a prompt (verified 2026-12-08, 2.1.335)

`initialize` lists `mcp` among the commands (`argumentHint`
`[reconnect|enable|disable [<server>|all]]`), and a prompt of it is answered by the CLI itself,
with no model call: a synthetic assistant text and a `result` with `num_turns: 0`.

- `/mcp` alone answers a count: "34 MCP servers: 26 connected, 3 connecting, 5 not
  connected, 0 disabled. Use `/mcp` in the terminal for details."
- `/mcp reconnect <server>`, `/mcp enable <server>`, `/mcp disable <server>` answer
  "Reconnect, enable, and disable aren't available in this session." and do nothing, for a
  real server as for a failed one; a name it does not know answers "There's no MCP server
  named …" first.

So the composer runs `/mcp reconnect <server>` itself, as `mcp_reconnect` (above), and leaves
the rest to the CLI (`MCPCommand`). Enable and disable are `mcp_toggle` (`serverName`,
`enabled`), which Drakar does not send: it changes the person's settings.

## A skill named further in than the prompt's start (verified 2026-12-09, 2.1.340)

The CLI runs a command only from the prompt's first character. A prompt `/zebra-probe` (a
project skill) ran the skill's body with no tool call. `please run /zebra-probe now` reached
the model as typed; the model then called its `Skill` tool (`{"skill":"zebra-probe"}`), whose
result was "Launching skill: zebra-probe" followed by the body as an `isSynthetic` user
message, and the skill ran (Haiku did it too). So a skill named mid-prompt costs one tool call
and depends on the model choosing it, and the CLI's own commands (`/compact`, `/mcp`) do
nothing there. The composer's `/` menu lists only the skills past the start
(`SlashCommand.token`, `AgentFeatures.midPromptSkills`). Not checked: a skill with
`disable-model-invocation`, which `initialize` does not mark and the model presumably cannot
call.

## Prompt suggestions (verified 2026-11-28, 2.1.332)

`initialize` with `"promptSuggestions": true` asks the CLI to guess the person's next prompt
once each turn ends. It writes the guess as a line of its own, after the turn's `result`:

```json
{"type":"prompt_suggestion","suggestion":"fix the bug in calc.py","uuid":"…","session_id":"…"}
```

The extension shows it as the empty composer's placeholder; Tab writes it in, and sending
anything, or a new turn, drops it. Drakar does the same (`Transcript.suggestedPrompt`).

- 2.1.332 wrote one after each turn of a two-turn session reading a file. 2.1.325 wrote none,
  even with `CLAUDE_CODE_ENABLE_PROMPT_SUGGESTION=1`: the line needs a newer CLI.
- Not after every turn, though: of five fresh one-turn runs of 2.1.332 with the same prompt
  and no flag of its skip list set, one wrote none. A single run without a line proves
  nothing; run a few. The check, from an empty folder holding a `calc.py` whose `add`
  subtracts (each run is one Haiku turn and one suggestion request):

  ```sh
  ( printf '%s\n' \
      '{"type":"control_request","request_id":"init-1","request":{"subtype":"initialize","hooks":null,"promptSuggestions":true}}' \
      '{"type":"user","session_id":"","parent_tool_use_id":null,"message":{"role":"user","content":[{"type":"text","text":"Read calc.py and tell me if add() has a bug. Do not edit anything."}]}}'
    sleep 60 ) |
    claude --input-format stream-json --output-format stream-json --verbose --model haiku \
      --allowedTools Read --no-session-persistence | grep -F '"prompt_suggestion"'
  ```
- Whether it guesses at all is the CLI's call: a server-side flag
  (`tengu_chomp_inflection`) unless `CLAUDE_CODE_ENABLE_PROMPT_SUGGESTION` is set, then the
  user's `promptSuggestionEnabled` setting. It skips a turn in plan mode, with a permission
  or an elicitation pending, or near a rate limit, and after 20 guesses in a row went unused
  it shows fewer ("Showing fewer prompt suggestions").
- `{"subtype":"set_prompt_suggestions_paused","paused":true}` stops the guessing for a host
  whose composer is out of sight; `false` starts it again from the next turn end. One flag
  in the process, which starts unpaused, so a new or reattached process is told again.
  2.1.332 answers it with an empty success and still guessed after the next turn: its own
  schema says a build where the pause is not yet enabled acknowledges it and keeps going.
  2.1.325 answers it with an empty success too.
- 2.1.332 also takes `{"subtype":"prompt_draft_activity"}`, which the extension sends at
  most every few seconds while the person types in an idle composer. Drakar does not send it
  yet; 2.1.325 does not know it.

## Remote Control (verified 2026-11-28, 2.1.332)

Remote Control connects the session to claude.ai/code and the Claude app, so the person can
drive it from there too while the process keeps running here. In a terminal it is
`/remote-control` or `claude --remote-control`. Under stream-json it is a control request,
the one the VS Code extension's toggle sends:

```json
{"type":"control_request","request_id":"remote-on-…","request":{"subtype":"remote_control","enabled":true,"name":"Fix the build"}}
```

- **On.** Answered once the connection is up, with the link:
  `{"session_url":"https://claude.ai/code/session_…","connect_url":"https://claude.ai/code?environment=…","environment_id":"","bridge_epoch":1,"bridge_session_id":"cse_…"}`.
  Asking again while it is on answers the same link, and connects nothing new. `session_url`
  is the session itself, which the Claude app opens too; `connect_url` (with an empty
  `environment_id` here) is claude.ai's list of the person's machines.
- **Off.** `enabled: false` answers an empty success.
- **`bridge_state`.** A `system` line says how the connection is doing:
  `{"type":"system","subtype":"bridge_state","state":"connected","bridge_epoch":1,…}`. 2.1.332
  writes `ready` at start, before anything was asked, and `connected` once turned on. It
  writes `failed` (with `detail` and `failure_kind`) or `policy_disabled` when the connection
  ends on its own; the extension shows that as off only when `bridge_epoch` is absent or
  matches the link's, so word about an older connection changes nothing.
- **Availability.** `initialize` answers `remote_control_available` (false when managed
  settings turn it off for good), beside `remote_control_auto_enable`,
  `remote_control_auto_connect_default` and `remote_control_auto_on_by_default` (all false
  here), which the extension reads to connect new sessions by itself. `get_settings`
  carries `remote_control_policy_lock_reason` when an organisation's policy keeps it off.
- **Refusals** come as control errors: "Remote Control cannot be enabled from inside a
  remote session", and "Remote control isn't available in … yet. To use it, start the
  session without …" for a mode of the CLI's that the bundle does not name.
- The extension also sends `reattach_session_id`, `keep_session_on_exit` and `work_secret`,
  for the desktop app's own sessions. Drakar sends none of them.

What Drakar does (`AgentSession.setRemoteControl`): the composer's Remote Control button
(hidden while off unless Settings › Appearance shows it), or
`/remote-control [name]` typed in the composer, sends the request off the note log. The
request id says which way it went (`remote-on-` or `remote-off-`), so a replay, which sent
nothing, reads the answer from the log as the live session did, and a relaunch shows a
session still connected as connected. Only the answer to the last request sent counts, live
and in a replay (which reads the requests off the log's `in` records), so a cancel answered
before the link it cancelled stays a cancel. Off shows at once in the window, as in the
extension, but only once the process can be told: never while the host is being reconnected.
The connection lives in the process, so a session under Remote Control is held open
(`AgentSession.isHeldOpen`): Drakar's quit and the tab's close hand it to the session host,
idle or not, and a closed tab's is not ended with its turn. It ends with End Session.

Typed as a prompt, `/remote-control` is answered by the CLI itself, with an assistant line
"/remote-control isn't available in this environment.", and turns nothing on (2.1.332): an
agent sending it through Drakar's MCP server connects nothing.

Not checked yet: whether a prompt typed in claude.ai shows in the stream as a `user` line,
and whether a permission answered there reaches Drakar as a `control_cancel_request`, so
that its card closes.

## Messages from other sessions (captured 2026-12-13, 2.1.346; extension 2.1.341)

Another session can send this one a message (the cross-session socket, Remote Control, or
the host's stdin). Claude Code holds it back from the model when this session or the
sender bypasses permission prompts and the other does not (`mode-mismatch`), when this
session bypasses and the sender stated no mode (`no-mode-asserted`), or when a
`crossSessionInbound` setting says `hold` (`explicit-setting`, `repo-setting`,
`managed-setting`; `invalid-setting` for a value it does not know). A message that only
waits for room in the queue is held with no cause.

Each change is a line (captured: a `default`-mode `claude -p` receiving from a bypassing
session over the local socket; `lane` and `preview.other_blocks` are there too):

```json
{"type":"system","subtype":"peer_message_hold","state":"held","hold_id":"…","message_uuid":"…",
 "from":"…","from_name":"…","verified_pid":42,"cause":"mode-mismatch","can_deliver":true,
 "always_scope":"mine","session_class":"…","preview":{"text":"…","is_whole":true,"total_chars":13}}
```

`state` is `held`, `released` or `dropped` (with `outcome`: `expired`, `refused`, `denied`,
`discarded`, `dropped`). `hold_id` is the same on every frame of one message. `preview` is
sent only to a host that said it shows held messages, and is the sender's words: untrusted,
kept from every model until released. `can_deliver` is false where a setting holds it or it
only waits for the queue. `always_scope` (`mine` or `any`) is the narrowest always choice
that covers the sender; `session_class` is what the always choice's `made_in` takes.

- `set_peer_delivery {shows_held_messages: true}`: the host lets a person answer held
  messages. Held frames then carry `preview`, and a hold lasts until answered (unless
  `dialogExpiry` is set). Without it the CLI drops a held message after `dialogExpiry`,
  5 minutes by default. `{session: null}` ends the conversation's always-deliver choice; `{}`
  changes nothing and reads it back. Each answers `{always_deliver: {session}}`, `session`
  being `{scope, paused, session_id, made_in}` or null.
- `decide_held_peer_message {hold_id, decision: "deliver"|"drop", always?: {scope, made_in}}`,
  only for the person's own press: `always` delivers later messages of that scope for the
  rest of the conversation. Answers `{outcome, always_deliver}`; `outcome` is `delivered`,
  `waiting` (delivered when the queue has room), `dropped`, `denied`, `refused`,
  `not-decidable` (a setting now holds it) or `gone` (already released or dropped).

Captured: `shows_held_messages: true` answered `{"always_deliver":{"session":null,"account":false}}`;
`decide_held_peer_message` with `always` answered `{"outcome":"delivered","always_deliver":
{"session":{"scope":"mine","made_in":"prompting","session_id":"…","paused":false}}}`, after a
`released` frame for the hold; `{}` read the same session back, and `{session: null}` answered
`session: null`. `session_class` was `prompting` for a session that asks before acting.

The CLI does not push a change to the always choice: `paused` turns true while the session
bypasses permissions. The extension reads it again (`{}`) after `system/init`, a
`system/status` carrying `permissionMode`, a `peer_message_hold` and a `conversation_reset`,
while a choice stands. Drakar does the same.

Drakar sends `shows_held_messages: true` at each start, after `initialize`, so a held message
waits for the person even while the app is closed and the session host keeps the process.
Its card (`HeldMessageCard`) sits above the composer: a held message holds up no turn. The
extension's "always deliver in every session on this computer", which writes
`crossSessionInbound: "accept"` to the user's settings, is left out.

## Mode and model (verified 2026-10-06, 2.1.288)

Before any prompt, no API call:

- `initialize`'s reply has `models`, each `{value, resolvedModel, displayName, description,
  supportsEffort, supportedEffortLevels, supportsAdaptiveThinking, supportsFastMode,
  supportsAutoMode}`, first `default`, then the aliases, then pinned ids; and
  `current_permission_mode`.
- `{"subtype":"set_model","model":"sonnet"}` → empty success.
- `{"subtype":"set_permission_mode","mode":"acceptEdits"}` → success `{"mode":"acceptEdits"}`,
  then `{"type":"system","subtype":"status","status":null,"permissionMode":"acceptEdits"}`.
  `auto` and `plan` likewise.
- `bypassPermissions` without `--allow-dangerously-skip-permissions` (or
  `--dangerously-skip-permissions`) → error `bypass_not_launched`.
- Transcript prompt lines carry `permissionMode`.

Captured as the `mode-and-model` fixture.

## Effort (verified 2026-10-06, 2.1.288)

Before any prompt, no API call:

- Each of `initialize`'s `models` says `supportsEffort` and `supportedEffortLevels`
  (`low`, `medium`, `high`, `xhigh`, `max` on every model that takes effort); `haiku` has
  neither.
- `{"subtype":"get_settings"}` → `{effective, sources, applied}`; `applied` is
  `{model, effort, advisor, ultracode, …}`, the resolved model id and the effort it runs
  with: `settings.json`'s `effortLevel`, else `--effort`'s, else the model's own. `effort`
  is null on a model without effort. `effective` is the merged settings: a
  `permissions.disableAutoMode` (or top-level `disableAutoMode`) of `"disable"` turns auto
  mode off, while `initialize` still marks every model `supportsAutoMode: true` (seen on
  2.1.312, 2026-10-28, with a project `settings.json`), so only this reply says.
- `{"subtype":"apply_flag_settings","settings":{"effortLevel":"low"}}` → empty success,
  and `applied.effort` follows. The flag layer is the process's alone: `settings.json` is
  not touched. An unknown level (`bogus`) is a success too, and changes nothing.
- Switching to `haiku` makes `applied.effort` null; back to `opus`, it is the level last
  applied, not the model's default.
- `--effort medium` at launch → `applied.effort` `medium`.

The VS Code extension writes a picked effort into the user's `settings.json`
(`updateSettings("userSettings", {effortLevel})`). Drakar sends it as a flag setting, so a
pick lasts for its session as the model's does.

## Lines beside the conversation (read from the 2.1.288 source, 2026-10-06; elicitations captured on 2.1.311)

What the CLI says that is not a block of the conversation, and what Drakar does with it.
Read out of the CLI's bundled JavaScript and the extension's (2.1.289). The two elicitation
rows were captured live on 2.1.311 (2026-10-27); the others are not seen on a live stream
yet:

| Line | Shape | Drakar |
| --- | --- | --- |
| `control_request` `elicitation` | Captured on 2.1.311 (2026-10-27, fixture `elicitation`, server `scripts/elicit-mcp-server.py`). A form: `mcp_server_name`, `message`, `mode: "form"`, `requested_schema` (the server's, unchanged), `property_order` (its top-level keys in the server's order). A URL: `mcp_server_name`, `message`, `mode: "url"`, `url`, `elicitation_id`. No `title`, `display_name` or `description` from a server that sets no `_meta`. | An MCP server asking the person. Sent whatever the client registered, and **waited on with no deadline**. The answer is the `control_response`'s `response`, `{action, content?}`: `{"action":"accept","content":{"team":"core","size":3,"api_token":"…","notify":true}}` reached the server unchanged (its tool result echoed it key for key, the integer and the boolean kept), and `{"action":"accept"}` answered the URL. The CLI does not write the answer to the session's JSONL itself; the token was there twice (`grep -c` 2), both in the tool result the server echoed it into (the `user` entry and its `api-request-blob`). Drakar shows it as a card and the person answers it: `accept` with the form's `content`, `accept` alone for a link they opened, `decline`, or `cancel` (`ClientMessage.answerElicitation`). It waits on the transcript (`Transcript.pendingElicitations`) until then, for as long as that takes, since the CLI sets no deadline; a `control_cancel_request` for its id, the turn's end or the process's exit takes it away. The note it leaves names the server and the question, never the answer. (The extension shows a card too, as of 2.1.354; an earlier note here said it declined every one.) |
| `system` `elicitation_complete` | `mcp_server_name`, `elicitation_id`, `uuid`, `session_id` | Captured on 2.1.311: sent when the server sends `notifications/elicitation/complete` for a URL elicitation, before the tool's result. Noted in the transcript as "`<server>` finished the step in the browser". |
| `control_request` `hook_callback`, `mcp_message`, `request_user_dialog` | | Sent only to a client that registered hooks, SDK MCP servers or `supportedDialogKinds` in `initialize`; Drakar registers none. Any subtype Drakar does not serve is answered `{"subtype":"error","error":"Unsupported control request subtype: <x>"}`, the SDK's own answer, so that nothing waits. |
| `result` with an `error_*` subtype | `errors: [String]` (`error_max_turns`, `error_max_budget_usd`, `error_during_execution`) | The reason is in `errors`, not `result`. A failed `success` (an API error) says it in `result`, after an `assistant` line of model `<synthetic>` saying the same. That line carries a top-level `error` (`rate_limit`, `authentication_failed`, `billing_error`, `server_error`, `invalid_request`); its transcript copy adds `apiErrorParams.rate_limit_info` (`resetsAt` epoch seconds, `rateLimitType` `five_hour` / `seven_day` / `seven_day_opus` …). Drakar draws it as a card, not a reply (`APIErrorNote`): a usage limit's reset comes from those params, else the session's last rejected `rate_limit_event`, else the text's `resets Dec 5 at 6am (Europe/Paris)`. Shown in red unless the last text already says it; an interrupt is not a failure. |
| `system` `api_retry` | `attempt`, `max_retries`, `retry_delay_ms`, `error_status`, `error` | The working indicator reads "Retrying (2/10)" until the next line. |
| `system` `status` `compacting` | `status: "compacting"`, then `compact_result` / `compact_error` | The working indicator reads "Compacting". |
| `system` `compact_boundary` | `compact_metadata: {trigger: auto \| manual, pre_tokens, post_tokens?}` | A note: "Conversation compacted (auto, 617K tokens before)". The transcript file writes the same line camelCased (`compactMetadata.preTokens`), which history does not read: it notes the `isCompactSummary` prompt instead. |
| `system` `notification` | `key`, `text`, `priority`, `color?`, `timeout_ms?` | A note, red when `color` is `error`. |

**Idle compaction never runs in Drakar's sessions** (read from the 2.1.316 binary,
2026-11-03). The CLI compacts a long conversation shortly before its prompt cache expires
(`idleCompaction`, on unless set false): 90 % into an hour's cache, only when the newest
request cached for an hour, auto-compact is on, the context holds at least 200k tokens
(`CLAUDE_CODE_IDLE_COMPACT_MIN_TOKENS`, floored at 100k) and no request has gone since. It
arms that timer only for a session it takes to be attended: interactive, or not a child
session and an entrypoint on a fixed list (`claude-vscode`, `claude-desktop`, `local-agent`,
the `remote*` ones…). Drakar's run `-p` and so are `sdk-cli`, which is not on it, so the
timer never arms. Setting `CLAUDE_CODE_ENTRYPOINT` to a listed one would misattribute every
request and change whatever else the CLI keys on it (and Drakar reads `claude-vscode` itself,
as "Show in VS Code"), so Drakar does it instead: it sends `/compact` when idle, by the same
rules (`IdleCompaction`, `AgentSession.compactIfIdle`). In an SDK session the CLI would not
compact either but write the summary in the background and swap it in at the next prompt
("Compacted using a summary written while you were away"); a plain `/compact` is what a
client can send.

## Plans, todos and subagents (verified 2026-10-06, 2.1.288; extension 2.1.289)

Captured live on `haiku` (fixtures `plan-request` and `subagent-and-todos`).

**ExitPlanMode** arrives as a `can_use_tool` with `input: {plan, planFilePath}` (the plan is
also written to `~/.claude/plans/<slug>.md` first), `requires_user_interaction: true` and no
suggestions. The extension's three answers, which Drakar's plan panel sends as they are:

| Choice | Answer |
| --- | --- |
| Yes, and auto-accept edits (or "use auto mode" when the model takes it) | `set_permission_mode` `acceptEdits` (or `auto`), then `allow` with the input unchanged. The extension retries in `acceptEdits` when `auto` is refused; Drakar offers `auto` only when the model reports `supportsAutoMode`, and a refusal shows under the mode pill. |
| Yes, and approve edits manually | `allow` with `updatedPermissions: [{type: setMode, mode: default, destination: session}]` |
| No, keep planning | `deny`, `message: "User chose to stay in plan mode and continue planning"`, `interrupt: true`: the CLI writes its own rejection, `[Request interrupted by user]`, and an interrupted result |
| Send feedback and keep planning | `deny`, `message` the extension's rejection prefix ("…The user provided the following reason for the rejection:", then a space) and the feedback, no `interrupt`: Claude reads it and plans again |

**TodoWrite** is deferred (a `ToolSearch` loads it first) and carries the whole list each
time: `{todos: [{content, activeForm, status: pending | in_progress | completed}]}`. The
structured result has `oldTodos` and `newTodos`. It is offered only to older models: the CLI
(2.1.288 and 2.1.296 alike) lists it, and the `Task*` tools, for a fixed set ending at the
Claude 4 family, or with `CLAUDE_CODE_ENABLE_TODO_TOOLS`. A Claude 5 session has neither, so
Drakar's todo card and strip only show for 4.x models.

**Agent** (the Task tool): the model picks the foreground or the background.

- In the **background** the tool result comes at once ("Async agent launched…", structured
  `{isAsync: true, status: "async_launched", agentId, outputFile}`), the turn may end, and
  nothing from inside the subagent is forwarded.
- In the **foreground** the CLI forwards, with `parent_tool_use_id` set to the Agent call's
  id, the subagent's prompt (a `user` text line, with `subagent_type` and `task_description`)
  and its tool calls and results, **but none of its text or thinking** without
  `--forward-subagent-text`. The tool result is the report inside a "[Subagent hand-back]"
  frame; the structured result has it clean in `content[].text`, with `status: "completed"`,
  `totalTokens`, `totalToolUseCount`, `totalDurationMs`.
- Either way, `system` lines follow it: `task_started` (`task_id`, `tool_use_id`,
  `description`, `is_backgrounded`, `spawn_depth`, `task_type: local_agent`), `task_progress`
  (`usage: {total_tokens, tool_uses, duration_ms}`, `last_tool_name`, `description` such as
  "Running Find all…"), `task_updated` (`task_id` and `patch: {status, end_time}` only), and
  `task_notification` (`status`, `summary`, `usage`, `output_file`). A background agent's
  end also arrives as a `<task-notification>` user text. `background_tasks_changed` lists
  what runs in the background, the whole set each time (`task_id`, `task_type`,
  `description`): Drakar keeps it for the agent map's background tasks, the subagents in it
  left to the tree. A `can_use_tool` asked from inside a subagent carries `agent_id`, its
  `task_id`, which is how the extension's agent map says an agent waits on a permission
  (read from the 2.1.332 webview, not captured).
- A **fork** (`subagent_type: "fork"`, 2.1.302 and later) behaves differently: see "2.1.308".

## Task controls (verified 2026-10-28, 2.1.312)

Captured live on `claude-haiku-4-5-20251001` with Drakar's arguments plus `--setting-sources
project`, in a scratch folder, from an environment with no `CLAUDE*` variables but
`CLAUDE_CONFIG_DIR` (fixtures `task-controls` and `subagent-file`; every `can_use_tool` was
answered `allow`). Three control requests, all answered at once, none of them starting a turn:

| Request | Case | Reply |
| --- | --- | --- |
| `{subtype: "background_tasks", tool_use_id}` | a running foreground Bash | `success`, `{backgrounded: true}` |
| | a call that already finished | `success`, `{backgrounded: false}` |
| | a session with `CLAUDE_CODE_DISABLE_BACKGROUND_TASKS=1` | `error`, "Background tasks are disabled in this session." |
| `{subtype: "get_task_output", task_id}` | a background Bash still sleeping | `success`, `{output: "", total_bytes: 0, truncated: false}` |
| | the same after its `task_notification` | `success`, `{output: "\n[exited with code 0]\n", total_bytes: 22, truncated: false}` |
| `{subtype: "stop_task", task_id}` | a running foreground Bash, a running foreground `Agent` | `success`, `{}` |
| | an unknown ID (`bnotatask`) | `success`, `{}` |

- **When a foreground Bash becomes a task.** Its `task_started` (`is_backgrounded: false`,
  `task_type: local_bash`) comes about 3 s after the command starts: 3.0 to 3.1 s after the
  permission answer for all three in the captured run, a subagent's Bash among them, and the
  same in an earlier run. Before then there is no task to stop or move, so a command that
  ends sooner never gets one. A subagent's Bash has `owned_by_subagent: true` and
  `parent_task_id`.
- **Moving a call.** `background_tasks_changed` (listing it) and `task_updated` with
  `patch: {is_backgrounded: true}` arrive with the reply. The tool result is not at once: it
  follows about 1 s later, and the turn goes on. Its text is "Command was manually
  backgrounded by user with ID: `<task_id>`. Output is being written to:
  `<tasks folder>/<task_id>.output`. If it is still running after 30m in the background, it
  will be stopped and you will be notified.", and its structured result has
  `backgroundTaskId` and `backgroundedByUser: true`. When the command ends, `task_updated`
  (`status: completed`), `task_notification` (`completed`, summary "Background command
  "…" completed (exit code 0)") and an empty `background_tasks_changed` arrive, then a turn
  nobody prompted (`system/init`, a reply, a `result` with `origin.kind:
  task-notification`), as for a fork.
- **A Bash the model starts with `run_in_background: true`** (seen 2026-11-28 on 2.1.325, in
  the session host's logs: 7 such calls across sessions). Its `task_started` comes with the
  call, already `is_backgrounded: true` (`task_type: local_bash`, `description` the call's).
  The result is at once, "Command running in background with ID: `<task_id>`. Output is
  being written to: `<path>`…", with `backgroundTaskId` in the structured result. Its end is
  the same as for a moved call: `task_notification` with `output_file`, an empty
  `background_tasks_changed`, then the unprompted turn opening with `system/init`. The
  transcript file keeps none of the `task_*` lines: only that tool result
  (`toolUseResult.backgroundTaskId`) and, later, a user line holding `<task-notification>`
  with `<tool-use-id>` and `<status>`. History alone says a task ran in the background only
  by pairing those two.
- **Task output.** The tail of the task's `.output` file, at most its last 8192 bytes
  (`truncated` past that), which the CLI ends with `[exited with code N]` once the command
  exits. A command that prints nothing reads empty while it runs. The file's path is in the
  backgrounded call's result ("Output is being written to: <path>.") and in the task's
  `task_notification` `output_file`. Drakar reads that file's tail itself, the same 8192
  bytes, and sends `get_task_output` only when it knows no path: every request and its reply
  would otherwise land in the session host's log, once a second.
- **A stopped task** reports two statuses: `task_updated` has `patch.status: "killed"` (with
  `end_time`), then `task_notification` has `status: "stopped"`, both before the empty
  success. The same for a Bash and an `Agent`. The Bash inside a stopped `Agent` gets only a
  `task_notification` `stopped` (`output_file: ""`). The turn is not interrupted: the call
  gets its result and the model replies, ending on an ordinary `success` result. A stopped
  Bash's result is `is_error`, "Exit code 137\n\n[killed]"; a stopped `Agent`'s is
  `is_error`, "[Request interrupted by user for tool use]" (`tool_result_meta`
  `non_execution_kind: interrupted`), and its subagent's Bash gets the usual "The user
  doesn't want to proceed…" rejection.
- **Refusals.** The only one seen is the disabled one above. `stop_task` treats an ID it can't
  find, or a task that already ended, as done: its handler swallows those two errors and
  answers an empty success. So the extension's "The agent could not be stopped. It may have
  finished already." needs a rarer error, read from the binary and not seen: a task owned by
  another agent, a type that can't be stopped, an ambiguous ID. The other refusals, also
  read and not seen: "stop_task: task_id must be a string", "background_tasks: tool_use_id
  must be a string", "get_task_output: task_id must be a string", and "get_task_output: no
  shell or Monitor task with that task_id in this session" (an ID that is neither a shell
  task of this session nor shaped like one).
- **With background tasks disabled** a foreground Bash gets no `task_*` lines at all (none in
  8 s of a 10 s sleep), and the model's Bash input has no `run_in_background`. The
  extension's condition for "Run in background" (a foreground `task_started`) is then never
  met; the refusal comes only to a request sent anyway.
- **The subagent's file.** `<session transcript minus .jsonl>/subagents/agent-<agentId>.jsonl`,
  and the stream's `task_id` is that `agentId` (`a7b2244ac3d1175c6` in both). Its
  conversation lines (prompt, attachments, assistant, tool results) all have `isSidechain:
  true`, but the request lines written since 2.1.300 (`api-request-shape`,
  `api-request-blob`, `api-request`) have no `isSidechain` key. The `.meta.json` beside it
  has `toolUseId`, `agentType`, `requestShape: foreground` and, after a stop,
  `stoppedByUser: true`. A stopped subagent's file ends on the rejected call and
  `[Request interrupted by user for tool use]`, with no closing text.

## Rewind (verified 2026-10-29, 2.1.312)

Captured live on 2026-10-29 on `claude-haiku-4-5-20251001` with Drakar's arguments plus
`--setting-sources project`, in a scratch folder, from an environment holding only `HOME`,
`PATH`, `USER`, `TMPDIR` and `CLAUDE_CODE_ENABLE_SDK_FILE_CHECKPOINTING=true` (fixtures
`rewind` and `rewind-history`; every `can_use_tool` was answered `allow`). Each prompt was
sent with a `uuid` of the driver's, as Drakar sends one. `CLAUDE_CONFIG_DIR` was left unset:
set to `~/.claude`, the same folder, the CLI looks for a keychain item named after a hash of
the folder (`Claude Code-credentials-<hash>`, by the items in this Mac's keychain) instead of
`Claude Code-credentials`, and every turn answers "Not logged in · Please run /login" with a
`success` result.

One control request, answered at once and starting no turn:
`{subtype: "rewind_files", user_message_id: <a prompt's uuid>, dry_run: Bool}`.

| Case | Reply |
| --- | --- |
| dry run, files differ | `success`, `{canRewind: true, filesChanged: ["/p/a.txt", "/p/b.txt"], insertions: 0, deletions: 2}` |
| dry run, nothing differs | `success`, `{canRewind: true, filesChanged: [], insertions: 0, deletions: 0}` |
| rewind | `success`, `{canRewind: true, skippedLinks: 0}` |
| dry run, an unknown uuid | `success`, `{canRewind: false, error: "No file checkpoint found for this message."}` |
| rewind, an unknown uuid | `error`, "No file checkpoint found for this message." |
| dry run, no environment variable | `success`, `{canRewind: false, error: "File rewinding is not enabled."}` |
| rewind, no environment variable | `error`, "File rewinding is not enabled." |

Seven answers:

1. **The replies.** The table. A refused dry run is a `success` carrying `canRewind: false`
   and `error`; a refused rewind is a `control_response` with `subtype: "error"` and the same
   string as its `error`, with no `response` and no `canRewind`. `filesChanged` holds absolute
   paths; `insertions` and `deletions` count lines. A rewind's reply has no file list: the dry
   run is the only place the files are named. A rewind writes no transcript line (no
   `rewind_stand_in` either), and nothing else arrives on stdout.
2. **A live prompt keeps the uuid it was sent with.** Its transcript `user` line has that
   `uuid` (`aaaaaaaa-…`), and so does the `file-history-snapshot` written after it
   (`messageId`). On stdout it comes back as `command_lifecycle`'s `command_uuid` (`queued`,
   `started`, `completed`) and the turn's `result`'s `user_message_uuid` and
   `user_message_uuids` (`rewind` lines 7 and 17). `status`'s `user_message_uuids` and
   `thinking_tokens`' `user_message_uuid` carried it too, live; the fixture drops both lines.
3. **A resumed process can rewind to prompts from before it, even before its own first
   prompt.** A process started with `--resume=<id>` answered dry runs for A and B before any
   prompt, and after its own prompt C for A, B and C; the rewind for C worked. It rebuilds the
   file history from the transcript's `file-history-snapshot` lines and the backups in
   `<config>/file-history/<session id>/`. A new session with no prompt yet answers "No file
   checkpoint found for this message." for another session's prompt.
4. **The refusals.** "No file checkpoint found for this message." (a uuid the session has no
   snapshot for) and "File rewinding is not enabled." (the environment variable missing, before
   and after a turn), both seen. Read in the binary and not seen: "Failed to rewind:
   <reason>" (the restore threw) and "rewindFiles: no turn received yet". The second belongs
   to another copy of the handler; the one that answers stream-json checks only enabled, then
   the checkpoint.
5. **`--resume-session-at` keeps the message it is given.** The CLI keeps every message up
   to and including that uuid. For a fork that ends just before prompt B, pass the uuid of
   the message before it: B's `parentUuid` (here A's closing "Done." line). Given B's own
   uuid, the fork keeps B unanswered; the next prompt follows it, and the model carried out
   B's two Writes again before answering. The first prompt's `parentUuid` is null: there is
   nothing to keep.
6. **Both forms work.** `--resume-session-at=<uuid>` (as the SDK passes it) and
   `--resume-session-at <uuid>` gave the same fork. It works under stream-json without
   `--print`, though the binary's help for `--resume-drops-turn` says it is "Ignored outside
   print mode, like --resume-session-at". An unknown uuid ends the process before the
   `initialize` reply, with exit status 1: one `result` (`error_during_execution`,
   `is_error`, `errors: ["No message found with message.uuid of: <uuid>"]`), the same text on
   stderr, and no transcript.
7. **The fork's transcript.** With `--resume=<id> --fork-session --resume-session-at=<uuid>`
   the new session's id arrives on its first turn's `system/init`, and its file is written
   then: a fork that is never prompted leaves no transcript, though a `file-history/<new id>/`
   folder appears (as it does for the unknown uuid in answer 6). The file opens with `mode`,
   `atis-latch`, `tools-used` and a `file-history-snapshot` for every prompt of the original,
   those after the cut included (C), then two `queue-operation` lines, then a copy of every
   kept line: the same `uuid` and `parentUuid`, `sessionId` rewritten, one `promptId` for all
   of them (the new prompt's own), no `turnAttributionKey` on the copied prompts. Then the new
   prompt, whose `parentUuid` is the cut. The original's transcript is not touched, and the
   fork's backups are hard links to the original's. The fork can rewind its copied prompts
   too: a dry run for A in an unprompted fork listed `a.txt` and `b.txt`.

- **Where a rewind goes.** To the files as they were just before that prompt ran. Rewinding
  to A (which created `a.txt`) deleted `a.txt` and `b.txt`; rewinding to B after that brought
  `a.txt` back to "one", and `b.txt`, already gone, stayed gone (`rewind-b-dry` lists only
  `a.txt`, 1 insertion, 0 deletions). A file the checkpoint had not yet seen is deleted. That
  is the point a fork from the same prompt ends at (answer 5).
- **The fixtures' ids.** Sent prompt uuids are kept as sent, and session ids agree (session
  `…0001` is the same in both). The other message uuids were zeroed in each fixture on its
  own, so the same line can have two: A's "Done." is `…0106` in `rewind` and `…0224` in
  `rewind-history`, where the CLI wrote one uuid.
- **What is tracked.** Files the edit tools wrote (Write, here; the extension warns that Bash
  changes to other files are not undone). Each prompt gets a `file-history-snapshot` line
  (`messageId`, `trackedFileBackups` by relative path, each with `backupFileName`, `version`,
  `realParentDir`), each edit a `file-history-delta` (`trackingPath`, `snapshotMessageId`).
  Backups are `<hash>@v<n>` files under `<config>/file-history/<session id>/`; a file that did
  not exist yet has `backupFileName: null`.

## Permission rules (verified 2026-10-31, 2.1.312)

Measured live on 2026-10-31 against claude 2.1.312, in a scratch project with a local allow
and deny rule. One control request lists the rules; changing them goes outside the stream,
as the extension does it.

**`list_permission_rules`** (`{subtype: "list_permission_rules"}`, no other fields) answers
`{state: {rules, workspaceDirectories, originalCwd, managedOnly, errors?}}`:

- `rules[]`: `behavior` (`allow`, `deny`, `ask`); `source` (`userSettings`,
  `projectSettings`, `localSettings`, `flagSettings`, `policySettings`, `cliArg`, `command`,
  `session`, `mcpMount`, `toolsNarrowing`, `mcpServerPolicy`, `hostCredential`; Drakar reads
  any other string as unknown, not as a failure); `rule`, verbatim, which may hold invisible
  or control characters; `description?`, the CLI's reading as `{prefix, emphasis?, suffix?}`
  ("Any Bash command starting with **npm run test**"); `editability` (`persistent`,
  `session`, `readonly`); `notInEffect?`, true when managed settings pin
  `allowManagedPermissionRulesOnly` and this non-policy rule is ignored.
- `workspaceDirectories[]`: `{path, source}`.
- `managedOnly`: the session applies policy rules only.
- `errors?`: settings files skipped for parse errors, as `get_settings` reports them.

The real reply, for the project with a local allow and deny:

```json
{"state": {"rules": [
  {"behavior": "allow", "source": "localSettings", "rule": "Bash(npm run test:*)",
   "description": {"prefix": "Any Bash command starting with ", "emphasis": "npm run test"},
   "editability": "persistent"},
  {"behavior": "deny", "source": "localSettings", "rule": "Read(./secrets/**)",
   "editability": "persistent"}],
 "workspaceDirectories": [], "originalCwd": "/…/rules", "managedOnly": false}}
```

A session's own approvals ("always allow" for this session) and `--allowedTools` rules are
listed only by the process that holds them. For a session with no process, Drakar starts a
`claude` in its folder under its account, sends `initialize` and `list_permission_rules`, and
lets it go once answered or after 20 s (`PermissionRulesProbe`); that listing has the
settings files' rules only.

**Changing a rule**: `claude edit-permission-rules --json`, run in the session's folder, one
edit as JSON on stdin.

| Edit | stdin |
| --- | --- |
| Add | `{"op": "add", "rules": [1…100 strings], "behavior": …, "destination": "userSettings" \| "projectSettings" \| "localSettings"}` |
| Remove | `{"op": "remove", "rule": …, "behavior": …, "source": <one of those three>}` |

- **Success.** Exit status 0; the last stdout line is `{"ok": true, "warnings": [String],
  "stored": [String]}`. `stored` is the rules as written, which can differ from what was
  sent.
- **Refusal.** Exit status 1, the reason on stderr, ready to show. Seen: a rule already
  present (`"Bash(npm run test:*)" is already in the allow rules in project local
  settings`; the whole add fails, the other rules with it), `Bash()` (empty parentheses), a
  malformed rule, a remove of a rule that is not there, and a remove from `session`. Session
  rules can't be removed this way.
- **`CLAUDE_CODE_CHILD_SESSION`.** With it in the environment the command refuses ("cannot
  be changed from an editor started inside a Claude Code session"). Drakar removes it for
  this command only (`PermissionRuleEditor`).
- **The running session picks the change up by itself.** Nothing is sent to it: in a
  stream-json session, the listing showed an added rule 1.3 s after the command returned.
  The extension reads the listing again up to 14 times, 300 ms apart, until the change
  shows; Drakar does the same with a session's own process, and reads one fresh probe for a
  session with none.

## Plan (verified 2026-10-31, 2.1.312)

**`get_plan`** (`{subtype: "get_plan"}`, no other fields), measured against 2.1.312 on
2026-10-31, answers `{exists: false}` or `{exists: true, content, path}`. `content` is the
plan's text; `path` is its file, under the account's `plans/`. `path` is left out only on
connections that persist frames server-side, never on a process Drakar drives. Asking never
creates a plan.

Drakar's Session › Open Plan (⌥⌘P), and the plan panel's "Open Plan File", send it and open
`path` in the side editor. `{exists: false}`, `exists` with no `path`, no reply in 10 s, or a
refusal leave a notice in the conversation instead: "No plan in this session yet." or
"Couldn't read the plan."

Checked live in Drakar on 2026-11-01, 2.1.312, Opus 5.5:

- **`path` is ExitPlanMode's `planFilePath`.** The file Claude wrote its plan to, the
  `planFilePath` in its ExitPlanMode call, and `get_plan`'s `path` were the same
  `~/.claude/plans/<slug>.md`.
- **An edit to the plan file before approval reaches Claude, and may still be ignored.** The
  approval's tool result ("User has approved your plan…") quotes the plan as the file holds
  it at that moment, so a step added on disk was in what Claude received. Claude followed its
  own version anyway and skipped the added step, in the one try made. Editing the plan file
  is not a reliable way to change the plan; "keep planning" with feedback is.

## Prompts sent mid-turn, and the command list (verified 2026-10-06, 2.1.288)

Captured live on `haiku` (fixture `queued-prompts`).

- **A prompt can go at any time.** Sent while a turn runs, it is held, and taken at the next
  tool boundary (it joins the running turn: one `result` for both) or, in a turn with no
  more tool calls, once that turn's `result` is out (a turn of its own, with a fresh
  `system/init`).
- **A `uuid` on the user line** makes the CLI report it: `{"type":"command_lifecycle",
  "command_uuid":<uuid>,"state":…}` with `queued`, `started` (taken into a turn),
  `completed`, or `cancelled` / `discarded` / `refused`. Written with or without
  `--replay-user-messages`, which would also echo each user line back (`isReplay: true`);
  Drakar does not pass it and places a queued prompt on `started`, as the extension's
  webview does.
- **Cancel** one before it is taken with `{"subtype":"cancel_async_message","message_uuid":…}`,
  answered `{"cancelled": true}` and a `cancelled` lifecycle line.
- **`interrupt` with `cancel_queued: true`** stops the turn and drops what was queued,
  answered `{"still_queued": [], "cancelled": [<uuid>…]}`. Drakar's Stop sends it.
- **An `interrupt` kills the background subagents too**, unless `initialize` carried
  `"perTaskStopAffordance": true`, which says the client can stop each task by itself
  (`stop_task`). Tried both ways on 2.1.354 (2026-12-21): without it a background agent ended
  `killed`; with it only the foreground call stopped, and the agent ran on to `completed`.
  Drakar sends it, its cards having a Stop of their own.
- **The queue is in the CLI's memory alone.** A process that dies loses it, so Drakar puts the
  person's own prompts back in the composer.
- **The command list** in `initialize`'s `commands` holds the skills and about 58 of the
  CLI's own (`builtin: true`: `compact`, `context`, `clear`, `model`, `usage`, `code-review`…),
  plus internal ones named `__…`, which the `/` menu leaves out. `system/commands_changed`
  carries a new list, same shape, when skills or plugins reload mid-session.

## Attachments (verified 2026-10-06, 2.1.288; extension 2.1.289)

A user line's `content` may carry images and documents ahead of the text, as the
extension's composer sends them (its `+` menu, paste and drop). Checked live on `haiku`: it
read a red PNG's colour and a text document's contents.

```jsonc
{"type":"image","source":{"type":"base64","media_type":"image/png","data":"iVBOR…"}}
{"type":"document","source":{"type":"base64","media_type":"application/pdf","data":"JVBER…"},"title":"spec.pdf"}
{"type":"document","source":{"type":"text","media_type":"text/plain","data":"…the file's text…"},"title":"notes.txt"}
{"type":"text","text":"the prompt"}
```

Order: the editor's context blocks, then the attachments, then the text, which is left out
when it is empty and nothing else is text. The transcript file keeps the blocks as sent,
base64 and all, which is how history shows a prompt's images. Drakar scales an image to
2000 px on its long edge (JPEG when the PNG passes 3.5 MB) and converts a format the API
does not take (a clipboard screenshot is TIFF) to PNG before sending; text files over 1 MB
and PDFs over 30 MB are refused. The CLI has image compression of its own ("Unable to
resize image…"), not relied on.

## Images in tool results (read from transcripts 2026-11-28, 2.1.33x)

A `tool_result`'s `content` array may hold `image` blocks, shaped as a prompt's are. Three
shapes turn up in real transcripts:

- **An image alone**: a `Read` of a screenshot. No file is named; the bytes are all there is.
- **Image, `[Image: source: <path>]`, then the tool's text**: an MCP tool's picture. The
  CLI saved a copy under `<projects>/<folder>/<session>/tool-results/mcp-<server>-blob-…jpg`
  and names it in a text block of its own; the n-th such line names the n-th image.
- **Text, then one image per page**: a `Read` of a PDF (`PDF pages extracted: 3 page(s)…`).

`toolUseResult` repeats the blocks, base64 and all. Drakar shows each image as a thumbnail
on the card (`ToolResultImage`), takes the `[Image: source:]` lines out of the text, opens
the saved copy (or the bytes, written to a temporary file) in Quick Look, and gives
`drakar_read_transcript` each image's size and file. ACP tool content may carry
`{"type":"image","mimeType","data"}`, read the same way for Antigravity.

## Signing in (checked 2026-12-14, 2.1.346)

A login can run out for good: the API then refuses each request with an `assistant` line
of model `<synthetic>`, `error: authentication_failed`, `isApiErrorMessage: true` and the
text "Failed to authenticate: this login reached its time limit and cannot be renewed. Run
`claude auth login` to sign in again, or use `claude setup-token` and set
CLAUDE_CODE_OAUTH_TOKEN for unattended jobs". The turn's `result` repeats the text.

- `claude auth status` prints JSON, signed in or not: `loggedIn`, `authMethod`,
  `loginExpiresAt` (ISO 8601 with milliseconds, `null` when signed out), `email`,
  `orgName`, `subscriptionType`, `configDirectory`. It exits 1 when signed out
  (`CLAUDE_CONFIG_DIR=$(mktemp -d) claude auth status`), with the JSON all the same.
- `claude auth login` (`--claudeai` default, `--console`, `--sso`, `--email`) signs in
  through the browser, or asks for a pasted code. Drakar runs it in a terminal-pane tab
  with the account's `CLAUDE_CONFIG_DIR`, the executable straight in the PTY, so its own
  exit status is read (`SignInStore`).
- **Unverified:** whether a process already running picks up a login made since. The
  refused session's account read as signed in minutes after its refusal while its process
  still ran; nobody sent through that process to see. Drakar's Retry restarts the process
  to be safe (`AgentSession.retryAfterSignIn`).

## Observed details worth knowing

- **Read-only commands never ask.** `echo amiral` ran with no `can_use_tool`; `touch`
  asked. What asks is the CLI's permission engine plus the user's settings, not ours.
- `permission_suggestions` are ready-made "always allow" choices (`addRules` to
  `localSettings`, `addDirectories` for the session, `setMode acceptEdits`). Offering them
  is how the extension's "don't ask again" buttons work.
- `--setting-sources project` keeps user-level hooks and plugins out of a spike run. A
  real session must not pass it: the user's settings are the point.

## Resuming (verified 2026-10-03, 2.1.288)

`--resume=<id>`, run from the session's own folder (the id is resolved against that
folder's project directory), keeps the **same** session id under stream-json and appends
to the same transcript; the model has the earlier turns. It does **not** replay the
history on stdout: no `user` or `assistant` lines for past turns. A UI draws the past from
the transcript file, `<config>/projects/<encoded cwd>/<id>.jsonl`, whose `user` and
`assistant` entries have the stream's shapes (assistant entries one block per line, as
live), plus `ai-title` entries for the title. One id can have a transcript under two
config directories, when a session was resumed after switching `CLAUDE_CONFIG_DIR`.

`--fork-session` with `--resume` continues a copy under a new id, which is how Drakar
opens a session another process has open (the registry at `<config>/sessions/<pid>.json`
says which; Armada's `docs/claude-code-sessions.md` describes it).

## Session titles (verified 2026-10-06, 2.1.288; extension 2.1.289)

A transcript carries two kinds of title line. `ai-title` (`aiTitle`) is the CLI's own
summary, written again as it refines it. `custom-title` (`customTitle`) is a name given
with `/rename`, `--name` or `rename_session`; every writer of one also writes an
`agent-name` line with the same text. The newest `custom-title` wins, and an `ai-title`
never replaces it, even a newer one: the extension's session list reads them that way,
and so does Drakar (`Transcript.title`, `SessionIndex`).

- **A fork copies the original's title.** `--fork-session` starts the new transcript with
  the original's `ai-title` line, verbatim, and keeps it after the fork's own turns, so a
  fork and its original list under the same title unless the fork is named.
- **`--name=<name>`** (one argument, so a name starting with a dash is not read as a flag)
  names a new session or a fork: a `custom-title` line at the head of the transcript,
  written again later. A session started with a name gets no `ai-title` at all.
- **`rename_session`** names a running session, as the extension sends it:

  ```jsonc
  {"type":"control_request","request_id":"…","request":{"subtype":"rename_session",
    "title":"Plum","source":"host","session_id":"<id>"}}
  ```

  The CLI answers `control_response` success at once and appends `custom-title` and
  `agent-name` lines. The process keeps the name for its own later writes.
- **No `ai-title` under stream-json unless asked** (checked 2026-12-13, 2.1.346): none of
  the `sdk-cli` transcripts on the developer's Mac had one, while the extension's, Claude
  Desktop's and the terminal's did. The extension asks with `generate_session_title` after
  each of the person's first prompts, until a title comes, three at most:

  ```jsonc
  {"type":"control_request","request_id":"…","request":{"subtype":"generate_session_title",
    "description":"<the prompt's text>","persist":true}}
  ```

  The CLI answers `{"title":"Mac CLI wrapper session names"}` (null when it made none) a few
  seconds later, and with `persist` appends the `ai-title` line itself. Drakar asks the same
  way (`AgentSession.asksTitle`), Settings › Agents › Title sessions allowing.
- **A sidecar, `<projects>/<encoded cwd>/<id>/custom-title.json`** (`{"customTitle":…}`,
  mode 0600 in a 0700 folder), is written beside the transcript by a rename. The CLI's
  `/resume` list takes a `custom-title` from the transcript's tail first, then the
  sidecar, then one from its head. Renaming a session no process has open therefore takes
  both: the line appended to the transcript, and the sidecar rewritten (Drakar's
  `SessionTitle.write`), or the sidecar's old name returns once the line is no longer
  near the end.

## Ending another process's session (verified 2026-10-06, 2.1.288; extension 2.1.289)

How "Move to This Window" takes a session from the app running it. A headless
stream-json `claude` signalled while idle exits in about a second: SIGINT with status 0,
SIGTERM 143, SIGHUP 129. Each time its `sessions/<pid>.json` and the `.key` beside it are
removed and the transcript ends whole (`cost-state` last). SIGTERM mid-turn is clean too:
during thinking, nothing is left half-written; during a Bash call, the CLI kills the
tool's child (exit 137) and writes a `tool_result` with its partial output before
exiting, and a resume reads that turn as cut short. The CLI's own debug log shows the
shutdown is graceful: MCP servers exit cleanly and SessionEnd hooks run.

The VS Code panel whose process got **SIGINT shows nothing**. After **SIGTERM** it shows
"Claude Code process exited with code 143" and the stderr tail. Either way **the next
message typed there resumes the same id** (`--resume=<id>`, a new pid, the same
transcript) without a word. The registry entry can appear already `busy`. So the app a
session moved from can take it back at any time. Drakar sends SIGTERM, which leaves that
panel saying the process ended, and a window running a session gives way the moment
another process registers it (`OpenSessions.liveChanged`).

A `claude` started from a VS Code session's shell registers as `claude-vscode`: the
entrypoint comes from the environment it inherits.

## What the extension passes as of 2.1.288

Read off its running processes on 2026-10-03, beyond the arguments above:
`--setting-sources=user,project,local`, `--thinking-display summarized`,
`--max-thinking-tokens 31999`, `--replay-user-messages` (the CLI echoes prompts back),
`--enable-auth-status`, `--no-chrome`, `--debug --debug-to-stderr`, and the user's
permission mode. Drakar passes `--thinking-display summarized`: without it thinking
blocks arrive with their text withheld; with it they stream as `thinking_delta` text
(checked on 2.1.288). It passes none of the others yet.

`result.total_cost_usd` is the session's running total, not the turn's (settled 2026-11-28,
2.1.332): one process's three turns read 0.0801, 0.0806, 0.0812 (fixture
`interrupt-keeps-queue`). The CLI also writes it to the transcript file as `cost-state` lines
(`totalCostUSD`, with durations and per-model usage) and restores it from them on `--resume`,
so the total carries over processes. It falls after a rewind's fork, a new session whose count
starts again; `Transcript.costUSD` adds what came before when it falls.

## Context usage (measured 2026-10-04, Claude Code 2.1.288)

`{"type":"control_request","request_id":…,"request":{"subtype":"get_context_usage","detail":"summary"}}`
is answered by the process that owns stdin, with `totalTokens`, `maxTokens` (the window:
200000 for the haiku session measured; a `[1m]` variant was not measured) and `categories`
(`name`, `tokens`, `color`, `kind`). `kind` is `used`, `deferred` or `free`; `isDeferred:
true` appears only on deferred categories, never as `false`. The deferred ones (MCP and
system tools, together larger than the whole prompt in the capture) and "Free space" are
listed but are not part of `totalTokens`, so a breakdown has to drop them by `kind`.
Mid-turn: answered in 35 ms (before the turn's
`result`). Between turns: 19 ms. `summary` made no `count_tokens` calls (`--debug` wrote
nothing to stderr in this build, so this rests on the timing: 35 and 19 ms in one run, not
a network round trip). Drakar asks after every `result`. Capture: `Fixtures/context-usage.jsonl`.

## Prompt cache (checked 2026-10-06, Claude Code 2.1.289)

An `assistant` line's `message.usage` splits what the request wrote to the cache by how
long it stays: `cache_creation: {ephemeral_5m_input_tokens, ephemeral_1h_input_tokens}`,
summing to `cache_creation_input_tokens`. A subscription session measured wrote only to
the hour-long cache. Transcript lines carry the same object and a `timestamp`. Nothing
reports the cache between requests, so Drakar reckons it as the VS Code extension's webview
does: from when the request behind the newest main-thread message was sent (the prompt or
tool result before it, else the message's arrival), for an hour if that message wrote any
hour-long tokens, five minutes if it wrote five-minute ones, the earlier TTL if it only read,
and unknown if it neither read nor wrote. A compaction makes it cold until a newer message.

## 2.1.296 (checked 2026-10-12)

The same scenarios run on 2.1.288 and 2.1.296 with Drakar's arguments (a tool turn with a
permission, Esc and Stop with a prompt queued, model and mode changes, context usage, rename,
a subagent, plan mode) decode alike: no new message type, no field Drakar reads gone. What
changed is additive and Drakar ignores it:

- New `system` subtypes: `permission_check_status` (`checking` once a tool's permission check
  has waited about four seconds, then `done`; marked internal) and `file_attachments_missing`
  (for prompts sent with `file_attachments`, which Drakar does not use).
- `task_*` and `background_tasks_changed` lines carry a `run_id`. A long foreground Bash
  command now has `task_started` and `task_notification` lines too (`task_type: local_bash`,
  `is_backgrounded: false`, `status: stopped` when interrupted); Drakar keeps them under the
  call and draws them only on a subagent's card.
- `result` gained `safety_stops`, `first_request_input_tokens` and `request_sent_wall_ms`;
  stream events carry `api_message_id`; a thinking block says its `thinking_display`.
- The `haiku` alias now resolves to `claude-haiku-5-5` (2.1.288: `claude-haiku-4-5`), and
  `set_model` to it switches a session off the models `TodoWrite` is offered to.
- A standalone `sleep N` in Bash is refused by the CLI ("Blocked: standalone sleep"); the
  model may also choose to background it. Captures that need a long command use
  `python3 -c 'import time; time.sleep(N)'` and ask for the foreground.
- The extension now passes `--permission-prompt-tool=stdio` as one argument; Drakar's two
  arguments are the same to the CLI.

## 2.1.308 (checked 2026-10-22)

The 2.1.296 scenarios were run again on 2.1.296 and 2.1.308 with Drakar's arguments, plus a
fork subagent and two prompts queued as content blocks. Both versions decode with no new
message type. Permission answers, Esc and Stop with a queued prompt (`aborted_tools`, the
`still_queued` and `cancelled` lists), mode and model changes, `get_context_usage`,
`rename_session`, a foreground `general-purpose` subagent and plan mode's `ExitPlanMode` all
match 2.1.296 line for line. What changed:

- **Fork subagents.** The model is now offered `subagent_type: "fork"`, and the CLI's system
  prompt encourages it ("Reach for it when research or multi-step implementation work would
  otherwise fill your context"); 2.1.296 refuses one ("Agent type 'fork' not found"). A fork
  always runs in the background (`task_started` `is_backgrounded: true`,
  `subagent_stats.requested.unset`): the `Agent` call's result is "Async agent launched…"
  and the turn ends. Then, with `parent_tool_use_id` set to the call's id, the fork's lines
  arrive between turns: its tool calls and results, and, unlike a foreground subagent, **its
  thinking and text too**. No prompt line is forwarded (`task_started` carries `prompt`).
  `task_progress`, `task_updated` and `task_notification` follow as for any subagent, and
  `background_tasks_changed` lists the fork while it runs.
- **A turn nobody prompted.** When the fork finishes, the CLI answers its notification at
  once: a fresh `system/init`, the main thread's reply, and a `result` with
  `origin: {kind: "task-notification", producer: "session-task", runId}`. No
  `<task-notification>` user line reaches stdout; the transcript file has it (with an
  `origin` key) and history shows it as a "Background task" note. Until 2026-10-22 Drakar
  marked a session running only when it sent a prompt, so during this turn the row read idle
  and Esc and Stop did nothing. Every turn opens with a `system/init`, and Drakar now takes
  it as a turn starting (captured as the `fork-subagent` fixture). `CLAUDE_CODE_FORK_SUBAGENT=0`
  would turn forks off; Drakar does not set it.
- **Prompts queued as content blocks** (2.1.299). Two prompts sent mid-turn with `content`
  arrays still run as one turn and one transcript line, but the first block now ends with a
  newline, so the model reads them apart. Drakar shows each on its own `started` lifecycle,
  as before.
- **Larger transcripts** (2.1.300). The file now holds what each API request carried:
  `api-request-shape` (the system prompt and tool schemas, about 120KB, written again
  whenever the tool set changes, for example on entering plan mode), `api-request` (about
  1-3KB per request), `api-request-blob` (the request's new content), plus `atis-latch` and
  `cost-state` lines. The same short scenario's file grew from about 250KB to 400KB (plan
  mode: 270KB to 540KB). History, `SessionIndex` and `TranscriptTail` skip these types. The
  64KB tail still found the newest usage, closing text and unanswered calls in every capture,
  because the request lines come before the reply they lead to. A tail read while a new
  shape line is the last thing written sees no usage until the reply lands. Folding a whole
  400KB file took about 20ms.
- Additive fields, which Drakar ignores: `system/init` has `additional_directories`,
  `original_cwd` and `user_message_uuids`; `result` has `origin` (above) and
  `subagent_stats.by_type`; the `initialize` reply has `mcpInstructions`.
- New literals in the binary, none of them seen on stdout in these runs: `system`
  `checkpoint_done` (an ephemeral marker for uploaded client events) and `rewind_stand_in`
  (a transcript line a rewind appends, empty `content`). Drakar reads a transcript in file
  order and would skip either.
- 2.1.304's `decider: "person"` concerns mods, the CLI's own UI extensions, not
  `--permission-prompt-tool stdio`: `can_use_tool` requests and their answers (Bash, Write,
  `ExitPlanMode`) are unchanged.

## 2.1.312 (checked 2026-10-28)

The 2.1.308 scenarios were run again on 2.1.308 and 2.1.312 with Drakar's arguments, from an
environment with no `CLAUDE*`, `ANTHROPIC*` or `MCP_*` variable but `CLAUDE_CONFIG_DIR`
(the transcripts say `entrypoint: sdk-cli`): a tool turn with a permission, Esc and Stop with
a prompt queued, two prompts queued as content blocks, model and mode changes
(`bypassPermissions` refused as `bypass_not_launched`), `get_context_usage` before and
between turns, `rename_session`, a foreground `general-purpose` subagent, a fork and its
notification turn, and plan mode's `ExitPlanMode`, four times on each. Both decode with no
new message type and no new `system` subtype: fed through `StreamMessage` and
`ClaudeTranslator`, nothing landed as `.unknown`, and the only `.other` were the `system`
subtypes 2.1.308 already sends (`thinking_tokens`, `background_tasks_changed`,
`session_title_changed`); no content block, stream event, delta or control request did. The
`initialize` reply (its `models` and `commands` entries too), every control reply,
`can_use_tool`, `command_lifecycle`, the `task_*` lines, the interrupts' `still_queued` and
`cancelled`, and the fork's `origin` have the same keys on both. The transcripts fold
alike: the same kinds of entries (their counts differ only where the model did), the
rename's title, the last prompt, and a context reading from the tail. The requests in "Task
controls" were captured on 2.1.312 only; their subtypes are in the 2.1.308 binary too. What
changed is additive and Drakar ignores it:

- `result` has `model_usage_since_last_result`, shaped as `modelUsage`, and each
  `modelUsage` entry splits its cache writes into `cacheCreationEphemeral5mInputTokens` and
  `cacheCreationEphemeral1hInputTokens`.
- `rate_limit_event`'s `unifiedWindows.five_hour` and `seven_day` each carry their own
  `status`, and `surpassedThreshold` once past one. `AccountUsage` reads `utilization`,
  `resetsAt` and the top-level `status` and `rateLimitType`, which are unchanged.
- Transcripts have `tools-used` lines (`{type, tools, sessionId}`, the names of the tools
  used so far, written again as the list grows). History, `SessionIndex` and
  `TranscriptTail` skip the type.
- New literals in the binary, none of them seen on stdout in these runs: a `post_turn_memory`
  task type (the background memory save, "saving memories", now run as a task; its `task_*`
  lines would name no `tool_use_id`, and Drakar keeps only task lines it can tie to a call);
  `system` `inherited_asks_settled` (remote transport only) and `turn_began_before_init`
  (the runner's activity tee, under `CLAUDE_CODE_TEE_SDK_STDOUT`); a `ui_prompt_paint` host
  request beside `ui_prompt_fill` and `ui_prompt_suggest`, for clients that register prompt
  surfaces (Drakar would refuse it as any request it does not serve); `submit_survey_feedback`,
  a request an SDK client sends; and a `project_doc_reads` transcript attachment.
- **Not a change, but seen once:** in one plan-mode run of four on 2.1.312, the model wrote
  its plan to a file it named itself in `<config>/plans/` instead of the path the
  `plan_mode` attachment gave it, so the write was asked (`decision_reason_type: mode`) and
  `ExitPlanMode` came with `input: {}`. The CLI fills `plan` and `planFilePath` from the
  session's plan file, and there was none; the result was "User has approved exiting plan
  mode. You can now proceed.", with `plan: null` in the structured result. The other runs, on
  both versions, wrote to the path given and carried `plan`. The reminder and that empty-plan
  result are in both binaries, so this is the model, not the release; Drakar's plan card
  then has no plan to show.
- Between the two, npm published 2.1.309 to 2.1.311; on 2026-10-28 2.1.312 was `latest` and
  `next`, 2.1.308 still `stable`. Of their changelog items, 2.1.311's "`claude -p` and SDK
  sessions saving transcript messages out of order" touches what Drakar reads; the transcripts
  above were in order on both. `make extension-diff` against the 2.1.311 snapshot shows only
  nine settings for auto mode (`autoMode.*`, `permissions.disableAutoMode`,
  `skipAutoPermissionPrompt`, `useAutoModeDuringPlan`); its requests and strings are unchanged.

## Raw captures

The captures this was written from are trimmed into
`apps/apple/Packages/DrakarKit/Tests/DrakarKitTests/Fixtures/`. Signatures, the init
payload's tool and server lists, and local paths were cut; the shapes were not.

Checking a new release (done for 2.1.296 on
2026-10-12, 2.1.308 on 2026-10-22 and 2.1.312 on 2026-10-28): the installer keeps earlier versions in `~/.local/share/claude/versions/`, so
`strings` the old and new binaries and diff their `subtype:"…"` and `type:"…"` literals for
what is new. Then run the same scripted scenarios on both with `ClaudeCommand`'s arguments
plus a pinned `--model claude-haiku-4-5-20251001` and `--setting-sources project`, in a
scratch folder, and compare the key sets per message type; a throwaway test that feeds the
lines through `StreamMessage` and `ClaudeTranslator` shows anything that lands as `.unknown`
or `.other`. Pin the model by id: the `haiku` alias moves between releases and takes
`TodoWrite` with it. Plan-mode runs leave a plan in `~/.claude/plans/`; delete it, and the
scratch folders' transcripts under `~/.claude/projects/`. To interrupt during a command,
wait for its `can_use_tool` and answer it first; interrupting while the request is pending
is also a valid scenario, but a different one (`control_cancel_request`). The 2026-10-22
driver also asked for a fork (`subagent_type: "fork"`) and waited past the first `result`
for the notification turn.

The same pass covers the extension's UI: `make extension-diff` lists what the installed
extension changed since the snapshot in `docs/extension-surface/` (requests its webview
sends, UI copy, settings), and `docs/extension-parity.md` records what Drakar does about
each request.

The changelog gives no dates; `npm view @anthropic-ai/claude-code time --json` does (publish
times, UTC), and `dist-tags` separates `latest` from `stable`. The changelog items between
2.1.296 and 2.1.308 that touch Drakar (2.1.299 queued content blocks, 2.1.300 larger
transcripts, 2.1.302 fork subagents, 2.1.304 mods) were all observed on 2026-10-22: see
"2.1.308". That day 2.1.308 was `latest`, `stable` and `next` at once; 2.1.297 and 2.1.298
were never published.
