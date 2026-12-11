import Foundation

struct WorkoutHeartSample: Codable, Hashable, Sendable {
  let date: Date
  let bpm: Double
}

struct WorkoutSplit: Codable, Hashable, Identifiable, Sendable {
  var id: Int { index }
  let index: Int
  let minutes: Double
  let distanceKm: Double
}

struct DailyHealthMetrics: Codable, Identifiable, Hashable, Sendable {
  var id: Date { date }
  let date: Date
  var sleepMinutes: Double? = nil
  var steps: Double? = nil
  var exerciseMinutes: Double? = nil
  var standMinutes: Double? = nil
  var activeEnergyKcal: Double? = nil
  var restingHR: Double? = nil
  var hrv: Double? = nil
  var vo2Max: Double? = nil
  var weightKg: Double? = nil
  var respiratoryRate: Double? = nil
  var oxygenSaturation: Double? = nil
  var bodyFatPercent: Double? = nil
  var bmi: Double? = nil
  var heightCm: Double? = nil
  var dietaryEnergyKcal: Double? = nil
  var proteinGrams: Double? = nil
  var carbohydrateGrams: Double? = nil
  var fatGrams: Double? = nil
}

extension DailyHealthMetrics {
  func fillingMissing(from shared: DailyHealthMetrics) -> DailyHealthMetrics {
    var merged = self
    let fields: [WritableKeyPath<DailyHealthMetrics, Double?>] = [\.sleepMinutes, \.steps, \.exerciseMinutes, \.standMinutes,
      \.activeEnergyKcal, \.restingHR, \.hrv, \.vo2Max, \.weightKg, \.respiratoryRate, \.oxygenSaturation,
      \.bodyFatPercent, \.bmi, \.heightCm, \.dietaryEnergyKcal, \.proteinGrams, \.carbohydrateGrams, \.fatGrams]
    for key in fields where merged[keyPath: key] == nil { merged[keyPath: key] = shared[keyPath: key] }
    return merged
  }
}

struct HealthProfile: Equatable {
  var age: Int? = nil
  var biologicalSex: String? = nil
  var bloodType: String? = nil
  var heightCm: Double? = nil
  var weightKg: Double? = nil
  var bodyFatPercent: Double? = nil
  var bmi: Double? = nil
}
