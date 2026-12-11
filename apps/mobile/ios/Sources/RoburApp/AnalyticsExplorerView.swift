import SwiftUI
import Charts

private enum ExplorerMode: String, CaseIterable, Identifiable {
  case overlay = "Combined timeline", components = "Score contributions", relationship = "Relationships"
  var id: String { rawValue }
}
struct AnalyticsExplorerView: View {
  @EnvironmentObject private var healthKit: HealthKitClient
  @EnvironmentObject private var journal: WorkoutJournal
  @AppStorage("RoburMaxHeartRate") private var maxHR = 190.0
  @AppStorage("RoburStepsGoal") private var stepsGoal = 8_000.0
  @AppStorage("RoburExerciseGoal") private var exerciseGoal = 30.0
  @State private var mode: ExplorerMode = .overlay
  @State private var chosen: [AnalyticsMetric] = [.recovery, .trainingMinutes, .sleep, .hrv]
  @State private var showMetricLibrary = false
  @Environment(\.horizontalSizeClass) private var widthClass
  @State private var scale: AnalyticsScale = .relative
  @State private var analysis: RecoveryAnalysis?
  @State private var chartData = AnalyticsChartData()
  @State private var dataRevision = 0
  @State private var preparingCharts = false
  @State private var readingsByDate: [AnalyticsMetric: [Date: Double]] = [:]
  @State private var scoresByDate: [Date: RecoveryHistoryPoint] = [:]
  @State private var analysisTask: Task<Void, Never>?
  @State private var readings: [AnalyticsMetric: [AnalyticsReading]] = [:]
  @State private var highlights: [AnalyticsHighlight] = []
  @State private var selected: Date?
  @State private var showHighlights = true
  @State private var fitness = false
  @State private var metricA: AnalyticsMetric = .acuteLoad
  @State private var metricB: AnalyticsMetric = .recovery
  @State private var lag = 1
  private let calendar = Calendar.current
  private var lowerBound: Date { healthKit.historyRange.startDate() ?? readings.values.compactMap { $0.first?.date }.min() ?? Date() }
  private var inspectionDate: Date { calendar.startOfDay(for: min(selected ?? Date(), Date())) }
  private var rawAllowed: Bool { Set(chosen.map(\.unit)).count <= 1 }
  private var effectiveScale: AnalyticsScale { scale == .raw && !rawAllowed ? .relative : scale }
  private var grain: Calendar.Component? {
    let count = calendar.dateComponents([.day], from: lowerBound, to: Date()).day ?? 0
    return count > 1800 ? .month : count > 180 ? .weekOfYear : nil
  }
  private var plotted: [AnalyticsPlotPoint] { chartData.points }
  private var plottedScores: [AnalyticsScorePlot] { chartData.scores }
  private var pairs: [AnalyticsPair] { chartData.plottedPairs }
  private var chartKey: String {
    [String(dataRevision), chosen.map(\.rawValue).joined(separator: ","), effectiveScale.rawValue,
      healthKit.historyRange.rawValue, String(fitness), metricA.rawValue, metricB.rawValue, String(lag)].joined(separator: "|")
  }
  private var visibleHighlights: [AnalyticsHighlight] { highlights.filter { $0.end >= lowerBound } }

