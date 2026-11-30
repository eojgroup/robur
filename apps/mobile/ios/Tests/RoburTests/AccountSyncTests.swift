import XCTest
@testable import Robur

final class AccountSyncTests: XCTestCase {
  func testTabletReadingsFillFromAccountWithoutOverwritingLocalMeasurements() {
    let date = Date(timeIntervalSince1970: 1_800_000_000)
    let local = DailyHealthMetrics(date: date, steps: 1200)
    let shared = DailyHealthMetrics(date: date, sleepMinutes: 480, steps: 9000, hrv: 55)
    let combined = local.fillingMissing(from: shared)
    XCTAssertEqual(combined.steps, 1200)
    XCTAssertEqual(combined.sleepMinutes, 480)
    XCTAssertEqual(combined.hrv, 55)
    XCTAssertNil(combined.weightKg)
  }
  func testRapidHistoryChangesCoalesceToLatestWithoutConcurrentImports() {
    var queue = HistoryRequestQueue()
    XCTAssertTrue(queue.begin(.quarter))
    XCTAssertFalse(queue.begin(.all))
    XCTAssertFalse(queue.begin(.year))
    XCTAssertEqual(queue.finish(), .year)
    XCTAssertTrue(queue.begin(.year))
    XCTAssertFalse(queue.begin(.all))
    XCTAssertFalse(queue.begin(.year))
    XCTAssertNil(queue.finish())
  }
  func testOfflineEditsSurviveInFlightAcknowledgementAndRetainDeletionTombstones() throws {
    let id = UUID().uuidString, key = "plan:\(id)"
    var archive = AccountEventArchive(owner: "test-owner")
    let first: [String: HealthSyncValue] = ["activity": .string("running")]
    archive.capture([key: ("plan", first)], now: Date(timeIntervalSince1970: 100))
    let sent = Array(archive.pending.values)
    archive.capture([key: ("plan", ["activity": .string("cycling")])], now: Date(timeIntervalSince1970: 101))
    archive.acknowledge(sent)
    XCTAssertEqual(archive.pending[key]?.data["activity"], .string("cycling"))
    archive.capture([:], now: Date(timeIntervalSince1970: 102))
    XCTAssertEqual(archive.pending[key]?.deleted, true)
    let restored = try JSONDecoder().decode(AccountEventArchive.self, from: JSONEncoder().encode(archive))
    XCTAssertEqual(restored.pending[key]?.deleted, true)
    XCTAssertEqual(restored.owner, "test-owner")
  }
  func testCrossPlatformDatesAndEmptyReviewsDecode() throws {
    let data = Data("{\"activity\":\"running\",\"startDate\":\"2026-11-30T12:00:00.000Z\",\"durationMinutes\":30,\"muscles\":[],\"state\":\"confirmed\"}".utf8)
    let plan = try HealthSyncBatch.decoder().decode(AccountPlan.self, from: data)
    XCTAssertEqual(plan.durationMinutes, 30)
    XCTAssertEqual(plan.activity, .running)
  }
  func testDecadesOfGraphHistoryHaveBoundedGeometry() async throws {
    let start = Date(timeIntervalSince1970: 1_500_000_000)
    let readings = (0..<7300).map { AnalyticsReading(date: start.addingTimeInterval(Double($0) * 86400), value: Double($0 % 30 + 1)) }
    let chart = try await TrainingAnalysisWorker.shared.charts(series: [.hrv: readings, .sleep: readings], history: [],
      metrics: [.hrv, .sleep], scale: .raw, start: start, grain: nil, fitness: false, x: .hrv, y: .sleep, lag: 0)
    XCTAssertLessThanOrEqual(chart.points.count, 482)
    XCTAssertEqual(Set(chart.points.map(\.segment)), [0])
    XCTAssertLessThanOrEqual(chart.plottedPairs.count, 400)
    XCTAssertEqual(chart.pairs.count, 7300)
    XCTAssertEqual(chart.pairCount, 7300)
    XCTAssertNotNil(chart.correlation)
  }
}
