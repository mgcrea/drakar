import DrakarKit
import RenderKitScroll
import SwiftUI

/// The transcript, what stopped it if anything did, the composer and the footer.
struct SessionView: View {
  @Bindable var item: ProjectSession
  let project: Project
  /// Read only to redraw the footer's account when a pick or the Settings default changes.
  @AppStorage(PreferenceKey.accountForFolder) private var picks = ""
  /// A drag of files or images is over the pane.
  @State private var isDropTargeted = false
  /// Room the timeline rail takes on each side of the column, so the composer stays centred
  /// on the transcript. Zero while the rail is hidden.
  @State private var timelineInset: CGFloat = 0
  /// The canvas mode showing the transcript now, for the footer.
  @State private var canvasMode: CanvasTranscript.Mode?
  @AppStorage(PreferenceKey.newSessionAccount) private var settingsAccount = ""

  /// How far above the bottom bar the transcript starts fading out.
  private static let fade: CGFloat = 24

  private var session: AgentSession { item.session }
  private var workspace: Workspace { project.workspace }

  /// The account the session runs, or will start, under. A runner session's is the runner's
  /// alone, and none of this Mac's stands in before it starts: its pills read the session's
  /// own lists, never an account's.
  private var account: ClaudeAccount? {
    if session.isOnRunner { return session.account }
    return session.effectiveAccount ?? AccountStore.shared.windowAccount(for: project.folder)
  }

  /// A session that can take a prompt offers to send one once its usage limit lifts.
  private var limitResume: LimitResume? {
    guard !session.isReadOnly, let entryID = session.status.usageLimitEntryID else { return nil }
    let others =
      SessionMoves.candidate(for: item).map { SessionMoves.destinations(from: $0.account) } ?? []
    return LimitResume(
      entryID: entryID, held: item.heldResume,
      hold: { project.holdResume(item) },
      cancel: { item.cancelHeldResume(restoring: true) },
      otherAccounts: others,
      continueOn: { project.continueOnAccount(item, $0) })
  }

  /// The newest request refused for its login, in a Claude session on this Mac: its card
  /// offers to sign in, then to send again. The composer is read by the card alone, so
  /// typing redraws the card rather than this view.
  private var signInOffer: SignInOffer? {
    guard !session.isReadOnly, !session.isOnRunner, session.agent == .claude,
      let failure = session.status.signInFailure, let account = session.effectiveAccount
    else { return nil }
    let item = item
    return SignInOffer(
      entryID: failure.entryID, account: account, prompt: failure.prompt,
      draft: { item.draft }, refusal: { item.session.retryAfterSignInRefusal },
      isRetrying: { item.isRetryingAfterSignIn },
      retry: { Task { await item.retryAfterSignIn() } })
  }

