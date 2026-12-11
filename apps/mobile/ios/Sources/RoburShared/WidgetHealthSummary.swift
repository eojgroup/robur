import Foundation

struct WidgetTrendPoint: Codable, Equatable, Sendable {
  let date: Date
  let value: Double
}
enum WidgetAnalyticsMode: String, Codable, CaseIterable, Identifiable, Sendable {
  case recovery, fitness, activity, signals, nutrition, muscles, actions
  var id: String { rawValue }
  var title: String { rawValue.capitalized }
  var symbol: String {
    switch self { case .nutrition: return "fork.knife"; case .recovery: return "heart.circle"; case .fitness: return "chart.xyaxis.line"; case .activity: return "figure.run"; case .signals: return "waveform.path.ecg"; case .actions: return "bolt.fill"; case .muscles: return "figure.strengthtraining.traditional" }
  }
  var availableSignals: [WidgetAnalyticsSignal] {
    switch self {
    case .recovery: return [.recovery, .sleep, .hrv, .restingHR]
    case .fitness: return [.fitness, .cardio, .training, .exercise]
    case .activity: return [.training, .steps, .exercise, .energy]
    case .signals: return [.hrv, .restingHR, .sleep, .respiratoryRate, .oxygen, .weight]
    case .nutrition: return [.dietaryEnergy, .protein, .carbohydrates, .fat]
    case .muscles, .actions: return []
    }
  }
}
enum WidgetAnalyticsPeriod: String, Codable, CaseIterable, Identifiable, Sendable {
  case week, month
  var id: String { rawValue }
  var days: Int { self == .week ? 7 : 28 }
  var title: String { "\(days)d" }
}
enum WidgetAnalyticsSignal: String, Codable, CaseIterable, Identifiable, Sendable {
  case dietaryEnergy, protein, carbohydrates, fat
  case recovery, fitness, training, sleep, hrv, restingHR, steps, exercise, stand, energy, cardio, respiratoryRate, oxygen, weight, bodyFat, bmi, height
  var id: String { rawValue }
  var title: String {
    switch self {
    case .dietaryEnergy: return "Intake"; case .protein: return "Protein"; case .carbohydrates: return "Carbs"; case .fat: return "Fat"
    case .recovery: return "Recovery"; case .fitness: return "Fitness"; case .training: return "Training"
    case .sleep: return "Sleep"; case .hrv: return "HRV"; case .restingHR: return "Resting HR"; case .steps: return "Steps"
    case .exercise: return "Exercise"; case .stand: return "Stand"; case .energy: return "Energy"; case .cardio: return "VO₂ max"
    case .respiratoryRate: return "Respiration"; case .oxygen: return "Oxygen"; case .weight: return "Body mass"
    case .bodyFat: return "Body fat"; case .bmi: return "BMI"; case .height: return "Height"
    }
  }
  var unit: String {
    switch self {
    case .dietaryEnergy: return "kcal"; case .protein, .carbohydrates, .fat: return "g"
    case .recovery, .fitness: return "/100"; case .training, .sleep, .exercise, .stand: return "min"
    case .hrv: return "ms"; case .restingHR: return "bpm"; case .steps: return "steps"; case .energy: return "kcal"
    case .cardio: return "mL/kg/min"; case .respiratoryRate: return "/min"; case .oxygen, .bodyFat: return "%"
    case .weight: return "kg"; case .bmi: return "kg/m²"; case .height: return "cm"
    }
  }
}
struct WidgetAnalyticsSettings: Codable, Equatable, Sendable {
  // Preserve existing Recovery placements while exposing one Analytics widget.
  static let widgetKind = "RoburRecovery"
  var mode: WidgetAnalyticsMode = .recovery
  var period: WidgetAnalyticsPeriod = .month
  var signals: [WidgetAnalyticsSignal] = [.recovery, .sleep, .hrv]
  var isValid: Bool { signals.count <= 3 && Set(signals).count == signals.count && signals.allSatisfy { mode.availableSignals.contains($0) } && (mode == .muscles || mode == .actions || !signals.isEmpty) }
  mutating func select(_ mode: WidgetAnalyticsMode) { self.mode = mode; signals = Array(mode.availableSignals.prefix(3)) }
  mutating func toggle(_ signal: WidgetAnalyticsSignal) {
    guard mode.availableSignals.contains(signal) else { return }
    if signals.contains(signal) { if signals.count > 1 { signals.removeAll { $0 == signal } } }
    else { if signals.count == 3 { signals.removeFirst() }; signals.append(signal) }
  }
  mutating func cycleSignals() {
    let available = mode.availableSignals
    guard !available.isEmpty else { return }
    let offset = ((signals.first.flatMap { available.firstIndex(of: $0) } ?? 0) + 1) % available.count
    signals = (0..<min(3, available.count)).map { available[(offset + $0) % available.count] }
  }
}
struct WidgetMetricTrend: Codable, Equatable, Identifiable, Sendable {
  var id: String { signal.rawValue }
  let signal: WidgetAnalyticsSignal
  let points: [WidgetTrendPoint]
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
  var signalTrends: [WidgetMetricTrend] = []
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
      ("dietaryEnergy", "Intake", "kcal", \.dietaryEnergyKcal),
      ("protein", "Protein", "g", \.proteinGrams),
      ("carbohydrates", "Carbohydrates", "g", \.carbohydrateGrams),
      ("fat", "Fat", "g", \.fatGrams),
      ("energy", "Active energy", "kcal", \.activeEnergyKcal), ("cardio", "VO₂ max", "mL/kg/min", \.vo2Max),
      ("respiratoryRate", "Respiratory rate", "/min", \.respiratoryRate), ("oxygen", "Oxygen saturation", "%", \.oxygenSaturation),
      ("weight", "Body mass", "kg", \.weightKg), ("bodyFat", "Body fat", "%", \.bodyFatPercent), ("bmi", "BMI", "kg/m²", \.bmi), ("height", "Height", "cm", \.heightCm)
    ]
    result.healthReadings = specs.compactMap { key, title, unit, path in
      guard let day = valid.last(where: { $0[keyPath: path].map { $0.isFinite && $0 >= 0 } ?? false }), let value = day[keyPath: path] else { return nil }
      return OverviewHealthReading(key: key, title: title, value: value, unit: unit, date: day.date)
    }
    result.signalTrends = specs.compactMap { key, _, _, path in
      guard let signal = WidgetAnalyticsSignal(rawValue: key) else { return nil }
      let points = valid.compactMap { day in day[keyPath: path].flatMap { $0.isFinite && $0 >= 0 ? WidgetTrendPoint(date: day.date, value: $0) : nil } }
      return WidgetMetricTrend(signal: signal, points: Array(points.suffix(28)))
    }
    result.signalTrends += [.init(signal: .recovery, points: Array(result.recoveryTrend.suffix(28))), .init(signal: .fitness, points: Array(result.fitnessTrend.suffix(28)))]
    let trainingDays = Dictionary(grouping: completed, by: { calendar.startOfDay(for: $0.start) })
    result.signalTrends.append(.init(signal: .training, points: trainingDays.keys.sorted().map { WidgetTrendPoint(date: $0, value: trainingDays[$0, default: []].reduce(0) { $0 + $1.minutes }) }))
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

extension WidgetHealthSummary {
  func chartSeries(settings: WidgetAnalyticsSettings, now: Date = Date(), calendar: Calendar = .current) -> [WidgetMetricTrend] {
    let start = calendar.date(byAdding: .day, value: 1 - settings.period.days, to: calendar.startOfDay(for: now)) ?? now
    return settings.signals.map { signal in
      let points = signalTrends.first { $0.signal == signal }?.points ?? []
      let valid = points.filter { $0.date >= start && $0.date <= now && $0.value.isFinite && $0.value >= 0 }
      let unique = Dictionary(valid.map { ($0.date, $0) }, uniquingKeysWith: { _, latest in latest })
      return WidgetMetricTrend(signal: signal, points: Array(unique.values.sorted { $0.date < $1.date }.suffix(28)))
    }
  }
}
