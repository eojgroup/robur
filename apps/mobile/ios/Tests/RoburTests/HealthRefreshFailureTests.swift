import XCTest
import HealthKit
@testable import Robur

final class HealthRefreshFailureTests: XCTestCase {
  @MainActor
  func testSummaryFailureStillRunsHistoryAndClearsInProgressMarker() async throws {
    let suite = "Robur.HealthFailure.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let client = HealthKitClient(defaults: defaults)
    var historyLoaded = false
    await client.refreshAvailableHealth(read: { throw NSError(domain: "Denied", code: 4) }, loadHistory: { historyLoaded = true })
    XCTAssertTrue(historyLoaded, "A denied summary category must not block history")
    XCTAssertNotNil(client.lastError)
    XCTAssertFalse(client.isRefreshing)
    XCTAssertFalse(defaults.bool(forKey: "RoburHealthImportInProgress"))
  }

  @MainActor
  func testInterruptedRefreshStartsInRecoveryWithoutAutomaticallyQueryingHealth() async throws {
    let suite = "Robur.HealthRecovery.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set(true, forKey: "RoburHealthImportInProgress")
    defaults.set("workout effort", forKey: "RoburHealthImportStage")
    defaults.set(true, forKey: "RoburHealthKitAuthorizationRequested")
    let client = HealthKitClient(defaults: defaults)
    XCTAssertTrue(client.healthRecoveryRequired)
    await client.refreshTodaySnapshot()
    XCTAssertFalse(client.isRefreshing)
    XCTAssertTrue(client.healthRecoveryRequired)
    XCTAssertTrue(client.healthDiagnosticSummary.contains("workout effort"))
    XCTAssertNotNil(client.lastError)
  }
}
