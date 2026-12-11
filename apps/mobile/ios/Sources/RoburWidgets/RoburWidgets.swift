import SwiftUI
import WidgetKit
import AppIntents

struct RoburWidgetEntry: TimelineEntry {
  let date: Date
  let summary: WidgetHealthSummary
  var settings = WidgetAnalyticsSettings()
  var nutrition: [NutritionPreset] = []
}
struct RoburHealthProvider: TimelineProvider {
  func placeholder(in context: Context) -> RoburWidgetEntry { .init(date: Date(), summary: .init(refreshedAt: Date())) }
  func getSnapshot(in context: Context, completion: @escaping (RoburWidgetEntry) -> Void) {
    if context.isPreview { completion(placeholder(in: context)); return }
    Task { completion(await entry()) }
  }
  func getTimeline(in context: Context, completion: @escaping (Timeline<RoburWidgetEntry>) -> Void) {
    Task { let value = await entry(); completion(Timeline(entries: [value], policy: .after(Date().addingTimeInterval(900)))) }
  }
  private func entry() async -> RoburWidgetEntry {
    let settings = await WidgetOverviewStore.shared.settings()
    let summary = await WidgetHealthCache.shared.read()
    return .init(date: Date(), summary: summary, settings: settings, nutrition: NutritionStore.readPresets())
  }
}

