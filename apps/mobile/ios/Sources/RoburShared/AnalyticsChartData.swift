import Foundation

struct AnalyticsPlotPoint: Identifiable, Sendable {
  var id: String { "\(metric.rawValue)-\(date.timeIntervalSince1970)" }
  let metric: AnalyticsMetric
  let date: Date
  let value: Double
  let segment: Int
}
struct AnalyticsContribution: Identifiable, Sendable {
  var id: String { title }
  let title: String
  let value: Double
}
struct AnalyticsScorePlot: Identifiable, Sendable {
  var id: Date { date }
  let date: Date
  let score: Double
  let parts: [AnalyticsContribution]
}
struct AnalyticsChartData: Sendable {
  var points: [AnalyticsPlotPoint] = []
  var scores: [AnalyticsScorePlot] = []
  var pairs: [AnalyticsPair] = []
  var plottedPairs: [AnalyticsPair] = []
  var correlation: Double? = nil
  var pairCount = 0
}

extension TrainingAnalysisWorker {
  /// Prepare geometry only when inputs/settings change, never while scrubbing.
  func charts(series: [AnalyticsMetric: [AnalyticsReading]], history: [RecoveryHistoryPoint],
              metrics: [AnalyticsMetric], scale: AnalyticsScale, start: Date, grain: Calendar.Component?,
              fitness: Bool, x: AnalyticsMetric, y: AnalyticsMetric, lag: Int, includeReports: Bool = true,
              calendar: Calendar = .current) throws -> AnalyticsChartData {
    try Task.checkCancellation()
    var result = AnalyticsChartData()
    let firstDay = calendar.startOfDay(for: start)
    // Bound Swift Charts geometry even for decades of imported history. Full daily
    // observations remain available to the inspector and relationship statistics.
    let plottedGrain: Calendar.Component? = grain ?? (history.count > 180 ? .weekOfYear : nil)
    for metric in metrics {
      try Task.checkCancellation()
      let source = (series[metric] ?? []).filter { scale != .relative || $0.date >= firstDay }
      let values = MetricAnalytics.compare(source, scale: scale, calendar: calendar).filter { $0.date >= firstDay }
      var grouped: [AnalyticsReading] = []
      if let grain = plottedGrain {
        let buckets = Dictionary(grouping: values) { calendar.dateInterval(of: grain, for: $0.date)?.start ?? $0.date }
        for date in buckets.keys.sorted() {
          let bucket = buckets[date]!
          grouped.append(.init(date: date, value: bucket.reduce(0) { $0 + $1.value } / Double(bucket.count)))
        }
      } else { grouped = values.map { .init(date: $0.date, value: $0.value) } }
      var segment = 0, previous: Date?
      let maxGap = plottedGrain == .month ? 40 : plottedGrain == .weekOfYear ? 9 : 2
      let strideSize = max(1, Int(ceil(Double(grouped.count) / 240)))
      for (index, point) in grouped.enumerated() where point.value.isFinite && abs(point.value) <= 1e12 {
        try Task.checkCancellation()
        if let previous, (calendar.dateComponents([.day], from: previous, to: point.date).day ?? 0) > maxGap { segment += 1 }
        if index % strideSize == 0 || index == grouped.count - 1 {
          result.points.append(.init(metric: metric, date: point.date, value: point.value, segment: segment))
        }
        previous = point.date
      }
    }
    guard includeReports else { return result }
    let eligible = history.filter { $0.date >= firstDay && (fitness ? $0.fitness : $0.recovery) != nil }
    let scoreGrain: Calendar.Component? = eligible.count > 1800 ? .month : plottedGrain
    let buckets = Dictionary(grouping: eligible) { point in scoreGrain.flatMap { calendar.dateInterval(of: $0, for: point.date)?.start } ?? point.date }
    result.scores = buckets.keys.sorted().map { date in
      let bucket = buckets[date]!, count = Double(bucket.count)
      var values: [String: Double] = [:], total = 0.0
      for point in bucket {
        total += Double((fitness ? point.fitness : point.recovery) ?? 0)
        for part in fitness ? point.fitnessComponents : point.recoveryComponents { values[part.title, default: 0] += part.contribution }
      }
      return AnalyticsScorePlot(date: date, score: total / count,
        parts: values.keys.sorted().map { AnalyticsContribution(title: $0, value: values[$0]! / count) })
    }
    result.pairs = MetricAnalytics.paired(series[x] ?? [], series[y] ?? [], lagDays: lag, calendar: calendar).filter { $0.date >= firstDay }
    result.pairCount = result.pairs.count
    result.correlation = MetricAnalytics.correlation(result.pairs)
    let pairStride = max(1, Int(ceil(Double(result.pairs.count) / 400)))
    result.plottedPairs = result.pairs.enumerated().compactMap { $0.offset % pairStride == 0 ? $0.element : nil }
    try Task.checkCancellation()
    return result
  }
}
