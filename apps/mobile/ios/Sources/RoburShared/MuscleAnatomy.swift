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
    let normalized = Dictionary(annotations.map { ($0.key.uppercased(), $0.value) }, uniquingKeysWith: { _, latest in latest })
    let tagged = sessions.filter { !(normalized[$0.id.uppercased()]?.muscles.isEmpty ?? true) }
    let exposure = MuscleGroup.allCases.map { group in
      let matches = tagged.filter { normalized[$0.id.uppercased()]?.muscles.contains(group) == true }
      return MuscleExposure(group: group, sessions7: matches.filter { $0.start >= week }.count,
        sessions28: matches.count, lastTrained: matches.map(\.start).max(), hasReviewedHistory: !tagged.isEmpty)
    }
    return Self(through: now, recordedSessions: sessions.count, taggedSessions: tagged.count, exposure: exposure)
  }
}
