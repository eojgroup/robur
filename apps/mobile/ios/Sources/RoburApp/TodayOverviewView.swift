import Charts
import SwiftUI

/// Overview uses a bounded, shared projection; Health queries and historical
/// scoring never run in a view builder. Existing data stays visible on refresh.
@MainActor
struct TodayOverviewView: View {
  @EnvironmentObject private var health: HealthKitClient
  @EnvironmentObject private var journal: WorkoutJournal
  @ObservedObject private var cloud = CloudHealthSync.shared
  @AppStorage("RoburMaxHeartRate") private var maxHR = 190.0
  @AppStorage("RoburStepsGoal") private var stepsGoal = 8000.0
  @AppStorage("RoburExerciseGoal") private var exerciseGoal = 30.0
  @State private var overview: WidgetHealthSummary?
  @State private var insights: InsightsSummary?
  @State private var guidance: [String] = []
  @State private var draft: PlanEntry?
  @State private var updating = false
  @State private var initialOverviewRead = false
  private var request: TrainingAnalysisRequest {
    TrainingAnalysisRequest(days: health.dailyMetrics, workouts: health.analyticsWorkouts,
      annotations: journal.annotations, maxHR: maxHR, stepsGoal: stepsGoal,
      exerciseGoal: exerciseGoal, historyStart: health.analyticsHistoryStart,
      fitnessReference: health.fitnessReference)
  }

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: 18) {
          statusHeader
          if !health.authorizationRequested && !(overview?.hasData ?? false) { HistoryPermissionView() }
          importStatus
          AdaptiveCardLayout { recoveryCard; fitnessCard }
          AdaptiveCardLayout { fitnessTrendCard; trainingSpectrum }
          muscleCard
          nextSteps
          healthSignals
          NavigationLink {
            ScrollView { HealthOverviewView().padding() }.background(RoburStyle.background)
          } label: { Label("Explore scores, baselines & reports", systemImage: "waveform.path.ecg") }
          Text("Robur scores describe recorded wellness and training patterns. Measurement dates and coverage matter; a score is not a diagnosis or a prediction of injury.")
            .font(.caption).foregroundStyle(.secondary)
        }.frame(maxWidth: RoburStyle.contentWidth).padding().frame(maxWidth: .infinity)
      }
      .background(RoburStyle.background)
      .navigationTitle("Today").navigationBarTitleDisplayMode(.inline)
      .toolbar {
        NavigationLink { HealthSettingsView() } label: { Image(systemName: "slider.horizontal.3") }
          .accessibilityLabel("Goals, appearance and notifications")
      }
      .task {
        let cached = await WidgetOverviewStore.shared.read()
        if overview == nil { overview = cached }
        initialOverviewRead = true
        await updateOverview()
        if health.authorizationRequested { await health.refreshTodaySnapshot() }
      }
      .task(id: request) { if initialOverviewRead { await updateOverview() } }
      .onChange(of: cloud.accountHealth) { previous, current in
        if previous != nil && current == nil { overview = nil; insights = nil }
      }
      .onChange(of: cloud.connected) { _, connected in
        if !connected { overview = nil; insights = nil; guidance = [] }
      }
      .onChange(of: cloud.accountID) { _, _ in overview = nil; insights = nil; guidance = [] }
      .refreshable {
        await health.refreshTodaySnapshot()
        await health.loadHistory(range: health.historyRange)
      }
      .sheet(item: $draft) { entry in
        TrainingPlanEditor(entry: entry, store: .shared, isNew: true)
      }
    }
  }

  private var statusHeader: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text("ROBUR / HUMAN PERFORMANCE").font(.caption.monospaced().weight(.semibold)).tracking(2).foregroundStyle(RoburStyle.orange)
      Text("Your body, in perspective.").font(.largeTitle.bold())
      HStack(spacing: 6) {
        Circle().fill(health.isLoadingHistory ? RoburStyle.orange : RoburStyle.green).frame(width: 7, height: 7)
        if health.isLoadingHistory || updating { Text("Updating · saved data stays available") }
        else if let through = overview?.sourceThrough { Text("Latest observation · \(through.formatted(date: .abbreviated, time: .omitted))") }
        else { Text("Connect Health to build your personal overview") }
      }.font(.caption).foregroundStyle(.secondary)
      if let saved = health.cachedHistoryDate {
        Text("Device cache · \(saved.formatted(date: .abbreviated, time: .shortened))").font(.caption2).foregroundStyle(.secondary)
      }
      if let saved = cloud.accountHealthCachedAt {
        Text("Account cache · \(saved.formatted(date: .abbreviated, time: .shortened)) · waiting for sync")
          .font(.caption2).foregroundStyle(.secondary)
      }
    }
  }

  @ViewBuilder private var importStatus: some View {
    if health.healthRecoveryRequired || health.historyError != nil || health.lastError != nil {
      VStack(alignment: .leading, spacing: 10) {
        Label("Health connection needs attention", systemImage: "heart.text.square").font(.headline)
        Text(health.historyError ?? health.lastError ?? "A previous import was interrupted. Your saved data is still available.")
          .font(.subheadline).foregroundStyle(.secondary)
        Button("Retry Health loading") {
          Task {
            if health.healthRecoveryRequired { await health.retryInterruptedHealthImport() }
            else { await health.refreshTodaySnapshot(); await health.loadHistory(range: health.historyRange) }
          }
        }.buttonStyle(.bordered).disabled(health.isLoadingHistory)
      }.roburCard()
    }
  }

  private var recoveryCard: some View {
    OverviewScoreCard(title: "Recovery", symbol: "waveform.path.ecg", value: overview?.recovery,
      points: overview?.recoveryTrend ?? [], color: RoburStyle.orange,
      subtitle: insights?.recoveryAnalysis.confidence ?? "Building your baseline",
      detail: insights.map { "\(Int(($0.recoveryAnalysis.coverage * 100).rounded()))% signal coverage · \($0.recoveryAnalysis.baselineDays) baseline days" }
        ?? "Sleep, autonomic signals and recorded load")
  }
  private var fitnessCard: some View {
    OverviewScoreCard(title: "Fitness", symbol: "figure.run", value: overview?.fitness,
      points: overview?.fitnessTrend ?? [], color: RoburStyle.green,
      subtitle: "Your training & activity trajectory",
      detail: "Personal index · view measured VO₂ max below")
  }

  private var fitnessTrendCard: some View {
    VStack(alignment: .leading, spacing: 12) {
      sectionLabel("CARDIO FITNESS", symbol: "heart.circle")
      HStack(alignment: .firstTextBaseline) {
        Text(overview?.cardioFitness.map { String(format: "%.1f", $0) } ?? "—").font(.system(size: 34, weight: .semibold, design: .rounded)).monospacedDigit()
        Text("mL/kg/min").font(.caption).foregroundStyle(.secondary)
      }
      OverviewTrend(points: overview?.cardioTrend ?? [], color: RoburStyle.orange)
        .frame(height: 100)
      if let date = overview?.cardioDate { Text("VO₂ max observation · \(date.formatted(date: .abbreviated, time: .omitted))").font(.caption).foregroundStyle(.secondary) }
      Text("Compare aerobic measurements with your strength, sport and endurance history in Progress. Robur does not convert other training into measured VO₂ max.")
        .font(.caption).foregroundStyle(.secondary)
    }.roburCard()
  }

  private var trainingSpectrum: some View {
    VStack(alignment: .leading, spacing: 14) {
      sectionLabel("TRAINING SPECTRUM / 28 DAYS", symbol: "circle.hexagongrid")
      if (overview?.trainingMix ?? []).isEmpty { Text("Recorded sessions will show your mix of endurance, strength, mobility and sport.").font(.subheadline).foregroundStyle(.secondary) }
      ForEach(overview?.trainingMix ?? []) { item in
        VStack(spacing: 6) {
          HStack {
            Label(item.title, systemImage: item.symbol).font(.subheadline)
            Spacer()
            Text("\(Int(item.minutes.rounded())) min").font(.caption.monospaced())
          }
          GeometryReader { geometry in
            ZStack(alignment: .leading) {
              Capsule().fill(RoburStyle.ink.opacity(0.06))
              Capsule().fill(item.category == "strength" ? RoburStyle.orange : RoburStyle.green)
                .frame(width: geometry.size.width * mixFraction(item.minutes))
            }
          }.frame(height: 6)
        }
      }
      Text("Different activities support different abilities. Strength can complement endurance; sport brings skill practice. These are activity labels, not measurements of muscle strength or coordination.")
        .font(.caption).foregroundStyle(.secondary)
    }.roburCard()
  }

  private var muscleCard: some View {
    VStack(alignment: .leading, spacing: 14) {
      sectionLabel("MUSCLE ATLAS", symbol: "figure.strengthtraining.functional")
      Text("See your focus. Shape your next session.").font(.title2.bold())
      if let projection = overview?.muscleTraining {
        MuscleBodyMap(coverage: projection.exposure, onSelect: { draft = TrainingPlanSeed.make(muscle: $0) })
          .frame(maxWidth: 390).frame(maxWidth: .infinity)
        HStack(spacing: 14) {
          legend("Tagged in 7 days", color: RoburStyle.orange)
          legend("Earlier in 28 days", color: Color.brown)
          legend("No recent tags", color: RoburStyle.green)
        }.font(.caption2)
        Text(projection.coverageText).font(.caption).foregroundStyle(.secondary)
        Text("Tap a muscle to draft a session. Colours describe reviewed sessions, not muscle recovery. Untagged sessions leave gaps in this picture.")
          .font(.caption).foregroundStyle(.secondary)
        DisclosureGroup("Anatomy & recorded exposure") {
          ForEach(projection.exposure) { item in
            Button { draft = TrainingPlanSeed.make(muscle: item.group) } label: {
              HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                  Text(item.group.latinName).font(.subheadline.weight(.medium))
                  Text("\(item.group.rawValue) · \(item.status)").font(.caption).foregroundStyle(.secondary)
                }
                Spacer(); Image(systemName: "plus.circle").foregroundStyle(RoburStyle.orange)
              }.padding(.vertical, 5)
            }.buttonStyle(.plain)
          }
        }.font(.subheadline)
      } else { Text("Review a workout and tag muscle groups to start your atlas.").font(.subheadline).foregroundStyle(.secondary) }
    }.roburCard()
  }

  private var nextSteps: some View {
    VStack(alignment: .leading, spacing: 12) {
      sectionLabel("NEXT STEPS", symbol: "arrow.up.forward")
      if let summary = insights {
        HStack {
          Text(summary.loadStatus).font(.headline)
          Spacer()
          Text("\(Int(summary.load7.rounded())) AU / 7d").font(.caption.monospaced())
        }
        Text("Load uses rated sessions. \(summary.recoveryAnalysis.loadCoverage.map { "\(Int(($0 * 100).rounded()))% of recent workouts have eligible effort." } ?? "Effort coverage is still building.")")
          .font(.caption).foregroundStyle(.secondary)
      }
      ForEach(Array(guidance.prefix(3).enumerated()), id: \.offset) { _, text in
        Text(text).font(.subheadline)
      }
      if let projection = overview?.muscleTraining {
        let focus = projection.focusCandidates(expected: Set(MuscleGroup.allCases))
        if let first = focus.first {
          Button { draft = TrainingPlanSeed.make(muscle: first) } label: {
            Label("Consider \(first.latinName)", systemImage: "plus.circle")
          }.buttonStyle(.bordered)
          Text("For a full-body goal: less represented in tagged sessions. Check incomplete tags, your goals and how you feel before adding work.")
            .font(.caption).foregroundStyle(.secondary)
        }
      }
    }.roburCard()
  }

  private var healthSignals: some View {
    VStack(alignment: .leading, spacing: 14) {
      sectionLabel("HEALTH SIGNALS", symbol: "cross.case")
      Text("The wider picture").font(.title2.bold())
      if let readings = overview?.healthReadings, !readings.isEmpty {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 135), alignment: .leading)], alignment: .leading, spacing: 14) {
          ForEach(readings) { reading in
            VStack(alignment: .leading, spacing: 5) {
              Text(reading.title).font(.caption).foregroundStyle(.secondary)
              Text("\(reading.value.formatted(.number.precision(.fractionLength(0...1)))) \(reading.unit)")
                .font(.headline.monospacedDigit())
              Text(reading.date, format: .dateTime.day().month(.abbreviated)).font(.caption2).foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity, minHeight: 80, alignment: .leading)
              .padding(10).background(RoburStyle.background, in: RoundedRectangle(cornerRadius: 12))
          }
        }
      } else {
        Text("Sleep, HRV, resting heart rate, activity, breathing and body measurements appear here when available. Health access never guarantees that a measurement exists.")
          .font(.subheadline).foregroundStyle(.secondary)
      }
    }.roburCard()
  }

  private func sectionLabel(_ title: String, symbol: String) -> some View {
    Label(title, systemImage: symbol).font(.caption.monospaced().weight(.semibold)).tracking(1).foregroundStyle(RoburStyle.orange)
  }
  private func legend(_ title: String, color: Color) -> some View {
    Label { Text(title) } icon: { Circle().fill(color).frame(width: 6, height: 6) }
  }
  private func mixFraction(_ minutes: Double) -> Double {
    let total = (overview?.trainingMix ?? []).reduce(0) { $0 + $1.minutes }
    return total > 0 ? min(1, max(0, minutes / total)) : 0
  }
  private func updateOverview() async {
    updating = true
    defer { updating = false }
    let captured = request
    // Initial empty publications are not a new observation. Preserve a saved
    // overview until the local/cache/account import has produced its snapshot.
    if captured.days.isEmpty && captured.workouts.isEmpty && overview?.hasData == true && health.healthHistoryRevision == nil { return }
    guard let result = try? await TodayProjectionWorker.shared.make(captured), !Task.isCancelled else { return }
    insights = result.insights; overview = result.overview; guidance = result.guidance
  }
}

