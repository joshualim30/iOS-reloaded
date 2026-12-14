import XCTest

@testable import CLI

final class LeaseTests: XCTestCase {
  private let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  private let id = UUID().uuidString

  override func tearDown() {
    try? fm.removeItem(at: folder)
    super.tearDown()
  }

  private func checkout(_ name: String) throws -> SimulatorLease {
    try SimulatorLease(
      simulator: name == "a" ? id : id.lowercased(),
      owner: folder.appendingPathComponent(name), directory: folder)
  }

  private func create(_ lease: SimulatorLease) throws -> ResultMap {
    try Data().write(to: lease.owner)
    return ["ok": true]
  }

  private func denied() -> ResultMap {
    XCTFail("Action ran without a reservation")
    return [:]
  }

  func testOrdinarySessionAndLegacyReservation() throws {
    let a = try checkout("a")
    let b = try checkout("b")
    XCTAssertEqual(a.file, b.file)
    XCTAssertThrowsError(try a.perform(.start, agent: nil) { throw Problem("build") })
    XCTAssertFalse(fm.fileExists(atPath: a.file.path))
    _ = try a.perform(.start, agent: nil) { try create(a) }
    _ = try a.perform(.apply, agent: "mcp") { [:] }
    XCTAssertEqual(try a.status(agent: nil)["reservation"] as? String, "session")
    try a.owner.path.write(to: a.file, atomically: true, encoding: .utf8)
    XCTAssertThrowsError(try b.perform(.start, agent: nil, body: denied))
    XCTAssertThrowsError(try a.perform(.acquire, agent: "a", body: denied))
    try fm.removeItem(at: a.owner)
    _ = try b.perform(.start, agent: nil) { try create(b) }
    _ = try a.perform(.stop, agent: nil) { [:] }
    XCTAssertEqual(try b.status(agent: nil)["reservation"] as? String, "session")
    _ = try b.perform(.stop, agent: nil) { [:] }
    XCTAssertFalse(fm.fileExists(atPath: b.file.path))
  }

  func testWholeTurnAndHandoff() throws {
    let a = try checkout("a")
    let b = try checkout("b")
    XCTAssertThrowsError(try a.perform(.acquire, agent: nil, body: denied))
    _ = try a.perform(.acquire, agent: "one") {
      XCTAssertThrowsError(try b.perform(.acquire, agent: "two", body: denied)) {
        XCTAssertTrue($0 is Busy)
      }
      return try create(a)
    }
    for action in [SimulatorLease.Action.acquire, .start, .apply, .stop, .release] {
      XCTAssertThrowsError(try a.perform(action, agent: "two", body: denied))
    }
    XCTAssertThrowsError(try a.perform(.stop, agent: nil, body: denied))
    XCTAssertThrowsError(try b.perform(.acquire, agent: "one", body: denied))
    XCTAssertEqual(try a.status(agent: "one")["reservation"] as? String, "owned")
    XCTAssertEqual(try b.status(agent: "two")["reservation"] as? String, "busy")
    _ = try a.perform(.release, agent: "one") {
      try fm.removeItem(at: a.owner)
      return [:]
    }
    _ = try b.perform(.acquire, agent: "two") { try create(b) }
    XCTAssertThrowsError(try a.perform(.release, agent: "one", body: denied))
    XCTAssertEqual(try b.status(agent: "two")["reservation"] as? String, "owned")
  }

  func testRenewalExpiryAndStaleOwner() throws {
    let a = try checkout("a")
    let b = try checkout("b")
    var now = Date()
    _ = try a.perform(.acquire, agent: "one", clock: { now }) { try create(a) }
    now.addTimeInterval(290)
    let result = try a.perform(.acquire, agent: "one", clock: { now }, body: denied)
    XCTAssertEqual(result["tier"] as? String, "renewed")
    now.addTimeInterval(20)
    XCTAssertThrowsError(try b.perform(.acquire, agent: "two", clock: { now }, body: denied))
    _ = try a.perform(.apply, agent: "one", clock: { now }) { [:] }
    now.addTimeInterval(295)
    XCTAssertThrowsError(try b.perform(.acquire, agent: "two", clock: { now }, body: denied))
    now.addTimeInterval(5)
    XCTAssertThrowsError(try a.perform(.apply, agent: "one", clock: { now }, body: denied))
    _ = try b.perform(.acquire, agent: "two", clock: { now }) { try create(b) }
    XCTAssertThrowsError(try a.perform(.apply, agent: "one", clock: { now }, body: denied))
    _ = try a.perform(.stop, agent: "one", clock: { now }) { [:] }
    XCTAssertEqual(try b.status(agent: "two")["reservation"] as? String, "owned")
  }
}
