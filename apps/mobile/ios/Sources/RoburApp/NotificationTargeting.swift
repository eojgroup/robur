import Foundation

struct TargetedHealthInsight: Identifiable, Equatable {
  let id: String
  let title: String
  let detail: String
  let privateBody: String
}
struct HealthAlertPreferences {
  var daily = false, weekly = false, movement = false, insights = false, nutrition = false
}
/// Deterministic decisions over fresh on-device aggregates, never cached account data.
enum NotificationTargeting {
  static func candidates(days: [DailyHealthMetrics], workouts: [WorkoutRecord], summary: InsightsSummary,
      preferences: HealthAlertPreferences, stepsGoal: Double, proteinGoal: Double = 0,
      refreshedAt: Date?, now: Date = Date(), calendar: Calendar = .current) -> [TargetedHealthInsight] {
    guard let refreshedAt, refreshedAt <= now, now.timeIntervalSince(refreshedAt) < 3600 else { return [] }
    let today = calendar.startOfDay(for: now), hour = calendar.component(.hour, from: now)
    let unique = Dictionary(days.filter { $0.date <= now }.map { (calendar.startOfDay(for: $0.date), $0) }, uniquingKeysWith: { _, latest in latest })
    let current = unique[today]
    let prior = unique.filter { $0.key < today && $0.key >= calendar.date(byAdding: .day, value: -30, to: today)! }.values
    func baseline(_ path: KeyPath<DailyHealthMetrics, Double?>) -> Double? {
      let values = prior.compactMap { $0[keyPath: path] }.filter { $0.isFinite && $0 > 0 && $0 <= 1e12 }
      return values.count >= 7 ? values.reduce(0) { $0 + $1 / Double(values.count) } : nil
    }
    let stamp = String(Int(today.timeIntervalSince1970))
    var result: [TargetedHealthInsight] = []
    var shifts: [String] = []
    let specs: [(String, KeyPath<DailyHealthMetrics, Double?>, Double, Bool)] = [
      ("sleep", \.sleepMinutes, 0.8, false), ("HRV", \.hrv, 0.8, false), ("resting HR", \.restingHR, 1.1, true)
    ]
    for (name, path, limit, higher) in specs {
      if let value = current?[keyPath: path], value.isFinite, value > 0, let mean = baseline(path),
        higher ? value / mean >= limit : value / mean <= limit {
        let change = (value / mean - 1) * 100
        if change.isFinite, abs(change) < 1e6 { shifts.append("\(name) \(Int(change.rounded()))%") }
      }
    }
    if shifts.count >= 2 && (preferences.insights || (preferences.daily && hour >= 8)) {
      result.append(.init(id: "recovery.\(stamp)", title: "Recovery signals shifted",
        detail: shifts.joined(separator: " · ") + " vs your prior recorded baseline. Compare the trends and how you feel before choosing intensity.",
        privateBody: "Several recent signals differ from your baseline. Review the comparison in Robur."))
    }
    let recentSessions = workouts.filter { $0.end <= now && $0.end >= now.addingTimeInterval(-48 * 3600) && $0.minutes.isFinite && $0.minutes > 0 }
    if preferences.insights, !recentSessions.isEmpty, let ratio = summary.loadRatio, ratio.isFinite, ratio > 1.5,
      (summary.recoveryAnalysis.loadCoverage ?? 0) >= 0.5 {
      result.append(.init(id: "load.\(stamp)", title: "Training load above your recent range",
        detail: String(format: "7-day load is %.1f× your average week across the prior 28-day window. Review session effort and recovery before adding more intensity.", ratio),
        privateBody: "Your recorded training pattern changed. Review load, effort and recovery together in Robur."))
    }
    if preferences.insights, let steps = current?.steps, steps.isFinite, steps <= 1e12, stepsGoal.isFinite, stepsGoal > 0, steps >= stepsGoal {
      result.append(.init(id: "steps.\(stamp)", title: "Your activity target is reached",
        detail: "\(Int(steps)) recorded steps · your target \(Int(stepsGoal)).", privateBody: "A personal activity target has been reached. See your progress in Robur."))
    }
    if preferences.nutrition, let protein = current?.proteinGrams, protein.isFinite, protein <= 1e12, proteinGoal.isFinite, proteinGoal > 0,
      proteinGoal <= 10000, protein >= proteinGoal {
      result.append(.init(id: "nutrition.\(stamp)", title: "Your protein target is recorded",
        detail: "\(Int(protein)) g logged · your target \(Int(proteinGoal)) g. This describes recorded entries, not a complete dietary assessment.",
        privateBody: "Your logged nutrition reached a target you chose. See the daily totals in Robur."))
    }
    if preferences.movement, hour >= 18, hour < 21, let steps = current?.steps, steps.isFinite, steps >= 0, steps <= 1e12,
      stepsGoal.isFinite, stepsGoal > 0, steps < stepsGoal * 0.25,
      !recentSessions.contains(where: { $0.end > now.addingTimeInterval(-2 * 3600) }) {
      result.append(.init(id: "movement.\(stamp)", title: "Review today’s activity coverage",
        detail: "\(Int(steps)) steps recorded against your \(Int(stepsGoal)) target. Check device coverage; add some movement if it fits your day.",
        privateBody: "Recorded activity is below your chosen target. Check coverage and your daily view in Robur."))
    }
    if preferences.weekly, calendar.component(.weekday, from: now) == 1, hour >= 18 {
      let start = calendar.date(byAdding: .day, value: -6, to: today)!
      var ids = Set<String>()
      let sessions = workouts.filter { $0.start >= start && $0.end <= now && $0.minutes.isFinite && $0.minutes > 0 && ids.insert($0.id.uppercased()).inserted }
      if sessions.count >= 2, !recentSessions.isEmpty {
        result.append(.init(id: "weekly.\(stamp)", title: "Your training week is ready",
          detail: "\(sessions.count) sessions · \(Int(sessions.reduce(0) { $0 + $1.minutes })) min · \(Set(sessions.map(\.activityType)).count) training types. Compare the mix and recovery trends in Robur.",
          privateBody: "Your recent sessions form a new weekly summary. Review training balance in Robur."))
      }
    }
    return result
  }
}
