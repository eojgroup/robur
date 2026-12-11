import SwiftUI
import UserNotifications
import Combine

@MainActor
final class HealthNotificationManager: ObservableObject {
  static let shared = HealthNotificationManager()
  @Published private(set) var status = "Notifications are off until you enable them."
  @Published private(set) var error: String?
  private let center = UNUserNotificationCenter.current()
  private let defaults = UserDefaults.standard
  private var revision = 0
  private let identifiers = ["robur.readiness", "robur.weekly"] + (9...20).map { "robur.move.\($0)" }

  func applySettings() async {
    revision += 1
    let currentRevision = revision
    let daily = defaults.bool(forKey: "RoburDailyReminder")
    let weekly = defaults.bool(forKey: "RoburWeeklyReminder")
    let movement = defaults.bool(forKey: "RoburMovementReminder")
    let insights = defaults.bool(forKey: "RoburInsightAlerts")
    let reviews = defaults.bool(forKey: "RoburWorkoutReviewReminders")
    let nutrition = defaults.bool(forKey: "RoburNutritionAlerts")
    center.removePendingNotificationRequests(withIdentifiers: identifiers)
    let pending = await center.pendingNotificationRequests()
    center.removePendingNotificationRequests(withIdentifiers: pending.filter {
      $0.identifier.hasPrefix("robur.insight.") || (!reviews && $0.identifier.hasPrefix("robur.review."))
    }.map(\.identifier))
    guard daily || weekly || movement || insights || reviews || nutrition else {
      status = "Notifications are off."
      return
    }
    do {
      let granted = try await center.requestAuthorization(options: [.alert, .sound])
      guard currentRevision == revision else { return }
      guard granted else { status = "Notifications are disabled in iOS Settings."; return }
      if currentRevision != revision { await applySettings(); return }
      status = "Enabled. Alerts require fresh Health data and a relevant change or personal target."
      error = nil
    } catch {
      self.error = "Unable to schedule notifications: \(error.localizedDescription)"
    }
  }

  func evaluate(summary: InsightsSummary, days: [DailyHealthMetrics], workouts: [WorkoutRecord], stepsGoal: Double,
      refreshedAt: Date?, now: Date = Date()) async {
    let preferences = HealthAlertPreferences(daily: defaults.bool(forKey: "RoburDailyReminder"),
      weekly: defaults.bool(forKey: "RoburWeeklyReminder"), movement: defaults.bool(forKey: "RoburMovementReminder"),
      insights: defaults.bool(forKey: "RoburInsightAlerts"), nutrition: defaults.bool(forKey: "RoburNutritionAlerts"))
    let candidates = NotificationTargeting.candidates(days: days, workouts: workouts, summary: summary, preferences: preferences,
      stepsGoal: stepsGoal, proteinGoal: defaults.double(forKey: "RoburNutritionProteinGoal"), refreshedAt: refreshedAt, now: now)
    guard (8..<21).contains(Calendar.current.component(.hour, from: now)), !candidates.isEmpty else { return }
    let settings = await center.notificationSettings()
    guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else { return }
    // One relevant alert per refresh; at most two per day, at least six hours apart.
    let day = Calendar.current.startOfDay(for: now).timeIntervalSince1970
    if defaults.double(forKey: "RoburAlertBudgetDay") != day {
      defaults.set(day, forKey: "RoburAlertBudgetDay"); defaults.set(0, forKey: "RoburAlertBudgetCount")
    }
    guard defaults.integer(forKey: "RoburAlertBudgetCount") < 2,
      now.timeIntervalSince1970 - defaults.double(forKey: "RoburAlertLastSent") >= 6 * 3600 else { return }
    for candidate in candidates {
      let category = candidate.id.components(separatedBy: ".")[0]
      guard defaults.string(forKey: "RoburLastInsight." + category) != candidate.id else { continue }
      if await insight(key: candidate.id, title: candidate.title,
        body: defaults.bool(forKey: "RoburNotificationDetails") ? candidate.detail : candidate.privateBody) {
        defaults.set(now.timeIntervalSince1970, forKey: "RoburAlertLastSent")
        defaults.set(defaults.integer(forKey: "RoburAlertBudgetCount") + 1, forKey: "RoburAlertBudgetCount")
      }
      break
    }
  }

