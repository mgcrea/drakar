# Drakar for iPhone, phase 2: writing

> Implement inline in the main session, task by task, with one review pass over the full diff
> at the end (the person's standing rule). Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** the paired phone acts on what it shows. It answers every Inbox item where it
stands (permission, question, plan, MCP form, an ask in text), takes a background session
into its window, and drives a session from a composer: send (queued while a turn runs), Stop,
Send now, End. It starts a session in a project. The Mac decides per phone whether it may send
work and whether it may answer permission prompts, and the licence gate reaches the phone.
App Lock puts Face ID in front of an app that can now act.

**Spec:** `docs/superpowers/specs/2026-11-29-iphone-companion-design.md`, §4.3 (the messages),
§5.3 (`takeIntoWindow`), §6.1 (screens), §8 (gates, switches, App Lock). Phase 1's plan,
`docs/superpowers/plans/2026-11-30-iphone-companion-phase-1.md`, has the global constraints,
all still in force. `docs/remote.md` describes what was built.

**Architecture:** no new pieces, no new network code.
- `DrakarMCP`: the answer-building rules factored out of the MCP tools so the phone's
  answers are built by the same code; `takeIntoWindow` on `SessionSource`; refusal sentences
  split from MCP's next-step hints.
- `DrakarRemote`: wire minor 1 (`WireVersion.minor = 1`): what a pending request is, the
  write requests, two answers; the phone's item merging, moved here to be tested.
- Mac (`Drakar/Remote/`): `RemoteMapping` maps pending requests; `RemoteLink` answers the
  writes through `SessionSource`, behind the device's switches; the switches in
  Settings › iPhone.
- Phone (`DrakarMobile/`): answer cards, the composer, New Session, App Lock, the demo Mac
  answering.

## Decisions taken here (the person corrects)

- **The phone sends intent, never a decision.** It says "allow, with suggestion 0" or "these
  labels for these questions"; the Mac builds the `PermissionDecision` or `ElicitationAnswer`
  from the request it holds, with `PermissionAnswer.decision`, `UserQuestion.answering` and
  the form rules MCP already uses. A phone cannot send an `updatedInput` of its own, as an MCP
  agent cannot.
- **A pending request travels whole enough to answer**, as MCP's `drakar_get_session`
  encodes it (`Encoding.pending`): tool, one-line target, the edit's diff (capped as items'
  are, 400 lines), the suggestions offered for the session by id and label, the questions with
  their options, the plan's markdown, a form's fields. It rides on `WireAttention.pending`, so
  the Inbox and the session screen draw from one list; no `detail` request.
- **Grok's folder trust is not answerable from the phone**, as MCP refuses it: the card says
  "Trust this folder on the Mac." and offers Open on Mac.
- **A form's link mode** (an MCP server asking the person to open a URL) offers Decline and
  Cancel only, as MCP does; opening the link is the Mac's.
- **The switches are per device, both on by default** (spec §8): `sendsWork` (start, send,
  stop, send now, end) and `answersPermissions` (permission prompts and plans, and starting in
  a mode that decides for the person: acceptEdits, auto, bypass). Questions, forms and asks
  are never switched off: answering is never gated, as on the Mac. MCP's switches play no part.
- **Refusals are the Mac's sentences without MCP's tool names.** `SessionError` gains a
  `hint` (MCP's next step, "drakar_send_message resumes it.") kept apart from `message`; MCP
  joins them, the phone shows `message`. Four sentences carry a hint today.
- **The phone's model logic moves into `DrakarRemote`** (`ItemList` merging, `AnswerDraft`
  validation), so `swift test` covers it and no `DrakarMobileTests` Xcode target is needed.
  The spec's "unit tests for the view models" become package tests of what the view models
  call.
- **End is in the session screen's menu, behind a confirmation**, and ends without closing the
  Mac's tab (`closingTab: false`), as the window's own End does.
- **App Lock**: off by default; when on, Face ID (or the passcode) when the app comes to the
  front after 5 minutes away, and a cover over the app switcher's snapshot. Lock-screen
  notification actions (phase 3) ask iOS to unlock instead.

## Global constraints (in addition to phase 1's)

- Work in `.claude/worktrees/iphone-phase-2` on branch `iphone-phase-2`; other sessions
  commit to `main` meanwhile. Rebase before the merge; land by fast-forward.
