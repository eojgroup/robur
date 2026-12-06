import XCTest
@testable import Robur

final class WorkoutRouteTests: XCTestCase {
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
