import SwiftUI
import HealthKit
import WatchKit
import WidgetKit
import AppIntents

private enum WatchTheme {
  static let orange = MetricColors.color("endurance", scheme: .dark)
  static let beige = Color(red: 0.96, green: 0.92, blue: 0.84)
  static let navy = Color(red: 0.055, green: 0.10, blue: 0.18)
}

@MainActor
final class RoburWatchDelegate: NSObject, WKApplicationDelegate {
  func applicationDidFinishLaunching() { WorkoutReviewSync.shared.activate() }
  func handle(_ workoutConfiguration: HKWorkoutConfiguration) {
    Task { await WatchWorkoutRecorder.shared.start(configuration: workoutConfiguration) }
  }
  func handleActiveWorkoutRecovery() {
    Task { await WatchWorkoutRecorder.shared.recoverActiveSession() }
  }
}

@main
struct RoburWatchApp: App {
  @WKApplicationDelegateAdaptor(RoburWatchDelegate.self) private var appDelegate
  init() { RoburWatchWorkoutShortcuts.updateAppShortcutParameters() }
  var body: some Scene {
    WindowGroup { RoburWatchRootView().tint(WatchTheme.orange) }
  }
}

struct RoburWatchRootView: View {
  @Environment(\.scenePhase) private var scenePhase
  @StateObject private var healthKit = HealthKitClient()
  @StateObject private var recorder = WatchWorkoutRecorder.shared
  @StateObject private var reviews = WorkoutReviewStore.shared
  @StateObject private var history = WatchWorkoutHistory()
  @StateObject private var sync = WorkoutReviewSync.shared
  @State private var reviewWorkout: WorkoutRecord?
  @State private var showNutrition = false
  @State private var confirmDiscard = false
  @State private var confirmFinish = false
  @State private var analytics: WidgetHealthSummary?
  @State private var analyticsSettings = WidgetAnalyticsSettings()
  @State private var loadingAnalytics = false
  @State private var analyticsRefreshedAt: Date?

  private var isActive: Bool {
    recorder.phase == .preparing || recorder.phase == .running || recorder.phase == .paused || recorder.phase == .saving
  }
  private var pending: [WorkoutRecord] { history.workouts.filter { reviews.annotation(for: $0.id) == nil } }
  private var snapshot: FitnessSnapshot { healthKit.snapshot ?? RoburData.noHealthData }

  var body: some View { NavigationStack { observedContent } }

  private var listContent: some View {
    List {
      if isActive { liveWorkout }
      else {
        analyticsSection
        if let notice = recorder.saveNotice {
          Section("Workout saved") { Label(notice, systemImage: "checkmark.circle").font(.caption) }
        }
        NavigationLink { NutritionView() } label: { Label("Nutrition", systemImage: "fork.knife") }
        startSection
        if recorder.phase == .finished, let workout = recorder.lastWorkout {
          Section("Workout saved") {
            Label(workout.title, systemImage: workout.symbol).foregroundStyle(WatchTheme.beige)
            Text("\(Int(workout.minutes)) min · saved to Health").font(.caption)
            Button("Quick review") { markPrompted(workout.id); reviewWorkout = workout }
            Button("Done") { recorder.discard() }
          }
        }
        reviewSection
        todaySection
      }
      if let error = recorder.error { Section { Text(error).font(.caption).foregroundStyle(.red) } }
    }
    .navigationTitle("Robur")
    .listStyle(.carousel)
    .containerBackground(WatchTheme.navy.gradient, for: .navigation)
  }

  private var presentedContent: some View {
    listContent
      .sheet(item: $reviewWorkout) { workout in
        WatchMuscleReviewView(workout: workout).environmentObject(reviews).environmentObject(sync)
      }
      .confirmationDialog("Discard this workout?", isPresented: $confirmDiscard) {
        Button("Discard workout", role: .destructive) { recorder.discard() }
      } message: { Text("An unsaved workout will not be added to Health.") }
      .confirmationDialog("Finish and save this workout?", isPresented: $confirmFinish) {
        Button("Finish & save") { Task { await recorder.finish() } }
      }
  }

