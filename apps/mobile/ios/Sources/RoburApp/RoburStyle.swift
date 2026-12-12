import SwiftUI
import WidgetKit

// Semantic surfaces follow light/dark mode; colour never carries meaning alone.
enum RoburStyle {
  static let navy = Color(red: 0.055, green: 0.10, blue: 0.18)
  static let beige = Color(red: 0.95, green: 0.91, blue: 0.83)
  static let green = adaptive(light: UIColor(red: 0.12, green: 0.32, blue: 0.25, alpha: 1), dark: UIColor(red: 0.42, green: 0.69, blue: 0.54, alpha: 1))
  static let orange = adaptive(light: UIColor(red: 0.68, green: 0.29, blue: 0.10, alpha: 1), dark: UIColor(red: 1, green: 0.65, blue: 0.35, alpha: 1))
  // Compatibility names keep existing screens on the same shared palette.
  static let teal = orange
  static let amber = adaptive(light: UIColor(red: 0.73, green: 0.32, blue: 0.055, alpha: 1), dark: UIColor(red: 1, green: 0.72, blue: 0.43, alpha: 1))
  static let blue = adaptive(light: UIColor(red: 0.09, green: 0.17, blue: 0.28, alpha: 1), dark: UIColor(red: 0.90, green: 0.85, blue: 0.75, alpha: 1))
  static let ink = adaptive(light: UIColor(red: 0.078, green: 0.161, blue: 0.235, alpha: 1), dark: UIColor(red: 0.95, green: 0.91, blue: 0.83, alpha: 1))
  static let background = adaptive(light: UIColor(red: 0.95, green: 0.91, blue: 0.83, alpha: 1), dark: UIColor(red: 0.055, green: 0.10, blue: 0.18, alpha: 1))
  static let surface = adaptive(light: UIColor(red: 1, green: 0.996, blue: 0.980, alpha: 1), dark: UIColor(red: 0.08, green: 0.14, blue: 0.23, alpha: 1))
  static let contentWidth: CGFloat = 1240
  private static func adaptive(light: UIColor, dark: UIColor) -> Color {
    Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? dark : light })
  }
}

/// Uses the available window width, so iPad Split View also falls back to one column.
struct AdaptiveCardLayout: Layout {
  var spacing: CGFloat = 20
  static func columnCount(for width: CGFloat) -> Int { width >= 1100 ? 3 : (width >= 760 ? 2 : 1) }

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let width = max(0, proposal.width ?? 360)
    let columns = min(max(1, subviews.count), Self.columnCount(for: width))
    let columnWidth = max(0, (width - CGFloat(columns - 1) * spacing) / CGFloat(columns))
    var height: CGFloat = 0
    for first in stride(from: 0, to: subviews.count, by: columns) {
      let rowHeight = (first..<min(first + columns, subviews.count)).map {
        subviews[$0].sizeThatFits(ProposedViewSize(width: columnWidth, height: nil)).height
      }.max() ?? 0
      height += rowHeight + (first == 0 ? 0 : spacing)
    }
    return CGSize(width: width, height: height)
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    let columns = min(max(1, subviews.count), Self.columnCount(for: bounds.width))
    let columnWidth = max(0, (bounds.width - CGFloat(columns - 1) * spacing) / CGFloat(columns))
    var y = bounds.minY
    for first in stride(from: 0, to: subviews.count, by: columns) {
      let rowHeight = (first..<min(first + columns, subviews.count)).map {
        subviews[$0].sizeThatFits(ProposedViewSize(width: columnWidth, height: nil)).height
      }.max() ?? 0
      for index in first..<min(first + columns, subviews.count) {
        subviews[index].place(at: CGPoint(x: bounds.minX + CGFloat(index - first) * (columnWidth + spacing), y: y),
          anchor: .topLeading, proposal: ProposedViewSize(width: columnWidth, height: nil))
      }
      y += rowHeight + spacing
    }
  }
}

extension View {
  func roburCard() -> some View {
    self.padding(20).frame(maxWidth: .infinity, alignment: .leading)
      .background(RoburStyle.surface, in: RoundedRectangle(cornerRadius: 24))
      .overlay { RoundedRectangle(cornerRadius: 24).stroke(RoburStyle.orange.opacity(0.18), lineWidth: 1) }
  }
}

