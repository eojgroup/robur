import XCTest
@testable import Robur

final class AccountHealthCacheTests: XCTestCase {
  func testAccountSummariesAreIsolatedExpireAndCanBeClearedIndependently() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let cache = AccountHealthCache(directory: directory), now = Date()
    let dashboardA = CloudHealthDashboard(records: [.init(kind: "daily", id: "day", observedAt: now, data: ["steps": .number(1000)])], lastSyncedAt: "synthetic-a")
    let dashboardB = CloudHealthDashboard(records: [], lastSyncedAt: "synthetic-b")
    try await cache.save(owner: "account-a", dashboard: dashboardA, now: now)
    try await cache.save(owner: "account-b", dashboard: dashboardB, now: now)
    let a = await cache.read(owner: "account-a", now: now)
    let b = await cache.read(owner: "account-b", now: now)
    XCTAssertEqual(a?.dashboard, dashboardA)
    XCTAssertEqual(b?.dashboard, dashboardB)
    await cache.clear(owner: "account-a")
    let removed = await cache.read(owner: "account-a", now: now)
    let retained = await cache.read(owner: "account-b", now: now)
    XCTAssertNil(removed)
    XCTAssertEqual(retained?.dashboard, dashboardB)
    let expired = await cache.read(owner: "account-b", now: now.addingTimeInterval(8 * 86400))
    XCTAssertNil(expired)
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).count, 0)
  }

  func testWrongOwnerPayloadIsRejectedEvenIfWrittenAtTheExpectedCachePath() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let cache = AccountHealthCache(directory: directory), now = Date()
    let dashboard = CloudHealthDashboard(records: [], lastSyncedAt: nil)
    try await cache.save(owner: "account-a", dashboard: dashboard, now: now)
    let file = try XCTUnwrap(try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).first)
    try JSONEncoder().encode(AccountHealthSnapshot(savedAt: now, owner: "account-b", dashboard: dashboard)).write(to: file)
    let mismatched = await cache.read(owner: "account-a", now: now)
    XCTAssertNil(mismatched)
    XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
  }
}
