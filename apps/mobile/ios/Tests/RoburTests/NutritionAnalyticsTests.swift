import XCTest
@testable import Robur

final class NutritionAnalyticsTests: XCTestCase {
  private var calendar: Calendar { var value = Calendar(identifier: .gregorian); value.timeZone = TimeZone(secondsFromGMT: 0)!; return value }
  private let now = Date(timeIntervalSince1970: 1_800_000_000)
  func testServingScalingPreservesRecipeAndRejectsUnsafeAmounts() throws {
    var preset = NutritionPreset(); preset.kcal = 200; preset.proteinGrams = 25; preset.creatineGrams = 5
    let double = try XCTUnwrap(NutritionAnalytics.scaled(preset, servings: 2))
    XCTAssertEqual(double.kcal, 400); XCTAssertEqual(double.proteinGrams, 50); XCTAssertEqual(double.creatineGrams, 10)
    XCTAssertEqual(preset.kcal, 200)
    for servings in [0, -1, 11, .nan, .infinity] { XCTAssertNil(NutritionAnalytics.scaled(preset, servings: servings)) }
    preset.kcal = 6000; XCTAssertNil(NutritionAnalytics.scaled(preset, servings: 2))
  }
  func testSparseNutritionKeepsUnknownDatesAndAveragesOnlyCompletedObservedDates() {
    let today = calendar.startOfDay(for: now), yesterday = calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: now))!
    let days = [DailyHealthMetrics(date: yesterday, dietaryEnergyKcal: 2000, proteinGrams: 0), DailyHealthMetrics(date: today, proteinGrams: 30), DailyHealthMetrics(date: now.addingTimeInterval(86400), dietaryEnergyKcal: 9000)]
    let trends = NutritionAnalytics.trends(days: days, now: now, calendar: calendar)
    let energy = trends.first { $0.signal == .dietaryEnergy }!.points
    XCTAssertEqual(energy.map(\.value), [2000]); XCTAssertEqual(energy.first?.date, yesterday)
    XCTAssertEqual(NutritionAnalytics.observedAverage(energy, before: today), 2000)
    XCTAssertEqual(NutritionAnalytics.observedAverage(trends.first { $0.signal == .protein }!.points, before: today), 0)
    XCTAssertNil(NutritionAnalytics.observedAverage([], before: today))
  }
  func testNutritionExportRequiresAdditionalDeviceChoiceAndFitsSingleWidget() throws {
    let day = DailyHealthMetrics(date: now, steps: 7000, dietaryEnergyKcal: 1800, proteinGrams: 110, carbohydrateGrams: 210, fatGrams: 70)
    let analysis = RecoveryInsights.make(days: [day], workouts: [], annotations: [:], maxHR: 190, now: now)
    let readings = [FitnessReading(id: "protein", date: now, value: 110, metric: .protein)]
    let basic = try HealthSyncExport.make(days: [day], workouts: [], readings: readings, annotations: [:], analysis: analysis, includeReviews: false, includeDetails: false, now: now)
    XCTAssertNil(basic.first { $0.kind == "daily" }?.data["proteinGrams"])
    XCTAssertFalse(basic.contains { $0.id == "protein" })
    let optedIn = try HealthSyncExport.make(days: [day], workouts: [], readings: readings, annotations: [:], analysis: analysis, includeReviews: false, includeDetails: false, includeNutrition: true, now: now)
    XCTAssertEqual(optedIn.first { $0.kind == "daily" }?.data["proteinGrams"], .number(110))
    XCTAssertTrue(optedIn.contains { $0.id == "protein" })
    let summary = WidgetHealthSummary.make(days: [day], workouts: [], now: now, calendar: calendar)
    XCTAssertEqual(summary.signalTrends.first { $0.signal == .protein }?.points.first?.value, 110)
    XCTAssertNotNil(WidgetOverviewStore.encoded(summary))
    var settings = WidgetAnalyticsSettings(); settings.select(.nutrition)
    XCTAssertTrue(settings.isValid); XCTAssertEqual(settings.signals, [.dietaryEnergy, .protein, .carbohydrates])
    XCTAssertEqual(AnalyticsMetric.protein.group, "Nutrition")
    XCTAssertEqual(AnalyticsMetric.protein.unit, "g")
  }
}
