import Foundation

enum TrainingGuidance {
  static func suggestions(workouts: [WorkoutRecord], now: Date = Date(), calendar: Calendar = .current) -> [String] {
    let start = now
    let week = calendar.date(byAdding: .day, value: -7, to: start)!
    let month = calendar.date(byAdding: .day, value: -28, to: start)!
    let unique = Dictionary(workouts.filter { $0.end <= now && $0.minutes.isFinite && $0.minutes > 0 }.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }).values
    let recent = unique.filter { $0.start >= week }
    let prior = unique.filter { $0.start >= month && $0.start < week }
    guard !recent.isEmpty else { return ["No recent workouts recorded. Check Health access and data coverage before choosing your next session."] }
    var advice: [String] = []
    // Compare recorded volume; missing effort is never filled with an invented rating.
    let minutes = recent.reduce(0) { $0 + $1.minutes }, baseline = prior.reduce(0) { $0 + $1.minutes } / 3
    if prior.count >= 6 && unique.contains(where: { $0.start <= month }) && baseline > 0 {
      let change = (minutes / baseline - 1) * 100
      advice.append(String(format: "Recorded volume: %.0f min in 7 days versus %.0f min/week in the preceding 21 days (%+.0f%%).", minutes, baseline, change))
      advice.append(change > 25 ? "Consider an easier session before adding more volume, especially if you feel tired. This is a review prompt, not a safety threshold." : "Keep changes gradual and adjust the next session to how recovered you feel.")
    } else { advice.append("Build a consistent recorded history before comparing weekly load. Missing workouts can change the picture.") }
    let hard = recent.filter { ($0.appleEffort ?? 0) >= 7 }.count
    if hard >= 3 { advice.append("\(hard) recorded sessions had Apple effort of at least 7/10 this week. Consider an easy or recovery session next; unrated workouts are unknown.") }
    let strength = recent.filter { $0.activityType.category == .strength }.count
    let endurance = recent.filter { $0.activityType.category == .endurance }.count
    if recent.count >= 3 && strength == 0 { advice.append("No strength session recorded this week. Consider adding one if it fits your goals and recovery.") }
    if recent.count >= 3 && endurance == 0 { advice.append("No endurance session recorded this week. Consider an easy aerobic session if it fits your goals.") }
    return advice
  }
}
