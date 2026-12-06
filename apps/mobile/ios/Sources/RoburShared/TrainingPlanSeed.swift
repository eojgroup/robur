import Foundation

/// Visual planning always opens an editable draft. Nothing is saved or exported
/// to Calendar until the existing editor's explicit actions are used.
enum TrainingPlanSeed {
  static func make(activity: WorkoutActivity = .functionalStrength, muscle: MuscleGroup? = nil,
                   day: Date? = nil, now: Date = Date(), calendar: Calendar = .current) -> PlanEntry {
    let next = calendar.nextDate(after: now, matching: DateComponents(minute: 0), matchingPolicy: .nextTime) ?? now
    let start = day.flatMap { calendar.date(bySettingHour: 12, minute: 0, second: 0, of: $0) } ?? next
    return PlanEntry(activity: muscle == nil ? activity : .functionalStrength, startDate: start,
      durationMinutes: 30, muscles: muscle.map { Set([$0]) } ?? [], state: .confirmed)
  }
}
