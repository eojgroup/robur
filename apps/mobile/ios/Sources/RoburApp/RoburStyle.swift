import SwiftUI

// Semantic surfaces follow light/dark mode; colour never carries meaning alone.
enum RoburStyle {
  static let navy = Color(red: 0.055, green: 0.10, blue: 0.18)
  static let beige = Color(red: 0.95, green: 0.91, blue: 0.83)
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
    let columns = Self.columnCount(for: width)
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
    let columns = Self.columnCount(for: bounds.width)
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
      .overlay { RoundedRectangle(cornerRadius: 24).stroke(RoburStyle.ink.opacity(0.06), lineWidth: 1) }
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
  @State private var notificationTask: Task<Void, Never>?
  var body: some View {
    TabView(selection: $selectedTab) {
      AnalyticsExplorerView().tabItem { Label("Overview", systemImage: "chart.xyaxis.line") }.tag(0)
      NavigationStack { HealthSyncSettingsView() }.tabItem { Label("Account", systemImage: "person.crop.circle") }.tag(2)
      TrainingPlannerView().tabItem { Label("Training", systemImage: "calendar") }.tag(1)
    }
    .tint(RoburStyle.orange)
    .foregroundStyle(RoburStyle.ink)
    .preferredColorScheme(appearance == "dark" ? .dark : (appearance == "light" ? .light : nil))
    .sheet(isPresented: $recorder.presentationRequested) { WorkoutCaptureView() }
    .modifier(WorkoutReviewPrompts())
    .task {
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
    .onChange(of: cloud.accountHealth) { _, dashboard in
      healthKit.mergeAccountHealth(dashboard?.records ?? [])
    }
    .onChange(of: cloud.connected) { _, connected in
      if connected { Task { await cloud.syncAccount(planner: planner, journal: journal) } }
    }
    .onChange(of: planner.entries) { _, _ in cloud.captureAccountChanges(planner: planner, journal: journal) }
    .onChange(of: journal.annotations) { _, _ in cloud.captureAccountChanges(planner: planner, journal: journal) }
    .onChange(of: reviews.reviews) { _, _ in journal.synchronizeReviews() }
    .onChange(of: healthKit.dailyMetrics) { _, days in
      let defaults = UserDefaults.standard
      let request = TrainingAnalysisRequest(days: days, workouts: healthKit.analyticsWorkouts,
        annotations: journal.annotations, maxHR: defaults.object(forKey: "RoburMaxHeartRate") as? Double ?? 190,
        stepsGoal: defaults.object(forKey: "RoburStepsGoal") as? Double ?? 8000,
        exerciseGoal: defaults.object(forKey: "RoburExerciseGoal") as? Double ?? 30,
        historyStart: healthKit.analyticsHistoryStart, fitnessReference: healthKit.fitnessReference)
      notificationTask?.cancel()
      notificationTask = Task {
        guard let summary = try? await TrainingAnalysisWorker.shared.make(request), !Task.isCancelled else { return }
        await HealthNotificationManager.shared.evaluate(summary: summary, days: days, stepsGoal: request.stepsGoal)
      }
    }
    .onOpenURL { url in
      if url.host == "today" || url.host == "progress" { selectedTab = 0 }
      else if url.host == "workouts" { selectedTab = 1 }
      else if TrainingPlannerStore.shared.open(url: url) { selectedTab = 1 }
    }
    .onChange(of: scenePhase) { _, phase in
      WorkoutMotionSuggestions.shared.setForeground(phase == .active)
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
