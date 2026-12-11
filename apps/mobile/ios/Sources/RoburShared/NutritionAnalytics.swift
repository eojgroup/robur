import Foundation

/// Logged quantities only. Missing dates are never interpreted as fasting or zero intake.
enum NutritionAnalytics {
  static let fields: [(WidgetAnalyticsSignal, KeyPath<DailyHealthMetrics, Double?>)] = [
    (.dietaryEnergy, \.dietaryEnergyKcal), (.protein, \.proteinGrams),
    (.carbohydrates, \.carbohydrateGrams), (.fat, \.fatGrams)
  ]
  static func trends(days: [DailyHealthMetrics], now: Date = Date(), calendar: Calendar = .current) -> [WidgetMetricTrend] {
    let start = calendar.date(byAdding: .day, value: -27, to: calendar.startOfDay(for: now)) ?? now
    return fields.map { signal, key in
      var points: [Date: Double] = [:]
      for day in days where day.date >= start && day.date <= now {
        if let value = day[keyPath: key], value.isFinite, value >= 0 { points[calendar.startOfDay(for: day.date)] = value }
      }
      return .init(signal: signal, points: points.keys.sorted().map { .init(date: $0, value: points[$0]!) })
    }
  }
  static func observedAverage(_ points: [WidgetTrendPoint], before today: Date) -> Double? {
    let completed = points.filter { $0.date < today && $0.value.isFinite && $0.value >= 0 }
    guard !completed.isEmpty else { return nil }
    return completed.reduce(0) { $0 + $1.value / Double(completed.count) }
  }
  static func scaled(_ preset: NutritionPreset, servings: Double) -> NutritionPreset? {
    guard servings.isFinite, servings > 0, servings <= 10, preset.isValid else { return nil }
    var result = preset
    result.kcal *= servings; result.proteinGrams *= servings; result.carbohydrateGrams *= servings
    result.fatGrams *= servings; result.creatineGrams *= servings
    return result.isValid ? result : nil
  }
}