struct OverviewScoreCard: View {
  let title: String
  let symbol: String
  let value: Int?
  let points: [WidgetTrendPoint]
  let color: Color
  let subtitle: String
  let detail: String
  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Label(title.uppercased(), systemImage: symbol).font(.caption.monospaced().weight(.semibold)).tracking(1)
      HStack(alignment: .firstTextBaseline, spacing: 5) {
        Text(value.map(String.init) ?? "—").font(.system(size: 60, weight: .medium, design: .rounded)).monospacedDigit().foregroundStyle(color)
        Text("/ 100").font(.caption.monospaced()).foregroundStyle(.secondary)
        Spacer()
        Gauge(value: Double(value ?? 0), in: 0...100) { Text(title) }.gaugeStyle(.accessoryCircularCapacity)
          .tint(color).accessibilityLabel("\(title) \(value.map(String.init) ?? "not enough data")")
      }
      Text(subtitle).font(.headline)
      OverviewTrend(points: points, color: color, score: true).frame(height: 85)
      Text(detail).font(.caption).foregroundStyle(.secondary)
    }.roburCard()
  }
}

struct OverviewTrend: View {
  let points: [WidgetTrendPoint]
  let color: Color
  var score = false
  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      if points.count >= 2 {
        Chart(Array(points.enumerated()), id: \.offset) { _, point in
          LineMark(x: .value("Date", point.date), y: .value("Value", point.value))
            .foregroundStyle(color).lineStyle(StrokeStyle(lineWidth: 2))
        }
        .chartYScale(domain: score ? 0...100 : extent)
        .chartYAxis(.hidden).chartXAxis(.hidden)
        .accessibilityLabel("\(points.count) dated observations, latest \(points.last!.value.formatted(.number.precision(.fractionLength(0...1))))")
        HStack {
          Text(points.first!.date, format: .dateTime.day().month(.abbreviated))
          Spacer()
          Text(points.last!.date, format: .dateTime.day().month(.abbreviated))
        }.font(.caption2.monospaced()).foregroundStyle(.secondary)
      } else {
        VStack(alignment: .leading, spacing: 5) {
          Image(systemName: "chart.xyaxis.line").foregroundStyle(color)
          Text("Building a trend").font(.subheadline.weight(.medium))
          Text("At least two observations needed").font(.caption).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
      }
    }
  }
  private var extent: ClosedRange<Double> {
    let lower = points.map(\.value).min() ?? 0, upper = points.map(\.value).max() ?? 1
    let padding = max((upper - lower) * 0.15, 1)
    return (lower - padding)...(upper + padding)
  }
}

struct TodayProjection: Sendable {
  let insights: InsightsSummary
  let overview: WidgetHealthSummary
  let guidance: [String]
}
actor TodayProjectionWorker {
  static let shared = TodayProjectionWorker()
  func make(_ request: TrainingAnalysisRequest, now: Date = Date()) async throws -> TodayProjection {
    let insights = try await TrainingAnalysisWorker.shared.make(request, now: now)
    try Task.checkCancellation()
    let overview = WidgetHealthSummary.make(days: request.days, workouts: request.workouts,
      annotations: request.annotations, analysis: insights.recoveryAnalysis, now: now)
    return TodayProjection(insights: insights, overview: overview,
      guidance: TrainingGuidance.suggestions(workouts: request.workouts, now: now))
  }
}
