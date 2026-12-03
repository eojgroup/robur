import XCTest
import HealthKit
@testable import Robur

final class HealthRefreshFailureTests: XCTestCase {
  @MainActor
  func testHistoryImportSurvivesItsViewTaskBeingCancelled() async {
    let controller = HistoryImportController()
    var started = false, completed = false, cancelled = false
    let viewTask = Task {
      await controller.run(range: .quarter) { _ in
        started = true
        do { try await Task.sleep(for: .milliseconds(50)); completed = true }
        catch { cancelled = true }
      }
    }
    while !started { await Task.yield() }
    viewTask.cancel()
    await viewTask.value
    XCTAssertTrue(completed)
    XCTAssertFalse(cancelled)
  }

  @MainActor
  func testHistoryCanStartFromAnAlreadyCancelledViewTask() async {
    let controller = HistoryImportController()
    var imported = false
    let viewTask = Task {
      withUnsafeCurrentTask { $0?.cancel() }
      await controller.run(range: .month) { _ in imported = !Task.isCancelled }
    }
    await viewTask.value
    XCTAssertTrue(imported)
  }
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
