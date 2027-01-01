import Foundation
import Testing

@testable import DrakarKit

@Suite("Project groups")
struct GroupedProjectsTests {
  private let app = GroupedProjects.Member(folder: "/w/app/")

  @Test func aProjectIsInTheGroupItIsPutIn() throws {
    var groups = GroupedProjects()
    let workMade = groups.add(named: " RGIS ")
    let work = try #require(workMade)
    let storeMade = groups.add(named: "App Store")
    let store = try #require(storeMade)
    #expect(work.name == "RGIS")
    #expect(work.tint != store.tint)
    groups.assign(app, to: work.id)
    #expect(groups.group(of: .init(folder: "/w/app"))?.id == work.id)
    groups.assign(app, to: store.id)
    #expect(groups.members(of: work.id).isEmpty)
    #expect(groups.members(of: store.id) == [app])
    groups.assign(app, to: nil)
    #expect(groups.group(of: app) == nil)
  }

  /// The same path on a runner is another project.
  @Test func aRunnersProjectIsApart() throws {
    var groups = GroupedProjects()
    let idMade = groups.add(named: "RGIS")
    let id = try #require(idMade).id
    groups.assign(app, to: id)
    #expect(groups.group(of: .init(folder: "/w/app", runner: "eva")) == nil)
  }

  @Test func aDeletedGroupLeavesItsProjectsInNone() throws {
    var groups = GroupedProjects()
    let idMade = groups.add(named: "RGIS")
    let id = try #require(idMade).id
    groups.assign(app, to: id)
    groups.delete(id)
    #expect(groups.isEmpty)
    #expect(groups.group(of: app) == nil)
    groups.assign(app, to: id)
    #expect(groups.members(of: id).isEmpty)
  }

  @Test func aBlankNameIsNone() throws {
    var groups = GroupedProjects()
    let blank = groups.add(named: "  ")
    #expect(blank == nil)
    let idMade = groups.add(named: "RGIS")
    let id = try #require(idMade).id
    groups.rename(id, to: " ")
    #expect(groups.group(withID: id)?.name == "RGIS")
  }

  @Test func whatIsStoredReadsBack() throws {
    var groups = GroupedProjects()
    let idMade = groups.add(named: "RGIS")
    let id = try #require(idMade).id
    groups.assign(app, to: id)
    groups.assign(.init(folder: "/w/app", runner: "eva"), to: id)
    let data = try #require(groups.encoded)
    #expect(GroupedProjects.decode(data) == groups)
    #expect(GroupedProjects.decode(Data("{".utf8)) == nil)
    // A colour this version does not know.
    let later = String(decoding: data, as: UTF8.self)
      .replacingOccurrences(of: "\"blue\"", with: "\"teal\"")
    #expect(GroupedProjects.decode(Data(later.utf8))?.group(of: app)?.tint == .gray)
  }
}