  var body: some View {
    LiveTranscript(
      session: session, earlier: item.earlier, scrollMemory: item.scrollMemory,
      reveal: item.revealRequest, find: item.find,
      cancelQueued: session.features.cancelsQueued ? { session.cancelQueued($0) } : nil,
      // As Esc: not while a server's question waits, whose panel lets the turn go on.
      sendQueuedNow: session.status.isRunning && !session.isReadOnly
        && item.pendingElicitation == nil
        ? {
          session.sendQueuedNow()
          item.focusRequest += 1
        } : nil
    )
    .onPreferenceChange(TimelineInset.self) { timelineInset = $0 }
    .onPreferenceChange(DrawnCanvasMode.self) { canvasMode = $0 }
    .environment(\.workerContext, WorkerContext(project: project, parent: item))
    .environment(\.askedQuestion, askedQuestion)
    .environment(\.taskControls, session.tasks)
    .environment(\.limitResume, limitResume)
    .environment(\.signInOffer, signInOffer)
    .environment(\.rewindOffer, rewindOffer)
    .environment(\.rewindAction, rewindAction)
    .environment(
      \.queuedEdit,
      session.features.editsQueued && !session.isReadOnly ? QueuedEditAction(item: item) : nil
    )
    // The card takes the keys when its question arrives or the session is shown, asked from
    // here: run after the update that made the card, the request reaches a card already up.
    // A session just shown builds its transcript lazily after this runs: a card made then
    // starts with the request already bumped and never sees it change, so it is asked again
    // once the card is up. Seen live on 2026-10-30: a session reached from its sidebar row
    // left the card's keys dead.
    .task(id: askedQuestion?.callID) {
      guard askedQuestion != nil else { return }
      item.questionFocusRequest += 1
      try? await Task.sleep(for: .milliseconds(150))
      if askedQuestion != nil { item.questionFocusRequest += 1 }
    }
    .onChange(of: waitingDrafts, initial: true) { _, waiting in
      item.scrollMemory.cards.keepDrafts(question: waiting.question, forms: waiting.forms)
    }
    // What a moved session continues: remembered once it has an id, read once shown.
    .task(id: item.sessionID) { await project.loadEarlier(item) }
    .composerOnScreen(of: session, isSelected: project.selectedID == item.id)
    .environment(\.askedElicitation, askedElicitation)
    // The same for a server's question, in its call's card or in the composer's place, and
    // again when it moves from one to the other.
    .task(id: elicitationFocusKey) {
      guard elicitationFocusKey != nil else { return }
      item.questionFocusRequest += 1
      try? await Task.sleep(for: .milliseconds(150))
      if elicitationFocusKey != nil { item.questionFocusRequest += 1 }
    }
    // Below the transcript's end, not after it: the history scrolls on under the composer
    // to the window's edge, and the scroll view keeps room for it as it grows. An inset and
    // not a `safeAreaBar`, whose scroll edge effect on the Mac is a band across the pane,
    // whatever its style, that put the card back in a tray.
    .safeAreaInset(edge: .bottom, spacing: 0) {
      VStack(spacing: 0) {
        if let problem {
          Docked { ProblemBanner(message: problem, diagnostics: session.diagnostics) }
        }
        if !session.isReadOnly,
          case let reviews = item.reviews.compactMap({ link in
            project.reviewState(of: link).map { (link: link, state: $0) }
          }), !reviews.isEmpty
        {
          Docked {
            ReviewCards(
              reviews: reviews, use: { project.useReviews(item, [$0]) },
              useAll: { project.useReviews(item) }, open: { project.openReview($0) },
              dismiss: { project.dismissReviews(item, [$0]) })
          }
        }
        if !session.isReadOnly, let held = session.status.pendingPeerMessages.first {
          // Above the composer and any panel in its place: it holds up no turn, so Stop, the
          // mode and a plan or a form stay where they are.
          Docked {
            HeldMessageCard(
              held: held, waiting: session.status.pendingPeerMessages,
              answer: { session.answer(held, $0) }
            )
            .id(held.id)
            .padding(.horizontal, timelineInset)
          }
        }
        if !session.isReadOnly, let always = session.status.alwaysDeliver {
          Docked {
            AlwaysDeliverStrip(choice: always, turnOff: session.stopAlwaysDeliver)
              .padding(.horizontal, timelineInset)
          }
        }
        if session.isReadOnly {
          Docked {
            ReadOnlyBanner(
              text: readOnlyText, host: host,
              takeOver: project.canTakeOver(item)
                ? { Handoff.takeOver.run(item, in: project) } : nil,
              fork: project.offersFork(item) ? { project.fork(item) } : nil,
              // Another Drakar's process is never taken from it.
              moveHere: elsewhereSummary.flatMap { summary in
                summary.live == nil || session.heldElsewhere != nil
                  ? nil
                  : (Project.canMoveHere(summary), { MoveHere.confirm(summary, into: project) })
              })
          }
        } else if let plan = pendingPlan {
          Docked {
            PlanPanel(
              plan: PlanApproval.plan(plan.request.input) ?? "",
              offersAutoMode: offersAutoMode,
              approve: { editsManually in
                session.approvePlan(
                  plan, editsManually: editsManually,
                  autoMode: offersAutoMode)
              },
              keepPlanning: { feedback in
                session.answer(plan, PlanApproval.keepPlanning(feedback: feedback))
              },
              openPlan: session.hasLiveRules && !session.isOnRunner
                ? { Task { await project.openPlan(item) } } : nil,
              review: project.offersReview(for: item) ? reviewControl : nil,
              fill: item.planFeedback.flatMap { $0.planID == plan.id ? $0 : nil }
            )
            .id(plan.id)
          }
          // A server's question waiting at the same time is never hidden behind the plan.
          if let pending = dockedElicitation {
            Docked { elicitationPanel(pending, isDocked: true).id(pending.requestID) }
          }
        } else if let pending = dockedElicitation {
          Docked { elicitationPanel(pending, isDocked: true).id(pending.requestID) }
        } else if askedQuestion != nil || askedElicitation != nil {
          Docked { QuestionWaitingStrip() }
        } else if let choice = pendingChoice {
          Docked {
            QuestionPanel(
              questions: UserQuestion.list(choice.request.input),
              answer: { answers in
                session.answer(
                  choice,
                  .allow(
                    updatedInput: UserQuestion.answering(choice.request.input, with: answers)))
              },
              skip: { session.answer(choice, .deny(message: UserQuestion.declinedMessage)) },
              agentName: session.agent.shortName,
              voiceCard: VoiceCardID(requestID: choice.requestID, callID: choice.request.toolUseID)
            )
            .id(choice.id)
          }
        } else {
          if let todos = runningTodos {
            // In the composer's column, floating as it does.
            TodoStrip(todos: todos)
              .glassEffect(.regular, in: .rect(cornerRadius: 10))
              .frame(maxWidth: ConversationColumn.card)
              .padding(.horizontal, 16)
              .padding(.bottom, 6)
              .frame(maxWidth: .infinity)
              .padding(.horizontal, timelineInset)
          }
          if let gone = session.goneOnRunnerText {
            // Nothing resumes it from here: a prompt would start another conversation in its
            // place, so a new session is offered for what it was (remote sessions spec §4).
            Docked {
              GoneOnRunnerBanner(text: gone, runner: session.runnerName ?? gone) {
                project.newSession(folder: session.folder)
              }
            }
          } else if !EntitlementMonitor.allowsWorkNow {
            // The licence gate: the card in the composer's place, the draft kept in `item`.
            // A read-only session never gets here, its banner stands in instead.
            Docked {
              LockedComposerCard(
                isRunning: session.status.isRunning, stop: { session.interrupt() }
              )
              .padding(.horizontal, timelineInset)
            }
          } else {
            let toMarked = project.sendsToMarked
            ComposerView(
              text: SessionValue(item, \.draft),
              autoClose: SessionValue(item, \.armedAutoClose),
              canSend: toMarked ? project.canSendToMarked : session.canSend || session.canQueue,
              isRunning: session.status.isRunning, agentName: session.agent.shortName,
              agent: session.agent,
              context: workspace.selection, pinned: workspace.pinned,
              unpin: { selection in workspace.pinned.removeAll { $0 == selection } },
              send: { text, context in
                // Drakar's own toggle, as the CLI's command is in a terminal.
                if !project.sendsToMarked, session.offersRemoteControl,
                  item.attachments.isEmpty,
                  let name = AgentSession.remoteControlCommandName(text)
                {
                  session.setRemoteControl(
                    session.remoteControl == .off, name: name.isEmpty ? nil : name)
                  return
                }
                // The CLI refuses it over stream-json; Drakar reconnects as Connectors does.
                // Attachments stay for the next prompt, as with the menu's row.
                if !project.sendsToMarked, session.agent == .claude,
                  let name = MCPCommand.reconnectName(in: text)
                {
                  session.reconnectServer(name)
                  return
                }
                let autoClose = item.armedAutoClose
                item.armedAutoClose = false
                if project.sendsToMarked {
                  project.broadcast(
                    text, context: context, attachments: item.attachments, autoClose: autoClose)
                } else {
                  project.takeOver(item)
                  let canAccept = session.canSend || session.canQueue
                  session.send(
                    text, context: context, attachments: item.attachments,
                    teamInstructions: project.teamInstructions(for: item, text: text))
                  if autoClose, canAccept, !session.isReadOnly { item.closesAfterTurn = true }
                }
                workspace.pinned = []
                item.attachments = []
                item.attachmentNote = nil
              },
              stop: { session.interrupt() },
              sessionFolder: session.folder, projectFolder: project.folder,
              takesFocus: project.focusesComposer,
              hint: item.composerHint, focusRequest: item.focusRequest,
              focused: { workspace.focusedPane = .composer },
              pills: SessionPills(
                session: session, folder: project.folder, account: account,
                canMoveProvider: project.canMoveProvider(item),
                moveProviderRefusal: project.providerMoveRefusal(for: item),
                moveProvider: project.offersProviderMove(for: item) && !toMarked
                  ? { agent in Task { await project.moveProvider(item, to: agent) } }
                  : nil,
                gauge: item.gauge(
                  accountModel: session.resuming.flatMap {
                    SessionMonitor.shared.accountModel(for: $0.account)
                  }),
                contextActions: ContextPopoverActions(
                  commands: { project.slashCommands(for: session) },
                  loadCommands: { project.loadSlashCommands(for: session) },
                  showDetails: { project.inspectorRequest = .session }),
                revealCall: { call in item.reveal(call: call) },
                children: { project.children(of: item) },
                childActions: project.childActions(of: item)),
              team: offersTeam && !toMarked ? $item.teamID : nil,
              review: project.offersReview(for: item) && !toMarked ? reviewControl : nil,
              fork: project.offersFork(item) && !toMarked
                ? ForkControl(
                  refusal: project.forkRefusal(for: item),
                  beforeTurn: project.midTurnForkPrompt(item) != nil,
                  fork: { project.fork(item) })
                : nil,
              remoteControl: session.offersRemoteControl && !toMarked
                ? RemoteControlControl(
                  state: session.remoteControl, refusal: session.remoteControlRefusal,
                  set: { session.setRemoteControl($0) })
                : nil,
              cycleMode: session.readsOnly
                ? nil : { SessionPills.cycle(session, account: account) },
              commands: project.slashCommands(for: session),
              midPromptSkills: session.features.midPromptSkills && !toMarked,
              pickCommand: { command, draft in
                item.draft = draft
                // The hint is for a name starting the draft; one further in keeps the
                // start's.
                let text = "/\(command.name) "
                guard draft.hasPrefix(text) else { return }
                item.prefill =
                  command.takesArguments
                  ? SkillPrefill(text: text, hint: command.argumentHint) : nil
              },
              loadCommands: { project.loadSlashCommands(for: session) },
              completions: { draft in
                toMarked ? nil : MCPCompletions.rows(for: draft, session: session)
              },
              prepareCompletions: { draft in
                if !toMarked { MCPCompletions.prepare(for: draft, session: session) }
              },
              attachments: item.attachments, attachmentNote: item.attachmentNote,
              removeAttachment: { attachment in
                item.attachments.removeAll { $0.id == attachment.id }
              },
              attach: item.attach,
              broadcast: project.broadcastLabel.map { label in
                BroadcastChip(label: label) { project.clearMarks() }
              },
              suggestion: toMarked ? nil : session.suggestedPrompt,
              shortcutAgents: toMarked ? nil : project.shortcutAgents(for: item)
            )
            .padding(.horizontal, timelineInset)
            // The menu's list comes from a short probe, read once the first `/` is typed,
            // anywhere a name can start: a Codex prompt naming a skill needs its path.
            .onChange(of: SlashCommand.mayName(in: item.draft)) { _, typed in
              if typed { project.loadSlashCommands(for: session) }
            }
          }
        }
        let _ = (picks, settingsAccount)
        SessionFooter(
          item: item,
          folder: project.folder,
          windowAccount: session.isOnRunner
            ? nil : AccountStore.shared.windowAccount(for: project.folder),
          elsewhere: session.isReadOnly ? elsewhere : nil,
          metalUse: canvasMode?.metalUse,
          start: { project.start(item) })
      }
      // What scrolls under fades out above the card, and is gone by the footer's line.
      .background {
        Rectangle()
          .fill(.background)
          .mask(
            LinearGradient(
              stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.45)],
              startPoint: .top, endPoint: .bottom)
          )
          .padding(.top, -Self.fade)
          .allowsHitTesting(false)
      }
    }
    .sheet(item: pendingPermission) { pending in
      PermissionSheet(pending: pending, runner: session.runnerName, session: item.id) { decision in
        session.answer(pending, decision)
      }
    }
    .sheet(isPresented: rewindSheetShown) {
      RewindSheet(rewinds: session.rewinds) { messageID in
        session.rewinds.cancel()
        rewindAction.fork(from: messageID)
      }
    }
    // A rewind that took closes the sheet (the session noted it), then Fork and rewind forks.
    // Also on appear: a session shown again may have finished while away.
    .onChange(of: session.rewinds.phase, initial: true) { _, phase in
      guard phase == .done, let request = session.rewinds.request else { return }
      session.rewinds.cancel()
      if request.thenFork { rewindAction.fork(from: request.messageID, afterRewind: true) }
    }
    // Esc anywhere in the session, as in the extension: the turn stops, what was queued
    // runs next, and the composer takes the keys. A panel or menu with Esc of its own
    // takes it first. While a server's question waits, Esc is left to its panel, whose
    // Decline lets the turn go on.
    .onKeyPress(.escape) {
      guard session.status.isRunning, !session.isReadOnly, item.pendingElicitation == nil
      else { return .ignored }
      session.interrupt(keepingQueued: true)
      item.focusRequest += 1
      return .handled
    }
    .opensFileLinks()
    .environment(\.sessionFolder, session.folder)
    // A runner's files are there: its paths show as text, and no editor opens them here.
    .environment(\.runnerName, session.runnerName)
    .environment(\.voiceSessionID, item.id)
    .environment(
      \.openInEditor, session.isOnRunner ? nil : OpenInEditorAction(workspace: workspace)
    )
    // Files and images dropped anywhere on the session go with the next prompt: from the
    // Finder, the screenshot thumbnail, Photos.
    .onDrop(of: AttachmentIntake.dropTypes, isTargeted: $isDropTargeted) { providers in
      guard !session.isReadOnly else { return false }
      Task { item.attach(await AttachmentIntake.sources(from: providers)) }
      return true
    }
    // The drop's exit never comes when the session's view leaves the window under a drag
    // (the deck hides it as another tab is shown), and the overlay stayed until a second
    // drag crossed it. The pointer moving over the pane with no button down means no drag
    // is under way: whatever the flag says, nothing is being dropped.
    .onContinuousHover { phase in
      guard isDropTargeted, case .active = phase, NSEvent.pressedMouseButtons == 0 else { return }
      isDropTargeted = false
    }
    .onDisappear { isDropTargeted = false }
    .overlay {
      if isDropTargeted && !session.isReadOnly {
        Label("Drop to attach", systemImage: "paperclip")
          .font(.title3.weight(.medium))
          .padding(.horizontal, 18)
          .padding(.vertical, 12)
          .glassEffect(.regular, in: .capsule)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .background(.tint.opacity(0.06))
          .overlay(
            RoundedRectangle(cornerRadius: 10)
              .strokeBorder(.tint, style: StrokeStyle(lineWidth: 2, dash: [6]))
              .padding(6)
          )
          .allowsHitTesting(false)
          .accessibilityIdentifier("session.dropTarget")
      }
    }
  }

  /// What the session's prompts offer: as it reads with no turn running; during one, the
  /// fork from any prompt the turn did not take after it opened, no code rewind. A value,
  /// so a prompt redraws only when it changes.
  private var rewindOffer: RewindOffer {
    RewindOffer.of(
      canFork: project.offersForkFrom(item), canRewindCode: session.offersCodeRewind,
      takenDuringTurn: session.status.isRunning ? session.promptsTakenDuringTurn : nil)
  }

  /// The Review menus' hold on the window, the composer's and the plan panel's.
  private var reviewControl: ReviewControl {
    let project = project
    let item = item
    return ReviewControl(
      sessionAgent: session.agent,
      refusal: { project.reviewRefusal(for: item, subject: $0, agent: $1) },
      start: { agent, subject in
        Task { await project.review(item, with: agent, subject: subject) }
      },
      startAll: { subject in
        Task {
          await project.review(item, with: project.agentsForAllReview(of: item), subject: subject)
        }
      },
      allAgents: { project.agentsForAllReview(of: item) },
      workFiles: { project.workFileCount(of: item) })
  }

  /// Whether the session can lead a team: one of the person's own on this Mac, not a worker
  /// or a reviewer.
  private var offersTeam: Bool {
    !session.isOnRunner && !session.readsOnly && item.startedBy == nil && item.reviewOf == nil
  }

  private var rewindAction: RewindMenuAction { RewindMenuAction(item: item, project: project) }

  /// Up from `Rewinds.start` until `cancel`. Dismissed by Esc, it is Never mind, except while
  /// a rewind already sent may be writing.
  private var rewindSheetShown: Binding<Bool> {
    let rewinds = session.rewinds
    return Binding(
      get: { rewinds.request != nil },
      set: { shown in
        if !shown, rewinds.phase != .rewinding { rewinds.cancel() }
      })
  }

  private var elsewhereSummary: SessionSummary? {
    guard let id = item.sessionID else { return nil }
    return SessionMonitor.shared.summary(ofSession: id)
  }

  /// Where the session is open, from the registry, for the banner.
  private var host: String { elsewhere.host }

  /// What the banner says: a Codex session another Drakar runs has no file to follow here.
  private var readOnlyText: String {
    // On the runner's own Drakar, a session a Mac owns (remote sessions spec §5).
    if session.heldElsewhere != nil, let owner = session.belongsTo {
      return String(localized: "Belongs to \(owner). Its transcript follows here.")
    }
    return session.heldElsewhere != nil && session.agent != .claude
      ? AgentSession.runsInAnotherWindow
      : String(localized: "Live in \(host). Its transcript follows here.")
  }

  /// The process that has the session open, from its own record, and where it runs.
  private var elsewhere: (status: ElsewhereStatus, host: String) {
    let summary = elsewhereSummary
    let status = ElsewhereStatus(summary?.live)
    if session.heldElsewhere != nil { return (status, String(localized: "another Drakar window")) }
    guard let summary else { return (.open, String(localized: "another app")) }
    return (status, SessionMonitor.shared.host(of: summary, excluding: project))
  }

  /// The first request waiting for a permission; answering it shows the next. Never
  /// dismissed except by answering, because a request left unanswered stalls the turn
  /// forever. A question is answered in `QuestionPanel` instead, in its card or below the
  /// transcript.
  private var pendingPermission: Binding<Transcript.PendingPermission?> {
    Binding(
      get: {
        session.status.pendingPermissions.first { !$0.request.isChoice && !$0.request.isPlan }
      },
      set: { _ in })
  }

  /// The newest todo list while a turn runs and some of it is left.
  private var runningTodos: [Todo]? {
    guard session.status.isRunning, let todos = session.status.todos,
      todos.contains(where: { $0.status != .completed })
    else { return nil }
    return todos
  }

  /// The session's model takes auto mode, as the mode pill reads it.
  private var offersAutoMode: Bool {
    SessionPills.offeredModes(session, models: SessionPills.models(for: session, account: account))
      .contains(.auto)
  }

  /// The first plan waiting, answered in place of the composer.
  private var pendingPlan: Transcript.PendingPermission? {
    session.status.pendingPermissions.first { $0.request.isPlan }
  }

  /// The first `AskUserQuestion` waiting: answered in its card when the transcript has it,
  /// else in place of the composer.
  private var pendingChoice: Transcript.PendingPermission? {
    session.status.pendingPermissions.first { $0.request.isChoice }
  }

  /// The questions whose half-written answers are kept.
  private var waitingDrafts: WaitingDrafts {
    WaitingDrafts(
      session: item.id, question: askedQuestion?.callID,
      forms: session.status.pendingElicitations.map(\.requestID))
  }

  private struct WaitingDrafts: Equatable {
    let session: ProjectSession.ID
    let question: String?
    let forms: [String]
  }

  /// The question answered in its card in the transcript: the one waiting, or the one the
  /// conversation ended on before its process had an answer. Nil for a request whose call
  /// the transcript lacks, which the composer's place answers instead.
  private var askedQuestion: AskedQuestion? {
    if let choice = pendingChoice {
      guard session.status.choiceHasCard, let id = choice.request.toolUseID else { return nil }
      return AskedQuestion(
        callID: id, requestID: choice.requestID, focusRequest: item.questionFocusRequest,
        answer: { answers in
          session.answer(
            choice,
            .allow(updatedInput: UserQuestion.answering(choice.request.input, with: answers)))
        },
        skip: { session.answer(choice, .deny(message: UserQuestion.declinedMessage)) })
    }
    guard let earlier = session.earlierQuestion else { return nil }
    return AskedQuestion(
      callID: earlier.id, requestID: nil, focusRequest: item.questionFocusRequest,
      answer: { answers in
        project.takeOver(item)
        session.answerEarlierQuestion(answers)
      },
      skip: session.dismissEarlierQuestion)
  }

  /// The first MCP server's question waiting, answered in the card of the call it interrupted
  /// when the transcript draws one (`AskedElicitation.anchor`). Nil otherwise: the composer's
  /// place answers it.
  private var askedElicitation: AskedElicitation? {
    guard let pending = item.pendingElicitation,
      let callID = session.status.elicitationAnchor
    else { return nil }
    let panel = elicitationPanel(pending)
    return AskedElicitation(
      callID: callID, requestID: pending.requestID, focusRequest: item.questionFocusRequest,
      count: session.status.pendingElicitations.count,
      hostLogsAnswers: panel.hostLogsAnswers, isReconnecting: panel.isReconnecting,
      panel: { panel })
  }

  /// The first MCP server's question waiting with no card in the transcript to answer it in:
  /// answered in the composer's place, below a plan waiting too.
  private var dockedElicitation: Transcript.PendingElicitation? {
    askedElicitation == nil ? item.pendingElicitation : nil
  }

  /// Changes with the question waiting and with where it is answered, so its panel takes the
  /// keys each time.
  private var elicitationFocusKey: [String]? {
    item.pendingElicitation.map { [$0.requestID, askedElicitation?.callID ?? ""] }
  }

  /// The questions wait in arrival order; the first is the one answered.
  private func elicitationPanel(_ pending: Transcript.PendingElicitation, isDocked: Bool = false)
    -> ElicitationPanel
  {
    let session = session
    return ElicitationPanel(
      elicitation: pending.elicitation,
      draft: item.scrollMemory.cards.form(pending.requestID, pending.elicitation.content),
      position: (1, session.status.pendingElicitations.count),
      answer: { session.answer(pending, $0) }, focusRequest: item.questionFocusRequest,
      isDocked: isDocked, hostLogsAnswers: session.hostLogsAnswersInFull,
      isReconnecting: session.isReconnecting, runner: session.runnerName)
  }

  private var problem: String? {
    switch session.phase {
    case .failed(let message): message
    case .exited(let status) where status != 0:
      String(localized: "\(session.agent.name) exited with status \(status).")
    case .idle, .starting, .ready, .exited: nil
    }
  }
}

