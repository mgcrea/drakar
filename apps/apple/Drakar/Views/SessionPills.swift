import DrakarKit
import SwiftUI

/// The session's permission mode, model and effort, on the composer's toolbar as the extension
/// has them: the model and its effort on the left, the mode on the right beside Send. A pick
/// applies to a running session at once, else at its start; new sessions start with Settings'
/// mode and model (docs/superpowers/specs/2026-10-06-mode-and-model-pills-design.md) and
/// Claude Code's effort.
struct SessionPills {
  let session: AgentSession
  let folder: URL
  /// The account the session runs, or will start, under: whose models the menu lists. None
  /// for a runner session not started yet, whose list is its process's own.
  let account: ClaudeAccount?
  /// Moves this session (unstarted or started) to another provider; nil when not offered
  /// (e.g. a runner session or broadcast mode).
  var canMoveProvider = false
  var moveProviderRefusal: String? = nil
  var moveProvider: ((AgentKind) -> Void)? = nil
  /// How full the session's context is; nil before any turn reported its tokens.
  var gauge: ContextGauge? = nil
  /// What the context pill's popover needs of the window; nil leaves the labels unclickable.
  var contextActions: ContextPopoverActions? = nil
  /// Scrolls the transcript to a call and opens its card: what an agent map row does.
  var revealCall: ((String) -> Void)? = nil
  /// The sessions this one set going (`Project.children(of:)`), read by the pill itself so
  /// that a child's change redraws the pill alone.
  var children: (() -> [ChildSession])? = nil
  var childActions: ChildSessionActions? = nil

  private var catalog: ModelCatalog { .shared }

  /// The list the session's pills offer: Codex's or Antigravity's own, a runner session's own,
  /// else the account's.
  static func models(for session: AgentSession, account: ClaudeAccount?) -> [ModelOption]? {
    if session.isOnRunner { return session.models }
    switch session.agent {
    case .codex: return ModelCatalog.shared.codexModels
    case .grok: return session.models ?? ModelCatalog.shared.grokModels
    case .agy: return ModelCatalog.shared.agyModels
    case .claude: return account.flatMap { ModelCatalog.shared.models(for: $0) }
    }
  }

  /// The agents pill, once the session started a subagent or another session.
  var agents: some View {
    AgentsPill(
      session: session, children: children, childActions: childActions, reveal: revealCall)
  }

