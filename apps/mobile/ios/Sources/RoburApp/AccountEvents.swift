import Foundation

struct AccountEvent: Codable, Equatable {
  let id: String
  let kind: String
  let updatedAt: String
  let deleted: Bool
  let data: [String: HealthSyncValue]
  var key: String { "\(kind):\(id.uppercased())" }
}
struct AccountEventResponse: Codable { let events: [AccountEvent] }
struct AccountPlan: Codable {
  let activity: WorkoutActivity
  let startDate: Date
  let durationMinutes: Int
  let muscles: Set<MuscleGroup>
  let state: PlanEntryState
  init(_ entry: PlanEntry) {
    activity = entry.activity; startDate = entry.startDate; durationMinutes = entry.durationMinutes
    muscles = entry.muscles; state = entry.state
  }
}

/// Durable offline outbox. Acknowledgements never erase edits made during a request.
struct AccountEventArchive: Codable {
  var owner = ""
  var events: [String: AccountEvent] = [:]
  var pending: [String: AccountEvent] = [:]
  var snapshots: [String: [String: HealthSyncValue]] = [:]
  static func timestamp(_ date: Date) -> String {
    let formatter = ISO8601DateFormatter(); formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter.string(from: date)
  }
  mutating func capture(_ values: [String: (String, [String: HealthSyncValue])], now: Date = Date()) {
    for (key, value) in values where snapshots[key] != value.1 {
      let event = AccountEvent(id: String(key.split(separator: ":").last ?? ""), kind: value.0,
        updatedAt: Self.timestamp(now), deleted: false, data: value.1)
      events[key] = event; pending[key] = event
    }
    for key in snapshots.keys where values[key] == nil && key.hasPrefix("plan:") {
      let event = AccountEvent(id: String(key.dropFirst(5)), kind: "plan", updatedAt: Self.timestamp(now), deleted: true, data: [:])
      events[key] = event; pending[key] = event
    }
    snapshots = values.mapValues { $0.1 }
  }
  mutating func acknowledge(_ sent: [AccountEvent]) {
    for event in sent where pending[event.key] == event { pending.removeValue(forKey: event.key) }
  }
}
