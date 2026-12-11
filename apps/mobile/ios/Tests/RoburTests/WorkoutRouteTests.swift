import XCTest
@testable import Robur

final class WorkoutRouteTests: XCTestCase {
  func testMapOverviewBoundsAndDeduplicatesRecentSessions() {
    let now = Date()
    let workouts = (0..<200).map { index in WorkoutRecord(id: UUID().uuidString, start: now.addingTimeInterval(-Double(index + 1) * 3600), end: now, title: "Run", symbol: "figure.run", minutes: 30, distanceKm: nil, energyKcal: nil, averageHeartRate: nil, source: "Fixture") }
    let result = TrainingMapSelection.candidates(workouts + [workouts[0]], days: 7, now: now)
    XCTAssertEqual(result.count, 24)
    XCTAssertEqual(TrainingMapSelection.scoped(workouts + [workouts[0]], days: 30, now: now).count, 200, "Map statistics retain the whole parent scope even though route reads are bounded")
    XCTAssertEqual(Set(result.map(\.id)).count, 24)
    XCTAssertEqual(result.first?.id, workouts[0].id)
    XCTAssertEqual(TrainingMapSelection.candidates(workouts, days: 1, now: now).count, 24)
    XCTAssertTrue(TrainingMapSelection.candidates(workouts, days: 1, now: now.addingTimeInterval(-30 * 86400)).isEmpty)
  }
  func testEmbeddedMapUsesParentScopeInsteadOfItsStandaloneThirtyDayDefault() {
    let now = Date(), start = now.addingTimeInterval(-120 * 86400)
    let workout = WorkoutRecord(id: UUID().uuidString, start: start, end: start.addingTimeInterval(1800), title: "Run", symbol: "figure.run", minutes: 30, distanceKm: nil, energyKcal: nil, averageHeartRate: nil, source: "Fixture")
    XCTAssertTrue(TrainingMapSelection.candidates([workout], days: 30, now: now).isEmpty)
    XCTAssertEqual(TrainingMapSelection.candidates([workout], days: nil, now: now).map(\.id), [workout.id])
  }
  func testRouteDisplayIsBoundedAndRetainsRealEndpoints() {
    let now = Date()
    let source = (0..<10000).map { WorkoutRoutePoint(latitude: 59 + Double($0) / 100000,
      longitude: 18 + Double($0) / 100000, date: now.addingTimeInterval(Double($0))) }
    let result = RoutePointBounds.downsample(source, limit: 1600)
    XCTAssertEqual(result.count, 1600)
    XCTAssertEqual(result.first, source.first)
    XCTAssertEqual(result.last, source.last)
    XCTAssertEqual(result.map(\.date), result.map(\.date).sorted())
  }
  func testInvalidCoordinatesNeverReachMapGeometry() {
    let now = Date()
    let points = [WorkoutRoutePoint(latitude: 59, longitude: 18, date: now),
      .init(latitude: .infinity, longitude: 18, date: now), .init(latitude: 91, longitude: 18, date: now),
      .init(latitude: 59, longitude: -181, date: now), .init(latitude: 59, longitude: .nan, date: now)]
    XCTAssertEqual(RoutePointBounds.downsample(points, limit: 10).count, 1)
    XCTAssertTrue(RoutePointBounds.downsample(points, limit: 1).isEmpty)
  }
  func testSeparateRouteSegmentsAreNotJoinedAcrossMissingData() {
    let now = Date()
    let track = WorkoutRouteTrack(points: [.init(latitude: 59, longitude: 18, date: now),
      .init(latitude: 60, longitude: 19, date: now.addingTimeInterval(120), segment: 1)], truncated: false)
    XCTAssertEqual(track.segments.count, 2)
    XCTAssertEqual(track.segments.map(\.points.count), [1, 1])
  }
}