- Never relaunch the person's Drakar. Hosted tests only (`hosted-windows-check`).
- Every write goes through `SessionSource`; `RemoteLink` adds the device's switches in front
  and nothing else. A phone path reaching around `SessionMCPSource` is a bug.
- A newer phone and an older Mac, or the reverse, still talk: an unknown request is answered
  `refused("This Drakar on the Mac can't do that yet: update it.")` (phase 1 does this), an
  unknown field is skipped. The phone hides a control the Mac's `hello.minor` predates.
- Nothing logs answers, prompts or form values. A form field the Mac marks secret
  (`ElicitationField.isSecret`) is a `SecureField` on the phone and is never kept after it is
  sent.
- The network audit does not move: no new socket, no new host. `make audit` passes unchanged.

## Task 0: Branch

- [ ] `git worktree add .claude/worktrees/iphone-phase-2 -b iphone-phase-2 main` (check
      `.claude/worktrees` is ignored).
- [ ] `make -C apps/apple build build-mobile` green before any change.

## Task 1: `DrakarMCP` — answers by intent, `takeIntoWindow`, sentences without tool names

Files: `Packages/DrakarMCP/Sources/DrakarMCP/{SessionSource,WriteTools,PermissionAnswer}.swift`,
`Drakar/MCP/SessionMCPSource.swift`, tests in `DrakarMCPTests` and `DrakarTests`.

- [ ] `SessionError.hint: String?`; `errorDescription` (what MCP returns) is
      `message + " " + hint`. Move the four tool names into hints
      (`SessionMCPSource.swift:246, 383, 387, 747`).
- [ ] `QuestionAnswers.validated(_ answers: [String: String], for: PermissionRequest)`: the
      typed core of `WriteTools.questionAnswers` (every asked question answered, none
      unknown), which the JSON version now calls.
- [ ] `FormAnswer.answer(action:values:for:)` taking typed values
      (`FormValue`: text, number, flag, choices), the core of `WriteTools.elicitationAnswer`,
      with the same refusals (link mode cannot be accepted, required fields, choice values
      offered).
- [ ] `SessionSource.takeIntoWindow(_ id: String) async throws`: `target(of:resumingEnded:
      false)`, and nothing sent. Refuses what `target` refuses (elsewhere, ended, unreachable
      runner).
- [ ] Tests: the typed cores against the cases the MCP tests already pin; `takeIntoWindow` on
      the fake source and, hosted, a background session reattached into its project window
      without the window becoming key.

## Task 2: `DrakarRemote` — wire minor 1

Files: `Packages/DrakarRemote/Sources/DrakarRemote/{Message,Model}.swift`, new
`Pending.swift`, `Answer.swift`, `ItemList.swift`; tests.

- [ ] `WirePending`: `.permission(WirePermission)` (tool, display name, target line, diff
      lines capped at 400 with the count left, suggestions `[(id, label)]`, `isPlan`,
      `plan: String?`, `isFolderTrust`), `.question([WireQuestion])` (question, header,
      options `[(label, description)]`, `multiSelect`), `.form(WireForm)` (server label,
      message, fields `[WireFormField]` with kind text/number/flag/choice/choices, required,
      secret, default; or `link: String`), `.unknown`.
- [ ] `WireAttention.pending: WirePending?` (absent from a minor-0 Mac).
- [ ] Requests: `send(sessionID, text)`, `stop`, `sendNow`, `takeIntoWindow`, `end`,
      `answerPermission(sessionID, requestID, verdict, always: [Int], message?, interrupt)`,
      `answerQuestion(sessionID, requestID, answers: [String: String])`,
      `answerForm(sessionID, requestID, action, values: [String: FormValue])`,
      `start(WireStart)` (folder, runner?, agent?, mode?, prompt).
- [ ] Answers: `.sent(queued: Bool)`, `.started(sessionID: String)`.
- [ ] `Hello.minor` read by the phone: `MacCapabilities.writes` true from minor 1.
- [ ] `ItemList`: the phone's merge of a page and `items` events (upsert by id keeping order,
      removals, earlier pages prepended, queued items last), moved from `AppModel`.
- [ ] `AnswerDraft`: a question's chosen labels and free text joined as the Mac's panel joins
      them (", " for multiSelect), "complete" only when every question has an answer; a
      form's values checked against the field kinds before sending.
