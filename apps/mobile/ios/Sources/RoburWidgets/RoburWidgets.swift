import SwiftUI
import WidgetKit

struct RoburWidgetEntry: TimelineEntry {
  let date: Date
  let summary: WidgetHealthSummary
}
struct RoburHealthProvider: TimelineProvider {
  func placeholder(in context: Context) -> RoburWidgetEntry { RoburWidgetEntry(date: Date(), summary: WidgetHealthSummary(refreshedAt: Date())) }
  func getSnapshot(in context: Context, completion: @escaping (RoburWidgetEntry) -> Void) {
    if context.isPreview { completion(placeholder(in: context)); return }
    Task { let data = await WidgetHealthCache.shared.read(); completion(RoburWidgetEntry(date: Date(), summary: data)) }
  }
  func getTimeline(in context: Context, completion: @escaping (Timeline<RoburWidgetEntry>) -> Void) {
    Task {
      let data = await WidgetHealthCache.shared.read()
      let now = Date(), expired = max(now.addingTimeInterval(1), data.refreshedAt.addingTimeInterval(3601))
      completion(Timeline(entries: [RoburWidgetEntry(date: now, summary: data), RoburWidgetEntry(date: expired, summary: data)],
        policy: .after(now.addingTimeInterval(900))))
    }
  }
}

