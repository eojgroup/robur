import SwiftUI
import Combine

/// Home uses a bounded drawing surface rather than a mutable tree of Charts marks.
/// Invalid coordinates never reach Core Graphics, even during a data/filter change.
struct HomePlotGeometry {
  let points: [AnalyticsPlotPoint]
  let dates: [Date]
  let start: Date
  let end: Date
  let lower: Double
  let upper: Double
  init(points: [AnalyticsPlotPoint], scale: AnalyticsScale, start: Date, end: Date) {
    self.start = start; self.end = max(end, start.addingTimeInterval(86400))
    self.points = Array(points.filter { $0.value.isFinite && abs($0.value) <= 1e12 && $0.date >= start && $0.date <= end }.prefix(1500))
    dates = Array(Set(self.points.map(\.date))).sorted()
    if scale == .relative { lower = -5; upper = 105 }
    else {
      let low = min(0, self.points.map(\.value).min() ?? 0), high = max(1, self.points.map(\.value).max() ?? 1)
      let margin = (high - low) * 0.08
      lower = low - margin; upper = high + margin
    }
  }
  func position(date: Date, value: Double, in rect: CGRect) -> CGPoint? {
    guard value.isFinite, abs(value) <= 1e12, rect.width > 0, rect.height > 0,
      date >= start, date <= end, upper > lower else { return nil }
    let x = rect.minX + CGFloat(date.timeIntervalSince(start) / end.timeIntervalSince(start)) * rect.width
    let y = rect.maxY - CGFloat((value - lower) / (upper - lower)) * rect.height
    guard x.isFinite, y.isFinite else { return nil }
    return CGPoint(x: x, y: y)
  }
  func nearest(to date: Date) -> Date? {
    guard !dates.isEmpty else { return nil }
    var low = 0, high = dates.count
    while low < high { let middle = (low + high) / 2; if dates[middle] < date { low = middle + 1 } else { high = middle } }
    if low == 0 { return dates[0] }; if low == dates.count { return dates.last }
    return date.timeIntervalSince(dates[low - 1]) <= dates[low].timeIntervalSince(date) ? dates[low - 1] : dates[low]
  }
}

struct HomeTrendChart: View {
  let plot: HomePlotGeometry
  let metrics: [AnalyticsMetric]
  @Binding var selected: Date?
  var body: some View {
    GeometryReader { geometry in
      let rect = CGRect(x: 8, y: 12, width: max(1, geometry.size.width - 54), height: max(1, geometry.size.height - 38))
      Canvas(rendersAsynchronously: true) { context, _ in
        for index in 0...4 {
          let value = plot.lower + (plot.upper - plot.lower) * Double(index) / 4
          if let point = plot.position(date: plot.start, value: value, in: rect) {
            var line = Path(); line.move(to: point); line.addLine(to: .init(x: rect.maxX, y: point.y))
            context.stroke(line, with: .color(RoburStyle.ink.opacity(0.13)), lineWidth: 0.5)
            context.draw(Text(value.formatted(.number.precision(.fractionLength(0...1)))).font(.system(size: 9, design: .monospaced)).foregroundColor(.secondary), at: .init(x: rect.maxX + 6, y: point.y), anchor: .leading)
          }
        }
        for index in 0...3 {
          let date = plot.start.addingTimeInterval(plot.end.timeIntervalSince(plot.start) * Double(index) / 3)
          if let point = plot.position(date: date, value: plot.lower, in: rect) {
            context.draw(Text(date, format: .dateTime.day().month(.abbreviated)).font(.system(size: 9)).foregroundColor(.secondary), at: .init(x: point.x, y: rect.maxY + 13), anchor: index == 0 ? .leading : index == 3 ? .trailing : .center)
          }
        }
        if plot.lower < 0 && plot.upper > 0, let zero = plot.position(date: plot.start, value: 0, in: rect) {
          var line = Path(); line.move(to: zero); line.addLine(to: .init(x: rect.maxX, y: zero.y))
          context.stroke(line, with: .color(RoburStyle.ink.opacity(0.55)), style: .init(lineWidth: 1, dash: [4, 3]))
        }
        for metric in metrics {
          var line = Path(), previous: AnalyticsPlotPoint?
          for point in plot.points where point.metric == metric {
            guard let position = plot.position(date: point.date, value: point.value, in: rect) else { continue }
            if let previous, previous.segment == point.segment { line.addLine(to: position) } else { line.move(to: position) }
            previous = point
          }
          context.stroke(line, with: .color(MetricColors.color(metric.rawValue)), style: .init(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
        }
        if let selected, let point = plot.position(date: selected, value: plot.lower, in: rect) {
          var line = Path(); line.move(to: .init(x: point.x, y: rect.minY)); line.addLine(to: point)
          context.stroke(line, with: .color(RoburStyle.ink.opacity(0.5)), style: .init(lineWidth: 1, dash: [3, 3]))
        }
      }
      .contentShape(Rectangle())
      .gesture(DragGesture(minimumDistance: 0).onChanged { value in
        let fraction = min(1, max(0, (value.location.x - rect.minX) / rect.width))
        selected = plot.nearest(to: plot.start.addingTimeInterval(Double(fraction) * plot.end.timeIntervalSince(plot.start)))
      })
      .accessibilityElement(children: .ignore)
      .accessibilityLabel("Personal trends. Drag to compare a date; current values and baseline differences appear above.")
      .accessibilityValue(selected?.formatted(date: .abbreviated, time: .omitted) ?? "Latest recorded values")
      .accessibilityAdjustableAction { direction in
        guard !plot.dates.isEmpty else { return }
        let current = selected.flatMap { plot.dates.firstIndex(of: $0) } ?? plot.dates.count - 1
        selected = plot.dates[min(plot.dates.count - 1, max(0, current + (direction == .increment ? 1 : -1)))]
      }
    }
  }
}

@MainActor
final class HomeRecoveryMonitor: ObservableObject {
  static let shared = HomeRecoveryMonitor()
  @Published private(set) var paused: Bool
  private var pending = Set<UUID>()
  private let defaults: UserDefaults
  init(defaults: UserDefaults = .standard) { self.defaults = defaults; paused = defaults.bool(forKey: "RoburHomeWorkInProgress") }
  func begin(_ stage: String) -> UUID {
    let token = UUID(); pending.insert(token)
    defaults.set(true, forKey: "RoburHomeWorkInProgress"); defaults.set(stage, forKey: "RoburHomeLastStage")
    return token
  }
  func finish(_ token: UUID) { pending.remove(token); if pending.isEmpty { defaults.set(false, forKey: "RoburHomeWorkInProgress") } }
  func background() { defaults.set(false, forKey: "RoburHomeWorkInProgress") }
  func resume() { paused = false; pending.removeAll(); defaults.set(false, forKey: "RoburHomeWorkInProgress") }
}
