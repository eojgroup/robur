import XCTest
@testable import Robur

final class HomeStabilityTests: XCTestCase {
  private var calendar: Calendar { var value = Calendar(identifier: .gregorian); value.timeZone = TimeZone(secondsFromGMT: 0)!; return value }
  private var now: Date { calendar.date(from: DateComponents(year: 2026, month: 12, day: 12, hour: 12))! }
  func testLongHistoryInspectionUsesTheSelectedDaysOwnBaseline() throws {
    let today = calendar.startOfDay(for: now)
    let readings = (0..<20000).map { index in AnalyticsReading(date: calendar.date(byAdding: .day, value: index - 19999, to: today)!, value: index == 19999 ? 120 : 100) }
    let current = try XCTUnwrap(AnalyticsSignalProjection.reading(metric: .hrv, sorted: readings, at: now, exactDay: true, calendar: calendar))
    XCTAssertEqual(current.value, 120); XCTAssertEqual(current.baseline, 100); XCTAssertEqual(current.observations, 30)
    XCTAssertEqual(current.deltaPercent ?? 0, 20, accuracy: 1e-8)
    let historical = try XCTUnwrap(AnalyticsSignalProjection.reading(metric: .hrv, sorted: readings, at: readings[5000].date, exactDay: true, calendar: calendar))
    XCTAssertEqual(historical.value, 100); XCTAssertEqual(historical.baseline, 100)
    XCTAssertEqual(historical.date, readings[5000].date)
    XCTAssertNil(AnalyticsSignalProjection.reading(metric: .hrv, sorted: readings, at: today.addingTimeInterval(86400), exactDay: true, calendar: calendar))
  }
  func testHomeGeometryRejectsInvalidCoordinatesAndBoundsMarks() throws {
    let start = now.addingTimeInterval(-86400)
    let source = (0..<2000).map { index in AnalyticsPlotPoint(metric: .hrv, date: start.addingTimeInterval(Double(index)), value: Double(index), segment: 0) }
    let invalid = [Double.nan, .infinity, .greatestFiniteMagnitude].map { AnalyticsPlotPoint(metric: .hrv, date: now, value: $0, segment: 0) }
    let geometry = HomePlotGeometry(points: invalid + source, scale: .percent, start: start, end: now)
    XCTAssertEqual(geometry.points.count, 1500)
    XCTAssertTrue(geometry.lower.isFinite); XCTAssertTrue(geometry.upper.isFinite)
    let rect = CGRect(x: 0, y: 0, width: 300, height: 200)
    for point in geometry.points { let position = try XCTUnwrap(geometry.position(date: point.date, value: point.value, in: rect)); XCTAssertTrue(position.x.isFinite && position.y.isFinite) }
    XCTAssertNil(geometry.position(date: now, value: .nan, in: rect))
    XCTAssertNil(geometry.position(date: now, value: 1, in: .zero))
    XCTAssertEqual(geometry.nearest(to: start.addingTimeInterval(20.3)), start.addingTimeInterval(20))
  }
  func testRoutineWorkoutRefreshRetainsOlderSummariesAndHonoursDeletionsInQueriedWindow() {
    let earliest = now.addingTimeInterval(-10 * 365 * 86400), healthStart = now.addingTimeInterval(-91 * 86400)
    let start = HealthHistoryReadings.workoutQueryStart(range: .quarter, earliest: earliest, healthStart: healthStart, now: now, calendar: calendar)
    XCTAssertEqual(start, calendar.date(byAdding: .day, value: -730, to: now))
    XCTAssertEqual(HealthHistoryReadings.workoutQueryStart(range: .all, earliest: earliest, healthStart: earliest, now: now), earliest)
    func record(_ id: String, _ date: Date, _ minutes: Double = 30) -> WorkoutRecord { .init(id: id, start: date, end: date.addingTimeInterval(1800), title: "Run", symbol: "figure.run", minutes: minutes, distanceKm: nil, energyKcal: nil, averageHeartRate: nil, source: "Fixture") }
    let old = record("older", earliest), deleted = record("deleted", now.addingTimeInterval(-86400)), fresh = record("fresh", now.addingTimeInterval(-7200))
    let merged = HealthHistoryReadings.mergingWorkouts(imported: [fresh, record("invalid", now, .greatestFiniteMagnitude)], previous: [old, deleted], since: start, fullHistory: false)
    XCTAssertEqual(merged.map(\.id), ["fresh", "older"])
    XCTAssertEqual(HealthHistoryReadings.mergingWorkouts(imported: [fresh], previous: [old], since: earliest, fullHistory: true).map(\.id), ["fresh"])
  }
  func testNonFiniteHealthSummaryCannotTrapIntegerConversion() {
    for bad in [Double.nan, .infinity, -.infinity, .greatestFiniteMagnitude] {
      let summary = HealthSnapshotBuilder.makeSnapshot(from: .init(sleepMinutes: nil, restingHeartRateBpm: bad, heartRateVariabilityMs: bad, runningKm: bad, cyclingKm: bad, strengthSessions: 0, trainingMinutes: 0, workoutCount: 0))
      XCTAssertEqual(summary, RoburData.noHealthData)
    }
  }
  @MainActor func testInterruptedHomeWorkPausesNextLaunchUntilExplicitResume() throws {
    let name = UUID().uuidString, defaults = try XCTUnwrap(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    let first = HomeRecoveryMonitor(defaults: defaults)
    XCTAssertFalse(first.paused)
    let a = first.begin("analysis"), b = first.begin("geometry")
    first.finish(a); XCTAssertTrue(defaults.bool(forKey: "RoburHomeWorkInProgress"))
    let afterInterruption = HomeRecoveryMonitor(defaults: defaults)
    XCTAssertTrue(afterInterruption.paused)
    afterInterruption.resume(); XCTAssertFalse(afterInterruption.paused)
    first.finish(b); XCTAssertFalse(defaults.bool(forKey: "RoburHomeWorkInProgress"))
    let c = first.begin("background")
    first.background(); XCTAssertFalse(defaults.bool(forKey: "RoburHomeWorkInProgress")); first.finish(c)
  }
  func testHomePlotSkipsReportsAndRelationshipAllocations() async throws {
    let readings = (0..<90).map { AnalyticsReading(date: now.addingTimeInterval(Double($0 - 89) * 86400), value: 50 + Double($0 % 10)) }
    let result = try await TrainingAnalysisWorker().charts(series: [.hrv: readings], history: [], metrics: [.hrv], scale: .percent,
      start: readings[0].date, grain: .day, fitness: false, x: .hrv, y: .hrv, lag: 0, includeReports: false, calendar: calendar)
    XCTAssertFalse(result.points.isEmpty); XCTAssertTrue(result.pairs.isEmpty); XCTAssertTrue(result.scores.isEmpty); XCTAssertNil(result.correlation)
  }
}