  /// Called for a newly saved or recently imported workout, never from passive motion.
  func remindToReview(_ workout: WorkoutRecord, now: Date = Date()) async {
    guard defaults.bool(forKey: "RoburWorkoutReviewReminders"), workout.end <= now,
          workout.end > now.addingTimeInterval(-48 * 3600) else { return }
    let key = "RoburReviewedNotificationIDs"
    guard !(defaults.stringArray(forKey: key) ?? []).contains(workout.id) else { return }
    let settings = await center.notificationSettings()
    guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else { return }
    // Recheck after the permission await before reserving this workout.
    guard defaults.bool(forKey: "RoburWorkoutReviewReminders"),
          WorkoutReviewStore.shared.annotation(for: workout.id) == nil else { return }
    var sent = defaults.stringArray(forKey: key) ?? []
    guard !sent.contains(workout.id) else { return }
    sent.append(workout.id)
    defaults.set(Array(sent.suffix(100)), forKey: key)
    let content = UNMutableNotificationContent()
    content.title = "Make the session yours"
    content.body = defaults.bool(forKey: "RoburNotificationDetails") ? "\(workout.activityType.title) · \(Int(workout.minutes)) min. Add effort and muscle tags to improve your analysis." : "Your recent session is ready for effort and muscle tags in Robur."
    content.sound = .default
    do {
      try await center.add(UNNotificationRequest(identifier: "robur.review." + workout.id, content: content,
        trigger: UNTimeIntervalNotificationTrigger(timeInterval: 2, repeats: false)))
    } catch {
      defaults.set((defaults.stringArray(forKey: key) ?? []).filter { $0 != workout.id }, forKey: key)
      self.error = "Unable to deliver workout reminder: \(error.localizedDescription)"
    }
  }

  func cancelWorkoutReview(_ id: String) {
    center.removePendingNotificationRequests(withIdentifiers: ["robur.review." + id])
    center.removeDeliveredNotifications(withIdentifiers: ["robur.review." + id])
  }

  private func insight(key: String, title: String, body: String) async -> Bool {
    let storageKey = "RoburLastInsight." + key.components(separatedBy: ".").first!
    guard defaults.string(forKey: storageKey) != key else { return false }
    let content = UNMutableNotificationContent()
    content.title = title
    content.body = body
    content.sound = .default
    do {
      try await center.add(UNNotificationRequest(identifier: "robur.insight." + key, content: content,
        trigger: UNTimeIntervalNotificationTrigger(timeInterval: 2, repeats: false)))
      defaults.set(key, forKey: storageKey)
      return true
    } catch { self.error = "Unable to deliver insight: \(error.localizedDescription)"; return false }
  }
}

struct HealthSettingsView: View {
  @EnvironmentObject private var healthKit: HealthKitClient
  @StateObject private var notifications = HealthNotificationManager.shared
  @AppStorage("RoburAppearance") private var appearance = "system"
  @AppStorage("RoburDailyReminder") private var daily = false
  @AppStorage("RoburWeeklyReminder") private var weekly = false
  @AppStorage("RoburMovementReminder") private var movement = false
  @AppStorage("RoburInsightAlerts") private var alerts = false
  @AppStorage("RoburWorkoutReviewReminders") private var reviews = false
  @AppStorage("RoburNutritionAlerts") private var nutritionAlerts = false
  @AppStorage("RoburNotificationDetails") private var notificationDetails = false
  @AppStorage("RoburMotionSuggestions") private var motionSuggestions = false
  @StateObject private var motion = WorkoutMotionSuggestions.shared
  @AppStorage("RoburStepsGoal") private var stepsGoal: Double = 8000
  @AppStorage("RoburExerciseGoal") private var exerciseGoal: Double = 30
  @AppStorage("RoburMaxHeartRate") private var maxHR: Double = 190
  @State private var pendingStepGoal: Double = 8000
  @State private var pendingExerciseGoal: Double = 30
  @State private var confirmGoals = false

  private var calculatedMax: Double { Double(208) - 0.7 * Double(healthKit.profile.age ?? 26) }