  /// The model, its effort when it takes one, and why the last change was refused if it was
  /// (in red), or that it takes from the next turn. Laid out by the toolbar's own row, not one
  /// of theirs: their labels fold in turn with the team's and the mode's (`LabelFold`).
  @ViewBuilder var model: some View {
    let models = Self.models(for: session, account: account)
    // Left of the model, as the extension has it.
    if Self.promptCache(of: session) != nil || session.status.lastTurn?.cachedReadTokens != nil
      || gauge != nil
    {
      ContextPill(session: session, gauge: gauge, actions: contextActions)
    }
    agents
    provider
    modelMenu(models)
      .onAppear(perform: loadModels)
    let levels = Self.effortLevels(session, models: models)
    if !levels.isEmpty { effortMenu(levels) }
    if session.agent == .codex, let option = Self.option(for: session, in: models),
      !option.serviceTiers.isEmpty
    {
      speedMenu(option)
    }
    if let note = session.pillNote {
      Text(note).font(.caption)
        .foregroundStyle(
          session.pillNoteIsRefusal ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary)
        )
        .lineLimit(1).help(note)
        // Cut before any label folds for it: the tooltip has it whole.
        .layoutPriority(LabelFold.beforeAll)
    }
  }

  private func loadModels() {
    // A runner session's list comes from its process alone: no probe of this Mac's.
    if session.isOnRunner { return }
    switch session.agent {
    case .codex: catalog.loadCodex()
    case .grok: catalog.loadGrok()
    case .agy: catalog.loadAgy()
    case .claude: if let account { catalog.load(folder: folder, account: account) }
    }
  }

  /// The session's prompt cache, once a reply has said anything of it; nil for an agent that
  /// keeps none Drakar can reckon.
  static func promptCache(of session: AgentSession) -> PromptCache? {
    let cache = session.status.promptCache
    guard session.features.showsPromptCache, cache.state(at: .now) != .unknown else { return nil }
    return cache
  }

  @ViewBuilder private var provider: some View {
    if let moveProvider {
      providerMenu(moveProvider)
    }
  }

  @ViewBuilder var mode: some View {
    if session.readsOnly {
      // A reviewer's mode is not the person's to change: it starts read-only, asking no more
      // than that needs when the session it reviews was in Bypass.
      let bypass = session.reviewerBypass && ClaudeChoice.allowsBypass
      Label(bypass ? "Read only · Bypass" : "Read only", systemImage: "lock")
        .pill(filled: false)
        .fixedSize()
        .foldsLabel(.mode)
        .help(
          bypass
            ? "A reviewer reads and writes nothing. It took Bypass from the session it reviews."
            : "A reviewer reads and writes nothing."
        )
        .accessibilityIdentifier("composer.mode")
    } else {
      modeMenu(Self.models(for: session, account: account))
    }
  }

  private func providerMenu(_ move: @escaping (AgentKind) -> Void) -> some View {
    let isStarted = session.isStarted
    return Menu {
      ForEach(AgentKind.allCases, id: \.self) { agent in
        if agent == session.agent {
          Button {
          } label: {
            Label(agent.name, systemImage: "checkmark")
          }
        } else {
          Button(isStarted ? String(localized: "Move to \(agent.name)") : agent.name) {
            move(agent)
          }
          .disabled(!canMoveProvider)
        }
      }
      if let moveProviderRefusal {
        Divider()
        Text(moveProviderRefusal)
      }
    } label: {
      AgentIcon(agent: session.agent)
        .pill(filled: true)
    }
    .pillMenu()
    .help(
      moveProviderRefusal
        ?? (isStarted
          ? String(localized: "\(session.agent.name). Move this session to another provider.")
          : String(localized: "\(session.agent.name). Switch to another provider."))
    )
    .accessibilityLabel(session.agent.name)
    .accessibilityIdentifier("composer.provider")
  }

  private func modeMenu(_ models: [ModelOption]?) -> some View {
    let shown = session.shownMode
    let mode = PermissionMode(rawValue: shown)
    return Menu {
      ForEach(Self.offeredModes(session, models: models), id: \.self) { option in
        Button {
          session.setMode(option)
        } label: {
          Label(option.title, systemImage: option.rawValue == shown ? "checkmark" : option.symbol)
        }
      }
    } label: {
      Label(PermissionMode.title(of: shown), systemImage: mode?.symbol ?? "questionmark.circle")
        .pill(filled: false)
    }
    .pillMenu()
    .foldsLabel(.mode)
    .help("Permission mode: \(PermissionMode.title(of: shown)). ⇧Tab moves to the next.")
    .accessibilityIdentifier("composer.mode")
  }

  private func modelMenu(_ models: [ModelOption]?) -> some View {
    let current = Self.option(for: session, in: models)
    let name = Self.modelLabel(for: session, in: models)
    return Menu {
      if let models = Self.offeredModels(session, models: models) {
        ForEach(models) { option in
          Button {
            session.setModel(option.value)
          } label: {
            if option.value == current?.value {
              Label(option.displayName, systemImage: "checkmark")
            } else {
              Text(option.displayName)
            }
            Text(option.description)
          }
        }
      } else {
        Text(loadingText)
      }
    } label: {
      Label(name, systemImage: "cpu")
        .pill(filled: true)
    }
    .pillMenu()
    .foldsLabel(.model)
    .help("Model: \(name)")
    .accessibilityIdentifier("composer.model")
  }

  private func effortMenu(_ levels: [String]) -> some View {
    let shown = session.shownEffort
    let title = Self.effortLabel(for: session)
    return Menu {
      ForEach(levels, id: \.self) { level in
        Button {
          session.setEffort(level)
        } label: {
          Label(
            EffortLevel.title(of: level),
            systemImage: level == shown ? "checkmark" : EffortLevel.symbol(of: level))
        }
      }
    } label: {
      Label(title, systemImage: EffortLevel.symbol(of: shown))
        .pill(filled: false)
    }
    .pillMenu()
    .foldsLabel(.effort)
    .help("Effort: \(title). How hard the model thinks before it answers.")
    .accessibilityIdentifier("composer.effort")
  }

  private func speedMenu(_ option: ModelOption) -> some View {
    let shown = session.serviceTierPick ?? session.threadServiceTier ?? option.defaultServiceTier
    let active = option.serviceTiers.first { $0.id == shown }
    let normal = String(localized: "Normal")
    return Menu {
      Button {
        session.setServiceTier("default")
      } label: {
        Label(normal, systemImage: active == nil ? "checkmark" : "bolt")
      }
      ForEach(option.serviceTiers) { tier in
        Button {
          session.setServiceTier(tier.id)
        } label: {
          let title = tier.description.isEmpty ? tier.name : "\(tier.name) — \(tier.description)"
          Label(title, systemImage: active == tier ? "checkmark" : "bolt.fill")
        }
      }
    } label: {
      if let active {
        Label(active.name, systemImage: "bolt.fill")
          .foregroundStyle(.orange)
          .pill(filled: false)
      } else {
        Image(systemName: "bolt").pill(filled: false, horizontalPadding: 4)
      }
    }
    .pillMenu()
    .accessibilityLabel("Speed")
    .accessibilityValue(Text(active?.name ?? normal))
    .accessibilityIdentifier("composer.speed")
    .help("Speed for the next turn: \(active?.name ?? normal)")
  }

  private var loadingText: String {
    if session.agent == .codex { return String(localized: "Loading Codex's models…") }
    if session.agent == .grok { return String(localized: "Loading Grok's models…") }
    if session.agent == .agy { return String(localized: "Loading Antigravity's models…") }
    // A runner session's list is its process's: none of this Mac's store's for the path.
    guard !session.isOnRunner, let account else {
      return String(localized: "Its models are listed once it starts.")
    }
    let probe = CapabilityStore.shared.capabilities(for: folder, account: account)
    if probe.isLoading || !probe.hasLoaded { return String(localized: "Loading models…") }
    return probe.skillsProblem ?? String(localized: "This Claude Code version didn't list models.")
  }

  /// The list as the menu offers it: the older models only while Settings shows them, the
  /// session's own always.
  static func offeredModels(_ session: AgentSession, models: [ModelOption]?) -> [ModelOption]? {
    guard session.agent == .claude else { return models }
    return models.map { ClaudeChoice.offered($0, keeping: option(for: session, in: $0)?.value) }
  }

  /// Codex's, Antigravity's and Grok's own lists. Claude Code's: Ask, Edit and Plan always;
  /// Auto for a model that says it takes it, unless settings turn it off; Bypass while allowed.
  static func offeredModes(_ session: AgentSession, models: [ModelOption]?) -> [PermissionMode] {
    if session.agent == .codex {
      return CodexPolicy.offeredModes(allowsBypass: session.offersBypass)
    }
    if session.agent == .grok {
      return GrokPolicy.offeredModes(allowsBypass: session.offersBypass)
    }
    if session.agent == .agy {
      return AgyPolicy.offeredModes(allowsBypass: session.offersBypass)
    }
    return PermissionMode.allCases.filter { mode in
      switch mode {
      case .auto:
        offersAuto(option(for: session, in: models), turnedOff: session.autoModeDisabled)
      case .bypass: session.offersBypass
      default: true
      }
    }
  }

  /// Auto for a model that takes it, while settings leave it on, as the extension decides.
  static func offersAuto(_ model: ModelOption?, turnedOff: Bool) -> Bool {
    !turnedOff && model?.supportsAutoMode == true
  }

  /// The levels the session's model takes; none for one without effort, or while the list
  /// is not known.
  static func effortLevels(_ session: AgentSession, models: [ModelOption]?) -> [String] {
    option(for: session, in: models)?.effortLevels ?? []
  }

  /// The level's title; "Default" before the process has said which it applies.
  static func effortLabel(for session: AgentSession) -> String {
    session.shownEffort.map(EffortLevel.title(of:)) ?? String(localized: "Default")
  }

  /// The list's entry for the session's model: its pick, else the running model, else
  /// `default`.
  static func option(for session: AgentSession, in models: [ModelOption]?) -> ModelOption? {
    guard let models else { return nil }
    // A pinned id (a restored session's `claude-fable-5-2`) is the alias that stands for it.
    if let pick = session.pickedModel {
      return models.first { $0.value == pick }
        ?? models.first { $0.value != "default" && $0.resolvedModel == pick }
    }
    if let running = session.status.session?.model {
      let base = running.replacingOccurrences(of: "[1m]", with: "")
      if let match = models.first(where: { $0.resolvedModel == base && $0.value != "default" }) {
        return match
      }
    }
    return models.first { $0.value == "default" }
  }

  /// The model's own name ("Opus 5.5"), never "Default (recommended)".
  static func modelLabel(for session: AgentSession, in models: [ModelOption]?) -> String {
    if session.agent == .codex {
      return option(for: session, in: models)?.displayName ?? session.pickedModel
        ?? session.status.session?.model ?? String(localized: "Codex's default")
    }
    if session.agent == .grok {
      return option(for: session, in: models)?.displayName ?? session.pickedModel
        ?? session.runningModel ?? String(localized: "Grok’s default")
    }
    if session.agent == .agy {
      return option(for: session, in: models)?.displayName ?? session.pickedModel
        ?? session.runningModel ?? String(localized: "Antigravity's default")
    }
    // What the process says it runs, once it said so after its start or a switch; and
    // Claude Code's default is whatever `settings.json` makes it: name what runs.
    let pick = session.pickedModel
    if let running = session.runningModel,
      session.appliedModel != nil || pick == nil || pick == "default"
    {
      return ModelName.display(running)
    }
    if let option = option(for: session, in: models) {
      return ModelName.display(option.resolvedModel ?? option.value)
    }
    if let pick = session.pickedModel, pick != "default" { return ModelName.display(pick) }
    if let running = session.status.session?.model { return ModelName.display(running) }
    return String(localized: "Default")
  }

  /// ⇧Tab: the next offered mode.
  static func cycle(_ session: AgentSession, account: ClaudeAccount?) {
    let offered = offeredModes(session, models: models(for: session, account: account))
    let current = PermissionMode(rawValue: session.shownMode) ?? .ask
    session.setMode(PermissionMode.next(after: current, among: offered))
  }
}

