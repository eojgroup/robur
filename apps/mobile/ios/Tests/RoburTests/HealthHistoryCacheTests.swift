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
  func testSavedSummaryStripsObservationsAndRestoresGeneralHealthReadings() async throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("history.json")
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    let now = Calendar.current.startOfDay(for: Date())
    var workout = WorkoutRecord(id: "local", start: now, end: now.addingTimeInterval(1800), title: "Strength", symbol: "dumbbell", minutes: 30,
      distanceKm: nil, energyKcal: 200, averageHeartRate: 120, source: "Health", appleEffort: 6)
    workout.heartRateSamples = [.init(date: now, bpm: 120)]
    workout.splits = [.init(index: 1, minutes: 10, distanceKm: 1)]
    let day = DailyHealthMetrics(date: now, sleepMinutes: 450, steps: 8000, hrv: 60, respiratoryRate: 14, oxygenSaturation: 98, bodyFatPercent: 20, proteinGrams: 120)
    let cache = HealthHistoryCache(url: url)
    try await cache.save(.init(savedAt: now, days: [day], workouts: [workout], reference: .init(value: 45, establishedAt: now)))
    let restored = await cache.read(now: now)
    let saved = try XCTUnwrap(restored)
    XCTAssertEqual(saved.workouts.first?.appleEffort, 6)
    XCTAssertEqual(saved.workouts.first?.heartRateSamples, [])
    XCTAssertEqual(saved.workouts.first?.splits, [])
    XCTAssertEqual(workout.heartRateSamples.count, 1, "Caching must not mutate the live workout")
    let readings = HealthHistoryReadings.make(days: saved.days)
    XCTAssertEqual(readings.first { $0.metric == .oxygenSaturation }?.value, 98)
    XCTAssertEqual(readings.first { $0.metric == .bodyFat }?.value, 20)
    XCTAssertEqual(readings.first { $0.metric == .protein }?.value, 120)
    XCTAssertEqual(readings.first { $0.metric == .respiratoryRate }?.value, 14)
    XCTAssertNil(readings.first { $0.metric == .weight })
  }
  func testFreshCoverageReusesNarrowerViewsButNotExpandedExpiredOrAnotherDaysHistory() {
    let calendar = Calendar.current, now = calendar.startOfDay(for: Date()).addingTimeInterval(3600)
    let start = calendar.date(byAdding: .day, value: -122, to: now)!
    let recent = HealthHistoryFreshness(loadedAt: now, start: start, includesAll: false)
    XCTAssertTrue(recent.canReuse(range: .quarter, now: now.addingTimeInterval(10)))
    XCTAssertTrue(recent.canReuse(range: .month, now: now.addingTimeInterval(10)))
    XCTAssertFalse(recent.canReuse(range: .year, now: now.addingTimeInterval(10)))
    XCTAssertFalse(recent.canReuse(range: .all, now: now.addingTimeInterval(10)))
    XCTAssertFalse(recent.canReuse(range: .month, now: now.addingTimeInterval(61)))
    XCTAssertFalse(recent.canReuse(range: .month, now: now.addingTimeInterval(-1)))
    let full = HealthHistoryFreshness(loadedAt: now, start: now, includesAll: true)
    XCTAssertTrue(full.canReuse(range: .all, now: now.addingTimeInterval(10)))
    XCTAssertTrue(full.canReuse(range: .year, now: now.addingTimeInterval(10)))
    let beforeMidnight = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now))!.addingTimeInterval(-10)
    let midnightCoverage = HealthHistoryFreshness(loadedAt: beforeMidnight, start: start, includesAll: true)
    XCTAssertFalse(midnightCoverage.canReuse(range: .month, now: beforeMidnight.addingTimeInterval(20)))
  }
  func testFailedCategoriesRetainSavedValuesButSuccessfulEmptyCategoriesClear() {
    let now = Calendar.current.startOfDay(for: Date()), previousDay = now.addingTimeInterval(-86400)
    let saved = [DailyHealthMetrics(date: previousDay, steps: 5000, hrv: 45), DailyHealthMetrics(date: now, steps: 8000, hrv: 50, weightKg: 75)]
    let incoming = [DailyHealthMetrics(date: now, steps: 9000)]
    let recovered = HealthHistoryReadings.retainingUnavailableMetrics(in: incoming, previous: saved,
      unavailable: [.hrv], start: previousDay, end: now)
    XCTAssertEqual(recovered.count, 2)
    XCTAssertEqual(recovered.last?.steps, 9000)
    XCTAssertEqual(recovered.last?.hrv, 50)
    XCTAssertEqual(recovered.first?.hrv, 45)
    XCTAssertNil(recovered.first?.steps)
    XCTAssertNil(recovered.last?.weightKg, "Successful empty categories must not resurrect data the user no longer shares")
    XCTAssertEqual(HealthHistoryReadings.retainingUnavailableMetrics(in: incoming, previous: saved,
      unavailable: [], start: previousDay, end: now), incoming)
  }
}
