import Foundation

extension MuscleGroup {
  /// Representative anatomical names for grouped review tags, not a claim that
  /// HealthKit measures individual muscles or that this is an exhaustive atlas.
  var latinName: String {
    switch self {
    case .chest: return "Pectoralis major"
    case .back: return "Latissimus dorsi · trapezius"
    case .shoulders: return "Deltoideus"
    case .arms: return "Biceps · triceps brachii"
    case .core: return "Rectus abdominis · obliqui"
    case .quads: return "Quadriceps femoris"
    case .hamstrings: return "Biceps femoris · semitendinosus"
    case .glutes: return "Gluteus maximus · medius"
    case .calves: return "Gastrocnemius · soleus"
    }
  }
}

struct MuscleExposure: Identifiable, Codable, Equatable, Sendable {
  enum State: String, Codable, Sendable { case recent, earlier, noRecentTags, unknown }
  var id: String { group.rawValue }
  let group: MuscleGroup
  var sessions7: Int = 0
  var sessions28: Int = 0
  var lastTrained: Date? = nil
  var hasReviewedHistory = false
  /// Full recorded session duration associated with each explicit review tag.
  /// Multi-tag sessions contribute the full duration to every tagged group;
  /// these values must not be added to estimate workout duration or activation.
  var minutes7: Double? = nil
  var minutes28: Double? = nil
  init(group: MuscleGroup, sessions7: Int = 0, sessions28: Int = 0,
       lastTrained: Date? = nil, hasReviewedHistory: Bool = false,
       minutes7: Double? = nil, minutes28: Double? = nil) {
    self.group = group; self.sessions7 = sessions7; self.sessions28 = sessions28
    self.lastTrained = lastTrained; self.hasReviewedHistory = hasReviewedHistory
    self.minutes7 = minutes7; self.minutes28 = minutes28
  }
  private enum CodingKeys: String, CodingKey {
    case group, sessions7, sessions28, lastTrained, hasReviewedHistory, minutes7, minutes28
  }
  init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    group = try values.decode(MuscleGroup.self, forKey: .group)
    sessions7 = try values.decodeIfPresent(Int.self, forKey: .sessions7) ?? 0
    sessions28 = try values.decodeIfPresent(Int.self, forKey: .sessions28) ?? 0
    lastTrained = try values.decodeIfPresent(Date.self, forKey: .lastTrained)
    hasReviewedHistory = try values.decodeIfPresent(Bool.self, forKey: .hasReviewedHistory) ?? false
    minutes7 = try values.decodeIfPresent(Double.self, forKey: .minutes7)
    minutes28 = try values.decodeIfPresent(Double.self, forKey: .minutes28)
  }
  func minutes(in period: MuscleHeatmapPeriod) -> Double? {
    guard hasReviewedHistory, let value = period == .week ? minutes7 : minutes28,
      value.isFinite, value >= 0 else { return nil }
    return value
  }
  var state: State {
    guard hasReviewedHistory else { return .unknown }
    return sessions7 > 0 ? .recent : sessions28 > 0 ? .earlier : .noRecentTags
  }
  var status: String {
    switch state {
    case .recent: return "\(sessions7) tagged session\(sessions7 == 1 ? "" : "s") in 7 days"
    case .earlier: return "\(sessions28) tagged session\(sessions28 == 1 ? "" : "s") in 28 days"
    case .noRecentTags: return "No tags in 28 days"
    case .unknown: return "Review coverage unavailable"
    }
  }
}

enum MuscleHeatmapPeriod: Int, CaseIterable, Identifiable, Codable, Sendable {
  case week = 7, month = 28
  var id: Int { rawValue }
  var days: Int { rawValue }
  var title: String { "\(days) days" }
}