/// The composer toolbar's labels that fold to their icon when the row is too narrow for them
/// all, first to fold first. Each is a layout priority in the row: a stack gives the higher ones
/// their width first, keeping the lower ones' icons. Everything else in the row is
/// `fixedSize`, else it is what gives way: the cache timer wrapped to a letter a line.
enum LabelFold: Double {
  case team = -4
  case effort = -3
  /// Late: Bypass is worth reading at a glance.
  case mode = -2
  case model = -1

  /// For what gives way before any label does.
  static let beforeAll: Double = -5
}

extension View {
  /// The label whole where the row has room for it, else its icon alone, folding in `fold`'s
  /// turn. The tooltip has to say what the label did.
  func foldsLabel(_ fold: LabelFold) -> some View {
    ViewThatFits(in: .horizontal) {
      labelStyle(.titleAndIcon)
      labelStyle(.iconOnly)
    }
    .layoutPriority(fold.rawValue)
  }

  /// A composer toolbar pill's menu: its label drawn as is, with no indicator, as the extension's.
  func pillMenu() -> some View {
    self
      .menuStyle(.button)
      .buttonStyle(.plain)
      .menuIndicator(.hidden)
      .fixedSize()
  }

  /// A composer toolbar pill's label: a capsule behind the model, only under the pointer for the
  /// mode and action buttons. `horizontalPadding` is tighter for an icon that sits against
  /// another icon, where the usual inset reads as a gap.
  func pill(filled: Bool, horizontalPadding: CGFloat = 8) -> some View {
    modifier(PillChrome(filled: filled, horizontalPadding: horizontalPadding))
  }
}

