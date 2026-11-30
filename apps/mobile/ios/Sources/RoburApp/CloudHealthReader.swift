import Foundation

struct CloudHealthDashboard: Decodable, Equatable {
  let records: [HealthSyncRecord]
  let lastSyncedAt: String?
}
extension HealthKitClient {
  /// Local HealthKit records win; cloud fills missing records on a second device.
  func mergeAccountHealth(_ records: [HealthSyncRecord]) {
    func number(_ data: [String: HealthSyncValue], _ key: String) -> Double? {
      if case .number(let value) = data[key], value.isFinite { return value }; return nil
    }
    func string(_ data: [String: HealthSyncValue], _ key: String) -> String? {
      if case .string(let value) = data[key] { return value }; return nil
    }
    let calendar = Calendar.current
    var days: [Date: DailyHealthMetrics] = [:]
    var sessions: [String: WorkoutRecord] = [:]
    for record in records {
      let d = record.data
      if record.kind == "daily" {
        let parts = (string(d, "date") ?? "").split(separator: "-").compactMap { Int($0) }
        let sourceDay = parts.count == 3 ? calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])) : nil
        let date = sourceDay ?? calendar.startOfDay(for: record.observedAt)
        if days[date] == nil {
          days[date] = DailyHealthMetrics(date: date, sleepMinutes: number(d,"sleepMinutes"), steps: number(d,"steps"),
            exerciseMinutes: number(d,"exerciseMinutes"), standMinutes: number(d,"standMinutes"), activeEnergyKcal: number(d,"activeEnergyKcal"),
            restingHR: number(d,"restingHR"), hrv: number(d,"hrv"), vo2Max: number(d,"vo2Max"), weightKg: number(d,"weightKg"),
            respiratoryRate: number(d,"respiratoryRate"), oxygenSaturation: number(d,"oxygenSaturation"), bodyFatPercent: number(d,"bodyFatPercent"), bmi: number(d,"bmi"), heightCm: number(d,"heightCm"))
        }
      } else if record.kind == "workout", sessions[record.id] == nil, let minutes = number(d,"minutes"), minutes > 0 {
        let activity = WorkoutActivity(rawValue: string(d,"activityType") ?? "other") ?? .other
        sessions[record.id] = WorkoutRecord(id: record.id, start: record.observedAt,
          end: string(d,"end").flatMap { ISO8601DateFormatter().date(from: $0) } ?? record.observedAt.addingTimeInterval(minutes * 60), title: string(d,"title") ?? activity.title, symbol: activity.symbol,
          minutes: minutes, distanceKm: number(d,"distanceKm"), energyKcal: number(d,"energyKcal"), averageHeartRate: number(d,"averageHeartRate"),
          source: "Robur account", appleEffort: number(d,"appleEffort"), activityType: activity)
      }
    }
    let mergedDays = days.values.sorted { $0.date < $1.date }
    let mergedWorkouts = sessions.values.sorted { $0.start > $1.start }
    if accountDays != mergedDays { accountDays = mergedDays }
    if accountWorkouts != mergedWorkouts { accountWorkouts = mergedWorkouts }

  }
}
