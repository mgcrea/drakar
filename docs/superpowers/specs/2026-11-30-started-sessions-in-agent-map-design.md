# Started sessions in the agents pill

Approved 2026-11-30, Reviews included. A session that starts another through Drakar's MCP
(`drakar_start_session`) shows that session in its composer's agents pill and agent map, as
it shows its own subagents: counted while it works, a blue dot while it waits on the person,
a row that opens its tab.

## Today

The pill reads `Transcript.agentSummary` and the panel `Transcript.agentMap`
(`DrakarKit/AgentMap.swift`), both built from `agentTasks`. Those fill only from the agent's
own subagent events: Claude Code's Task/Agent calls and `background_tasks_changed`, and
ACP's `invoke_subagent`. A `drakar_start_session` call is an ordinary MCP card in the parent.
The MCP server can't name its caller either: it is one endpoint, often behind Bastion
(`local-drakar`), so nothing links the child to the parent.

## The link: the parent's own transcript

The parent's transcript already holds the link: its `drakar_start_session` call and that
call's result, which names the child. Nothing new goes over MCP, and the link rebuilds itself
from the transcript after a relaunch or a replay.

What the result holds, checked on a real Claude Code transcript (plumeau, 2026-11-29):
Claude Code drops the text lede ("Started … in …") and keeps only `structuredContent`,
serialized: `{"session":{"id":"01a2…","agent":"grok","readOnly":false,"title":…,"folder":…}}`.
The parser reads, in order:

1. the result content as JSON, `session.id` (Claude Code, and any client that keeps only
   `structuredContent`);
2. any JSON text block holding `session.id` (MCP 2025-06-18 clients get the lede and the JSON
   as two blocks);
3. the lede, `^Started (\S+) in ` (a client that keeps the text only).

An error result, or one that names no id, links nothing. The lede and the JSON shape become a
contract: `StartedSession.parse` sits in DrakarKit beside a constant for the lede, and
`WriteTools` writes the lede from that constant, so a change to either side breaks a test.