struct RoburRootView: View {
  @AppStorage("RoburAppearance") private var appearance = "system"
  @Environment(\.scenePhase) private var scenePhase
  @EnvironmentObject private var healthKit: HealthKitClient
  @EnvironmentObject private var journal: WorkoutJournal
  @StateObject private var recorder = PhoneWorkoutRecorder.shared
  @StateObject private var reviews = WorkoutReviewStore.shared
  @StateObject private var cloud = CloudHealthSync.shared
  @StateObject private var planner = TrainingPlannerStore.shared
  @State private var selectedTab = 0
  @AppStorage("RoburMaxHeartRate") private var maxHR = 190.0
  @AppStorage("RoburStepsGoal") private var stepsGoal = 8000.0
  @AppStorage("RoburExerciseGoal") private var exerciseGoal = 30.0
  private var overviewRequest: TrainingAnalysisRequest {
    TrainingAnalysisRequest(days: healthKit.dailyMetrics, workouts: healthKit.analyticsWorkouts,
      annotations: journal.annotations, maxHR: maxHR,
      stepsGoal: stepsGoal, exerciseGoal: exerciseGoal,
      historyStart: healthKit.analyticsHistoryStart, fitnessReference: healthKit.fitnessReference)
  }
  private var tabs: some View {
    TabView(selection: $selectedTab) {
      TodayOverviewView().tabItem { Label("Overview", systemImage: "chart.xyaxis.line") }.tag(0)
      NavigationStack { NutritionView() }.tabItem { Label("Nutrition", systemImage: "fork.knife") }.tag(4)
      TrainingPlannerView().tabItem { Label("Train", systemImage: "calendar") }.tag(2)
      NavigationStack { HealthSyncSettingsView() }.tabItem { Label("Account", systemImage: "person.crop.circle") }.tag(3)
    }
    .tint(RoburStyle.orange)
    .foregroundStyle(RoburStyle.ink)
    .preferredColorScheme(appearance == "dark" ? .dark : (appearance == "light" ? .light : nil))
    .sheet(isPresented: $recorder.presentationRequested) { WorkoutCaptureView() }
    .modifier(WorkoutReviewPrompts())
  }
  private var accountTasks: some View {
    tabs.task {
      healthKit.mergeAccountHealth(cloud.accountHealth?.records ?? [])
      await cloud.refreshAccountConfiguration()
      LegacyLocationCleanup.run()
      WorkoutReviewSync.shared.activate()
      journal.synchronizeReviews()
      WorkoutMotionSuggestions.shared.setForeground(scenePhase == .active)
    }
    .task(id: scenePhase) {
      guard scenePhase == .active else { return }
      while !Task.isCancelled {
        await cloud.syncAccount(planner: planner, journal: journal)
        cloud.startAutomaticUpload(health: healthKit, journal: journal)
        do { try await Task.sleep(for: .seconds(30)) } catch { return }
      }
    }
  }
  private var accountObservers: some View {
    accountTasks.onChange(of: cloud.accountHealth) { _, dashboard in
      healthKit.mergeAccountHealth(dashboard?.records ?? [])
      if dashboard == nil { Task { await WidgetOverviewStore.shared.clear(); WidgetCenter.shared.reloadAllTimelines() } }
    }
    .onChange(of: cloud.connected) { _, connected in
      if connected { Task { await cloud.syncAccount(planner: planner, journal: journal) } }
      else { Task { await WidgetOverviewStore.shared.clear(); WidgetCenter.shared.reloadAllTimelines() } }
    }
    .onChange(of: cloud.accountID) { _, _ in
      Task { await WidgetOverviewStore.shared.clear(); WidgetCenter.shared.reloadAllTimelines() }
    }
    .onChange(of: planner.entries) { _, _ in cloud.captureAccountChanges(planner: planner, journal: journal) }
    .onChange(of: journal.annotations) { _, _ in cloud.captureAccountChanges(planner: planner, journal: journal) }
    .onChange(of: reviews.reviews) { _, _ in journal.synchronizeReviews() }
  }
  private var healthObservers: some View {
    accountObservers.onReceive(NotificationCenter.default.publisher(for: .roburNutritionLogged)) { _ in
      Task { await healthKit.refreshNutritionHistory() }
    }.onChange(of: healthKit.healthHistoryRevision) { _, _ in
      cloud.startAutomaticUpload(health: healthKit, journal: journal)
    }
    .onChange(of: healthKit.isLoadingHistory) { _, loading in
      if !loading { cloud.startAutomaticUpload(health: healthKit, journal: journal) }
    }
    .task(id: overviewRequest) { await updateOverviewProjection() }
  }
  private func updateOverviewProjection() async {
    let monitor = HomeRecoveryMonitor.shared
    guard !monitor.paused else { return }
    do { try await Task.sleep(for: .milliseconds(150)); try Task.checkCancellation() } catch { return }
    let request = overviewRequest
    guard !request.days.isEmpty || !request.workouts.isEmpty else { return }
    let ticket = monitor.begin("overview and widget analysis")
    defer { monitor.finish(ticket) }
    guard let summary = try? await TrainingAnalysisWorker.shared.make(request), !Task.isCancelled else { return }
    // An empty launch state must not erase the last useful widget projection.
    guard !request.days.isEmpty || !request.workouts.isEmpty else { return }
    let projection = WidgetHealthSummary.make(days: request.days, workouts: request.workouts,
      annotations: request.annotations, analysis: summary.recoveryAnalysis)
    if await WidgetOverviewStore.shared.save(projection) { WidgetCenter.shared.reloadAllTimelines() }
    await HealthNotificationManager.shared.evaluate(summary: summary, days: healthKit.healthUploadDays, workouts: healthKit.healthUploadWorkouts,
      stepsGoal: request.stepsGoal, refreshedAt: healthKit.healthHistoryRevision)
  }
  var body: some View {
    healthObservers
    .onOpenURL { url in
      if url.host == "nutrition" {
        if let recipe = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "recipe" })?.value,
          recipe.utf8.count < 6000, let data = recipe.data(using: .utf8), let value = try? JSONDecoder().decode(NutritionPreset.self, from: data), value.isValid { NutritionStore.shared.incoming = value }
        selectedTab = 4
      }
      else if url.host == "workout" {
        let action = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "action" })?.value
        Task { if action == "pause" { await recorder.pause() }; if action == "resume" { await recorder.resume() } }
        recorder.presentationRequested = true
      }
      else if url.host == "today" { selectedTab = 0 }
      else if url.host == "map" { UserDefaults.standard.set("Map", forKey: "RoburRequestedInspector"); selectedTab = 0 }
      else if url.host == "progress" { selectedTab = 0 }
      else if url.host == "muscles" {
        UserDefaults.standard.set("Muscles", forKey: "RoburRequestedInspector"); selectedTab = 0
      }
      else if url.host == "workouts" || url.host == "train" || (url.host == "plan" && url.path.isEmpty) { selectedTab = 2 }
      else if TrainingPlannerStore.shared.open(url: url) { selectedTab = 2 }
    }
    .onChange(of: scenePhase) { _, phase in
      WorkoutMotionSuggestions.shared.setForeground(phase == .active)
      if phase == .background { HomeRecoveryMonitor.shared.background() }
      if phase == .active { journal.synchronizeReviews() }
      if phase == .active && (healthKit.lastUpdated.map { Date().timeIntervalSince($0) > 60 } ?? true) {
        Task { await healthKit.refreshTodaySnapshot() }
      }
    }
    .alert("Workout journal", isPresented: Binding(get: { journal.storageError != nil }, set: { if !$0 { journal.storageError = nil } })) {
      Button("OK") { journal.storageError = nil }
    } message: { Text(journal.storageError ?? "") }
  }
}