/// A panel in the composer's place, or above it, that stays a band across the pane as before
/// the composer floated: a question's options and a banner's text read on the window's
/// background, not on the transcript scrolling under it.
private struct Docked<Content: View>: View {
  @ViewBuilder let content: Content

  var body: some View {
    VStack(spacing: 0) {
      Divider()
      content.background(.background)
    }
  }
}

/// In place of the composer while a question is answered in its card above: a prompt sent
/// now would not reach a turn held up by it. Scrolled away, Latest goes back to the card,
/// the last thing in the transcript while it waits.
private struct QuestionWaitingStrip: View {
  var body: some View {
    Label("Waiting for your answer above", systemImage: "questionmark.bubble")
      .font(.callout)
      .foregroundStyle(.secondary)
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.horizontal, 12)
      .padding(.vertical, 8)
      .accessibilityIdentifier("question.waiting")
  }
}

private struct ProblemBanner: View {
  let message: String
  let diagnostics: String

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Label(message, systemImage: "exclamationmark.triangle.fill")
        .foregroundStyle(.orange)
      if !diagnostics.isEmpty {
        Text(diagnostics.suffix(600))
          .font(.caption.monospaced())
          .foregroundStyle(.secondary)
          .textSelection(.enabled)
          .lineLimit(6)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(12)
    .background(.orange.opacity(0.08))
  }
}