Which calls count: any whose `ToolKind` is `.mcp(server: _, tool: "drakar_start_session")`,
whatever the server is called (`drakar`, `local-drakar`, a gateway's name). A third-party
server with a tool of that exact name would be misread. That risk is accepted.

### DrakarKit

- `Transcript.startedSessions: [StartedSession]`, in the order results landed, one per call id, kept as results
  land (both `.toolResult` and an ACP item placed with its result), never by scanning entries.
  `StartedSession`: `callID`, `sessionID`, `agent`, `readOnly`, `title` (from the result row,
  else the call's `prompt`, first 80 characters), `startedAt` (the call's time).
- `Status.startedSessions: [StartedSession]`, in the order the starts answered. It changes only when a start's result
  lands, so status readers are not redrawn more often than today.
- A start made inside a subagent is listed with the others, not nested under the subagent:
  the sessions have a section of their own (changed while building, 2026-11-30).

### The app: joining ids to live sessions

The child's state isn't in the parent's transcript, so the app reads it from the child itself.
`Project.children(of:)` and `ChildSession.State` (`Drakar/Services/ChildSessions.swift`):

| Where the child is | State shown |
|---|---|
| A window's own row (`OpenSessions.shared.locate`), `status.isWaitingOnPerson` | Waiting (blue) |
| …and `status.isWorking` | Working (green) |
| …and its last turn failed (`lastTurn.outcome == .failed`) | Failed (red) |
| …and otherwise | Idle: its turn is over and its reply waits for the parent |
| Not in a window, but live in the session host or the monitor | In the background (grey) |
| Ended, or closed with `close_tab` | Ended (grey) |

The pill view reads each child's `AgentSession.status` through observation, so a child
changing state redraws only the parent's pill. A parent has a few children at most, so the
lookup isn't cached. A child in no tab is looked for in the windows' groups only while a
process holds it (`SessionMonitor.liveSessions`), since those groups are costly to work out and
an ended child is the usual end of a hand-off.

## The pill and the map

- **Pill shown** when `agents.hasAgents` or the session has a child.
- **Count**: subagents working plus children working. A child waiting on the person counts as
  working, just as a subagent waiting on a permission does.
- **Dot**: the most urgent of subagents and children, with the existing order: waiting, then
  running, then failed, then idle. A child's permission prompt turns the parent's dot blue. That
  is the point: the person sees from the parent that the hand-off is stuck on them.
- **Panel**: a "Sessions" section after the agents and before the background tasks, one row per
  child, oldest first. Each row shows the agent's icon, the title, the state label, the time
  since it started, and an eye badge when read-only.
  - **Click**: shows the child's tab in its window and brings that window forward, as a
    notification's click does. A child running with no tab opens as its sidebar row would
    (`openElsewhere`). An ended child in no window can't be opened: its row keeps Show Call.
  - **Stop** while it works: interrupts its turn, as Escape does in its tab (`drakar_interrupt`'s
    call).
  - **Context menu**: Show Call (reveals the parent's `drakar_start_session` card, as an agent
    row's click does today) and End Session.
- **Help text** for waiting: "A session this one started is waiting for you · Click to open the
  agent map" when only a child waits; the existing text otherwise.
- **Ended children stay listed** as Ended, as finished subagents stay. They no longer count.
- **No elapsed time on a session's row** (changed while building): only the start's result
  dates it, and Codex's and Antigravity's histories are read without their lines' times.
- **A fork lists its parent's children.** It carries the parent's `drakar_start_session` calls,
  and those sessions were started by the conversation it continues, so it counts them, and
  its Stop and End Session reach them. Kept as is (2026-11-30).

## Reviews

A Review session is a child too, and `StoredReview` (`ProjectReviews.swift`) already links the
reviewer to its origin. Its rows go in the same section with a `checkmark.seal` badge, resolved
the same way, so the pill means "everything this session set going". This is the one call
beyond the ask; strike it to keep the slice to MCP starts.

## Not in this

- **A Codex parent.** Done since: its `mcpToolCall` items have cards, and a start made
  through Bastion's call wrapper links too (2026-12-14, f21017c5).
- **A Grok parent: unverified.** Antigravity's `call_mcp_tool` maps to `.mcp` already. Grok's
  ACP tool calls for an MCP tool were never recorded, so the plan's first step records one and
  maps it if needed.
- **`drakar_send_message` to a session this one didn't start.** That links nothing.
- **Nesting children under their parent in the sidebar.** Decided against (2026-12-14): Open
  rows carry a mark and the parent's name and stay flat, since nesting would fight the sort
  menu and a parent can be in another window.
- **A `startedBy` field in `drakar_list_sessions`.** Possible later from the same link.
- **An Open Session button on the `drakar_start_session` card.** It would be cheap, but it is a
  separate change.

## Known gaps at landing (review, 2026-11-30)

- **A child held by the session host with no tab reads Ended.** Fixed 2026-12-05: the pill
  reads what the toolbar's fleet last listed (`Fleet.entries`, read every 10 s and on any
  change a window shows), so a child a host keeps with no tab is Background (Waiting when it
  waits on the person), and a click takes it back into its project's window as the fleet's
  list does. It can still lag up to 10 s behind a host's change. End on it (2026-12-05) has
  its host stop the process and forget it where it is, as End Idle Sessions does on the
  runner, without opening it in a window first.
- **A start made inside a Claude Code subagent is lost after a relaunch.** Live, a foreground
  subagent's results arrive with `parent_tool_use_id` and link. On disk they are in
  `subagents/agent-<id>.jsonl`, which the history does not read, so a relaunch or reattach
  drops them. A background subagent's starts never link. The fix: read those files'
  `drakar_start_session` results when the history loads.
- **A Background child has no End Session**, only Stop: ending it would go through the host.
- **The pill looks each child up in every window** (`OpenSessions.locate`), so a parent with
  children redraws its pill when any window's session changes state (not per token). Cache
  the lookups by child id if it shows in a profile.

## Tests

- DrakarKit: parse the Claude Code result (the plumeau JSON), the two-block 2025-06-18 shape,
  and the lede alone. An error result links nothing. Any server name counts. A start inside a
  ACP item completed with its result links once. Claude Code's transcript lines link.
- App: `children(of:)` against a window's tabs and with none, reviewers included; the count,
  the dot and the help combine subagents and children.
- WriteTools: the lede is built from the shared constant.

## Live check

From a Claude Code session, start a Grok child with `read_only`. Then check that:

- the pill appears with a count of 1 and a green dot;
- a permission prompt in the child turns the dot blue;
- once the child's turn ends, the count is 0 and the row reads Idle;
- `drakar_end_session close_tab` turns the row to Ended;
- clicking the row opens the child's tab;
- after an app relaunch, the row is still there.