/// A borderless composer toolbar button with the same capsule hover chrome as the unfilled pills.
struct PillButtonStyle: ButtonStyle {
  var horizontalPadding: CGFloat = 8

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .pill(filled: false, horizontalPadding: horizontalPadding)
      .opacity(configuration.isPressed ? 0.75 : 1)
  }
}

/// The prompt cache: the minutes left while warm, and once cold a timer in orange when the
/// next message re-caches a large conversation, dimmed when it costs little (a small one, or
/// a compacted one). The extension paints every cold timer red; red here is the context ring's
/// critical level, and a cold cache is a cost, not a fault. The sentence saying which shows on
/// hover. Redrawn on each minute counted from the anchor, which is when either figure changes.
struct PromptCacheLabel: View {
  let cache: PromptCache

  var body: some View {
    TimelineView(.periodic(from: cache.anchor ?? .now, by: 60)) { context in
      Face(state: cache.state(at: context.date))
    }
  }

  private struct Face: View {
    let state: PromptCache.State

    var body: some View {
      Group {
        if case .warm(let minutes) = state {
          Label("\(minutes)m", systemImage: "timer").monospacedDigit()
        } else {
          Image(systemName: "timer")
            .foregroundStyle(state.isCostlyCold ? AnyShapeStyle(.orange) : AnyShapeStyle(.tertiary))
        }
      }
      .fixedSize()
      .help(state.help ?? "")
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(state.help ?? "")
      .accessibilityIdentifier("promptCache")
    }
  }
}