/// In place of the composer once a runner session's process has ended or gone out of reach:
/// nothing resumes it from this Mac in v1, so New Session starts another on the same runner
/// folder.
private struct GoneOnRunnerBanner: View {
  let text: String
  let runner: String
  let newSession: () -> Void

  var body: some View {
    HStack {
      Label(text, systemImage: "stop.circle")
        .foregroundStyle(.secondary)
        .accessibilityIdentifier("session.goneOnRunner")
      Spacer()
      Button("New Session", action: newSession)
        .help("Start a new session in this folder on \(runner).")
        .accessibilityIdentifier("session.newOnRunner")
    }
    .padding(12)
  }
}

/// In place of the composer while another process has the session open: two writers on one
/// transcript would interleave its history. Another app's session can move here between
/// turns (`moveHere`: whether it can now, and the move).
private struct ReadOnlyBanner: View {
  let text: String
  let host: String
  let takeOver: (() -> Void)?
  let fork: (() -> Void)?
  let moveHere: (enabled: Bool, move: () -> Void)?

  var body: some View {
    HStack {
      Label(text, systemImage: "eye")
        .foregroundStyle(.secondary)
        .accessibilityIdentifier("session.readOnly")
      Spacer()
      if let takeOver {
        Button("Take Over Here", action: takeOver)
          .help("Go on with this session in this window.")
          .accessibilityIdentifier("session.takeOver")
      }
      if let fork {
        Button("Fork a Copy", action: fork)
          .help("Continue a copy under a new id, leaving the original where it is.")
          .accessibilityIdentifier("session.fork")
      }
      if let moveHere {
        Button("Move Here…", action: moveHere.move)
          .disabled(!moveHere.enabled)
          .help(
            moveHere.enabled
              ? "End it in \(host) and go on with it in this window."
              : "It can move here once its turn in \(host) ends."
          )
          .accessibilityIdentifier("session.moveHere")
      }
    }
    .padding(12)
  }
}