private enum WidgetMetric: Equatable { case recovery, training, fitness, health, muscles }
private struct RoburHealthWidgetView: View {
  let entry: RoburWidgetEntry
  let metric: WidgetMetric
  @Environment(\.widgetFamily) private var family
  private let orange = Color(red: 1, green: 0.65, blue: 0.35)
  private let beige = Color(red: 0.95, green: 0.91, blue: 0.83)
  private var stale: Bool { entry.summary.isStale(at: entry.date) }
  private var isSmall: Bool {
    #if os(watchOS)
    true
    #else
    family == .systemSmall
    #endif
  }
  private var isLarge: Bool {
    #if os(watchOS)
    false
    #else
    family == .systemLarge
    #endif
  }
  private var title: String {
    switch metric { case .recovery: return "RECOVERY"; case .training: return "TRAINING · 7 DAYS"; case .fitness: return "FITNESS TRAJECTORY"; case .health: return "HEALTH SIGNALS"; case .muscles: return "MUSCLE EXPOSURE" }
  }
  private var symbol: String {
    switch metric { case .recovery: return "heart.circle"; case .training: return "figure.run"; case .fitness: return "chart.xyaxis.line"; case .health: return "waveform.path.ecg"; case .muscles: return "figure.strengthtraining.traditional" }
  }
  private var value: String {
    guard !stale else { return "—" }
    switch metric {
    case .recovery: return entry.summary.recovery.map(String.init) ?? "—"
    case .training: return entry.summary.trainingMinutes.flatMap { $0.isFinite ? $0.formatted(.number.precision(.fractionLength(0))) : nil } ?? "—"
    case .fitness: return entry.summary.fitness.map(String.init) ?? "—"
    case .health: return entry.summary.steps.map { $0.formatted(.number.precision(.fractionLength(0))) } ?? "—"
    case .muscles: return entry.summary.muscleTraining.map { String($0.taggedSessions) } ?? "—"
    }
  }
  private var unit: String {
    switch metric { case .recovery, .fitness: return entry.summary.usesAppAnalysis ? "/100 estimate" : "/100 local estimate"; case .training: return "recorded min"; case .health: return "steps today"; case .muscles: return "tagged sessions · 28d" }
  }
  private var trend: [WidgetTrendPoint] {
    guard !stale else { return [] }
    switch metric { case .recovery: return entry.summary.recoveryTrend; case .fitness: return entry.summary.fitnessTrend; case .health: return entry.summary.activityTrend; default: return [] }
  }
  var body: some View {
    content
      .privacySensitive()
      .containerBackground(for: .widget) { Color(red: 0.055, green: 0.10, blue: 0.18) }
      .widgetURL(URL(string: metric == .muscles ? "robur://muscles" : metric == .training ? "robur://plan" : "robur://today"))
  }
  @ViewBuilder private var content: some View {
    switch family {
    case .accessoryInline: Label("\(title): \(value)", systemImage: symbol)
    case .accessoryCircular:
      if let score = metric == .recovery ? entry.summary.recovery : metric == .fitness ? entry.summary.fitness : nil, !stale {
        Gauge(value: Double(score), in: 0...100) { Image(systemName: symbol) } currentValueLabel: { Text(value) }.gaugeStyle(.accessoryCircular).tint(orange)
      } else { VStack { Image(systemName: symbol); Text(value).font(.headline) } }
    case .accessoryRectangular:
      VStack(alignment: .leading, spacing: 2) {
        Label(title, systemImage: symbol).font(.caption2)
        Text("\(value) \(unit)").font(.headline)
        Text(stale ? "Open Robur to refresh" : "Updated \(entry.summary.refreshedAt.formatted(date: .omitted, time: .shortened))").font(.caption2)
      }
    default: overviewContent.foregroundStyle(beige)
    }
  }
  private var overviewContent: some View {
    VStack(alignment: .leading, spacing: 8) {
      Label(title, systemImage: symbol).font(.caption2.monospaced().weight(.semibold)).tracking(1).foregroundStyle(orange)
      if metric == .muscles { muscleContent }
      else { numericContent }
      Spacer(minLength: 0)
      Text(refreshCaption)
        .font(.system(size: 9, design: .monospaced)).foregroundStyle(beige.opacity(0.65))
    }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
  }
  private var refreshCaption: String {
    if stale { return "Open Robur to refresh" }
    let time = entry.summary.refreshedAt.formatted(date: .omitted, time: .shortened)
    guard let date = entry.summary.sourceThrough else { return "Updated \(time)" }
    return "Data \(date.formatted(.dateTime.day().month().year())) · \(time)"
  }
  @ViewBuilder private var numericContent: some View {
    if metric == .training && !isSmall { trainingContent }
    else if metric == .fitness && !isSmall { fitnessContent }
    else { basicNumericContent }
  }
  private var basicNumericContent: some View {
    VStack(alignment: .leading, spacing: 5) {
      HStack(alignment: .firstTextBaseline, spacing: 6) {
        Text(value).font(.system(size: 34, weight: .semibold, design: .rounded)).minimumScaleFactor(0.5)
        Text(unit).font(.caption2).foregroundStyle(beige.opacity(0.7))
      }
      if !trend.isEmpty { WidgetSparkline(points: trend, color: orange, boundedScore: metric == .recovery || metric == .fitness).frame(height: 30) }
      if !stale { supportingReadings }
      if value == "—" && !stale { Text(metric == .fitness || metric == .recovery ? "More recorded baseline data needed" : "No approved reading available").font(.caption2).foregroundStyle(beige.opacity(0.7)) }
    }
  }
  private var trainingContent: some View {
    HStack(alignment: .top, spacing: 14) {
      VStack(alignment: .leading, spacing: 3) {
        Text(value).font(.system(size: 30, weight: .semibold, design: .rounded)).minimumScaleFactor(0.5)
        Text("recorded min · 7d").font(.system(size: 9)).foregroundStyle(beige.opacity(0.7))
        if !stale, let count = entry.summary.workoutCount { Text("\(count) sessions").font(.caption2) }
      }.frame(maxWidth: 105, alignment: .leading)
      if !stale {
        VStack(alignment: .leading, spacing: isLarge ? 6 : 3) {
          Text("ACTIVITY MIX · 28d").font(.system(size: 9, weight: .semibold, design: .monospaced)).foregroundStyle(orange)
          if entry.summary.trainingMix.isEmpty { Text("No recorded sessions").font(.caption2).foregroundStyle(beige.opacity(0.7)) }
          ForEach(entry.summary.trainingMix.prefix(5)) { item in trainingMixRow(item) }
          if let start = entry.summary.trainingMixStart, let end = entry.summary.trainingMixThrough {
            Text("\(start.formatted(.dateTime.day().month()))–\(end.formatted(.dateTime.day().month()))")
              .font(.system(size: 8, design: .monospaced)).foregroundStyle(beige.opacity(0.65))
          }
        }.frame(maxWidth: .infinity, alignment: .leading)
      }
    }
  }
  private func trainingMixRow(_ item: OverviewTrainingMix) -> some View {
    let total = entry.summary.trainingMix.reduce(0) { $0 + $1.minutes }
    let fraction = total > 0 ? min(1, max(0, item.minutes / total)) : 0
    return VStack(spacing: 2) {
      HStack(spacing: 3) {
        Text(item.title).lineLimit(1).minimumScaleFactor(0.65)
        Spacer(minLength: 0)
        Text("\(item.minutes.formatted(.number.precision(.fractionLength(0))))m").monospacedDigit()
      }.font(.system(size: isLarge ? 11 : 9))
      GeometryReader { geometry in
        Capsule().fill(beige.opacity(0.12)).overlay(alignment: .leading) {
          Capsule().fill(item.category == "strength" ? orange : Color(red: 0.36, green: 0.60, blue: 0.46))
            .frame(width: geometry.size.width * fraction)
        }
      }.frame(height: isLarge ? 5 : 3)
    }.accessibilityLabel("\(item.title), \(item.minutes.formatted(.number.precision(.fractionLength(0)))) minutes, \(item.sessions) sessions in 28 days")
  }
  private var fitnessContent: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(alignment: .top, spacing: 14) {
        VStack(alignment: .leading, spacing: 3) {
          Text(value).font(.system(size: 30, weight: .semibold, design: .rounded))
          Text(unit).font(.system(size: 9)).foregroundStyle(beige.opacity(0.7))
          if !trend.isEmpty { WidgetSparkline(points: trend, color: orange, boundedScore: true).frame(height: isLarge ? 55 : 27) }
          if value == "—" && !stale { Text("More baseline data needed").font(.caption2) }
        }.frame(maxWidth: .infinity, alignment: .leading)
        if !stale, let cardio = entry.summary.cardioFitness {
          VStack(alignment: .leading, spacing: 3) {
            Text("VO₂ max").font(.caption2).foregroundStyle(beige.opacity(0.7))
            Text(String(format: "%.1f", cardio)).font(.system(size: 21, weight: .semibold, design: .rounded))
            Text("mL/kg/min").font(.system(size: 8)).foregroundStyle(beige.opacity(0.7))
            WidgetSparkline(points: entry.summary.cardioTrend, color: beige).frame(height: isLarge ? 55 : 18)
            if let date = entry.summary.cardioDate { Text(date, format: .dateTime.day().month().year()).font(.system(size: 8, design: .monospaced)).foregroundStyle(beige.opacity(0.65)) }
          }.frame(maxWidth: .infinity, alignment: .leading)
        }
      }
      if isLarge { Text("Composite fitness and measured cardio fitness are separate signals.").font(.caption2).foregroundStyle(beige.opacity(0.65)) }
    }
  }
  @ViewBuilder private var supportingReadings: some View {
    if metric == .recovery, let sleep = entry.summary.sleepMinutes {
      datedReading("Sleep", value: String(format: "%.1f h", sleep / 60), date: entry.summary.sleepDate)
    }
    if metric == .training, let count = entry.summary.workoutCount { Text("\(count) recorded sessions").font(.caption) }
    if metric == .fitness, let cardio = entry.summary.cardioFitness {
      datedReading("VO₂ max", value: String(format: "%.1f", cardio), date: entry.summary.cardioDate)
      if isLarge { Text("Composite fitness and measured cardio fitness are separate signals.").font(.caption2).foregroundStyle(beige.opacity(0.65)) }
    }
    if metric == .health {
      ForEach(Array(entry.summary.healthReadings.filter { ["sleep", "hrv", "restingHR"].contains($0.key) }.prefix(isSmall ? 1 : 3))) { reading in
        datedReading(reading.title, value: "\(reading.value.formatted(.number.precision(.fractionLength(0...1)))) \(reading.unit)", date: reading.date)
      }
    }
  }
  private func datedReading(_ title: String, value: String, date: Date?) -> some View {
    HStack(spacing: 4) {
      Text("\(title) \(value)")
      if let date { Text(date, format: .dateTime.day().month()).foregroundStyle(beige.opacity(0.65)) }
    }.font(.caption2).lineLimit(1).minimumScaleFactor(0.7)
  }
  @ViewBuilder private var muscleContent: some View {
    if let projection = entry.summary.muscleTraining, !stale {
      HStack(spacing: 8) {
        MuscleBodyMap(coverage: projection.exposure, compact: true).frame(maxWidth: isSmall ? .infinity : 140)
          .environment(\.colorScheme, .dark)
        if !isSmall {
          VStack(alignment: .leading, spacing: 6) {
            Text("\(projection.taggedSessions)/\(projection.recordedSessions) sessions tagged").font(.caption)
            Text("Orange: tagged in 7d\nBronze: tagged in 28d\nGreen: no recent tags").font(.caption2).foregroundStyle(beige.opacity(0.7))
            Text("Unreviewed ≠ untrained").font(.caption2).foregroundStyle(orange)
          }
        }
      }.frame(maxHeight: isSmall ? 100 : 170)
      if projection.taggedSessions == 0 { Text("Add muscle tags in Robur").font(.caption2).foregroundStyle(beige.opacity(0.65)) }
    } else {
      Text("Open Robur to share the latest muscle overview with this widget.").font(.caption).foregroundStyle(beige.opacity(0.7))
    }
  }
}

