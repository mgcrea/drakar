import DrakarKit
import SwiftUI

/// Settings › Teams: whether Drakar picks the account for Claude Code sessions other agents
/// start and for Claude Code reviews, how it picks, and which accounts it may pick from.
struct ClaudeRoutingSection: View {
  @AppStorage("drakar.routing.delegates") private var routesDelegates = false
  @AppStorage("drakar.routing.reviews") private var routesReviews = false
  @AppStorage("drakar.routing.strategy") private var strategy = Strategy.expiringFirst.rawValue

  private typealias Strategy = AccountRouting.Strategy

  private func title(_ strategy: Strategy) -> LocalizedStringKey {
    switch strategy {
    case .expiringFirst: "Soonest reset"
    case .mostAvailable: "Most capacity left"
    case .balanced: "Balanced"
    case .preferred: "The folder’s account first"
    }
  }

  var body: some View {
    let accounts = AccountStore.shared.accounts
    Section {
      Toggle("Automatically choose for MCP sessions", isOn: $routesDelegates)
        .accessibilityIdentifier("settings.routing.delegates")
      Toggle("Automatically choose for reviews", isOn: $routesReviews)
        .accessibilityIdentifier("settings.routing.reviews")
      Picker("Prefer", selection: $strategy) {
        ForEach(Strategy.allCases, id: \.self) { strategy in
          Text(title(strategy)).tag(strategy.rawValue)
        }
      }
      .accessibilityIdentifier("settings.routing.strategy")
    } header: {
      Text("Claude Code account routing")
    } footer: {
      Text(
        "These choices apply to Claude Code on this Mac. Your own sessions keep their usual account."
      )
    }
    Section {
      if accounts.isEmpty {
        Text("No Claude Code accounts found")
          .foregroundStyle(.secondary)
      }
      ForEach(accounts, id: \.key) { account in
        RoutingAccountRow(account: account)
      }
    } header: {
      Text("Accounts for routing")
    } footer: {
      Text(
        "MCP clients can see usage and request any account you enable here. Drakar skips accounts at their reserve. If none qualify, automatic starts stop."
      )
    }
    Section {
      ForEach([AgentKind.codex, .agy, .grok], id: \.self) { AgentReserveRow(agent: $0) }
    } header: {
      Text("Other agents")
    } footer: {
      Text(
        "Teams start no worker on an agent down to its reserve. One on pace to run out before its week resets works only when no other choice can."
      )
    }
  }
}

/// How much of an agent's usage its team workers leave to the person.
private struct AgentReserveRow: View {
  let agent: AgentKind
  @AppStorage private var reserve: Int

  init(agent: AgentKind) {
    self.agent = agent
    _reserve = AppStorage(
      wrappedValue: WorkerCapacity.defaultReserve, WorkerCapacity.reserveKey(agent))
  }

  var body: some View {
    Stepper(value: $reserve, in: 0...90, step: 5) {
      LabeledContent("Keep in reserve on \(agent.name)", value: "\(reserve)%")
    }
    .accessibilityLabel("Keep in reserve on \(agent.name)")
    .accessibilityValue("\(reserve)%")
    .accessibilityIdentifier("settings.routing.reserve.agent.\(agent.rawValue)")
  }
}

/// One account's switch, and its reserve once it is on.
private struct RoutingAccountRow: View {
  let account: ClaudeAccount
  @AppStorage private var isEnabled: Bool
  @AppStorage private var reserve: Int

  init(account: ClaudeAccount) {
    self.account = account
    _isEnabled = AppStorage(wrappedValue: false, "drakar.routing.enabled.\(account.key)")
    _reserve = AppStorage(wrappedValue: 10, "drakar.routing.reserve.\(account.key)")
  }

  var body: some View {
    let name = AccountStore.shared.profile(for: account).name
    Toggle(isOn: $isEnabled) {
      Text(name)
      Text(ContentView.abbreviated(account.directory))
    }
    .accessibilityIdentifier("settings.routing.enabled.\(account.name)")
    if isEnabled {
      Stepper(value: $reserve, in: 0...90, step: 5) {
        LabeledContent("Keep in reserve", value: "\(reserve)%")
      }
      .accessibilityLabel("Keep in reserve on \(name)")
      .accessibilityValue("\(reserve)%")
      .accessibilityIdentifier("settings.routing.reserve.\(account.name)")
    }
  }
}