/// The last turn's cache reads, when the agent reports a count.
struct CachedInputLabel: View {
  let count: Int

  var body: some View {
    let description = String(
      localized: "Cached input tokens on the last turn: \(count.formatted())")
    Label(SessionDetailsFormat.tokens(count), systemImage: "tray")
      .monospacedDigit()
      .fixedSize()
      .help(description)
      .accessibilityLabel(description)
      .accessibilityIdentifier("cachedInputTokens")
  }
}

/// How full the context is, beside the cache timer and in its spirit: a ring and the share
/// used, amber from the share chosen in Settings › Appearance and red from 90 % as the sidebar
/// gauge has it, and the figures on hover.
struct ContextUsageLabel: View {
  let gauge: ContextGauge
  /// Where the session compacts itself, as far as Drakar knows.
  var autoCompaction: AutoCompaction? = nil
  @Preference(PreferenceKey.contextHighlight) private var highlightFrom =
    ContextGauge.defaultHighlight

  var body: some View {
    HStack(spacing: 4) {
      Ring(fraction: gauge.fraction, tint: tint)
      Text(gauge.fraction, format: .percent.precision(.fractionLength(0)))
        .monospacedDigit()
        .foregroundStyle(level == .normal ? AnyShapeStyle(.secondary) : AnyShapeStyle(tint))
    }
    .fixedSize(horizontal: true, vertical: false)
    .help(help)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("Context")
    .accessibilityValue(help)
    .accessibilityIdentifier("contextUsage")
  }

  private var level: ContextGauge.Level { gauge.level(highlightingFrom: highlightFrom) }

  private var tint: Color {
    switch level {
    case .normal: .secondary
    case .high: .orange
    case .critical: .red
    }
  }

  private var help: String {
    let used = gauge.used.formatted(.number.notation(.compactName))
    let limit = gauge.window.limit.formatted(.number.notation(.compactName))
    var parts = [String(localized: "\(used) of \(limit) tokens of context used.")]
    if let autoCompaction {
      let sentence = autoCompaction.sentence { $0.formatted(.number.notation(.compactName)) }
      parts.append(sentence + ".")
    }
    parts.append(gauge.window.source.explanation)
    return parts.joined(separator: " ")
  }

  /// A track and the used share over it, from twelve o'clock, the size of a callout glyph.
  private struct Ring: View {
    let fraction: Double
    let tint: Color

    var body: some View {
      ZStack {
        Circle().stroke(.quaternary, lineWidth: 2)
        Circle()
          .trim(from: 0, to: fraction)
          .stroke(tint, style: StrokeStyle(lineWidth: 2, lineCap: .round))
          .rotationEffect(.degrees(-90))
      }
      .frame(width: 11, height: 11)
      .animation(.easeOut(duration: 0.2), value: fraction)
    }
  }
}

private struct PillChrome: ViewModifier {
  let filled: Bool
  var horizontalPadding: CGFloat = 8
  @Environment(\.isEnabled) private var isEnabled
  @State private var isHovered = false

  func body(content: Content) -> some View {
    let activeHover = isEnabled && isHovered
    content
      .font(.callout)
      .foregroundStyle(isEnabled ? (activeHover ? .primary : .secondary) : .tertiary)
      .padding(.horizontal, horizontalPadding)
      .padding(.vertical, 4)
      .background(
        Color.secondary.opacity(activeHover ? 0.2 : filled ? 0.12 : 0), in: Capsule()
      )
      .contentShape(Capsule())
      .hoverTracked { isHovered = $0 }
      .animation(.easeOut(duration: 0.12), value: activeHover)
  }
}
