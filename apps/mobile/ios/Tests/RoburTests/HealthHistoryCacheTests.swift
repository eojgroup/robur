import XCTest
@testable import Robur

final class HealthHistoryCacheTests: XCTestCase {
  func testCacheRoundTripExpiryCorruptionAndClear() async throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("history.json")
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    let cache = HealthHistoryCache(url: url), now = Date()
    let day = DailyHealthMetrics(date: now, steps: 1234)
    try await cache.save(.init(savedAt: now, days: [day], workouts: [], reference: .init(value: nil, establishedAt: .distantFuture)))
    let restored = await cache.read(now: now)
    XCTAssertEqual(restored?.days, [day])
    let expired = await cache.read(now: now.addingTimeInterval(8 * 86400))
    XCTAssertNil(expired)
    try Data("corrupt".utf8).write(to: url)
    let corrupt = await cache.read(now: now)
    XCTAssertNil(corrupt)
    await cache.clear()
    XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
  }
  func testGuidanceDoesNotInventTraining() {
    XCTAssertTrue(TrainingGuidance.suggestions(workouts: []).first!.contains("No recent workouts"))
  }
}