private struct WidgetSparkline: View {
  let points: [WidgetTrendPoint]
  let color: Color
  var boundedScore = false
  var body: some View {
    GeometryReader { geometry in
      let clean = points.filter { $0.value.isFinite }.suffix(60)
      let low = boundedScore ? 0 : clean.map(\.value).min() ?? 0
      let high = boundedScore ? 100 : max(low + 1, clean.map(\.value).max() ?? 1)
      let first = clean.first?.date.timeIntervalSince1970 ?? 0
      let last = max(first + 86400, clean.last?.date.timeIntervalSince1970 ?? 1)
      Path { path in
        var previous: Date?
        for point in clean {
          let position = CGPoint(x: CGFloat((point.date.timeIntervalSince1970 - first) / (last - first)) * geometry.size.width,
            y: CGFloat(1 - (point.value - low) / (high - low)) * geometry.size.height)
          if let previous, point.date.timeIntervalSince(previous) < 3 * 86400 { path.addLine(to: position) }
          else { path.move(to: position) }
          previous = point.date
        }
      }.stroke(color, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
      ForEach(Array(clean.enumerated()), id: \.offset) { _, point in
        Circle().fill(color).frame(width: 3, height: 3)
          .position(x: CGFloat((point.date.timeIntervalSince1970 - first) / (last - first)) * geometry.size.width,
            y: CGFloat(1 - (point.value - low) / (high - low)) * geometry.size.height)
      }
    }.accessibilityLabel("\(points.count) recorded dates, \(points.first?.date.formatted(date: .abbreviated, time: .omitted) ?? "unknown") to \(points.last?.date.formatted(date: .abbreviated, time: .omitted) ?? "unknown"); gaps remain empty")
  }
}

private var roburWidgetFamilies: [WidgetFamily] {
  #if os(watchOS)
  [.accessoryCircular, .accessoryRectangular, .accessoryInline]
  #else
  [.systemSmall, .systemMedium, .systemLarge, .accessoryCircular, .accessoryRectangular, .accessoryInline]
  #endif
}
struct RoburRecoveryWidget: Widget {
  let kind = "RoburRecovery"
  var body: some WidgetConfiguration {
    StaticConfiguration(kind: kind, provider: RoburHealthProvider()) { RoburHealthWidgetView(entry: $0, metric: .recovery) }
      .configurationDisplayName("Recovery").description("Your recovery overview and recorded trend.").supportedFamilies(roburWidgetFamilies)
  }
}
struct RoburTrainingWidget: Widget {
  let kind = "RoburTraining"
  var body: some WidgetConfiguration {
    StaticConfiguration(kind: kind, provider: RoburHealthProvider()) { RoburHealthWidgetView(entry: $0, metric: .training) }
      .configurationDisplayName("Training spectrum").description("Recorded volume over 7 days and activity mix over 28 days.").supportedFamilies(roburWidgetFamilies)
  }
}
struct RoburFitnessWidget: Widget {
  let kind = "RoburFitness"
  var body: some WidgetConfiguration {
    StaticConfiguration(kind: kind, provider: RoburHealthProvider()) { RoburHealthWidgetView(entry: $0, metric: .fitness) }
      .configurationDisplayName("Fitness trajectory").description("Composite fitness trend with measured cardio fitness in context.").supportedFamilies(roburWidgetFamilies)
  }
}
struct RoburGeneralHealthWidget: Widget {
  let kind = "RoburGeneralHealth"
  var body: some WidgetConfiguration {
    StaticConfiguration(kind: kind, provider: RoburHealthProvider()) { RoburHealthWidgetView(entry: $0, metric: .health) }
      .configurationDisplayName("Health signals").description("Activity, sleep and heart readings with their source dates.").supportedFamilies(roburWidgetFamilies)
  }
}
#if os(iOS)
struct RoburMuscleWidget: Widget {
  let kind = "RoburMuscles"
  var body: some WidgetConfiguration {
    StaticConfiguration(kind: kind, provider: RoburHealthProvider()) { RoburHealthWidgetView(entry: $0, metric: .muscles) }
      .configurationDisplayName("Muscle exposure").description("Reviewed muscle groups across the last 7 and 28 days.").supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
  }
}
#endif
@main struct RoburWidgetBundle: WidgetBundle {
  var body: some Widget {
    RoburRecoveryWidget(); RoburTrainingWidget(); RoburFitnessWidget(); RoburGeneralHealthWidget()
    #if os(iOS)
    RoburMuscleWidget()
    #endif
  }
}