- [ ] Tests: every new message round-trips; a minor-0 attention decodes with `pending` nil;
      an unknown pending kind decodes as `.unknown`; `ItemList` merges (the cases phase 1
      found by hand: a growing last item, a removed item, an earlier page over a moved
      list); `AnswerDraft` completeness and joining.

## Task 3: Mac — map pending requests

File: `Drakar/Remote/RemoteMapping.swift`, tests in `DrakarTests/Remote/`.

- [ ] `pending(_ PendingItem) -> WirePending`, built from what `Encoding.pending` reads:
      `AlwaysOffer.offered` for suggestions, with the label the Mac's permission panel shows
      for each; `UserQuestion.list`; `PlanApproval.plan`; the edit's diff through the same
      line mapping items use; `ElicitationForm.fields`.
- [ ] Sizes: a plan over `Item.textLimit` is cut with "… the rest on the Mac"; the attention
      event stays under `plaintextBudget` (a pending that would not fit drops its diff first,
      then its plan text, and says so).
- [ ] Tests per kind, including a Codex request (its one session-long yes) and Antigravity's
      (no suggestions offered).

## Task 4: Mac — the writes, behind the device's switches

Files: `Drakar/Remote/{RemoteLink,RemoteStore}.swift`, `RemoteLinkTests.swift`.

- [ ] `PairedDevice.sendsWork`, `answersPermissions`, decoded as `true` when absent (a
      phase-1 `devices.json`). `RemoteStore.update(_:)`.