struct HistoryRangePicker: View {
  @EnvironmentObject private var healthKit: HealthKitClient
  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Picker("History", selection: Binding(get: { healthKit.historyRange }, set: { range in
        Task { await healthKit.loadHistory(range: range) }
      })) {
        ForEach(HistoryRange.allCases) { range in Text(range.rawValue).tag(range) }
      }.pickerStyle(.segmented)
      if healthKit.isLoadingHistory {
        HStack { ProgressView(); Text("Reading Apple Health history…").font(.caption) }
      }
      if let date = healthKit.cachedHistoryDate {
        Text("Saved on this device · \(date.formatted(date: .abbreviated, time: .shortened)). Refreshing from Health when available.").font(.caption).foregroundStyle(.secondary)
      }
      if let error = healthKit.lastError { Text(error).font(.callout).foregroundStyle(.secondary) }
      if healthKit.healthRecoveryRequired {
        Button("Retry Health loading") { Task { await healthKit.retryInterruptedHealthImport() } }.buttonStyle(.borderedProminent)
      }
      if let error = healthKit.historyError { Text(error).font(.callout).foregroundStyle(.red) }
    }
  }
}

struct HistoryPermissionView: View {
  @EnvironmentObject private var healthKit: HealthKitClient
  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Label("Your history, on your device", systemImage: "heart.text.square")
        .font(.headline)
      Text("Share workouts and cardio fitness from Apple Health. Available history depends on the data and access you choose to share.")
        .font(.subheadline).foregroundStyle(.secondary)
      Button("Manage Health access") { healthKit.requestAuthorization() }
        .buttonStyle(.borderedProminent)
    }.roburCard()
  }
}
