import XCTest
@testable import Robur

@MainActor
final class CloudHealthReaderTests: XCTestCase {
  func testUnboundedCloudNumbersCannotReachWorkoutIntegerFormattingOrCharts() {
    let defaults = UserDefaults(suiteName: UUID().uuidString)!
    let health = HealthKitClient(defaults: defaults), now = Date()
    health.mergeAccountHealth([
      .init(kind: "daily", id: "day", observedAt: now, data: ["steps": .number(Double.greatestFiniteMagnitude), "hrv": .number(55), "weightKg": .number(-1), "date": .string("0001-01-01")]),
      .init(kind: "workout", id: "huge", observedAt: now, data: ["minutes": .number(1e100)]),
      .init(kind: "workout", id: "valid", observedAt: now.addingTimeInterval(-3600), data: ["minutes": .number(30), "averageHeartRate": .number(1e100)])
    ])
    XCTAssertNil(health.accountDays.first?.steps)
    XCTAssertNil(health.accountDays.first?.weightKg)
    XCTAssertEqual(health.accountDays.first?.hrv, 55)
    XCTAssertTrue(Calendar.current.isDate(health.accountDays.first!.date, inSameDayAs: now))
    XCTAssertEqual(health.accountWorkouts.map(\.id), ["valid"])
    XCTAssertEqual(health.accountWorkouts.map { Int($0.minutes) }, [30])
    XCTAssertNil(health.accountWorkouts.first?.averageHeartRate)
  }
}