  var body: some View {
    Form {
      Section("Appearance") {
        Picker("Colour mode", selection: $appearance) {
          Text("Follow device").tag("system")
          Text("Light").tag("light")
          Text("Dark").tag("dark")
        }
      }
      Section("Your goals") {
        Stepper("Steps: \(Int(pendingStepGoal)) / day", value: $pendingStepGoal, in: 1000...40000, step: 500)
        Stepper("Exercise: \(Int(pendingExerciseGoal)) min / day", value: $pendingExerciseGoal, in: 5...180, step: 5)
        Button("Apply goals") { confirmGoals = true }
        if let suggestion = TrainingInsights.adaptiveStepGoal(days: healthKit.dailyMetrics, current: stepsGoal) {
          Text(suggestion.reason).font(.caption).foregroundStyle(.secondary)
          Button("Review suggested target: \(Int(suggestion.proposed)) steps") {
            pendingStepGoal = suggestion.proposed
            confirmGoals = true
          }
        }
        Text("Goal changes always require your confirmation. Adaptive suggestions use your recent 30-day activity.")
          .font(.caption).foregroundStyle(.secondary)
      }
      Section("Heart-rate zones") {
        Stepper("Maximum heart rate: \(Int(maxHR)) bpm", value: $maxHR, in: 100...240, step: 1)
        if healthKit.profile.age != nil {
          Button("Use age estimate (\(Int(calculatedMax)) bpm)") { maxHR = calculatedMax.rounded() }
        }
        Text("Default: 190 bpm until configured. Age estimate: 208 − 0.7 × age. Zones use 50/60/70/80/90% of max HR; these are training estimates, not a clinical test.")
          .font(.caption).foregroundStyle(.secondary)
      }
      Section("Workout suggestions") {
        Toggle("Suggest running or cycling while open", isOn: $motionSuggestions)
        Text(motion.status).font(.caption).foregroundStyle(.secondary)
        Text("Uses sustained motion on supported devices. Every suggestion needs your confirmation. Live sensor recording runs on Apple Watch; Robur does not use passive heart rate to start sessions.")
          .font(.caption).foregroundStyle(.secondary)
      }
      Section("Local notifications") {
        Toggle("Morning recovery changes · after 08:00", isOn: $daily)
        Toggle("Weekly training summary · Sunday evening", isOn: $weekly)
        Toggle("Low recorded activity · evening", isOn: $movement)
        Toggle("Personal targets & recovery changes", isOn: $alerts)
        Toggle("Nutrition target reached", isOn: $nutritionAlerts)
        Toggle("Quick review after workouts", isOn: $reviews)
        Toggle("Show Health details in notifications", isOn: $notificationDetails)
        Text(notifications.status).font(.caption).foregroundStyle(.secondary)
        if let error = notifications.error { Text(error).font(.caption).foregroundStyle(.red) }
        Text("Checked when Health refreshes while Robur is open. Uses recent local data, personal baselines and your chosen targets. No generic repeating alerts. Quiet hours 21:00–08:00; at most two insight alerts per day, six hours apart. Health values stay private unless you enable details. Workout reviews are separate.")
          .font(.caption).foregroundStyle(.secondary)
      }
      Section("Health access") {
        NavigationLink("Web dashboard & optional sync") { HealthSyncSettingsView() }
        Button("Review requested Health categories") { healthKit.requestAuthorization() }
        Text("Weight, height, body composition and supported Health characteristics are optional. Apple’s Medical ID, emergency contacts and clinical records are not imported. Manage existing permissions in the Health app.")
          .font(.caption).foregroundStyle(.secondary)
      }
    }
    .scrollContentBackground(.hidden)
    .background(RoburStyle.background)
    .navigationTitle("Goals & reminders")
    .task { await notifications.applySettings() }
    .onAppear { pendingStepGoal = stepsGoal; pendingExerciseGoal = exerciseGoal }
    .onChange(of: daily) { _, _ in refreshNotifications() }
    .onChange(of: weekly) { _, _ in refreshNotifications() }
    .onChange(of: movement) { _, _ in refreshNotifications() }
    .onChange(of: alerts) { _, _ in refreshNotifications() }
    .onChange(of: nutritionAlerts) { _, _ in refreshNotifications() }
    .onChange(of: reviews) { _, _ in refreshNotifications() }
    .onChange(of: motionSuggestions) { _, _ in motion.updateMonitoring() }
    .confirmationDialog("Apply these daily goals?", isPresented: $confirmGoals) {
      Button("Apply \(Int(pendingStepGoal)) steps and \(Int(pendingExerciseGoal)) exercise minutes") {
        stepsGoal = pendingStepGoal; exerciseGoal = pendingExerciseGoal
      }
    }
  }

  private func refreshNotifications() { Task { await notifications.applySettings() } }
}