/// A session another process runs, as its footer says it: from that process's own record in
/// the account's `sessions` folder.
enum ElsewhereStatus: Equatable {
  case working
  case ready
  /// On a permission prompt or a question: `waitingFor` says which.
  case waiting(String?)
  /// No record, or a status this Drakar does not know.
  case open

  init(_ live: LiveSession?) {
    self =
      switch live?.status {
      case "busy": .working
      case "idle": .ready
      case "waiting": .waiting(live?.waitingFor)
      default: .open
      }
  }

  func text(in host: String) -> String {
    switch self {
    case .working: String(localized: "Working in \(host)")
    case .ready: String(localized: "Ready in \(host)")
    case .waiting: String(localized: "Waiting in \(host)")
    case .open: String(localized: "Open in \(host)")
    }
  }
}

private struct SessionFooter: View {
  let item: ProjectSession
  /// The window's folder, whose account pick an unstarted session's menu changes.
  let folder: URL
  /// The account new sessions in the window start under; none in a runner's window.
  let windowAccount: ClaudeAccount?
  /// Set for a session another process runs: its state comes from there.
  let elsewhere: (status: ElsewhereStatus, host: String)?
  /// What Metal draws of the transcript now; nil when the standard one is shown.
  let metalUse: String?
  let start: () -> Void
  @State private var isStartHovered = false

