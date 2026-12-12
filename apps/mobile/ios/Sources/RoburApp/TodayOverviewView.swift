import SwiftUI

private enum AnalysisPanel: String, CaseIterable, Identifiable {
  case signals = "Signals", nutrition = "Food", muscles = "Muscles", sessions = "Sessions", map = "Map"
  var id: String { rawValue }
}

/// A fixed workspace: chart and filters stay visible while only its inspector
/// scrolls. Historical calculations and geometry are prepared away from the UI.
@MainActor
struct TodayOverviewView: View {
  @EnvironmentObject private var health: HealthKitClient
  @ObservedObject private var cloud = CloudHealthSync.shared
  @EnvironmentObject private var journal: WorkoutJournal
  @AppStorage("RoburMaxHeartRate") private var maxHR = 190.0
  @AppStorage("RoburStepsGoal") private var stepsGoal = 8000.0
  @AppStorage("RoburExerciseGoal") private var exerciseGoal = 30.0
  @AppStorage("RoburRequestedInspector") private var requestedInspector = ""
  @StateObject private var recovery = HomeRecoveryMonitor.shared
  @State private var overview: WidgetHealthSummary?
  @State private var analysis: RecoveryAnalysis?
  @State private var readings: [AnalyticsMetric: [AnalyticsReading]] = [:]
  @State private var signals: [AnalyticsSignal] = []
  @State private var workouts: [WorkoutRecord] = []
  @State private var highlights: [AnalyticsHighlight] = []
  @State private var chartData = AnalyticsChartData()
  @State private var dataRevision = 0
  @State private var selected: Date?
  @State private var chosen: [AnalyticsMetric] = [.recovery, .fitness, .sleep, .hrv]
  @State private var scale: AnalyticsScale = .percent
  @State private var panel: AnalysisPanel = .signals
  @State private var musclePeriod: MuscleHeatmapPeriod = .month
  @State private var selectedMuscle: MuscleGroup?
  @State private var draft: PlanEntry?
  @State private var detail: WorkoutRecord?
  @State private var updating = false
  @State private var calculationID = UUID()
  @State private var initialCacheRead = false
  private let previewRoutes: [String: WorkoutRouteTrack]
  init(muscles: Bool = false, map: Bool = false, previewRoutes: [String: WorkoutRouteTrack] = [:]) {
    self.previewRoutes = previewRoutes
    _panel = State(initialValue: map ? .map : muscles ? .muscles : .signals)
  }
  private var request: TrainingAnalysisRequest {
    TrainingAnalysisRequest(days: health.dailyMetrics, workouts: health.analyticsWorkouts,
      annotations: journal.annotations, maxHR: maxHR, stepsGoal: stepsGoal,
      exerciseGoal: exerciseGoal, historyStart: health.analyticsHistoryStart, fitnessReference: health.fitnessReference)
  }
  private var start: Date { health.historyRange.startDate() ?? readings.values.compactMap { $0.first?.date }.min() ?? Date() }
  private var plotKey: String { "\(dataRevision)|\(chosen.map(\.rawValue).joined(separator: ","))|\(scale.rawValue)|\(health.historyRange.rawValue)" }

