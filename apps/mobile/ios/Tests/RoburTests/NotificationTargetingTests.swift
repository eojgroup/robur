import XCTest
@testable import Robur

final class NotificationTargetingTests: XCTestCase {
  private var calendar: Calendar { var value = Calendar(identifier: .gregorian); value.timeZone = TimeZone(secondsFromGMT: 0)!; return value }
  private var now: Date { calendar.date(from: DateComponents(year: 2026, month: 12, day: 11, hour: 18))! }
  private func evaluate(_ days: [DailyHealthMetrics], fresh: Date?, preferences: HealthAlertPreferences = .init(insights: true), proteinGoal: Double = 0) -> [TargetedHealthInsight] {
    let summary = TrainingInsights.make(days: days, workouts: [], annotations: [:], maxHR: 190, now: now, calendar: calendar)
    return NotificationTargeting.candidates(days: days, workouts: [], summary: summary, preferences: preferences, stepsGoal: 8000,
      proteinGoal: proteinGoal, refreshedAt: fresh, now: now, calendar: calendar)
  }
  func testNoGenericReminderWithoutRelevantDataOrWhenDataIsStale() {
    let day = DailyHealthMetrics(date: calendar.startOfDay(for: now), steps: 9000)
    XCTAssertTrue(evaluate([day], fresh: nil).isEmpty)
    XCTAssertTrue(evaluate([day], fresh: now.addingTimeInterval(-3601)).isEmpty)
    XCTAssertTrue(evaluate([day], fresh: now.addingTimeInterval(60)).isEmpty)
    XCTAssertTrue(evaluate([], fresh: now, preferences: .init(daily: true, weekly: true, movement: true, insights: true, nutrition: true)).isEmpty)
    XCTAssertTrue(evaluate([day], fresh: now, preferences: .init()).isEmpty)
    XCTAssertEqual(evaluate([day], fresh: now).first?.id.components(separatedBy: ".").first, "steps")
  }
  func testRecoveryAlertNeedsTwoChangesAndSevenDistinctPriorDates() {
    let today = calendar.startOfDay(for: now)
    let baseline = (1...7).map { DailyHealthMetrics(date: calendar.date(byAdding: .day, value: -$0, to: today)!, sleepMinutes: 480, restingHR: 50, hrv: 60) }
    let changed = DailyHealthMetrics(date: today, sleepMinutes: 300, restingHR: 60, hrv: 60)
    XCTAssertTrue(evaluate(Array(baseline.prefix(6)) + [changed], fresh: now).isEmpty)
    XCTAssertTrue(evaluate(Array(repeating: baseline[0], count: 10) + [changed], fresh: now).isEmpty)
    let result = evaluate(baseline + [changed], fresh: now)
    XCTAssertEqual(result.first?.title, "Recovery signals shifted")
    XCTAssertTrue(result.first?.detail.contains("sleep -38%") == true)
    XCTAssertFalse(result.first?.privateBody.contains("300") == true)
    let single = DailyHealthMetrics(date: today, sleepMinutes: 300, restingHR: 50, hrv: 60)
    XCTAssertTrue(evaluate(baseline + [single], fresh: now).isEmpty)
  }
  func testNutritionAlertNeedsOptInAndPersonalTarget() {
    let day = DailyHealthMetrics(date: calendar.startOfDay(for: now), proteinGrams: 100)
    XCTAssertTrue(evaluate([day], fresh: now, preferences: .init(nutrition: true)).isEmpty)
    XCTAssertTrue(evaluate([day], fresh: now, proteinGoal: 90).isEmpty)
    XCTAssertTrue(evaluate([day], fresh: now, preferences: .init(nutrition: true), proteinGoal: 110).isEmpty)
    XCTAssertEqual(evaluate([day], fresh: now, preferences: .init(nutrition: true), proteinGoal: 90).first?.title, "Your protein target is recorded")
  }
  func testMalformedExtremeValuesDoNotEnterNotificationFormatting() {
    let day = DailyHealthMetrics(date: calendar.startOfDay(for: now), steps: .greatestFiniteMagnitude, proteinGrams: .infinity)
    XCTAssertTrue(evaluate([day], fresh: now, preferences: .init(insights: true, nutrition: true), proteinGoal: 90).isEmpty)
  }
}