  private var observedContent: some View {
    presentedContent
      .onChange(of: recorder.phase) { _, phase in
        if phase == .finished, let workout = recorder.lastWorkout { markPrompted(workout.id); reviewWorkout = workout; Task { await history.refresh(force: true); await refreshAnalytics(force: true) } }
      }
      .onChange(of: history.workouts) { _, _ in promptRecentReview() }
      .onChange(of: reviews.reviews) { _, _ in Task { await refreshAnalytics(force: true) } }
      .onChange(of: analyticsSettings) { _, settings in
        Task { await WidgetOverviewStore.shared.saveSettings(settings); WidgetCenter.shared.reloadTimelines(ofKind: WidgetAnalyticsSettings.widgetKind) }
      }
      .onChange(of: scenePhase) { _, phase in
        if phase == .active { sync.activate(); if !isActive { Task { await history.refresh(); await refreshAnalytics() } } }
      }
      .task {
        sync.activate()
        analyticsSettings = await WidgetOverviewStore.shared.settings()
        analytics = await WidgetOverviewStore.shared.read()
        await recorder.recoverActiveSession()
        if !isActive {
          await healthKit.refreshTodaySnapshot()
          if healthKit.authorizationRequested { await history.refresh() }
          await refreshAnalytics()
        }
      }
      .sheet(isPresented: $showNutrition) { NavigationStack { NutritionView() } }
      .onOpenURL { url in
        if url.host == "nutrition" { showNutrition = true }
        if url.host == "workout" {
          let action = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "action" })?.value
          if action == "pause" { recorder.pause() }
          else if action == "resume" { recorder.resume() }
          else if !isActive { Task { await recorder.start(activity: .running) } }
        }
        if url.host == "muscles" { analyticsSettings.select(.muscles) }
      }
  }

  private func refreshAnalytics(force: Bool = false) async {
    analyticsSettings = await WidgetOverviewStore.shared.settings()
    guard !loadingAnalytics, !isActive, healthKit.authorizationRequested else { return }
    if !force, let analyticsRefreshedAt, Date().timeIntervalSince(analyticsRefreshedAt) < 60 { return }
    loadingAnalytics = true
    defer { loadingAnalytics = false }
    let summary = await WidgetHealthReader().read(annotations: reviews.reviews.mapValues(\.annotation))
    if summary.hasData || analytics == nil { analytics = summary; _ = await WidgetOverviewStore.shared.save(summary) }
    analyticsRefreshedAt = Date()
    WidgetCenter.shared.reloadTimelines(ofKind: WidgetAnalyticsSettings.widgetKind)
  }

  private var analyticsSection: some View {
    Section {
      HStack {
        Label(analyticsSettings.mode.title, systemImage: analyticsSettings.mode.symbol).font(.headline)
        Spacer(minLength: 0)
        Button(analyticsSettings.period.title) { analyticsSettings.period = analyticsSettings.period == .week ? .month : .week }
          .font(.caption).buttonStyle(.bordered).controlSize(.mini)
      }.foregroundStyle(WatchTheme.orange)
      if let analytics {
        if analyticsSettings.mode == .actions {
        NavigationLink("Nutrition quick add") { NutritionView() }
        Text("Workout actions are below; widget buttons can start, pause or resume a workout.").font(.caption2)
      } else if analyticsSettings.mode == .muscles {
          if let projection = analytics.muscleTraining {
            MuscleBodyMap(coverage: projection.exposure, compact: true,
              period: analyticsSettings.period == .week ? .week : .month, showsLegend: false, showsRanking: false)
              .frame(height: 180).environment(\.colorScheme, .dark)
            Text("Tagged session minutes · \(analyticsSettings.period.title)").font(.caption2).foregroundStyle(.secondary)
          } else { Text("Add a muscle review to a workout to build your map.").font(.caption2) }
        } else {
          let series = analytics.chartSeries(settings: analyticsSettings)
          WidgetAnalyticsChart(series: series, period: analyticsSettings.period).frame(height: 86)
          HStack(alignment: .top, spacing: 5) {
            ForEach(series) { item in
              VStack(alignment: .leading, spacing: 2) {
                Text(item.signal.title).foregroundStyle(WidgetAnalyticsChart.color(item.signal))
                Text(item.points.last.map { $0.value.formatted(.number.precision(.fractionLength(0...1))) } ?? "—").font(.headline).monospacedDigit()
                Text(item.signal.unit).foregroundStyle(.secondary)
              }.font(.system(size: 9)).frame(maxWidth: .infinity, alignment: .leading).lineLimit(1).minimumScaleFactor(0.6)
            }
          }
          ScrollView(.horizontal) {
            HStack(spacing: 5) {
              ForEach(analyticsSettings.mode.availableSignals) { signal in
                Button(signal.title) { analyticsSettings.toggle(signal) }
                  .font(.system(size: 10)).buttonStyle(.bordered).controlSize(.mini)
                  .tint(analyticsSettings.signals.contains(signal) ? WidgetAnalyticsChart.color(signal) : .gray)
              }
            }
          }.scrollIndicators(.hidden)
        }
        Text(analytics.isStale(at: Date()) ? "Saved data · refresh Health to update" : "Watch Health · individual metric ranges")
          .font(.system(size: 9)).foregroundStyle(.secondary)
      } else {
        Text(healthKit.authorizationRequested ? "Your approved Health readings appear here." : "Connect Health below to see your trends.").font(.caption2).foregroundStyle(.secondary)
      }
      ScrollView(.horizontal) {
        HStack(spacing: 5) {
          ForEach(WidgetAnalyticsMode.allCases) { mode in
            Button { analyticsSettings.select(mode) } label: { Label(mode.title, systemImage: mode.symbol).font(.system(size: 10)) }
              .buttonStyle(.bordered).controlSize(.mini).tint(analyticsSettings.mode == mode ? WatchTheme.orange : .gray)
          }
        }
      }.scrollIndicators(.hidden)
      if loadingAnalytics { ProgressView().controlSize(.mini) }
    } header: { Text("Analytics") }
  }

  private func markPrompted(_ id: String) {
    let key = "RoburWatchQuickReviewPromptedIDs"
    var ids = UserDefaults.standard.stringArray(forKey: key) ?? []
    ids.removeAll { $0 == id }; ids.append(id)
    UserDefaults.standard.set(Array(ids.suffix(100)), forKey: key)
  }

  private func promptRecentReview() {
    guard scenePhase == .active, !isActive, reviewWorkout == nil else { return }
    let prompted = Set(UserDefaults.standard.stringArray(forKey: "RoburWatchQuickReviewPromptedIDs") ?? [])
    guard let workout = pending.first(where: { $0.end <= Date() && $0.end >= Date().addingTimeInterval(-48 * 3600) && !prompted.contains($0.id) }) else { return }
    markPrompted(workout.id)
    reviewWorkout = workout
  }

  private var startSection: some View {
    Section("Start a workout") {
      ForEach([WorkoutActivity.running, .cycling, .tennis, .functionalStrength]) { activity in
        Button { Task { await recorder.start(activity: activity) } } label: {
          Label(activity.title, systemImage: activity.symbol).foregroundStyle(WatchTheme.beige)
        }
      }
    }
  }

  private var liveWorkout: some View {
    Section {
      Label(recorder.activity.title, systemImage: recorder.activity.symbol).font(.headline).foregroundStyle(WatchTheme.orange)
      Text(duration(recorder.elapsedSeconds)).font(.system(.largeTitle, design: .rounded, weight: .bold)).monospacedDigit()
      if recorder.phase == .preparing { ProgressView("Starting…") }
      if recorder.phase == .saving { ProgressView("Saving to Health…") }
      if recorder.phase == .paused { Label("Paused", systemImage: "pause.fill").foregroundStyle(WatchTheme.orange) }
      HStack(alignment: .top) {
        liveMetric("Heart rate", value: recorder.heartRateBPM, unit: "bpm", symbol: "heart.fill")
        Spacer()
        liveMetric("Energy", value: recorder.energyKcal, unit: "kcal", symbol: "flame.fill")
      }
      if let distance = recorder.distanceMeters, distance > 0 {
        Label(String(format: "%.2f km", distance / 1000), systemImage: "point.bottomleft.forward.to.point.topright.scurvepath")
      }
      if recorder.phase == .running {
        Button("Pause", systemImage: "pause.fill") { recorder.pause() }
      } else if recorder.phase == .paused {
        Button("Resume", systemImage: "play.fill") { recorder.resume() }
      }
      if recorder.phase == .running || recorder.phase == .paused {
        Button("Finish & save", systemImage: "checkmark") { confirmFinish = true }
      }
      if recorder.canRetrySave {
        Button("Retry save") { Task { await recorder.finish() } }
      }
      if recorder.phase != .saving || recorder.error != nil {
        Button("Discard", role: .destructive) { confirmDiscard = true }
      }
      Text("Live readings depend on Watch sensors and permissions. Missing measurements stay blank.")
        .font(.caption2).foregroundStyle(.secondary)
    } header: { Text("Live workout") }
  }

  private var reviewSection: some View {
    Section("Workouts to review") {
      if pending.isEmpty {
        Text(history.workouts.isEmpty ? "Record with Robur or Apple Workout, then add a quick review here." : "All recent workouts reviewed.")
          .font(.caption).foregroundStyle(.secondary)
      }
      ForEach(Array(pending.prefix(8))) { workout in
        Button { markPrompted(workout.id); reviewWorkout = workout } label: {
          VStack(alignment: .leading, spacing: 4) {
            Label(workout.title, systemImage: workout.symbol)
            Text(workout.start.formatted(date: .abbreviated, time: .omitted) + " · \(Int(workout.minutes)) min")
              .font(.caption2).foregroundStyle(.secondary)
          }
        }
      }
      if !history.workouts.isEmpty {
        NavigationLink("Last 7 days") {
          List(history.workouts) { workout in
            Button { markPrompted(workout.id); reviewWorkout = workout } label: {
              VStack(alignment: .leading, spacing: 3) {
                Label(workout.title, systemImage: workout.symbol)
                Text(reviews.annotation(for: workout.id) == nil ? "Needs review" : "Reviewed").font(.caption2).foregroundStyle(.secondary)
              }
            }
          }.navigationTitle("Last 7 days")
        }
      }
      if history.loading { ProgressView() }
      if let error = history.error { Text(error).font(.caption).foregroundStyle(.secondary) }
      Text(sync.status).font(.caption2).foregroundStyle(.secondary)
      Button("Refresh workouts") { Task { await history.refresh() } }
    }
  }

  private var todaySection: some View {
    Section("Health today") {
      Label(snapshot.sleepMinutes > 0 ? RoburData.duration(snapshot.sleepMinutes) : "Sleep unavailable", systemImage: "moon.fill").foregroundStyle(MetricColors.color("sleep", scheme: .dark))
      Label(snapshot.restingHeartRateBpm > 0 ? "\(snapshot.restingHeartRateBpm) bpm resting" : "Resting HR unavailable", systemImage: "heart.fill").foregroundStyle(MetricColors.color("restingHR", scheme: .dark))
      Text(healthKit.statusText).font(.caption2).foregroundStyle(.secondary)
      Button(healthKit.authorizationRequested ? "Refresh Health" : "Connect Health") {
        if healthKit.authorizationRequested { Task { await healthKit.refreshTodaySnapshot(); await history.refresh(); await refreshAnalytics(force: true) } }
        else { healthKit.requestAuthorization() }
      }
    }
  }

  private func duration(_ seconds: Double) -> String {
    let value = max(0, Int(seconds))
    return value >= 3600 ? String(format: "%d:%02d:%02d", value / 3600, (value / 60) % 60, value % 60)
      : String(format: "%02d:%02d", value / 60, value % 60)
  }
  private func liveMetric(_ title: String, value: Double?, unit: String, symbol: String) -> some View {
    VStack(alignment: .leading, spacing: 3) {
      Image(systemName: symbol).foregroundStyle(MetricColors.color(title, scheme: .dark))
      Text(value.map { String(format: "%.0f", $0) } ?? "—").font(.title3.bold()).monospacedDigit()
      Text(unit).font(.caption2).foregroundStyle(.secondary)
    }.accessibilityElement(children: .ignore).accessibilityLabel("\(title): \(value.map { String(format: "%.0f %@", $0, unit) } ?? "Unavailable")")
  }
}

