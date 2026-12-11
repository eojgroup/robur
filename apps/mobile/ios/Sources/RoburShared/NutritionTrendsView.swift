import SwiftUI

/// Four small charts share a date range; unlike units are never added together.
struct NutritionTrendsView: View {
  let trends: [WidgetMetricTrend]
  var compact = false
  @State private var period: WidgetAnalyticsPeriod = .week
  @AppStorage("RoburNutritionEnergyGoal") private var energyGoal = 0.0
  @AppStorage("RoburNutritionProteinGoal") private var proteinGoal = 0.0
  private var today: Date { Calendar.current.startOfDay(for: Date()) }
  private var start: Date { Calendar.current.date(byAdding: .day, value: 1 - period.days, to: today) ?? today }
  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        Text("NUTRITION / RECORDED").font(.caption2.monospaced().weight(.semibold))
        Spacer()
        Picker("Nutrition period", selection: $period) { ForEach(WidgetAnalyticsPeriod.allCases) { Text($0.title).tag($0) } }.labelsHidden().frame(maxWidth: 130)
      }
      LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
        ForEach(trends) { trend in tile(trend) }
      }
      Text("Today is partial · averages use logged prior dates · gaps ≠ zero intake")
        .font(.system(size: 9)).foregroundStyle(.secondary)
      if !compact {
        NutritionDisclosure("Personal goals") {
          goal("Energy · kcal/day", value: $energyGoal)
          goal("Protein · g/day", value: $proteinGoal)
          Text("Optional targets you choose. Zero means no target.").font(.caption2).foregroundStyle(.secondary)
        }.font(.caption)
      }
    }
  }
  private func goal(_ title: String, value: Binding<Double>) -> some View {
    HStack { Text(title); Spacer(); TextField("Optional", value: value, format: .number).multilineTextAlignment(.trailing).frame(maxWidth: 90) }
  }
  private func tile(_ trend: WidgetMetricTrend) -> some View {
    let points = trend.points.filter { $0.date >= start && $0.date <= Date() && $0.value.isFinite && $0.value >= 0 }
    let value = points.last { Calendar.current.isDate($0.date, inSameDayAs: today) }?.value
    let average = NutritionAnalytics.observedAverage(points, before: today)
    let goal = trend.signal == .dietaryEnergy ? energyGoal : trend.signal == .protein ? proteinGoal : 0
    return VStack(alignment: .leading, spacing: 4) {
      HStack { Text(trend.signal.title.uppercased()); Spacer(); Text(trend.signal.unit) }.font(.system(size: 9, design: .monospaced)).foregroundStyle(.secondary)
      HStack(alignment: .firstTextBaseline, spacing: 4) {
        Text(value.map { $0.formatted(.number.precision(.fractionLength(0...1))) } ?? "—").font(.system(.title3, design: .monospaced).weight(.semibold))
        if let value, goal.isFinite, goal > 0, goal <= 10000 { Text("/ \(goal.formatted())").font(.caption2).foregroundStyle(.secondary).accessibilityLabel("\(value) of your \(goal) target") }
      }
      NutritionSparkline(points: points, start: start, end: Date(), color: WidgetAnalyticsChart.color(trend.signal)).frame(height: compact ? 22 : 32)
      HStack { Text(average.map { "AVG \($0.formatted(.number.precision(.fractionLength(0...1))))" } ?? "NO PRIOR LOGS"); Spacer(); Text("\(points.count)/\(period.days)d") }
        .font(.system(size: 8, design: .monospaced)).foregroundStyle(.secondary)
    }.padding(8).background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 7))
      .accessibilityElement(children: .combine)
  }
}

struct NutritionSparkline: View {
  let points: [WidgetTrendPoint]
  let start: Date
  let end: Date
  var color = Color.orange
  var body: some View {
    GeometryReader { geometry in
      let values = Array(points.filter { $0.value.isFinite && $0.value >= 0 && $0.date >= start && $0.date <= end }.suffix(28))
      let high = max(1, values.map(\.value).max() ?? 1)
      let duration = max(86400, end.timeIntervalSince(start))
      ZStack {
        Path { path in path.move(to: .init(x: 0, y: geometry.size.height)); path.addLine(to: .init(x: geometry.size.width, y: geometry.size.height)) }.stroke(.secondary.opacity(0.25), lineWidth: 0.5)
        ForEach(Array(values.enumerated()), id: \.offset) { _, point in
          let height = max(1, CGFloat(point.value / high) * geometry.size.height)
          RoundedRectangle(cornerRadius: 1).fill(color.opacity(0.75))
            .frame(width: max(2, geometry.size.width / 38), height: height)
            .position(x: max(2, CGFloat(point.date.timeIntervalSince(start) / duration) * (geometry.size.width - 4)), y: geometry.size.height - height / 2)
        }
      }
    }.accessibilityLabel("Daily recorded totals. \(points.count) observed dates; missing dates stay empty.")
  }
}

/// watchOS has neither DisclosureGroup nor pop-up menus.
struct NutritionDisclosure<Content: View>: View {
  let title: String
  let content: Content
  @State private var expanded = false
  init(_ title: String, @ViewBuilder content: () -> Content) { self.title = title; self.content = content() }
  var body: some View {
    #if os(watchOS)
    VStack(alignment: .leading, spacing: 6) {
      Button { expanded.toggle() } label: { Label(title, systemImage: expanded ? "chevron.up" : "chevron.down") }.buttonStyle(.plain)
      if expanded { content }
    }
    #else
    DisclosureGroup(title) { content }
    #endif
  }
}
