#if os(iOS)
import Foundation

struct HealthHistorySnapshot: Codable, Sendable {
  let savedAt: Date
  let days: [DailyHealthMetrics]
  let workouts: [WorkoutRecord]
  let reference: FitnessReference
}

/// Retains the query coverage independently of which range the UI currently shows.
struct HealthHistoryFreshness {
  var loadedAt: Date?
  var start: Date?
  var includesAll = false

  func canReuse(range: HistoryRange, now: Date, calendar: Calendar = .current) -> Bool {
    guard let loadedAt, now >= loadedAt, now.timeIntervalSince(loadedAt) < 60,
      calendar.isDate(loadedAt, inSameDayAs: now) else { return false }
    if includesAll { return true }
    guard let visible = range.startDate(now: now, calendar: calendar) else { return includesAll }
    guard let start else { return false }
    let context = calendar.date(byAdding: .day, value: -31, to: visible) ?? visible
    let baseline = calendar.date(byAdding: .day, value: -91, to: now) ?? context
    return start <= min(context, baseline)
  }
}

enum HealthHistoryReadings {
  private static let fields: [(FitnessMetric, WritableKeyPath<DailyHealthMetrics, Double?>)] = [
    (.sleep, \.sleepMinutes), (.steps, \.steps), (.exercise, \.exerciseMinutes), (.stand, \.standMinutes),
    (.energy, \.activeEnergyKcal), (.restingHR, \.restingHR), (.hrv, \.hrv), (.cardio, \.vo2Max),
    (.weight, \.weightKg), (.bodyFat, \.bodyFatPercent), (.bmi, \.bmi), (.height, \.heightCm),
    (.respiratoryRate, \.respiratoryRate), (.oxygenSaturation, \.oxygenSaturation),
    (.dietaryEnergy, \.dietaryEnergyKcal), (.protein, \.proteinGrams), (.carbohydrates, \.carbohydrateGrams), (.fat, \.fatGrams)
  ]

  /// A failed query must not erase saved values. Successful empty queries remain
  /// authoritative, including when a user has stopped sharing that category.
  static func retainingUnavailableMetrics(in days: [DailyHealthMetrics], previous: [DailyHealthMetrics],
      unavailable: Set<FitnessMetric>, start: Date, end: Date) -> [DailyHealthMetrics] {
    guard !unavailable.isEmpty else { return days }
    var result = Dictionary(days.map { ($0.date, $0) }, uniquingKeysWith: { _, latest in latest })
    let firstDay = Calendar.current.startOfDay(for: start)
    for previousDay in previous where previousDay.date >= firstDay && previousDay.date <= end {
      var day = result[previousDay.date] ?? DailyHealthMetrics(date: previousDay.date)
      for (metric, field) in fields where unavailable.contains(metric) { day[keyPath: field] = previousDay[keyPath: field] }
      if fields.contains(where: { day[keyPath: $0.1] != nil }) { result[day.date] = day }
    }
    return result.values.sorted { $0.date < $1.date }
  }

  static func workoutQueryStart(range: HistoryRange, earliest: Date, healthStart: Date, now: Date, calendar: Calendar = .current) -> Date {
    if range == .all { return earliest }
    let warmup = calendar.date(byAdding: .day, value: -730, to: now) ?? healthStart
    return max(earliest, min(healthStart, warmup))
  }
  static func mergingWorkouts(imported: [WorkoutRecord], previous: [WorkoutRecord], since start: Date, fullHistory: Bool) -> [WorkoutRecord] {
    var records: [String: WorkoutRecord] = [:]
    if !fullHistory { for record in previous where record.start < start && record.minutes.isFinite && record.minutes > 0 && record.minutes <= 525600 { records[record.id.uppercased()] = record } }
    for record in imported where record.minutes.isFinite && record.minutes > 0 && record.minutes <= 525600 {
      records[record.id.uppercased()] = record
    }
    return records.values.sorted { $0.start > $1.start }
  }

  /// Reconstructs every supported summary metric without retaining raw Health samples.
  static func make(days: [DailyHealthMetrics]) -> [FitnessReading] {
    let uniqueDays = Dictionary(days.map { ($0.date, $0) }, uniquingKeysWith: { _, latest in latest })
    return uniqueDays.values.flatMap { day in
      fields.compactMap { metric, field -> FitnessReading? in
        guard let value = day[keyPath: field], value.isFinite, value >= 0 else { return nil }
        return FitnessReading(id: "\(metric.rawValue)-\(day.date.timeIntervalSince1970)", date: day.date, value: value, metric: metric)
      }
    }.sorted { $0.date < $1.date }
  }
}

/// Device-local summaries only. Encoding and disk I/O never block the UI actor.
actor HealthHistoryCache {
  static let shared = HealthHistoryCache()
  private let url: URL
  init(url: URL = URL.cachesDirectory.appending(path: "Robur/health-history-v1.json")) { self.url = url }
  func clear() { try? FileManager.default.removeItem(at: url) }
  func read(now: Date = Date()) -> HealthHistorySnapshot? {
    guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size < 20_000_000,
      let data = try? Data(contentsOf: url), let value = try? JSONDecoder().decode(HealthHistorySnapshot.self, from: data),
      value.savedAt <= now, now.timeIntervalSince(value.savedAt) < 7 * 86400 else { clear(); return nil }
    return value
  }
  func save(_ value: HealthHistorySnapshot) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let summaries = value.workouts.sorted { $0.start > $1.start }.prefix(20000).map { record in
      var summary = record; summary.heartRateSamples = []; summary.splits = []; return summary
    }
    let snapshot = HealthHistorySnapshot(savedAt: value.savedAt, days: Array(value.days.sorted { $0.date < $1.date }.suffix(20000)), workouts: summaries, reference: value.reference)
    let data = try JSONEncoder().encode(snapshot)
    guard data.count < 20_000_000 else { return }
    try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
  }
}
#endif