- [ ] `Peer.handle` for each write. Order: the switch (refused with "Sending work from this
      iPhone is off. Turn it on in Drakar's Settings › iPhone on the Mac." / "Answering
      permission prompts from this iPhone is off…"), then the request built by Task 1's
      cores, then `SessionSource`. A thrown `SessionError` answers `refused(message)`.
- [ ] `start` with a mode that `decidesForThePerson` needs `answersPermissions` too.
- [ ] Folder trust: refused with "Trust this folder on the Mac." before reaching the source.
- [ ] After a write that moves the Inbox, the events loop already sends `attentionChanged`
      (`changes()`); no extra push.
- [ ] Hosted tests on `RemoteLink` with the stub source (extend `StubSource` to record writes):
      each request reaches its `SessionSource` call with the built decision; each switch off
      refuses with its sentence and calls nothing; a licence refusal comes back as the
      composer's sentence; folder trust refused; an old phone's unknown request refused.

## Task 5: Mac — Settings › iPhone switches

File: `Drakar/Remote/PhoneSettingsPane.swift`, `SettingsPaneTests` if it lists rows.

- [ ] Under each device: **Send work** and **Answer permission prompts** toggles, with one
      footnote: "A paired iPhone acts as you. Revoke it if it is lost."
- [ ] Changing a switch takes effect on the next request; no reconnect.

## Task 6: Phone — connection and model for writes

Files: `DrakarMobile/Connection/*`, `DrakarMobile/Model/AppModel.swift`.

- [ ] `AppModel.perform(_ body: RequestBody) async -> String?`: sends, returns the refusal
      sentence or nil; one in-flight flag per item so a double tap sends once.
- [ ] Use `ItemList` (Task 2) in place of `AppModel`'s own merging.
- [ ] Writes disabled while the Mac is offline, with the offline sentence; hidden when
      `MacCapabilities.writes` is false, with "Update Drakar on your Mac to answer from
      here."
- [ ] The licence event greys the composer and New Session with its sentence; answering stays.
- [ ] An answered Inbox item disappears when the Mac's next `attentionChanged` drops it, not
      optimistically; a spinner on the row meanwhile.

## Task 7: Phone — answer cards

Files: `DrakarMobile/Views/InboxView.swift`, new `Views/AnswerCards.swift`,
`Views/PlanSheet.swift`, `Views/FormSheet.swift`.

- [ ] Permission: tool and target, the diff behind a disclosure, **Allow**, **Allow for
      Session** (one button per offered suggestion, the Mac's label; none offered, none
      shown), **Deny** (a reason field in a confirmation, optional; "and stop the turn"
      switch).
- [ ] Question: each question's options as buttons (multiSelect as toggles), an "Other" text
      field, **Send** once `AnswerDraft` is complete.
- [ ] Plan: opens `PlanSheet` (the plan's markdown through `MarkdownText`), **Approve**
      (edits still ask, as MCP's allow), **Keep Planning** with a feedback field.
- [ ] Form: opens `FormSheet`: a control per field kind, secrets as `SecureField`, **Submit**,
      **Decline**, **Cancel**; link mode shows the server's message and the link as text, with
      Decline and Cancel.
- [ ] Ask in text / offered in text: the ask's text and a reply field: **Reply** sends it as
      the session's next message (`send`).
- [ ] Background row: "Waiting: <what>" and **Open on Mac** (`takeIntoWindow`); it turns into
      the answerable row when the Mac's list does.
- [ ] Elsewhere row: what it wants, "Running in <holder>", no buttons.
- [ ] A refusal shows under the card in the Mac's sentence, and stays until the next attempt.

## Task 8: Phone — the composer and the session's controls

File: `DrakarMobile/Views/SessionView.swift`.

- [ ] Composer at the bottom: a growing text field, **Send** (while a turn runs, the prompt
      queues and shows above the composer, as the `.queued` items already do), **Stop** while
      running, **Send Now** when a prompt is queued.
- [ ] The session's own pending cards (Task 7's views, the attention list filtered by
      session) above the composer.
- [ ] A read-only session, one running elsewhere, held by another Drakar, or a background one
      shows the Mac's sentence in place of the composer, with **Open on Mac** for a
      background one.
- [ ] Menu: **Open on Mac** (background), **End Session…** with a confirmation.
- [ ] Sent text clears only on `.sent`; a refusal keeps it with the sentence.

## Task 9: Phone — New Session

Files: new `DrakarMobile/Views/NewSessionView.swift`, `SessionsView.swift` (+ button).

- [ ] Project: this Mac's tracked projects, then the runner's folders (from `projects`), last
      used first. Agent: the four, the Mac refusing what it cannot run. Mode: Ask (default),
      Plan, Accept Edits, Auto, Bypass, the last three marked "decides for you". Prompt.
- [ ] **Start** sends `start`; on `.started(id)` the sheet closes onto that session.
- [ ] Hidden behind the licence sentence when work is refused.

## Task 10: Phone — App Lock

Files: new `DrakarMobile/Model/AppLock.swift`, `MobileSettingsView.swift`,
`DrakarMobileApp.swift`, the target's Info.plist keys.

- [ ] `INFOPLIST_KEY_NSFaceIDUsageDescription` = "Drakar asks for Face ID before showing your
      sessions."
- [ ] Settings › App Lock toggle (off by default), stored in `UserDefaults`.
- [ ] On `scenePhase` → background: note the time and show a cover (the app icon on the
      background colour) so the switcher's snapshot shows nothing. On active after 5 minutes,
      or at launch when on: `LAContext.evaluatePolicy(.deviceOwnerAuthentication)` before the
      cover lifts; failure keeps the cover with **Unlock**.
- [ ] The connection keeps running under the cover; nothing is drawn.

## Task 11: Demo Mac answers

File: `DrakarMobile/Connection/DemoMacConnection.swift`.

- [ ] The demo's Inbox carries one item of each kind with a `pending`; answering one removes
      it after a short delay and appends a matching item to its session; send echoes a reply
      turn; start opens a new demo session. App Review uses this (spec §10, risk 6).

## Task 12: Docs, checks, review, ship

- [ ] `docs/remote.md`: the writes, the switches, intent-not-decision, App Lock. Spec:
      "Departures in the build (phase 2)". `docs/mcp.md` if the hint split shows in MCP
      text. CHANGELOG Unreleased, `make changelog`.
- [ ] `make -C apps/apple format-swift-check`, `make audit`, `make changelog-check`.
- [ ] Full suites once: `make test`, `make -C apps/apple test-app` (compare failures with
      the known flakes before calling one a regression).
- [ ] One review pass on the full diff (`model: opus`, effort high); fix findings inline.
- [ ] Rebase on `main`, land by fast-forward, then `make -C apps/apple testflight-ios` (needs
      the commit count past 873) and, with the person on their phone: answer a permission,
      a question, a plan and a form; send, queue, Send Now, Stop; start a session; turn each
      switch off and see its sentence; App Lock after 5 minutes.