  var body: some View { NavigationStack { presentedWorkspace } }
  private var presentedWorkspace: some View {
    observedWorkspace
      .sheet(item: $draft) { TrainingPlanEditor(entry: $0, store: .shared, isNew: true) }
      .sheet(item: $detail) { WorkoutDetailView(workout: $0) }
  }
  private var observedWorkspace: some View {
    workspace
      .task { await restoreOverview(); if health.authorizationRequested && !recovery.paused { await health.refreshTodaySnapshot() } }
      .task(id: request) { if initialCacheRead && !recovery.paused { await updateData() } }
      .task(id: plotKey) { await prepareChart() }
      .onChange(of: panel) { _, value in if value == .nutrition { chosen = [.dietaryEnergy, .protein, .carbohydrates, .fat] } }
      .onChange(of: health.historyRange) { _, _ in selected = nil; Task { await updateData() } }
      .onChange(of: requestedInspector, initial: true) { _, value in
        if let target = AnalysisPanel(rawValue: value) { panel = target; requestedInspector = "" }
      }
      .onChange(of: cloud.accountID) { _, _ in overview = nil; readings = [:]; signals = [] }
  }
  private var workspace: some View {
    GeometryReader { geometry in
      VStack(spacing: 8) {
        statusStrip
        rangeControls
        metricTags
        if recovery.paused {
          HStack {
            Text("Previous refresh interrupted · saved trends").font(.caption2)
            Spacer()
            Button("Resume") { recovery.resume(); Task { await health.retryInterruptedHealthImport(); await updateData() } }.font(.caption.weight(.semibold))
          }.padding(7).background(RoburStyle.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
        }
        if geometry.size.width >= 850 || (geometry.size.width >= 650 && geometry.size.height < 450) { wideWorkspace }
        else { narrowWorkspace(height: geometry.size.height) }
      }.padding(.horizontal, 12).padding(.vertical, 8)
    }.background(RoburStyle.background)
      .navigationTitle("Overview").navigationBarTitleDisplayMode(.inline)
      .toolbar { workspaceToolbar }
  }
  @ToolbarContentBuilder private var workspaceToolbar: some ToolbarContent {
    ToolbarItemGroup(placement: .topBarTrailing) {
      NavigationLink { AnalyticsExplorerView() } label: { Image(systemName: "chart.xyaxis.line") }.accessibilityLabel("Advanced comparison and reports")
      Menu {
        Button("Refresh Health", systemImage: "arrow.clockwise") { Task { await refresh() } }
        Button("Manage Health access", systemImage: "heart.text.square") { health.requestAuthorization() }
        NavigationLink { HealthSettingsView() } label: { Label("Settings", systemImage: "slider.horizontal.3") }
      } label: { Image(systemName: "ellipsis.circle") }.accessibilityLabel("Data and display actions")
    }
  }
  private var statusStrip: some View {
    HStack(spacing: 6) {
      Circle().fill(health.isLoadingHistory || updating ? RoburStyle.orange : RoburStyle.green).frame(width: 6, height: 6)
      Text(health.isLoadingHistory || updating ? "UPDATING" : "ROBUR / ANALYTICS").font(.caption2.monospaced().weight(.semibold))
      Spacer()
      if let score = overview?.recovery { Text("REC \(score)").foregroundStyle(RoburStyle.orange) }
      if let score = overview?.fitness { Text("FIT \(score)").foregroundStyle(RoburStyle.green) }
      if health.historyError != nil || health.lastError != nil {
        Button("RETRY") { Task { await refresh() } }.font(.caption2.monospaced())
      } else if health.cachedHistoryDate != nil { Text("CACHED").foregroundStyle(.secondary) }
    }.font(.caption2.monospaced()).lineLimit(1)
  }
  private var rangeControls: some View {
    HStack(spacing: 8) {
      Picker("Period", selection: Binding(get: { health.historyRange }, set: { value in Task { await health.loadHistory(range: value) } })) {
        ForEach(HistoryRange.allCases) { Text($0.rawValue).tag($0) }
      }.pickerStyle(.segmented)
      Menu {
        Picker("Scale", selection: $scale) {
          Text("Range 0–100").tag(AnalyticsScale.relative)
          Text("Change from baseline %").tag(AnalyticsScale.percent)
          Text("Standard deviations").tag(AnalyticsScale.zScore)
        }
      } label: { Image(systemName: "slider.horizontal.3").frame(width: 28, height: 30) }.accessibilityLabel("Chart scale")
    }
  }
  private var metricTags: some View {
    VStack(alignment: .leading, spacing: 5) {
      HStack {
        Text("YOUR RECORDED 30-DAY BASELINE").font(.system(size: 9, design: .monospaced)).foregroundStyle(.secondary)
        Spacer()
        Menu {
          ForEach(AnalyticsMetric.allCases.filter { !chosen.contains($0) }) { metric in
            Button(metric.title) { chosen.append(metric) }.disabled(chosen.count >= 6)
          }
        } label: { Label("Signals", systemImage: "plus.circle").font(.caption2) }.accessibilityLabel("Add metric overlay")
      }
      LazyVGrid(columns: [GridItem(.adaptive(minimum: 155), spacing: 6)], spacing: 6) {
        ForEach(chosen) { metric in overviewTile(metric) }
      }
    }
  }
  private func overviewTile(_ metric: AnalyticsMetric) -> some View {
    let signal = inspectedSignal(metric)
    let display = signal.map { "\($0.value.formatted(.number.precision(.fractionLength(0...1)))) \(metric.unit)" } ?? "— \(metric.unit)"
    let values = Array((readings[metric] ?? []).suffix(28)).map { WidgetTrendPoint(date: $0.date, value: $0.value) }
    return VStack(alignment: .leading, spacing: 3) {
      HStack(spacing: 4) {
        Circle().fill(MetricColors.color(metric.rawValue)).frame(width: 5, height: 5)
        Text(metric.title).font(.system(size: 10, weight: .medium)).lineLimit(1)
        Spacer(minLength: 0)
        if chosen.count > 1 { Button { chosen.removeAll { $0 == metric } } label: { Image(systemName: "xmark").font(.system(size: 9)).frame(width: 20, height: 20) }.buttonStyle(.plain).accessibilityLabel("Remove \(metric.title)") }
      }
      HStack(spacing: 5) {
        Text(display).font(.system(size: 16, weight: .semibold, design: .monospaced)).lineLimit(1).minimumScaleFactor(0.7)
        Spacer(minLength: 0)
        NutritionSparkline(points: values, start: Calendar.current.date(byAdding: .day, value: -27, to: Calendar.current.startOfDay(for: Date()))!, end: Date(), color: MetricColors.color(metric.rawValue)).frame(width: 44, height: 18)
      }
      HStack(spacing: 3) {
        Text(signal?.baselineDescription ?? "Baseline needs 7 prior dates").font(.system(size: 9, design: .monospaced)).lineLimit(1)
        Spacer(minLength: 0)
        if let signal { Text(signal.date, format: .dateTime.day().month(.abbreviated)).font(.system(size: 8)).foregroundStyle(.secondary) }
      }
    }.padding(7).background(RoburStyle.surface, in: RoundedRectangle(cornerRadius: 7))
      .accessibilityElement(children: .contain)
  }
  private var wideWorkspace: some View {
    HStack(alignment: .top, spacing: 10) {
      VStack(spacing: 8) { timeline; chartFootnote; eventStrip }.frame(maxWidth: .infinity, maxHeight: .infinity)
      VStack(spacing: 8) { panelPicker; inspector }.frame(width: 330)
    }
  }
  private func narrowWorkspace(height: CGFloat) -> some View {
    VStack(spacing: 7) {
      timeline.frame(height: max(135, min(225, height * 0.29)))
      chartFootnote
      panelPicker
      inspector.frame(maxHeight: .infinity)
    }
  }
  private var timeline: some View {
    ZStack {
      HomeTrendChart(plot: HomePlotGeometry(points: chartData.points, scale: scale, start: start, end: Date()), metrics: chosen, selected: $selected)
      if chartData.points.isEmpty {
        VStack(spacing: 7) {
          Text(updating || health.isLoadingHistory ? "Updating saved trends…" : scale == .percent ? "Building your personal baseline" : "Choose recorded signals").font(.subheadline)
          if scale == .percent { Button("Show recorded range") { scale = .relative }.font(.caption).buttonStyle(.bordered) }
          if !health.authorizationRequested { Button("Connect Health") { health.requestAuthorization() }.buttonStyle(.bordered) }
          if health.healthRecoveryRequired && !recovery.paused { Button("Retry Health import") { Task { await health.retryInterruptedHealthImport() } } }
        }.padding(10).background(RoburStyle.surface, in: RoundedRectangle(cornerRadius: 8))
      }
    }.padding(8).background(RoburStyle.surface, in: RoundedRectangle(cornerRadius: 8))
  }
  private var chartFootnote: some View {
    HStack(alignment: .top, spacing: 6) {
      Text(selected.map { $0.formatted(date: .abbreviated, time: .omitted) } ?? "LATEST")
        .font(.caption2.monospaced().weight(.semibold))
      Spacer()
      Text(scale == .relative ? "Each signal’s range 0–100 · raw values above" : scale == .percent ? "0 = your prior 30d baseline · ≥7 observations" : "σ vs prior 30d · gaps stay empty")
        .font(.system(size: 9)).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
    }
  }
  private var panelPicker: some View {
    Picker("Inspector", selection: $panel) { ForEach(AnalysisPanel.allCases) { item in
      if item == .nutrition { Image(systemName: "fork.knife").accessibilityLabel("Nutrition").tag(item) }
      else { Text(item.rawValue).tag(item) }
    } }.pickerStyle(.segmented)
  }
  @ViewBuilder private var inspector: some View {
    switch panel {
    case .nutrition: ScrollView { NutritionTrendsView(trends: NutritionAnalytics.trends(days: health.dailyMetrics), compact: true).padding(8) }
    case .signals: signalInspector
    case .muscles: muscleInspector
    case .sessions: sessionInspector
    case .map: mapInspector
    }
  }
  private var signalInspector: some View {
    ScrollView {
      LazyVStack(spacing: 0) {
        signalTableHeader
        ForEach(signals) { signal in signalRow(signal) }
        eventStrip
        if let error = health.historyError ?? health.lastError { Text(error).font(.caption).foregroundStyle(.secondary).padding(8) }
      }
    }.background(RoburStyle.surface, in: RoundedRectangle(cornerRadius: 8))
  }
  private var signalTableHeader: some View {
    HStack { Text("SIGNAL / DATE"); Spacer(); Text("LATEST"); Text("Δ BASELINE").frame(width: 76, alignment: .trailing) }
      .font(.system(size: 9, design: .monospaced)).foregroundStyle(.secondary).padding(8)
  }
  private func signalRow(_ signal: AnalyticsSignal) -> some View {
    Button { toggle(signal.metric) } label: {
      HStack(spacing: 6) {
        Circle().fill(chosen.contains(signal.metric) ? MetricColors.color(signal.metric.rawValue) : RoburStyle.ink.opacity(0.15)).frame(width: 5, height: 5)
        VStack(alignment: .leading, spacing: 2) {
          Text(signal.metric.title).font(.system(size: 11, weight: .medium))
          Text(signal.date, format: .dateTime.day().month(.abbreviated)).font(.system(size: 9)).foregroundStyle(.secondary)
        }
        Spacer(minLength: 2)
        Text("\(signal.value.formatted(.number.precision(.fractionLength(0...1)))) \(signal.metric.unit)")
          .font(.system(size: 11, design: .monospaced))
        VStack(alignment: .trailing, spacing: 2) {
          Text(signal.deltaPercent.map { String(format: "%+.1f%%", $0) } ?? "—")
            .foregroundStyle(deltaColor(signal.deltaPercent))
          Text(signal.variationPercent.map { String(format: "CV %.1f%%", $0) } ?? "\(signal.observations) obs")
            .font(.system(size: 8, design: .monospaced)).foregroundStyle(.secondary)
        }.font(.system(size: 10, design: .monospaced)).frame(width: 70, alignment: .trailing)
      }.padding(.horizontal, 8).padding(.vertical, 7)
        .background(chosen.contains(signal.metric) ? RoburStyle.orange.opacity(0.05) : Color.clear)
    }.buttonStyle(.plain).accessibilityLabel("\(signal.metric.title), \(signal.value) \(signal.metric.unit), \(signal.observations) baseline observations. Toggle overlay")
      .overlay(alignment: .bottom) { Divider().opacity(0.4) }
  }
  private var muscleInspector: some View {
    VStack(spacing: 6) {
      if let projection = overview?.muscleTraining {
        Picker("Muscle period", selection: $musclePeriod) {
          Text("7d").tag(MuscleHeatmapPeriod.week)
          Text("28d").tag(MuscleHeatmapPeriod.month)
        }.pickerStyle(.segmented)
        MuscleBodyMap(coverage: projection.exposure, selected: selectedMuscle, onSelect: { selectedMuscle = $0 }, compact: true, period: musclePeriod)
          .frame(maxHeight: .infinity)
        if let group = selectedMuscle {
          Button { draft = TrainingPlanSeed.make(muscle: group) } label: { Label("Plan \(group.latinName)", systemImage: "plus.circle") }
            .font(.caption).buttonStyle(.bordered)
        }
        Text("\(projection.coverageText) · associated session minutes, not activation time").font(.system(size: 9)).foregroundStyle(.secondary)
      } else { Text("Add muscle tags to workout reviews to build the heatmap.").font(.caption).foregroundStyle(.secondary) }
    }.padding(8).background(RoburStyle.surface, in: RoundedRectangle(cornerRadius: 8))
  }
  private var sessionInspector: some View {
    ScrollView {
      LazyVStack(spacing: 0) {
        ForEach(workouts) { workout in
          Button { detail = workout } label: { sessionRow(workout) }.buttonStyle(.plain)
        }
        if workouts.isEmpty { Text("No recorded sessions in this period").font(.caption).foregroundStyle(.secondary).padding() }
      }
    }.background(RoburStyle.surface, in: RoundedRectangle(cornerRadius: 8))
  }
  private func sessionRow(_ workout: WorkoutRecord) -> some View {
    HStack(spacing: 8) {
      Image(systemName: workout.symbol).foregroundStyle(MetricColors.training(workout.activityType.category)).frame(width: 18)
      VStack(alignment: .leading, spacing: 3) {
        Text(workout.title).font(.system(size: 12, weight: .medium))
        Text(workout.start, format: .dateTime.day().month(.abbreviated)).font(.system(size: 9)).foregroundStyle(.secondary)
      }
      Spacer()
      Text("\(Int(workout.minutes))m").font(.caption.monospaced())
      if let effort = workout.appleEffort { Text(String(format: "E %.1f", effort)).font(.system(size: 10, design: .monospaced)).foregroundStyle(RoburStyle.orange) }
    }.padding(9).overlay(alignment: .bottom) { Divider().opacity(0.4) }
  }
  private var mapInspector: some View {
    VStack(spacing: 4) {
      if let selected {
        HStack {
          Text(selected, format: .dateTime.day().month()).font(.caption2.monospaced())
          Spacer()
          Button("Full range", systemImage: "xmark.circle") { self.selected = nil }.font(.caption2)
        }.padding(.horizontal, 6)
      }
      TrainingMapOverview(workouts: workouts.filter { selected == nil || Calendar.current.isDate($0.start, inSameDayAs: selected!) }, embedded: true, onSelectDate: { selected = $0 }, previewTracks: previewRoutes)
    }
  }
  private var eventStrip: some View {
    VStack(alignment: .leading, spacing: 5) {
      if let analysis {
        Text("COVERAGE \(Int((analysis.coverage * 100).rounded()))% · BASELINE \(analysis.baselineDays)d · \(analysis.methodologyVersion)")
          .font(.system(size: 9, design: .monospaced)).foregroundStyle(.secondary)
      }
      ForEach(Array(highlights.suffix(3))) { item in
        HStack(spacing: 5) { Text(item.title).font(.system(size: 10, weight: .medium)); Text(item.start, format: .dateTime.day().month()).font(.system(size: 9)).foregroundStyle(.secondary) }
      }
      Text("Changes describe observations, not good/bad outcomes. Unrated or untagged sessions remain unknown.").font(.system(size: 9)).foregroundStyle(.secondary)
    }.frame(maxWidth: .infinity, alignment: .leading).padding(8)
  }
  private func deltaColor(_ value: Double?) -> Color { guard let value else { return .secondary }; return value >= 0 ? RoburStyle.orange : RoburStyle.green }
  private func toggle(_ metric: AnalyticsMetric) { if chosen.contains(metric) { if chosen.count > 1 { chosen.removeAll { $0 == metric } } } else if chosen.count < 6 { chosen.append(metric) } }
  private func inspectedSignal(_ metric: AnalyticsMetric) -> AnalyticsSignal? {
    if let selected { return AnalyticsSignalProjection.reading(metric: metric, sorted: readings[metric] ?? [], at: selected, exactDay: true) }
    return signals.first { $0.metric == metric }
  }
  private func restoreOverview() async {
    let owner = cloud.accountID
    let saved = await WidgetOverviewStore.shared.read()
    if overview == nil && owner == cloud.accountID {
      overview = saved
      if let saved {
        readings = HomeSavedProjection.series(saved)
        signals = AnalyticsSignalProjection.make(series: readings)
        chartData.points = chosen.flatMap { metric in MetricAnalytics.compare(readings[metric] ?? [], scale: scale).map {
          AnalyticsPlotPoint(metric: metric, date: $0.date, value: $0.value, segment: 0)
        } }
      }
    }
    initialCacheRead = true
    if !recovery.paused { await updateData() }
  }
  private func updateData() async {
    guard !recovery.paused else { return }
    do { try await Task.sleep(for: .milliseconds(150)); try Task.checkCancellation() } catch { return }
    let captured = request
    let ticket = recovery.begin("home analysis")
    defer { recovery.finish(ticket) }
    if captured.days.isEmpty && captured.workouts.isEmpty && overview?.hasData == true && health.healthHistoryRevision == nil { return }
    let id = UUID(); calculationID = id; updating = true
    defer { if calculationID == id { updating = false } }
    guard let result = try? await TrainingAnalysisWorker.shared.analytics(captured), !Task.isCancelled,
      let projection = try? await TodayProjectionWorker.shared.make(captured), !Task.isCancelled,
      captured == request, calculationID == id else { return }
    analysis = result.analysis; readings = result.readings; overview = projection.overview
    highlights = result.highlights; signals = projection.signals
    workouts = captured.workouts.filter { $0.start >= start && $0.end <= Date() && $0.end >= $0.start && $0.minutes.isFinite && $0.minutes > 0 }.sorted { $0.start > $1.start }
    dataRevision += 1
  }
  private func prepareChart() async {
    guard !recovery.paused else { return }
    guard !readings.isEmpty else { return }
    let ticket = recovery.begin("home trend preparation")
    defer { recovery.finish(ticket) }
    let key = plotKey
    let days = Calendar.current.dateComponents([.day], from: start, to: Date()).day ?? 0
    let grain: Calendar.Component = days > 1800 ? .month : days > 180 ? .weekOfYear : .day
    guard let result = try? await TrainingAnalysisWorker.shared.charts(series: readings, history: analysis?.history ?? [],
      metrics: chosen, scale: scale, start: start, grain: grain, fitness: false, x: .acuteLoad, y: .recovery, lag: 0, includeReports: false), !Task.isCancelled, key == plotKey else { return }
    chartData = result
  }
  private func refresh() async { await health.refreshTodaySnapshot(); await health.loadHistory(range: health.historyRange) }
}

struct AnalyticsSignal: Identifiable, Sendable {
  var id: String { metric.rawValue }
  let metric: AnalyticsMetric
  let date: Date
  let value: Double
  let deltaPercent: Double?
  let observations: Int
  let variationPercent: Double?
  let baseline: Double?
  var baselineDescription: String {
    guard observations >= 7, let baseline, baseline.isFinite else { return "\(observations)/7 baseline dates" }
    let difference = value - baseline
    guard difference.isFinite else { return "No comparison available" }
    let unit = metric.unit == "/100" ? "pts" : metric.unit
    return String(format: "%+.1f", difference) + " " + unit + " vs 30d"
  }
}
enum AnalyticsSignalProjection {
  static func make(series: [AnalyticsMetric: [AnalyticsReading]], now: Date = Date()) -> [AnalyticsSignal] {
    AnalyticsMetric.allCases.compactMap { metric in
      let values = (series[metric] ?? []).filter { $0.date <= now && $0.value.isFinite && abs($0.value) <= 1e12 }.sorted { $0.date < $1.date }
      return reading(metric: metric, sorted: values, at: now)
    }
  }
  /// Binary lookup plus at most one month of observations, independent of history length.
  static func reading(metric: AnalyticsMetric, sorted values: [AnalyticsReading], at date: Date, exactDay: Bool = false,
      calendar: Calendar = .current) -> AnalyticsSignal? {
    let target = calendar.startOfDay(for: date)
    let nextDay = calendar.date(byAdding: .day, value: 1, to: target) ?? target.addingTimeInterval(86400)
    var low = 0, high = values.count
    while low < high {
      let middle = (low + high) / 2
      if values[middle].date < nextDay { low = middle + 1 } else { high = middle }
    }
    guard low > 0 else { return nil }
    let index = low - 1, latest = values[index]
    guard latest.value.isFinite, abs(latest.value) <= 1e12,
      !exactDay || calendar.isDate(latest.date, inSameDayAs: date) else { return nil }
    let latestDay = calendar.startOfDay(for: latest.date)
    let lower = calendar.date(byAdding: .day, value: -30, to: latestDay) ?? latest.date
    var baseline: [Double] = [], cursor = index - 1, seen = Set<Date>()
    while cursor >= 0 && values[cursor].date >= lower {
      let point = values[cursor], day = calendar.startOfDay(for: point.date)
      if day < latestDay, point.value.isFinite, abs(point.value) <= 1e12, seen.insert(day).inserted { baseline.append(point.value) }
      cursor -= 1
    }
    let mean = baseline.isEmpty ? 0 : baseline.reduce(0, +) / Double(baseline.count)
    let variance = baseline.isEmpty ? 0 : baseline.reduce(0) { $0 + pow($1 - mean, 2) } / Double(baseline.count)
    let cv = baseline.count >= 7 && abs(mean) > 0 ? sqrt(variance) / abs(mean) * 100 : nil
    let delta = baseline.count >= 7 && mean != 0 ? (latest.value / mean - 1) * 100 : nil
    return AnalyticsSignal(metric: metric, date: latest.date, value: latest.value,
      deltaPercent: delta.flatMap { $0.isFinite ? $0 : nil }, observations: baseline.count,
      variationPercent: cv.flatMap { $0.isFinite ? $0 : nil }, baseline: baseline.count >= 7 ? mean : nil)
  }
}

struct TodayProjection: Sendable {
  let insights: InsightsSummary
  let overview: WidgetHealthSummary
  let guidance: [String]
  let signals: [AnalyticsSignal]
}
actor TodayProjectionWorker {
  static let shared = TodayProjectionWorker()
  func make(_ request: TrainingAnalysisRequest, now: Date = Date()) async throws -> TodayProjection {
    let insights = try await TrainingAnalysisWorker.shared.make(request, now: now)
    let analytics = try await TrainingAnalysisWorker.shared.analytics(request, now: now)
    try Task.checkCancellation()
    return TodayProjection(insights: insights, overview: WidgetHealthSummary.make(days: request.days, workouts: request.workouts,
      annotations: request.annotations, analysis: insights.recoveryAnalysis, now: now), guidance: TrainingGuidance.suggestions(workouts: request.workouts, now: now), signals: AnalyticsSignalProjection.make(series: analytics.readings, now: now))
  }
}

enum HomeSavedProjection {
  static func series(_ summary: WidgetHealthSummary) -> [AnalyticsMetric: [AnalyticsReading]] {
    var result: [AnalyticsMetric: [AnalyticsReading]] = [:]
    for trend in summary.signalTrends {
      let metric = trend.signal == .training ? AnalyticsMetric.trainingMinutes : AnalyticsMetric(rawValue: trend.signal.rawValue)
      guard let metric else { continue }
      result[metric] = trend.points.filter { $0.value.isFinite && abs($0.value) <= 1e12 }.sorted { $0.date < $1.date }.map { .init(date: $0.date, value: $0.value) }
    }
    return result
  }
}