/// One relative scale across both anatomical views, based only on explicit tags.
/// Zero means no associated tagged time in this window, never no training.
struct MuscleHeatmapScale: Sendable {
  let coverage: [MuscleExposure]
  var period: MuscleHeatmapPeriod = .month
  var ranked: [MuscleExposure] {
    coverage.filter { ($0.minutes(in: period) ?? 0) > 0 }.sorted {
      let left = $0.minutes(in: period) ?? 0, right = $1.minutes(in: period) ?? 0
      return left == right ? $0.group.rawValue < $1.group.rawValue : left > right
    }
  }
  var maximumMinutes: Double? { ranked.first?.minutes(in: period) }
  func intensity(for group: MuscleGroup) -> Double? {
    guard let exposure = coverage.first(where: { $0.group == group }),
      let value = exposure.minutes(in: period) else { return nil }
    guard let maximumMinutes, maximumMinutes > 0 else { return 0 }
    return min(1, max(0, value / maximumMinutes))
  }
}

struct MuscleTrainingProjection: Codable, Equatable, Sendable {
  let through: Date
  let recordedSessions: Int
  let taggedSessions: Int
  let exposure: [MuscleExposure]
  var coverageText: String { "\(taggedSessions) of \(recordedSessions) recorded sessions have muscle tags · 28 days" }
  /// A planning prompt only, conditional on a user's chosen full-body goals.
  /// Untagged sessions never count as proof that a muscle was not trained.
  func focusCandidates(expected: Set<MuscleGroup>) -> [MuscleGroup] {
    guard taggedSessions >= 2, recordedSessions > 0,
      Double(taggedSessions) / Double(recordedSessions) >= 0.5 else { return [] }
    // Absence of a tag never establishes absence of training. Focus prompts
    // require that the region has actually appeared in reviewed history.
    let eligible = exposure.filter { expected.contains($0.group) && $0.sessions28 > 0 }
    guard let peak = eligible.map(\.sessions28).max(), peak > 0 else { return [] }
    return eligible.filter { $0.sessions7 == 0 && $0.sessions28 < peak }
      .sorted { $0.sessions28 == $1.sessions28 ? $0.group.rawValue < $1.group.rawValue : $0.sessions28 < $1.sessions28 }
      .map(\.group)
  }
  static func make(workouts: [WorkoutRecord], annotations: [String: WorkoutAnnotation], now: Date = Date(), calendar: Calendar = .current) -> Self {
    let today = calendar.startOfDay(for: now)
    let start = calendar.date(byAdding: .day, value: -27, to: today) ?? today
    let week = calendar.date(byAdding: .day, value: -6, to: today) ?? today
    var seen = Set<String>()
    let sessions = workouts.filter { $0.start >= start && $0.start <= now && $0.end <= now && $0.end >= $0.start && $0.minutes.isFinite && $0.minutes > 0 && seen.insert($0.id.uppercased()).inserted }
    // A canonical ID match wins. Sorted aliases make legacy casing collisions
    // deterministic without combining two potentially superseded reviews.
    var normalized: [String: WorkoutAnnotation] = [:]
    for key in annotations.keys.sorted() {
      let id = key.uppercased()
      if normalized[id] == nil || key == id { normalized[id] = annotations[key] }
    }
    let tagged = sessions.filter { !(normalized[$0.id.uppercased()]?.muscles.isEmpty ?? true) }
    let exposure = MuscleGroup.allCases.map { group in
      let matches = tagged.filter { normalized[$0.id.uppercased()]?.muscles.contains(group) == true }
      let recent = matches.filter { $0.start >= week }
      func total(_ records: [WorkoutRecord]) -> Double? {
        let value = records.reduce(0) { $0 + $1.minutes }
        return value.isFinite ? value : nil
      }
      return MuscleExposure(group: group, sessions7: recent.count,
        sessions28: matches.count, lastTrained: matches.map(\.start).max(), hasReviewedHistory: !tagged.isEmpty,
        minutes7: total(recent), minutes28: total(matches))
    }
    return Self(through: now, recordedSessions: sessions.count, taggedSessions: tagged.count, exposure: exposure)
  }
}
