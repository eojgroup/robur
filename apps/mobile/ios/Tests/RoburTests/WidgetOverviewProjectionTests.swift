import XCTest
@testable import Robur

final class WidgetOverviewProjectionTests: XCTestCase {
  private let now = Date(timeIntervalSince1970: 1_793_433_600)
  func testWidgetUsesProvidedAppAnalysisAndKeepsMeasurementDates() throws {
    let measured = now.addingTimeInterval(-86400)
    let point = RecoveryHistoryPoint(date: measured, recovery: 72, fitness: 64, coverage: 1,
      recoveryComponents: [], fitnessComponents: [], load: nil, acuteLoad: nil, chronicLoad: nil)
    let analysis = RecoveryAnalysis(methodologyVersion: "fixture", date: now, score: 72, fitnessScore: 64,
      recoveryComponents: [], fitnessComponents: [], history: [point], coverage: 1, baselineDays: 28, loadCoverage: nil, sleepDebtMinutes: nil)
    let summary = WidgetHealthSummary.make(days: [DailyHealthMetrics(date: measured, hrv: 55, vo2Max: 48, heightCm: 180)], workouts: [], analysis: analysis, now: now)
    XCTAssertEqual(summary.recovery, analysis.score)
    XCTAssertEqual(summary.fitness, analysis.fitnessScore)
    XCTAssertEqual(summary.fitnessTrend.first?.value, 64)
    XCTAssertEqual(summary.fitnessTrend.first?.date, measured)
    XCTAssertEqual(summary.methodologyVersion, "fixture")
    XCTAssertEqual(summary.healthReadings.first { $0.key == "height" }?.value, 180)
    XCTAssertEqual(summary.cardioDate, measured)
    let encoded = try XCTUnwrap(WidgetOverviewStore.encoded(summary))
    XCTAssertEqual(try JSONDecoder().decode(WidgetHealthSummary.self, from: encoded), summary)
  }
  func testProjectionNeverContainsReviewFreeTextAndIsBounded() throws {
    let workout = WorkoutRecord(id: "a", start: now.addingTimeInterval(-3600), end: now.addingTimeInterval(-1800), title: "Private workout title", symbol: "dumbbell",
      minutes: 30, distanceKm: nil, energyKcal: nil, averageHeartRate: nil, source: "Private device", activityType: .traditionalStrength)
    var summary = WidgetHealthSummary.make(days: [], workouts: [workout], annotations: ["a": WorkoutAnnotation(muscles: [.back], notes: "Private review note")], now: now)
    let data = try XCTUnwrap(WidgetOverviewStore.encoded(summary))
    let text = String(decoding: data, as: UTF8.self)
    XCTAssertFalse(text.contains("Private"))
    XCTAssertEqual(summary.muscleTraining?.taggedSessions, 1)
    XCTAssertEqual(summary.trainingMix.first?.category, "strength")
    XCTAssertEqual(summary.trainingMix.first?.minutes, 30)
    XCTAssertEqual(summary.trainingMix.first?.sessions, 1)
    summary.fitnessTrend = Array(repeating: WidgetTrendPoint(date: now, value: 60), count: 61)
    XCTAssertNil(WidgetOverviewStore.encoded(summary))
  }
  func testTrainingMixUsesTwentyEightDaysButWeekTotalUsesSeven() {
    func workout(_ id: String, days: Double, activity: WorkoutActivity) -> WorkoutRecord {
      let start = now.addingTimeInterval(-days * 86400 - 3600)
      return WorkoutRecord(id: id, start: start, end: start.addingTimeInterval(1800), title: "Session", symbol: "figure.run",
        minutes: 30, distanceKm: nil, energyKcal: nil, averageHeartRate: nil, source: "Fixture", activityType: activity)
    }
    let recent = workout("recent", days: 1, activity: .running)
    var invalid = workout("invalid", days: 2, activity: .mobility)
    invalid = WorkoutRecord(id: invalid.id, start: invalid.start, end: invalid.start.addingTimeInterval(-1), title: invalid.title,
      symbol: invalid.symbol, minutes: invalid.minutes, distanceKm: nil, energyKcal: nil, averageHeartRate: nil, source: invalid.source, activityType: invalid.activityType)
    let summary = WidgetHealthSummary.make(days: [], workouts: [recent, recent,
      workout("earlier", days: 10, activity: .traditionalStrength), workout("old", days: 40, activity: .tennis), invalid], now: now)
    XCTAssertEqual(summary.trainingMinutes, 30)
    XCTAssertEqual(summary.workoutCount, 1)
    XCTAssertEqual(summary.trainingMix.reduce(0) { $0 + $1.sessions }, 2)
    XCTAssertEqual(Set(summary.trainingMix.map(\.category)), ["endurance", "strength"])
    XCTAssertEqual(summary.trainingMixThrough, now)
  }
}