private struct RoburAnalyticsWidgetView: View {
  let entry: RoburWidgetEntry
  @Environment(\.widgetFamily) private var family
  private let orange = Color(red: 1, green: 0.65, blue: 0.35)
  private let beige = Color(red: 0.95, green: 0.91, blue: 0.83)
  private var series: [WidgetMetricTrend] { entry.summary.chartSeries(settings: entry.settings, now: entry.date) }
  private var tiny: Bool {
    #if os(watchOS)
    true
    #else
    family == .systemSmall
    #endif
  }
  private var large: Bool {
    #if os(watchOS)
    false
    #else
    family == .systemLarge
    #endif
  }
  private var stale: Bool { entry.summary.isStale(at: entry.date) }
  private var openURL: URL { URL(string: entry.settings.mode == .actions ? "robur://nutrition" : entry.settings.mode == .muscles ? "robur://muscles" : "robur://today")! }
  var body: some View {
    content.foregroundStyle(beige).privacySensitive()
      .containerBackground(for: .widget) { Color(red: 0.055, green: 0.10, blue: 0.18) }
      .widgetURL(openURL)
  }
  @ViewBuilder private var content: some View {
    switch family {
    case .accessoryInline:
      Label("\(entry.settings.mode.title) · \(latestValue)", systemImage: entry.settings.mode.symbol)
    case .accessoryCircular:
      VStack(spacing: 1) { Image(systemName: entry.settings.mode.symbol); Text(latestValue).font(.headline) }
    case .accessoryRectangular: rectangular
    default: dashboard
    }
  }
  private var latestValue: String {
    if entry.settings.mode == .actions { return "Open" }
    if entry.settings.mode == .muscles, let projection = entry.summary.muscleTraining {
      let scale = MuscleHeatmapScale(coverage: projection.exposure, period: entry.settings.period == .week ? .week : .month)
      return scale.maximumMinutes.map { "\($0.formatted(.number.precision(.fractionLength(0))))m" } ?? "—"
    }
    guard let item = series.first, let point = item.points.last else { return "—" }
    return point.value.formatted(.number.precision(.fractionLength(0)))
  }
  private var dashboard: some View {
    VStack(alignment: .leading, spacing: large ? 7 : 5) {
      HStack {
        Label("ROBUR", systemImage: entry.settings.mode.symbol).font(.system(size: 10, weight: .semibold, design: .monospaced)).foregroundStyle(orange)
        Spacer(minLength: 0)
        Text(stale ? "SAVED" : entry.settings.mode == .muscles ? "TAGGED" : "SCALED").font(.system(size: 7, design: .monospaced)).foregroundStyle(beige.opacity(0.6))
        Link(destination: openURL) { Image(systemName: "arrow.up.right").font(.caption).frame(width: 18, height: 18) }.accessibilityLabel("Open Robur analytics")
      }
      graph.frame(maxHeight: .infinity)
      if entry.settings.mode != .muscles && entry.settings.mode != .actions { readings }
      if large && entry.settings.mode != .muscles && entry.settings.mode != .actions { signalFilters }
      controls
      if entry.settings.mode != .actions {
        if #available(iOS 17.0, watchOS 11.0, *) {
          Button(intent: SelectRoburAnalyticsMode(mode: .actions)) { Label("Actions", systemImage: "bolt.fill") }.font(.system(size: 9)).tint(orange)
        } else { Link("Actions ↗", destination: URL(string: "robur://nutrition")!).font(.system(size: 9)) }
      }
      if large { Text(stale ? "Saved data · open Robur to update" : "Each metric has its own range · \(entry.settings.period.title)").font(.system(size: 9)).foregroundStyle(beige.opacity(0.6)).lineLimit(1) }
    }
  }
  @ViewBuilder private var graph: some View {
    if entry.settings.mode == .actions { quickActions }
    else if entry.settings.mode == .muscles {
      if let projection = entry.summary.muscleTraining {
        MuscleBodyMap(coverage: projection.exposure, compact: true,
          period: entry.settings.period == .week ? .week : .month, showsLegend: large, showsRanking: large)
          .environment(\.colorScheme, .dark)
      } else { Text("Review muscles in Robur to build your map").font(.caption2).foregroundStyle(beige.opacity(0.7)) }
    } else {
      WidgetAnalyticsChart(series: series, period: entry.settings.period, now: entry.date)
        .frame(minHeight: 42, idealHeight: large ? 130 : 46)
    }
  }
  @ViewBuilder private var quickActions: some View {
    if #available(iOS 17.0, watchOS 11.0, *) {
      VStack(alignment: .leading, spacing: 5) {
        HStack(spacing: 5) {
          if let preset = entry.nutrition.first {
            Button(intent: LogRoburNutritionIntent(preset: .init(id: preset.id, name: preset.name))) { Label(preset.name, systemImage: "plus.circle") }.lineLimit(1).minimumScaleFactor(0.6)
          }
          Button(intent: CycleRoburNutritionIntent()) { Image(systemName: "arrow.triangle.2.circlepath") }.accessibilityLabel("Next nutrition preset")
          if family == .accessoryRectangular {
            Button(intent: CycleRoburAnalyticsMode()) { Image(systemName: "chart.xyaxis.line") }.accessibilityLabel("Return to analytics")
          }
        }
        HStack(spacing: 5) {
          Link(destination: URL(string: "robur://workout")!) { Image(systemName: "figure.run") }.accessibilityLabel("Start or continue workout")
          Link(destination: URL(string: "robur://workout?action=pause")!) { Image(systemName: "pause") }.accessibilityLabel("Pause workout")
          Link(destination: URL(string: "robur://workout?action=resume")!) { Image(systemName: "play") }.accessibilityLabel("Resume workout")
          Link(destination: URL(string: "robur://nutrition")!) { Image(systemName: "fork.knife") }.accessibilityLabel("All nutrition presets")
          #if os(iOS)
          Link(destination: URL(string: "robur://map")!) { Image(systemName: "map") }.accessibilityLabel("Training map overview")
          #endif
        }
      }.font(.system(size: 10)).buttonStyle(.bordered).tint(orange).controlSize(.mini)
    } else { Link("Open Robur actions ↗", destination: URL(string: "robur://nutrition")!) }
  }
  private var readings: some View {
    HStack(alignment: .top, spacing: 6) {
      ForEach(series) { item in
        VStack(alignment: .leading, spacing: 1) {
          Text(item.signal.title).font(.system(size: tiny ? 8 : 10)).foregroundStyle(WidgetAnalyticsChart.color(item.signal))
          HStack(alignment: .firstTextBaseline, spacing: 2) {
            Text(item.points.last.map { $0.value.formatted(.number.precision(.fractionLength(0...1))) } ?? "—").font(.system(size: tiny ? 13 : 15, weight: .semibold, design: .rounded)).monospacedDigit()
            if !tiny { Text(item.signal.unit).font(.system(size: 8)).foregroundStyle(beige.opacity(0.6)) }
          }
        }.frame(maxWidth: .infinity, alignment: .leading).lineLimit(1).minimumScaleFactor(0.6)
      }
    }
  }
  @ViewBuilder private var controls: some View {
    if #available(iOS 17.0, watchOS 11.0, *) { interactiveControls }
    else { Link("\(entry.settings.mode.title) · \(entry.settings.period.title) ↗", destination: openURL).font(.caption2) }
  }
  @available(iOS 17.0, watchOS 11.0, *) private var interactiveControls: some View {
    HStack(spacing: 5) {
      Button(intent: CycleRoburAnalyticsMode()) {
        Label(entry.settings.mode.title, systemImage: "line.3.horizontal.decrease").lineLimit(1).minimumScaleFactor(0.65)
      }.accessibilityLabel("Next analytics view, currently \(entry.settings.mode.title)")
      Spacer(minLength: 0)
      if entry.settings.mode != .muscles {
        Button(intent: CycleRoburAnalyticsSignals()) { Image(systemName: "circle.grid.2x2") }
          .accessibilityLabel("Next metric overlays")
      }
      Button(intent: CycleRoburAnalyticsPeriod()) { Text(entry.settings.period.title).monospacedDigit() }
        .accessibilityLabel("Change period, currently \(entry.settings.period.days) days")
    }.font(.system(size: tiny ? 10 : 11, weight: .medium)).buttonStyle(.bordered).tint(orange).controlSize(.mini)
  }
  @ViewBuilder private var signalFilters: some View {
    if #available(iOS 17.0, watchOS 11.0, *) {
      HStack(spacing: 4) {
        ForEach(entry.settings.mode.availableSignals) { signal in
          Button(intent: ToggleRoburAnalyticsSignal(signal: signal)) { Text(signal.title).font(.system(size: 9)).lineLimit(1).minimumScaleFactor(0.6) }
            .buttonStyle(.bordered).tint(entry.settings.signals.contains(signal) ? WidgetAnalyticsChart.color(signal) : beige.opacity(0.3))
        }
      }.controlSize(.mini)
    }
  }
  @ViewBuilder private var rectangular: some View {
    if entry.settings.mode == .actions { quickActions }
    else { VStack(alignment: .leading, spacing: 3) {
      HStack { Text(entry.settings.mode.title).font(.caption2.bold()); Spacer(); Text(latestValue).font(.caption.bold()) }
      if entry.settings.mode == .muscles, let projection = entry.summary.muscleTraining {
        MuscleBodyMap(coverage: projection.exposure, compact: true, period: entry.settings.period == .week ? .week : .month, showsLegend: false, showsRanking: false).frame(height: 31)
      } else { WidgetAnalyticsChart(series: series, period: entry.settings.period, now: entry.date).frame(height: 16) }
      controls
    } }
  }
}
struct RoburAnalyticsWidget: Widget {
  let kind = WidgetAnalyticsSettings.widgetKind
  var body: some WidgetConfiguration {
    StaticConfiguration(kind: kind, provider: RoburHealthProvider()) { RoburAnalyticsWidgetView(entry: $0) }
      .configurationDisplayName("Robur analytics")
      .description("One compact dashboard. Switch recovery, fitness, activity, health and muscles; change the chart period without opening the app.")
      .supportedFamilies(families)
  }
  private var families: [WidgetFamily] {
    #if os(watchOS)
    [.accessoryRectangular, .accessoryCircular, .accessoryInline]
    #else
    [.systemSmall, .systemMedium, .systemLarge, .accessoryRectangular, .accessoryCircular, .accessoryInline]
    #endif
  }
}
@main struct RoburWidgetBundle: WidgetBundle {
  var body: some Widget { RoburAnalyticsWidget() }
}
