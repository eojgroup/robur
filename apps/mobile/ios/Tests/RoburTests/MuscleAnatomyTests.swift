import XCTest
@testable import Robur

final class MuscleAnatomyTests: XCTestCase {
  private let now = Date(timeIntervalSince1970: 1_793_433_600)
  private var calendar: Calendar { var value = Calendar(identifier: .gregorian); value.timeZone = TimeZone(secondsFromGMT: 0)!; return value }
  private func workout(_ id: String, daysAgo: Int) -> WorkoutRecord {
    let date = calendar.date(byAdding: .day, value: -daysAgo, to: now)!
    return WorkoutRecord(id: id, start: date, end: date.addingTimeInterval(1800), title: "Strength", symbol: "dumbbell", minutes: 30,
      distanceKm: nil, energyKcal: nil, averageHeartRate: nil, source: "Fixture", activityType: .traditionalStrength)
  }
  func testWithoutReviewsTheAtlasIsUnknownRatherThanUntrained() {
    let result = MuscleTrainingProjection.make(workouts: [workout("a", daysAgo: 1)], annotations: [:], now: now, calendar: calendar)
    XCTAssertEqual(result.recordedSessions, 1)
    XCTAssertEqual(result.taggedSessions, 0)
    XCTAssertTrue(result.exposure.allSatisfy { $0.state == .unknown })
    XCTAssertTrue(result.focusCandidates(expected: Set(MuscleGroup.allCases)).isEmpty)
  }
  func testExposureUsesReviewedUniqueCompletedSessionsAndRealDates() {
    let recent = workout("ABC", daysAgo: 1), earlier = workout("old", daysAgo: 10)
    let result = MuscleTrainingProjection.make(workouts: [recent, recent, earlier, workout("future", daysAgo: -2), workout("outside", daysAgo: 31)],
      annotations: ["abc": WorkoutAnnotation(muscles: [.back, .arms]), "old": WorkoutAnnotation(muscles: [.chest])], now: now, calendar: calendar)
    XCTAssertEqual(result.recordedSessions, 2)
    XCTAssertEqual(result.taggedSessions, 2)
    let back = result.exposure.first { $0.group == .back }!
    XCTAssertEqual(back.sessions7, 1)
    XCTAssertEqual(back.lastTrained, recent.start)
    XCTAssertEqual(back.state, .recent)
    XCTAssertEqual(result.exposure.first { $0.group == .chest }?.state, .earlier)
    XCTAssertEqual(result.exposure.first { $0.group == .quads }?.state, .noRecentTags)
  }
  func testFocusSuggestionsRespectExpectedMusclesAndReviewCoverage() {
    let sessions = [workout("a", daysAgo: 2), workout("b", daysAgo: 4), workout("c", daysAgo: 10)]
    let annotations = ["a": WorkoutAnnotation(muscles: [.back]), "b": WorkoutAnnotation(muscles: [.back]), "c": WorkoutAnnotation(muscles: [.chest])]
    let result = MuscleTrainingProjection.make(workouts: sessions, annotations: annotations, now: now, calendar: calendar)
    XCTAssertEqual(result.focusCandidates(expected: [.back, .chest, .quads]), [.chest])
    XCTAssertTrue(result.focusCandidates(expected: [.back]).isEmpty)
    let sparse = MuscleTrainingProjection.make(workouts: sessions + (0..<5).map { workout("unknown\($0)", daysAgo: 3) },
      annotations: annotations, now: now, calendar: calendar)
    XCTAssertTrue(sparse.focusCandidates(expected: [.back, .chest]).isEmpty)
    XCTAssertEqual(Set(MuscleGroup.allCases.map(\.latinName)).count, MuscleGroup.allCases.count)
  }
}