  private var session: AgentSession { item.session }

  /// Known before the process starts: the newest message's model, or the one the sidebar row
  /// read from the file.
  private var modelID: String? {
    ModelName.current(
      initModel: session.status.session?.model,
      messageModel: session.status.contextModelID ?? item.preview?.context?.modelID,
      attachmentModel: item.preview?.modelID)
  }

  var body: some View {
    HStack(spacing: 12) {
      status
      if let metalUse {
        Label("Metal", systemImage: "m.square.fill")
          .help(metalUse)
          .accessibilityIdentifier("session.metal")
      }
      // No session host took it (spec §5): it is the app's own child.
      if elsewhere == nil, session.isProcessRunning, !session.isHosted {
        Text("Stops when Drakar quits.")
          .accessibilityIdentifier("stopsWithApp")
      }
      if session.isReconnecting {
        Text("Reconnecting to the session host…")
          .accessibilityIdentifier("reconnecting")
      }
      Spacer()
      if elsewhere != nil {
        // The composer's, which a session another process runs has none of.
        if let cache = SessionPills.promptCache(of: session) {
          PromptCacheLabel(cache: cache)
        }
        if let gauge = item.gauge(
          accountModel: session.resuming.flatMap {
            SessionMonitor.shared.accountModel(for: $0.account)
          })
        {
          ContextUsageLabel(gauge: gauge)
        }
        if let mode = session.status.historyPermissionMode {
          Text(PermissionMode.title(of: mode))
        }
        if let modelID {
          Text(ModelName.display(modelID)).help(modelID)
        }
        if let effort = session.status.historyEffort {
          Text(EffortLevel.title(of: effort)).help("Effort")
        }
      }
      if let started = item.preview?.started {
        StartedLabel(started: started)
      }
      if let runner = session.runnerName {
        runnerAccount(runner)
      } else if session.features.showsAccount {
        account
      }
      if let version = session.status.session?.agentVersion {
        Text("\(session.agent.name) \(version)")
          .help(session.executable.map { ContentView.abbreviated($0) } ?? "")
      } else if let version = session.status.writerVersion {
        Text("\(session.agent.name) \(version)").help("The version that last wrote this session")
      }
      if let cost = session.status.costUSD {
        CostText(cost, apiKeySource: session.status.session?.apiKeySource)
      }
    }
    .font(.caption)
    .foregroundStyle(.secondary)
    .padding(.horizontal, 12)
    .padding(.vertical, 6)
    .onChange(of: session.phase) { _, phase in
      if phase != .idle { isStartHovered = false }
    }
  }

