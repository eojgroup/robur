import XCTest
@testable import Robur

final class WidgetAnalyticsSettingsTests: XCTestCase {
  func testEveryWidgetMetricAndViewHasSiriDisplayMetadata() {
    XCTAssertEqual(Set(WidgetAnalyticsSignal.caseDisplayRepresentations.keys), Set(WidgetAnalyticsSignal.allCases))
    XCTAssertEqual(Set(WidgetAnalyticsMode.caseDisplayRepresentations.keys), Set(WidgetAnalyticsMode.allCases))
  }

  func testFiltersStayBoundedAndKeepAtLeastOneMetric() throws {
    var settings = WidgetAnalyticsSettings()
    settings.select(.signals)
    XCTAssertEqual(settings.signals, [.hrv, .restingHR, .sleep])
    settings.toggle(.oxygen)
    XCTAssertEqual(settings.signals, [.restingHR, .sleep, .oxygen])
    settings.toggle(.restingHR); settings.toggle(.sleep); settings.toggle(.oxygen)
    XCTAssertEqual(settings.signals, [.oxygen])
    settings.toggle(.fitness)
    XCTAssertEqual(settings.signals, [.oxygen], "A hidden mode cannot inject unrelated metrics")
    XCTAssertNotNil(WidgetOverviewStore.encodedSettings(settings))
    settings.signals = [.oxygen, .oxygen]
    XCTAssertNil(WidgetOverviewStore.encodedSettings(settings))
    settings.select(.muscles)
    XCTAssertTrue(settings.signals.isEmpty)
    XCTAssertNotNil(WidgetOverviewStore.encodedSettings(settings))
    settings.select(.signals); settings.cycleSignals()
    XCTAssertEqual(settings.signals, [.restingHR, .sleep, .respiratoryRate])
    XCTAssertTrue(settings.isValid)
  }

  func testPeriodFiltersRecordedDatesWithoutInventingZeroActivity() {
    var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    let now = Date(timeIntervalSince1970: 1_800_000_000), today = calendar.startOfDay(for: now)
    let older = calendar.date(byAdding: .day, value: -14, to: today)!
    let measured = calendar.date(byAdding: .day, value: -2, to: today)!
    var summary = WidgetHealthSummary(refreshedAt: now)
    summary.signalTrends = [.init(signal: .steps, points: [.init(date: older, value: 5000), .init(date: measured, value: 0), .init(date: now.addingTimeInterval(86400), value: 9000)])]
    var settings = WidgetAnalyticsSettings(); settings.select(.activity); settings.signals = [.steps]; settings.period = .week
    let week = summary.chartSeries(settings: settings, now: now, calendar: calendar)
    XCTAssertEqual(week.first?.points, [.init(date: measured, value: 0)])
    settings.period = .month
    XCTAssertEqual(summary.chartSeries(settings: settings, now: now, calendar: calendar).first?.points.count, 2)
    XCTAssertEqual(summary.chartSeries(settings: settings, now: now, calendar: calendar).first?.points.last?.date, measured)
  }

  func testSummaryProjectsRealDailyTrainingWithoutRawRecordsOrNotes() throws {
    let now = Date(), start = now.addingTimeInterval(-7200)
    let workout = WorkoutRecord(id: "synthetic", start: start, end: start.addingTimeInterval(1800), title: "Run", symbol: "figure.run", minutes: 30,
      distanceKm: nil, energyKcal: nil, averageHeartRate: nil, source: "Fixture")
    let summary = WidgetHealthSummary.make(days: [DailyHealthMetrics(date: Calendar.current.startOfDay(for: now), hrv: 55)], workouts: [workout],
      annotations: ["synthetic": WorkoutAnnotation(notes: "Private fixture note")], now: now)
    XCTAssertEqual(summary.signalTrends.first { $0.signal == .training }?.points.map(\.value), [30])
    XCTAssertEqual(summary.signalTrends.first { $0.signal == .hrv }?.points.map(\.value), [55])
    let data = try XCTUnwrap(WidgetOverviewStore.encoded(summary))
    XCTAssertLessThan(data.count, WidgetOverviewStore.byteLimit)
    XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("Private fixture note"))
  }
}
