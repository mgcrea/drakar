import AppKit
import DrakarKit
import Foundation
import Observation
import SupportKit
import os

/// The pane of a project window the keys go to, stored by name. No case is to be added: an
/// older Drakar decodes every project's memory at once (`ProjectMemory`), and one value it
/// does not know makes it read none, then write back only the windows it has open, losing
/// the rest. A pane added later is stored beside it, as the sidebar is
/// (`StoredProject.sidebarHasKeys`).
enum FocusedPane: String, Codable {
  case composer, editor
  /// The tab strip; before the tabs, the sidebar's list, which is what an older Drakar reads
  /// it as.
  case sessions
}

/// What a project window keeps between launches: the sessions it held and the one shown,
/// the editor's tabs and the active one, and the pane the keys were in.
struct StoredProject: Codable, Equatable {
  var sessions: [ResumeTarget] = []
  var selected: String?
  /// Per session id, the message id of the ask dismissed. Optional so that a window stored
  /// before the field existed still decodes.
  var dismissedQuestions: [String: String]?
  /// The open tabs' paths, in order. Optional for the same reason.
  var documents: [String]?
  var activeDocument: String?
  var focusedPane: FocusedPane?
  /// The sidebar's list had the keys, `focusedPane` saying `.sessions`: apart, since a pane
  /// value an older Drakar does not know loses it every project's memory (`FocusedPane`).
  /// Nil for false, so that the window stored is otherwise as before.
  var sidebarHasKeys: Bool?
  /// How the sidebar sorts; nil for `.opened`, and for a window stored before sorting.
  var sessionOrder: SessionOrder?
  var starredSessions: Set<String>?
  /// After Replying moves on; nil for off (`AfterReply.stays`).
  var movesOnAfterReply: Bool?
  /// With `movesOnAfterReply`, it moves on in any project window (`AfterReply.nextInAnyProject`);
  /// nil for this window's own. Apart, so that an older Drakar still reads the window's
  /// as moving on.
  var movesOnAfterReplyAcrossProjects: Bool? = nil
  /// The batches still sending or running. Optional so that a window stored before they were
  /// kept still decodes.
  var fanOuts: [StoredFanOut]?
  /// Forks that ran no turn, so have no transcript of their own to resume. Optional so that a
  /// window stored before they were kept still decodes.
  var pendingForks: [StoredFork]?
  /// Last known title per session id, so reopened tabs show their title immediately before
  /// background previews or history finish loading. Optional so that a window stored before
  /// it existed still decodes.
  var titles: [String: String]? = nil
  /// The reviews open between restored tabs (`StoredReview`). Optional so that a window
  /// stored before reviews still decodes.
  var reviews: [StoredReview]? = nil
  /// Each started session's parent, by the child's session id (`StartedBy`). Optional so
  /// that a window stored before it existed still decodes.
  var startedBy: [String: StartedBy]? = nil

  /// Local lead selections by session ID. Older windows have no team information.
  var teamSelections: [String: StoredTeamSelection]?
  /// The places of its teams' members (`StoredTeamSeat`). Optional so that a window stored
  /// before they were kept still decodes.
  var teamSeats: [StoredTeamSeat]? = nil
  /// The model each session's last process ran (`AgentSession.restoredModel`), by session id,
  /// so that a restored tab resumes on it rather than on Claude Code's default. Optional so
  /// that a window stored before it existed still decodes.
  var models: [String: String]? = nil

  /// Nothing worth bringing back: no session, no tab, no batch, and no sort or switch chosen.
  var isEmpty: Bool {
    sessions.isEmpty && documents?.isEmpty != false && sessionOrder == nil
      && movesOnAfterReply == nil && fanOuts?.isEmpty != false
      && pendingForks?.isEmpty != false
  }
}

/// A fork not yet sent: what it forks and where, its name, and its composer's draft (a fork
/// from a prompt holds that prompt's text).
struct StoredFork: Codable, Equatable {
  var target: ResumeTarget
  var name: String?
  var draft: String
  /// The folder a fork into another folder came from (`AgentSession.movedFrom`), which its
  /// first prompt tells the agent: kept here, as `ResumeTarget` never stores it.
  var movedFrom: String?
  var isStarred: Bool?
  /// An unsent fork shares its source ID, so keep its selection on the fork itself.
  var teamSelection: StoredTeamSelection?
  /// Names its attachments in the `DraftStore`, forks of one session having only its id.
  var draftID: UUID?
}

/// The team a tab leads. Its member ID and inbox are its seat's (`StoredTeamSeat`), which an
/// unsent fork has none of.
struct StoredTeamSelection: Codable, Equatable {
  /// Nil keeps a pending Solo notice until the next eligible prompt.
  var teamID: UUID?
  /// Whether the conversation was told of a team, and so has to be told of Solo. Nil, from an
  /// older version, counts as told.
  var wasTold: Bool?
}

/// Each project's `StoredProject`, app-wide in `UserDefaults` by folder and runner: the only
/// place a window's sessions come back from. Not the window's scene storage, which macOS
/// brings back only when it restores windows (quitting closes them by default), and which
/// after a crash came back paired with another window's route, showing its sessions under
/// the wrong project. Removing a row from the window is what lets it go.
enum ProjectMemory {
  static let key = "drakar.projectSessions"

  /// `runner`: the runner the folder is on, nil for this Mac's.
  static func stored(
    for folder: URL, runner: String? = nil, in defaults: UserDefaults = SupportDefaults.store
  ) -> StoredProject? {
    all(in: defaults)[path(of: folder, runner: runner)]
  }

  static func remember(
    _ stored: StoredProject, for folder: URL, runner: String? = nil,
    in defaults: UserDefaults = SupportDefaults.store
  ) {
    var all = all(in: defaults)
    all[path(of: folder, runner: runner)] = stored.isEmpty ? nil : stored
    defaults.set(try? JSONEncoder().encode(all), forKey: key)
  }

  private static func all(in defaults: UserDefaults) -> [String: StoredProject] {
    defaults.data(forKey: key).flatMap {
      try? JSONDecoder().decode([String: StoredProject].self, from: $0)
    } ?? [:]
  }

  /// A runner's folder under its runner's id, which no path of this Mac's starts with.
  static func path(of folder: URL, runner: String?) -> String {
    let path = ProjectPath.normalize(folder)
    return runner.map { "\($0):\(path)" } ?? path
  }
}