struct WatchMuscleReviewView: View {
  let workout: WorkoutRecord
  @EnvironmentObject private var reviews: WorkoutReviewStore
  @EnvironmentObject private var sync: WorkoutReviewSync
  @Environment(\.dismiss) private var dismiss
  @State private var muscles: Set<MuscleGroup> = []
  @State private var quick = WorkoutQuickReview()
  @State private var notes = ""
  @State private var loaded = false
  @State private var showNotes = false

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: 14) {
          Image(systemName: workout.symbol).font(.largeTitle).foregroundStyle(WatchTheme.orange)
          Text("How did it go?").font(.title3.bold()).foregroundStyle(WatchTheme.beige)
          Text(workout.title + " · \(Int(workout.minutes)) min").font(.caption).foregroundStyle(.secondary)
          WorkoutReviewFields(workout: workout, muscles: $muscles, quick: $quick)
          Button(showNotes ? "Hide note" : "Add note (optional)") { showNotes.toggle() }
          if showNotes {
            TextField("Add a note", text: $notes)
              .onChange(of: notes) { _, value in if value.count > WorkoutReviewRules.maximumNotes { notes = String(value.prefix(WorkoutReviewRules.maximumNotes)) } }
            Text("Use dictation or the keyboard. \(notes.count)/\(WorkoutReviewRules.maximumNotes)").font(.caption2).foregroundStyle(.secondary)
          }
          if let error = reviews.lastError { Text(error).font(.caption).foregroundStyle(.red) }
          Button { save() } label: {
            Label("Save review", systemImage: "checkmark.circle.fill")
          }.buttonStyle(.borderedProminent).tint(WatchTheme.orange)
          Text("Saved on this Watch and queued to your paired iPhone. Reviews sync; raw Health readings do not.")
            .font(.caption2).foregroundStyle(.secondary)
        }.padding()
      }
      .navigationTitle("Quick review")
      .onAppear {
        guard !loaded else { return }
        if let annotation = reviews.annotation(for: workout.id) {
          muscles = annotation.muscles
          quick = annotation.quickReview ?? .init()
          notes = annotation.notes
        }
        else if WatchWorkoutRecorder.shared.lastWorkout?.id == workout.id {
          muscles = WatchWorkoutRecorder.shared.muscleGroups
          notes = WatchWorkoutRecorder.shared.notes
        }
        showNotes = !notes.isEmpty
        loaded = true
      }
    }
  }

  private func save() {
    var annotation = WorkoutAnnotation(muscles: muscles, notes: notes)
    annotation.quickReview = quick.isEmpty ? nil : quick
    guard reviews.save(annotation: annotation, forID: workout.id) else { return }
    sync.activate()
    dismiss()
  }
}