  /// The session's account, or for one not started yet the account it will start under;
  /// marked as its sidebar row is when it is not the window's.
  @ViewBuilder private var account: some View {
    if let account = session.effectiveAccount ?? windowAccount {
      accountLabel(account)
    }
  }

  @ViewBuilder private func accountLabel(_ account: ClaudeAccount) -> some View {
    let profile = AccountStore.shared.profile(for: account)
    let label = Label(
      profile.plan.map { "\(profile.name) (\($0))" } ?? profile.name,
      systemImage: "person.crop.circle")
    let help =
      session.effectiveAccount == nil
      ? String(
        localized: "Starts under the account in \(ContentView.abbreviated(account.directory))")
      : String(localized: "Runs under the account in \(ContentView.abbreviated(account.directory))")
    let isWindows = account.key == windowAccount?.key
    let marked = Group {
      if isWindows {
        label
      } else {
        label
          .padding(.horizontal, 5)
          .padding(.vertical, 1)
          .background(Capsule().fill(.quaternary))
      }
    }
    let fullHelp =
      isWindows
      ? help : help + " " + String(localized: "New sessions in this window start under another.")
    let accounts = AccountStore.shared.accounts
    if let action = switchAction, accounts.count > 1 {
      Menu {
        ForEach(accounts, id: \.key) { other in
          let profile = AccountStore.shared.profile(for: other)
          Toggle(
            isOn: Binding(
              get: { other.key == account.key },
              set: { _ in if other.key != account.key { action(other) } })
          ) {
            Text(profile.plan.map { "\(profile.name) (\($0))" } ?? profile.name)
          }
        }
      } label: {
        marked
      }
      .menuStyle(.button)
      .buttonStyle(.plain)
      .menuIndicator(.hidden)
      .fixedSize()
      .help(fullHelp + " " + String(localized: "Click to switch accounts."))
      .accessibilityIdentifier("session.account")
    } else {
      marked.help(fullHelp)
    }
  }

  /// What picking another account in the footer does, or nil when the session cannot switch:
  /// a started one moves to it as its tab's Move to does, and one not started yet changes the
  /// window's account it starts under.
  private var switchAction: ((ClaudeAccount) -> Void)? {
    if let candidate = SessionMoves.candidate(for: item) {
      return { SessionMoves.moveOne(candidate, to: $0) }
    }
    guard !session.isStarted, session.accountPick == nil, !session.isOnRunner else { return nil }
    let folder = folder
    return { AccountStore.shared.pick($0, for: folder) }
  }

  /// A runner session's account: the runner's, by its directory there, never one of this
  /// Mac's profiles at the same path (Ruling 11).
  private func runnerAccount(_ runner: String) -> some View {
    let directory = session.account?.directory.path(percentEncoded: false)
    return Label(
      directory.map { URL(filePath: $0).lastPathComponent } ?? runner,
      systemImage: "person.crop.circle"
    )
    .help(
      directory.map { String(localized: "Runs under the account in \($0) on \(runner)") }
        ?? String(localized: "Starts under the account of \(runner)'s shell"))
  }

  @ViewBuilder private var status: some View {
    if let (status, host) = elsewhere {
      let text = status.text(in: host)
      switch status {
      case .working: Label(text, systemImage: "circle.fill").foregroundStyle(.blue)
      case .ready: Label(text, systemImage: "circle.fill").foregroundStyle(.green)
      case .waiting(let what):
        Label(text, systemImage: "circle.fill").foregroundStyle(.orange)
          .help(what.map { String(localized: "Waiting for: \($0)") } ?? "")
      case .open: Label(text, systemImage: "circle")
      }
    } else {
      ownStatus
    }
  }

