import Foundation

struct WidgetTrendPoint: Codable, Equatable, Sendable {
  let date: Date
  let value: Double
}
struct OverviewHealthReading: Codable, Equatable, Identifiable, Sendable {
  var id: String { key }
  let key: String
  let title: String
  let value: Double
  let unit: String
  let date: Date
}
struct OverviewTrainingMix: Codable, Equatable, Identifiable, Sendable {
  var id: String { category }
  let category: String
  let title: String
  let symbol: String
  let minutes: Double
  let sessions: Int
}

/// A bounded projection for overview surfaces, never raw observations or notes.
/// The app supplies its analysis so widgets use the same scores and methodology.
struct WidgetHealthSummary: Codable, Equatable, Sendable {
  let refreshedAt: Date
  var recovery: Int? = nil
  var sleepMinutes: Double? = nil
  var steps: Double? = nil
  var trainingMinutes: Double? = nil
  var workoutCount: Int? = nil
  var cardioFitness: Double? = nil
  var cardioDate: Date? = nil
  var sleepDate: Date? = nil
  var fitness: Int? = nil
  var usesAppAnalysis = false
  var recoveryTrend: [WidgetTrendPoint] = []
  var fitnessTrend: [WidgetTrendPoint] = []
  var cardioTrend: [WidgetTrendPoint] = []
  var activityTrend: [WidgetTrendPoint] = []
  var healthReadings: [OverviewHealthReading] = []
  var trainingMix: [OverviewTrainingMix] = []
  var trainingMixStart: Date? = nil
  var trainingMixThrough: Date? = nil
  var muscleTraining: MuscleTrainingProjection? = nil
  var methodologyVersion: String? = nil
  var sourceThrough: Date? = nil
  var hasData: Bool { recovery != nil || sleepMinutes != nil || steps != nil || trainingMinutes != nil || cardioFitness != nil || fitness != nil || !healthReadings.isEmpty || !trainingMix.isEmpty }
  func isStale(at now: Date) -> Bool { now.timeIntervalSince(refreshedAt) > 3_600 || refreshedAt > now.addingTimeInterval(60) }

  static func make(days: [DailyHealthMetrics], workouts: [WorkoutRecord], annotations: [String: WorkoutAnnotation] = [:],
                   analysis: RecoveryAnalysis? = nil, now: Date = Date(), calendar: Calendar = .current) -> Self {
    let today = calendar.startOfDay(for: now)
    let valid = days.filter { $0.date <= now }.sorted { $0.date < $1.date }
    let recent = valid.filter { $0.date >= calendar.date(byAdding: .day, value: -2, to: today)! }
    let sleep = recent.last { ($0.sleepMinutes ?? 0).isFinite && ($0.sleepMinutes ?? 0) > 0 }
    let cardio = valid.last { ($0.vo2Max ?? 0).isFinite && ($0.vo2Max ?? 0) > 0 }
    let start = calendar.date(byAdding: .day, value: -6, to: today)!
    let monthStart = calendar.date(byAdding: .day, value: -27, to: today)!
    var ids = Set<String>()
    let completed = workouts.filter { $0.start >= monthStart && $0.start <= now && $0.end <= now && $0.end >= $0.start && $0.minutes.isFinite && $0.minutes > 0 && ids.insert($0.id.uppercased()).inserted }
    let sessions = completed.filter { $0.start >= start }
    // Standalone widget fallback has no review journal or app-specific goals.
    // Supplied app analysis takes precedence over this limited local fallback.
    let scored = analysis ?? TrainingInsights.make(days: days, workouts: [], annotations: [:], maxHR: 190, now: now, calendar: calendar).recoveryAnalysis
    let steps = valid.last { calendar.isDate($0.date, inSameDayAs: today) }?.steps
    var result = Self(refreshedAt: now, recovery: scored.score, sleepMinutes: sleep?.sleepMinutes,
      steps: steps.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil },
      trainingMinutes: sessions.isEmpty ? nil : sessions.reduce(0) { $0 + $1.minutes },
      workoutCount: sessions.isEmpty ? nil : sessions.count, cardioFitness: cardio?.vo2Max,
      cardioDate: cardio?.date, sleepDate: sleep?.date)
    result.usesAppAnalysis = analysis != nil
    result.fitness = scored.fitnessScore
    result.methodologyVersion = scored.methodologyVersion
    result.recoveryTrend = Array(scored.history.suffix(30).compactMap { point in
      guard let value = point.recovery, point.date <= now else { return nil }
      return WidgetTrendPoint(date: point.date, value: Double(value))
    })
    result.fitnessTrend = Array(scored.history.suffix(60).compactMap { point in
      guard let value = point.fitness, point.date <= now else { return nil }
      return WidgetTrendPoint(date: point.date, value: Double(value))
    })
    result.cardioTrend = Array(valid.compactMap { day in day.vo2Max.flatMap { $0.isFinite && $0 > 0 ? WidgetTrendPoint(date: day.date, value: $0) : nil } }.suffix(30))
    result.activityTrend = Array(valid.compactMap { day in day.steps.flatMap { $0.isFinite && $0 >= 0 ? WidgetTrendPoint(date: day.date, value: $0) : nil } }.suffix(30))
    let specs: [(String, String, String, KeyPath<DailyHealthMetrics, Double?>)] = [
      ("sleep", "Sleep", "min", \.sleepMinutes), ("hrv", "HRV · SDNN", "ms", \.hrv),
      ("restingHR", "Resting HR", "bpm", \.restingHR), ("steps", "Steps", "steps", \.steps),
      ("exercise", "Exercise", "min", \.exerciseMinutes), ("stand", "Stand time", "min", \.standMinutes),
      ("energy", "Active energy", "kcal", \.activeEnergyKcal), ("cardio", "VO₂ max", "mL/kg/min", \.vo2Max),
      ("respiratoryRate", "Respiratory rate", "/min", \.respiratoryRate), ("oxygen", "Oxygen saturation", "%", \.oxygenSaturation),
      ("weight", "Body mass", "kg", \.weightKg), ("bodyFat", "Body fat", "%", \.bodyFatPercent), ("bmi", "BMI", "kg/m²", \.bmi), ("height", "Height", "cm", \.heightCm)
    ]
    result.healthReadings = specs.compactMap { key, title, unit, path in
      guard let day = valid.last(where: { $0[keyPath: path].map { $0.isFinite && $0 >= 0 } ?? false }), let value = day[keyPath: path] else { return nil }
      return OverviewHealthReading(key: key, title: title, value: value, unit: unit, date: day.date)
    }
    let mix = TrainingBalance.make(workouts: completed, now: now, days: 28, calendar: calendar)
    result.trainingMix = Array(mix.categories.prefix(5).map { item in
      OverviewTrainingMix(category: item.category.rawValue, title: item.category.title, symbol: item.category.symbol,
        minutes: item.minutes, sessions: item.sessions)
    })
    result.trainingMixStart = monthStart
    result.trainingMixThrough = now
    result.muscleTraining = MuscleTrainingProjection.make(workouts: workouts, annotations: annotations, now: now, calendar: calendar)
    result.sourceThrough = ([valid.last?.date, completed.map(\.end).max()].compactMap { $0 }).max()
    return result
  }
}
