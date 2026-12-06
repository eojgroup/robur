import XCTest
@testable import Robur

final class TodayOverviewTests: XCTestCase {
  func testOverviewUsesTheSameScoresAsDetailedAnalysisAndPreservesMissingData() async throws {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let days = (0..<60).map { offset in
      DailyHealthMetrics(date: Calendar.current.date(byAdding: .day, value: -offset, to: now)!,
        sleepMinutes: 450, steps: 8500, exerciseMinutes: 40, restingHR: 54, hrv: 60, vo2Max: 46)
    }
    let request = TrainingAnalysisRequest(days: days, workouts: [], annotations: [:], maxHR: 190)
    let result = try await TodayProjectionWorker().make(request, now: now)
    XCTAssertEqual(result.overview.recovery, result.insights.recoveryAnalysis.score)
    XCTAssertEqual(result.overview.fitness, result.insights.recoveryAnalysis.fitnessScore)
    XCTAssertEqual(result.overview.methodologyVersion, result.insights.recoveryAnalysis.methodologyVersion)
    XCTAssertLessThanOrEqual(result.overview.fitnessTrend.count, 60)
    XCTAssertLessThanOrEqual(result.overview.cardioTrend.count, 30)
    XCTAssertTrue(result.overview.trainingMix.isEmpty)
    XCTAssertFalse(result.overview.healthReadings.contains { $0.key == "oxygen" })
    let empty = try await TodayProjectionWorker().make(
      TrainingAnalysisRequest(days: [], workouts: [], annotations: [:], maxHR: 190), now: now)
    XCTAssertNil(empty.overview.recovery)
    XCTAssertNil(empty.overview.fitness)
    XCTAssertNil(empty.overview.cardioFitness)
    XCTAssertTrue(empty.overview.healthReadings.isEmpty)
  }

  func testVisualPlanningCreatesEditableDraftForChosenDayAndMuscle() {
    let calendar = Calendar.current
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let day = calendar.date(byAdding: .day, value: 4, to: now)!
    let seed = TrainingPlanSeed.make(muscle: .glutes, day: day, now: now, calendar: calendar)
    XCTAssertTrue(calendar.isDate(seed.startDate, inSameDayAs: day))
    XCTAssertEqual(seed.muscles, [.glutes])
    XCTAssertEqual(seed.activity, .functionalStrength)
    XCTAssertNil(seed.calendarEventID)
    XCTAssertNil(seed.reminderID)
    XCTAssertFalse(seed.calendarWasExported)
    let run = TrainingPlanSeed.make(activity: .running, now: now, calendar: calendar)
    XCTAssertEqual(run.activity, .running)
    XCTAssertTrue(run.muscles.isEmpty)
    XCTAssertGreaterThan(run.startDate, now)
  }
}