  @ViewBuilder private var ownStatus: some View {
    switch session.phase {
    case .idle:
      if session.canSend {
        Button(action: start) {
          Label("Not started", systemImage: "circle.dotted")
            .foregroundStyle(isStartHovered ? .primary : .secondary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverTracked { isStartHovered = $0 }
        .help(
          session.resuming != nil
            ? String(localized: "Click to restart the session.")
            : String(localized: "Click to start the session.")
        )
        .accessibilityIdentifier("session.start")
      } else {
        Label("Not started", systemImage: "circle.dotted")
      }
    case .starting:
      Label("Starting…", systemImage: "circle.dotted")
    case .ready where session.status.isRunning:
      Label("Working", systemImage: "circle.fill").foregroundStyle(.blue)
    case .ready:
      Label("Ready", systemImage: "circle.fill").foregroundStyle(.green)
    case .failed, .exited:
      Label("Stopped", systemImage: "circle")
    }
  }
}

/// How long ago the session began (`5d 3h ago`), its date and time on hover; redrawn each
/// minute, alone, so the rest of the footer is not.
private struct StartedLabel: View {
  let started: Date

  var body: some View {
    TimelineView(.everyMinute) { context in
      // A capture's minute start would shave the age down by up to a minute and the
      // golden would flip. The fixture's launch is the clock the offsets were taken from.
      let now = ScreenshotMode.fixedNow ?? context.date
      Label(
        String(localized: "\(SessionAge.compact(now.timeIntervalSince(started))) ago"),
        systemImage: "clock"
      )
      .help(
        String(
          localized:
            "Started \(started.formatted(date: .abbreviated, time: .shortened))"))
    }
    .accessibilityIdentifier("session.started")
  }
}

/// The only part of the pane that reads the transcript, which changes with every token: the
/// composer, the panels and the footer around it read the session's `status` and are not
/// rebuilt as text streams in.
private struct LiveTranscript: View {
  @State private var canvasRail = CanvasRail()
  @State private var canvasEnvironment = HostedRowEnvironment()
  @State private var canvasPosition = CanvasPosition()
  @AppStorage(PreferenceKey.showsTimeline) private var showsTimeline = true
  @AppStorage(PreferenceKey.pinsLastPrompt) private var pinsLastPrompt = false
  @AppStorage(PreferenceKey.metalTranscript) private var metalTranscript = true
  @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
  @Environment(\.accessibilitySwitchControlEnabled) private var switchControl
  let session: AgentSession
  var earlier: [EarlierPart] = []
  let scrollMemory: ProjectSession.ScrollMemory
  var reveal: RevealRequest?
  var find: TranscriptFind?
  var cancelQueued: ((QueuedPrompt) -> Void)?
  var sendQueuedNow: (() -> Void)?

  var body: some View {
    content.environment(\.cardDisclosure, scrollMemory.cards)
  }

  @ViewBuilder private var content: some View {
    let transcript = session.displayedTranscript
    if let mode = CanvasTranscript.resolvedMode(
      enabled: metalTranscript, voiceOver: voiceOver || switchControl),
      earlier.isEmpty, find?.state.isPresented != true,
      CanvasTranscript.supports(transcript, mode: mode)
    {
      // The bar names the turn being read with or without the rail.
      let enabled = mode.usesAtlasLayout
      let inset = showsTimeline && enabled && canvasRail.shown ? TimelineRail.room : 0
      CanvasTranscript(
        transcript: transcript, mode: mode, reveal: reveal,
        find: find, promptStep: find?.promptStep,
        rail: enabled ? canvasRail : nil, railInset: inset, agent: session.agent,
        scrollMemory: scrollMemory, displaySerial: session.displaySerial,
        topInset: enabled && pinsLastPrompt ? LastPromptBar.room : 0,
        environment: canvasEnvironment, position: mode == .mixed ? canvasPosition : nil,
        cancelQueued: cancelQueued, sendQueuedNow: sendQueuedNow
      )
      .background {
        if mode == .mixed { HostedRowEnvironmentRelay(environment: canvasEnvironment).equatable() }
      }
      .environment(\.promptOrigins, session.promptOrigins)
      .id(mode)
      .preference(key: TimelineInset.self, value: inset)
      .preference(key: DrawnCanvasMode.self, value: mode)
      .overlay(alignment: .trailing) {
        if inset > 0 { CanvasRailOverlay(rail: canvasRail) }
      }
      .overlay(alignment: .top) {
        if enabled {
          CanvasPromptBar(
            rail: canvasRail, transcript: transcript, isPinned: pinsLastPrompt, inset: inset)
        }
      }
      .overlay(alignment: .bottomTrailing) {
        if mode == .mixed {
          CanvasFollowOverlay(
            position: canvasPosition, isRunning: transcript.isRunning,
            revision: transcript.revision)
        }
      }
    } else {
      TranscriptView(
        transcript: transcript, agent: session.agent,
        anchor: Binding(
          get: { [scrollMemory] in scrollMemory.top },
          set: { [scrollMemory] in scrollMemory.top = $0 }),
        reveal: reveal, cancelQueued: cancelQueued, sendQueuedNow: sendQueuedNow,
        earlier: earlier, find: find, sessionThinking: scrollMemory.thinking
      )
      .environment(\.promptOrigins, session.promptOrigins)
    }
  }
}
