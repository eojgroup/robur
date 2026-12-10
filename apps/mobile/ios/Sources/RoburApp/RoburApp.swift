import SwiftUI
import AppIntents

@main
struct RoburApp: App {
  @StateObject private var journal = WorkoutJournal()
  @StateObject private var healthKit = HealthKitClient()
  init() { RoburPhoneWorkoutShortcuts.updateAppShortcutParameters() }

  var body: some Scene {
    WindowGroup {
      RoburRootView()
        .environmentObject(healthKit)
        .environmentObject(journal)
    }
  }
}
