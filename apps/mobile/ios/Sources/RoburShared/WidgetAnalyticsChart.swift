import SwiftUI

/// A small bounded chart shared by the widget and Watch. Lines keep their own
/// units; the shared vertical range compares patterns, never unlike magnitudes.
struct WidgetAnalyticsChart: View {
  let series: [WidgetMetricTrend]
  let period: WidgetAnalyticsPeriod
  var now = Date()
  static func color(_ signal: WidgetAnalyticsSignal) -> Color {
    switch signal {
    case .dietaryEnergy: return Color.orange
    case .protein: return Color(red: 0.43, green: 0.72, blue: 0.57)
    case .carbohydrates: return Color(red: 0.52, green: 0.68, blue: 0.83)
    case .fat: return Color(red: 0.72, green: 0.58, blue: 0.42)
    case .recovery, .training, .exercise, .energy: return Color(red: 1, green: 0.65, blue: 0.35)
    case .fitness, .hrv, .steps, .oxygen: return Color(red: 0.43, green: 0.72, blue: 0.57)
    case .sleep, .cardio, .weight, .height: return Color(red: 0.94, green: 0.90, blue: 0.80)
    default: return Color(red: 0.52, green: 0.68, blue: 0.83)
    }
  }
  var body: some View {
    GeometryReader { geometry in
      let start = Calendar.current.date(byAdding: .day, value: 1 - period.days, to: Calendar.current.startOfDay(for: now)) ?? now
      let duration = max(86400, now.timeIntervalSince(start))
      ZStack {
        Path { path in
          for fraction in [0.0, 0.5, 1.0] {
            path.move(to: CGPoint(x: 0, y: geometry.size.height * fraction))
            path.addLine(to: CGPoint(x: geometry.size.width, y: geometry.size.height * fraction))
          }
        }.stroke(.white.opacity(0.12), style: StrokeStyle(lineWidth: 0.5, dash: [2, 4]))
        ForEach(series) { item in
          let points = item.points.filter { $0.value.isFinite && $0.date >= start && $0.date <= now }.suffix(28)
          let score = item.signal == .recovery || item.signal == .fitness
          let minimum = points.map(\.value).min() ?? 0
          let maximum = points.map(\.value).max() ?? 1
          let low = score ? 0 : minimum - max(1, maximum - minimum) * 0.1
          let high = score ? 100 : maximum + max(1, maximum - minimum) * 0.1
          Path { path in
            var previous: Date?
            for point in points {
              let position = CGPoint(x: point.date.timeIntervalSince(start) / duration * geometry.size.width,
                y: (1 - (point.value - low) / (high - low)) * geometry.size.height)
              if let previous, point.date.timeIntervalSince(previous) < 3 * 86400 { path.addLine(to: position) }
              else { path.move(to: position) }
              previous = point.date
            }
          }.stroke(Self.color(item.signal), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
          ForEach(Array(points.enumerated()), id: \.offset) { _, point in
            Circle().fill(Self.color(item.signal)).frame(width: 3, height: 3)
              .position(x: point.date.timeIntervalSince(start) / duration * geometry.size.width,
                y: (1 - (point.value - low) / (high - low)) * geometry.size.height)
          }
        }
        if series.allSatisfy({ $0.points.isEmpty }) {
          Text("No shared readings in \(period.title)").font(.caption2).foregroundStyle(.secondary)
        }
      }
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("\(period.days) day trend. \(series.map { $0.signal.title + ": " + String($0.points.count) + " recorded dates" }.joined(separator: ", ")). Each metric uses its own range; gaps remain empty.")
  }
}