  var body: some View {
    NavigationStack { observedOverview }
  }
  private var observedOverview: some View {
    overviewContent
      .onChange(of: healthKit.dailyMetrics) { _, _ in recalculate() }
      .onChange(of: healthKit.analyticsWorkouts) { _, _ in recalculate() }
      .onChange(of: healthKit.fitnessReference) { _, _ in recalculate() }
      .onChange(of: journal.annotations) { _, _ in recalculate() }
      .onChange(of: chosen) { _, _ in if !rawAllowed && scale == .raw { scale = .relative } }
      .onChange(of: maxHR) { _, _ in recalculate() }
      .onChange(of: stepsGoal) { _, _ in recalculate() }
      .onChange(of: exerciseGoal) { _, _ in recalculate() }
      .onChange(of: healthKit.historyRange) { _, _ in selected = nil; recalculate() }
      .onDisappear { analysisTask?.cancel() }
      .task(id: chartKey) { await prepareCharts() }
  }
  private var overviewContent: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 16) {
        timelineCard
        trainingGuidance
        supportingReports
        if !visibleHighlights.isEmpty { highlightsList }
        NavigationLink { FitnessHistoryView(embedded: true) } label: { Label("Training timeline & individual charts", systemImage: "chart.xyaxis.line") }
        if !healthKit.authorizationRequested { HistoryPermissionView() }
      }.frame(maxWidth: RoburStyle.contentWidth).padding().frame(maxWidth: .infinity)
    }.background(RoburStyle.background)
      .navigationTitle("Progress").navigationBarTitleDisplayMode(.inline)
      .toolbar {
        NavigationLink { HealthSettingsView() } label: { Image(systemName: "slider.horizontal.3") }.accessibilityLabel("Goals, appearance and notifications")
        Button { healthKit.requestAuthorization() } label: { Image(systemName: "heart.text.square") }.accessibilityLabel("Manage Health access")
      }
      .task { if healthKit.authorizationRequested { await healthKit.refreshTodaySnapshot() }; recalculate() }
      .refreshable { await healthKit.refreshTodaySnapshot(); await healthKit.loadHistory(range: healthKit.historyRange) }
      .sheet(isPresented: $showMetricLibrary) { metricLibrary }
  }
  private var timelineCard: some View {
    VStack(alignment: .leading, spacing: 14) {
      HistoryRangePicker()
      chartPresets
      ZStack {
        chartCanvas
        if preparingCharts { ProgressView("Updating timeline…").padding(12).background(RoburStyle.surface, in: Capsule()) }
      }
      inspector
      chartProperties
    }.roburCard()
  }
  @ViewBuilder private var chartCanvas: some View {
    switch mode {
    case .overlay: overlay
    case .components: componentsChart
    case .relationship: relationship
    }
  }
  private var supportingReports: some View {
    DisclosureGroup("Reports, scores & training details") {
      HealthOverviewView(compactOnly: true)
      TrainingReportView()
    }.roburCard()
  }
  private var trainingGuidance: some View {
    VStack(alignment: .leading, spacing: 10) {
      Label("Plan your next session", systemImage: "figure.cooldown").font(.headline)
      ForEach(TrainingGuidance.suggestions(workouts: healthKit.analyticsWorkouts), id: \.self) { Text($0).font(.subheadline) }
      Text("Based on recorded training, not injury prediction. Missing data and your goals matter; use your own recovery and how you feel.").font(.caption).foregroundStyle(.secondary)
    }.roburCard()
  }
  private var presetValues: [(String, [AnalyticsMetric])] {
    [("Balanced", [.recovery, .trainingMinutes, .sleep, .hrv]),
     ("Training", [.trainingMinutes, .strengthMinutes, .appleEffort, .personalFeeling]),
     ("Recovery", [.recovery, .sleep, .hrv, .restingHR]),
     ("Health", [.steps, .cardio, .weight, .restingHR])]
  }
  private var chartPresets: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Text("Your shared timeline").font(.title3.bold())
        Spacer()
        Button { showMetricLibrary = true } label: { Label("Metrics", systemImage: "plus.circle") }.font(.subheadline)
      }
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: 8) {
          ForEach(presetValues, id: \.0) { preset in
            Button { chosen = preset.1; mode = .overlay } label: {
              Text(preset.0).font(.subheadline.weight(.medium)).padding(.horizontal, 14).padding(.vertical, 9)
                .background(chosen == preset.1 ? RoburStyle.orange : RoburStyle.background, in: Capsule())
                .foregroundStyle(chosen == preset.1 ? RoburStyle.surface : RoburStyle.ink)
            }.buttonStyle(.plain).accessibilityAddTraits(chosen == preset.1 ? .isSelected : [])
          }
        }
      }
    }
  }
  private var overlay: some View {
    let chartPoints = plotted
    let metricCounts = Dictionary(grouping: chartPoints, by: \.metric).mapValues(\.count)
    let markedPoints = chartPoints.filter { metricCounts[$0.metric, default: 0] < 60 || calendar.isDate($0.date, inSameDayAs: inspectionDate) }
    return VStack(alignment: .leading, spacing: 8) {
      if chartPoints.isEmpty {
        ContentUnavailableView("Your timeline starts here", systemImage: "chart.xyaxis.line", description: Text("Connect your account or Apple Health, then choose the metrics you want to explore."))
          .frame(height: widthClass == .regular ? 420 : 310)
      } else {
        Chart {
          if showHighlights { bands }
          ForEach(chartPoints) { point in
            LineMark(x: .value("Date", point.date), y: .value("Value", point.value), series: .value("Segment", "\(point.metric.rawValue)-\(point.segment)"))
              .foregroundStyle(by: .value("Metric", point.metric.title)).lineStyle(metricLineStyle(point.metric))
          }
          ForEach(markedPoints) { point in
            PointMark(x: .value("Date", point.date), y: .value("Value", point.value))
              .foregroundStyle(by: .value("Metric", point.metric.title)).symbolSize(24)
          }
          if let selected { RuleMark(x: .value("Selected", selected)).foregroundStyle(RoburStyle.ink.opacity(0.35)).lineStyle(StrokeStyle(dash: [4, 4])) }
        }.chartForegroundStyleScale(domain: chosen.map(\.title), range: chosen.map { MetricColors.color($0.rawValue) })
          .chartLegend(.hidden).chartYScale(domain: effectiveScale == .relative ? -5...105 : overlayDomain(chartPoints))
          .chartYAxisLabel(effectiveScale == .relative ? "Relative range" : effectiveScale == .raw ? chosen.first?.unit ?? "" : effectiveScale == .percent ? "% from baseline" : "standard deviations")
          .chartXSelection(value: $selected).frame(height: widthClass == .regular ? 440 : 330)
      }
      Text(effectiveScale == .relative ? "Each line shows its own low-to-high range in this period. Compare patterns; original values appear below. Higher does not always mean better." : effectiveScale == .raw ? "Recorded readings share the same unit. Missing observations stay empty." : "Compared with each metric’s preceding 30 days, excluding today; at least 7 recorded dates are needed.")
        .font(.caption).foregroundStyle(.secondary)
      Text("Touch and drag across the chart to inspect a day.").font(.caption).foregroundStyle(.secondary)
    }
  }
  private func metricLineStyle(_ metric: AnalyticsMetric) -> StrokeStyle {
    let index = chosen.firstIndex(of: metric) ?? 0
    let patterns: [[CGFloat]] = [[], [6, 3], [2, 3]]
    return StrokeStyle(lineWidth: 2.5, dash: patterns[index % patterns.count])
  }
  private var metricLibrary: some View {
    NavigationStack {
      List {
        Section { Text("All your analytics use this timeline. Choose up to six lines so each stays readable.").font(.subheadline).foregroundStyle(.secondary) }
        ForEach(["Recovery & fitness", "Training", "Muscle groups", "Health & activity", "Nutrition"], id: \.self) { group in
          Section(group) {
            ForEach(AnalyticsMetric.allCases.filter { $0.group == group }) { metric in
              Toggle(isOn: Binding(get: { chosen.contains(metric) }, set: { enabled in
                if enabled && chosen.count < 6 { chosen.append(metric) }
                else if !enabled { chosen.removeAll { $0 == metric } }
              })) {
                HStack {
                  Circle().fill(MetricColors.color(metric.rawValue)).frame(width: 8, height: 8)
                  VStack(alignment: .leading) {
                    Text(metric.title)
                    Text(readings[metric]?.isEmpty == false ? "\(readings[metric]?.count ?? 0) recorded days" : "No recorded data").font(.caption).foregroundStyle(.secondary)
                  }
                }
              }.disabled(!chosen.contains(metric) && chosen.count >= 6)
            }
          }
        }
      }.navigationTitle("Build your view").toolbar { Button("Done") { showMetricLibrary = false } }
    }
  }
  private var chartProperties: some View {
    DisclosureGroup("Chart settings & analysis") {
      VStack(alignment: .leading, spacing: 12) {
        Picker("View", selection: $mode) { ForEach(ExplorerMode.allCases) { Text($0.rawValue).tag($0) } }
        Picker("Comparison", selection: $scale) {
          Text("Relative range").tag(AnalyticsScale.relative)
          Text("Personal baseline").tag(AnalyticsScale.percent)
          Text("Standard deviations").tag(AnalyticsScale.zScore)
          if rawAllowed { Text("Recorded units").tag(AnalyticsScale.raw) }
        }
        Toggle("Highlight notable periods", isOn: $showHighlights)
        Text("Missing dates remain empty. Baseline comparisons need seven prior recorded days. Scoring: \(analysis?.methodologyVersion ?? RecoveryAnalysis.version).")
          .font(.caption).foregroundStyle(.secondary)
      }.padding(.top, 12)
    }.font(.subheadline)
  }
  private func overlayDomain(_ points: [AnalyticsPlotPoint]) -> ClosedRange<Double> {
    let low = min(0, points.map(\.value).min() ?? 0), high = max(1, points.map(\.value).max() ?? 1)
    let margin = (high - low) * 0.08
    return (low - margin)...(high + margin)
  }
  @ChartContentBuilder private var bands: some ChartContent {
    ForEach(visibleHighlights) { event in
      RectangleMark(xStart: .value("Start", event.start), xEnd: .value("End", calendar.date(byAdding: .day, value: 1, to: event.end) ?? event.end))
        .foregroundStyle(event.kind == .effort ? Color.orange.opacity(0.12) : RoburStyle.blue.opacity(0.09))
    }
  }
  private var componentsChart: some View {
    let titles = ["HRV", "Resting HR", "Respiratory rate", "Sleep", "Recent sleep shortfall", "Training demand", "Cardio", "Activity", "Consistency", "Strength"]
    return VStack(alignment: .leading, spacing: 12) {
      Picker("Score", selection: $fitness) { Text("Recovery").tag(false); Text("Fitness").tag(true) }.pickerStyle(.segmented)
      Chart {
        if showHighlights { bands }
        ForEach(plottedScores) { point in
          ForEach(point.parts) { part in
            BarMark(x: .value("Date", point.date, unit: grain ?? .day), y: .value("Points", part.value))
              .foregroundStyle(by: .value("Component", part.title))
          }
        }
        ForEach(plottedScores) { point in
          LineMark(x: .value("Date", point.date), y: .value("Overall", point.score)).foregroundStyle(RoburStyle.ink).lineStyle(StrokeStyle(lineWidth: 1.5))
        }
        if let selected { RuleMark(x: .value("Selected", selected)).foregroundStyle(.secondary) }
      }.chartForegroundStyleScale(domain: titles, range: titles.map { MetricColors.color($0) })
        .chartYScale(domain: 0...100).chartYAxisLabel("score points").chartXSelection(value: $selected).frame(height: 310)
      Text("\(grain == nil ? "Daily" : grain == .month ? "Monthly mean" : "Weekly mean") component contributions sum to the score, within rounding. Missing inputs change effective weights; missing overall scores are omitted. Details show the selected day's inputs. \(analysis?.methodologyVersion ?? RecoveryAnalysis.version).")
        .font(.caption).foregroundStyle(.secondary)
      ForEach((fitness ? selectedScore?.fitnessComponents : selectedScore?.recoveryComponents) ?? []) { part in
        VStack(alignment: .leading, spacing: 3) {
          HStack { Circle().fill(MetricColors.color(part.key)).frame(width: 8, height: 8); Text(part.title).fontWeight(.medium); Spacer(); Text(String(format: "%.1f pts · %.0f%%", part.contribution, part.effectiveWeight * 100)).monospacedDigit() }
          Text("\(part.current.formatted(.number.precision(.fractionLength(0...1)))) \(part.unit) · baseline \(part.baseline.map { $0.formatted(.number.precision(.fractionLength(0...1))) } ?? "—")").foregroundStyle(.secondary)
          Text(part.explanation).foregroundStyle(.secondary)
        }.font(.caption)
      }
    }
  }
  private var selectedScore: RecoveryHistoryPoint? { scoresByDate[inspectionDate] }
  private var relationship: some View {
    VStack(alignment: .leading, spacing: 12) {
      metricPicker("Metric A", selection: $metricA)
      metricPicker("Metric B", selection: $metricB)
      Picker("Compare B", selection: $lag) { Text("Same day").tag(0); Text("1 day later").tag(1); Text("3 days later").tag(3); Text("7 days later").tag(7) }
      if let r = chartData.correlation { Text("r = \(r.formatted(.number.precision(.fractionLength(2)))) · \(chartData.pairCount) paired dates").font(.headline).monospacedDigit() }
      else { Text("Correlation needs 14 paired dates with variation in both measures.").font(.caption).foregroundStyle(.secondary) }
      Chart(pairs) { pair in
        PointMark(x: .value(metricA.title, pair.x), y: .value(metricB.title, pair.y)).foregroundStyle(MetricColors.color(metricB.rawValue).opacity(0.75))
      }.chartXAxisLabel("\(metricA.title) · \(metricA.unit)").chartYAxisLabel("\(metricB.title) · \(metricB.unit)").frame(height: 310)
      Text("Pearson correlation pairs A with B \(lag == 0 ? "on the same date" : "\(lag) days later"). Only observed pairs are used. This is an association, not evidence of cause.").font(.caption).foregroundStyle(.secondary)
    }
  }
  private func metricPicker(_ title: String, selection: Binding<AnalyticsMetric>) -> some View {
    Picker(title, selection: selection) { ForEach(AnalyticsMetric.allCases) { Text($0.title).tag($0) } }
  }
  private var inspector: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Text(selected == nil ? "Latest day" : "Selected day").font(.caption).foregroundStyle(.secondary)
        Spacer()
        DatePicker("Inspect date", selection: Binding(get: { inspectionDate }, set: { selected = $0 }), in: ...Date(), displayedComponents: .date).labelsHidden()
      }
      LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), alignment: .leading)], alignment: .leading, spacing: 16) {
        ForEach(chosen) { metric in
          let reading = readingsByDate[metric]?[inspectionDate]
          VStack(alignment: .leading, spacing: 3) {
            Label { Text(metric.title) } icon: { Circle().fill(MetricColors.color(metric.rawValue)).frame(width: 7, height: 7) }.font(.caption).foregroundStyle(.secondary)
            Text(reading.map { "\($0.formatted(.number.precision(.fractionLength(0...1)))) \(metric.unit)" } ?? "—").font(.headline).monospacedDigit()
          }
        }
      }
      ForEach(visibleHighlights.filter { $0.start <= inspectionDate && $0.end >= inspectionDate }) { event in
        Text("\(event.title): \(event.detail)").font(.caption).foregroundStyle(.secondary)
      }
      let sessions = healthKit.analyticsWorkouts.filter { calendar.isDate($0.start, inSameDayAs: inspectionDate) }
      if !sessions.isEmpty {
        DisclosureGroup("\(sessions.count) workout\(sessions.count == 1 ? "" : "s") on this day") {
          ForEach(sessions) { workout in
            VStack(alignment: .leading, spacing: 4) {
              Label(workout.title, systemImage: workout.symbol).font(.subheadline.weight(.medium))
              Text("\(Int(workout.minutes)) min · Apple effort \(workout.appleEffort.map { String(format: "%.1f", $0) } ?? "—")/10").font(.caption)
              if let review = journal.annotations[workout.id], !review.muscles.isEmpty {
                Text(MuscleGroup.allCases.filter { review.muscles.contains($0) }.map(\.rawValue).joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
              }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 6)
          }
        }.font(.subheadline)
      }
    }.padding(.vertical, 8)
  }
  private var highlightsList: some View {
    DisclosureGroup("\(visibleHighlights.count) notable periods") {
      ForEach(Array(visibleHighlights.prefix(100))) { event in
        Button { selected = event.start } label: {
          VStack(alignment: .leading, spacing: 4) {
            Label(event.title, systemImage: event.kind == .effort ? "flag" : "waveform.path.ecg").font(.subheadline)
            Text(event.start, format: .dateTime.day().month().year()).font(.caption)
            Text(event.detail).font(.caption).foregroundStyle(.secondary)
          }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 6)
        }.buttonStyle(.plain)
      }
      Text("Descriptive patterns, not diagnoses or injury predictions.").font(.caption).foregroundStyle(.secondary)
    }.roburCard()
  }
  private func prepareCharts() async {
    preparingCharts = true
    let result = try? await TrainingAnalysisWorker.shared.charts(series: readings, history: analysis?.history ?? [],
      metrics: chosen, scale: effectiveScale, start: lowerBound, grain: grain, fitness: fitness, x: metricA, y: metricB, lag: lag)
    guard !Task.isCancelled else { return }
    if let result { chartData = result }
    preparingCharts = false
  }
  private func recalculate() {
    analysisTask?.cancel()
    let request = TrainingAnalysisRequest(days: healthKit.dailyMetrics, workouts: healthKit.analyticsWorkouts,
      annotations: journal.annotations, maxHR: maxHR, stepsGoal: stepsGoal, exerciseGoal: exerciseGoal,
      historyStart: healthKit.analyticsHistoryStart, fitnessReference: healthKit.fitnessReference)
    analysisTask = Task {
      try? await Task.sleep(for: .milliseconds(120))
      guard !Task.isCancelled, let result = try? await TrainingAnalysisWorker.shared.analytics(request), !Task.isCancelled else { return }
      analysis = result.analysis; readings = result.readings; highlights = result.highlights
      readingsByDate = result.readingsByDate; scoresByDate = result.scoresByDate
      dataRevision += 1
    }
  }
}
