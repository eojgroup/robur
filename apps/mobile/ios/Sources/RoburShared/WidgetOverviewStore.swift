import Foundation
import Security

/// A device-only, bounded projection shared with the widget on this device.
/// Uses a dedicated access group, never the account credential service/group.
actor WidgetOverviewStore {
  static let shared = WidgetOverviewStore()
  static let byteLimit = 65_536
  private var group: String? {
    guard let value = Bundle.main.object(forInfoDictionaryKey: "RoburOverviewKeychainGroup") as? String,
      !value.isEmpty, !value.contains("$("), value.hasSuffix(".com.eojgroup.robur.overview") else { return nil }
    return value
  }
  private func query(account: String = "summary") -> [String: Any]? {
    guard let group else { return nil }
    return [kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: "com.eojgroup.robur.widget-overview.v1",
      kSecAttrAccount as String: account, kSecAttrAccessGroup as String: group,
      kSecAttrSynchronizable as String: false]
  }
  static func encoded(_ summary: WidgetHealthSummary) -> Data? {
    guard summary.recoveryTrend.count <= 60, summary.fitnessTrend.count <= 60,
      summary.cardioTrend.count <= 60, summary.activityTrend.count <= 60,
      summary.healthReadings.count <= 24, summary.trainingMix.count <= 5,
      summary.signalTrends.count <= 24, summary.signalTrends.allSatisfy({ $0.points.count <= 60 }),
      (summary.muscleTraining?.exposure.count ?? 0) <= 9,
      let data = try? JSONEncoder().encode(summary), data.count <= byteLimit else { return nil }
    return data
  }
  @discardableResult
  func save(_ summary: WidgetHealthSummary) -> Bool {
    guard let query = query(), let data = Self.encoded(summary) else { return false }
    let attributes: [String: Any] = [kSecValueData as String: data,
      kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
    let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
    if status == errSecItemNotFound {
      return SecItemAdd(query.merging(attributes) { _, value in value } as CFDictionary, nil) == errSecSuccess
    }
    return status == errSecSuccess
  }
  func read(now: Date = Date()) -> WidgetHealthSummary? {
    guard var query = query() else { return nil }
    query[kSecReturnData as String] = true
    query[kSecMatchLimit as String] = kSecMatchLimitOne
    var result: CFTypeRef?
    guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
      let data = result as? Data, data.count <= Self.byteLimit,
      let summary = try? JSONDecoder().decode(WidgetHealthSummary.self, from: data),
      summary.refreshedAt <= now.addingTimeInterval(60), now.timeIntervalSince(summary.refreshedAt) < 86_400 else { return nil }
    return summary
  }
  func updateNutrition(_ trends: [WidgetMetricTrend], now: Date = Date()) {
    var summary = read(now: now) ?? WidgetHealthSummary(refreshedAt: now)
    let signals: Set<WidgetAnalyticsSignal> = [.dietaryEnergy, .protein, .carbohydrates, .fat]
    summary.signalTrends.removeAll { signals.contains($0.signal) }
    summary.signalTrends += trends.filter { signals.contains($0.signal) }
    summary.healthReadings.removeAll { signals.contains(WidgetAnalyticsSignal(rawValue: $0.key) ?? .recovery) }
    summary.healthReadings += trends.compactMap { trend in
      guard signals.contains(trend.signal), let point = trend.points.last, point.value.isFinite, point.value >= 0 else { return nil }
      return OverviewHealthReading(key: trend.signal.rawValue, title: trend.signal.title, value: point.value, unit: trend.signal.unit, date: point.date)
    }
    save(summary)
  }
  func clear() {
    guard let query = query() else { return }
    SecItemDelete(query as CFDictionary)
  }
  static func encodedSettings(_ settings: WidgetAnalyticsSettings) -> Data? {
    guard settings.isValid, let data = try? JSONEncoder().encode(settings), data.count <= 1024 else { return nil }
    return data
  }
  func settings() -> WidgetAnalyticsSettings {
    guard var query = query(account: "analytics-settings") else { return .init() }
    query[kSecReturnData as String] = true; query[kSecMatchLimit as String] = kSecMatchLimitOne
    var result: CFTypeRef?
    guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
      let data = result as? Data, data.count <= 1024,
      let settings = try? JSONDecoder().decode(WidgetAnalyticsSettings.self, from: data), settings.isValid else { return .init() }
    return settings
  }
  @discardableResult func saveSettings(_ settings: WidgetAnalyticsSettings) -> Bool {
    guard let query = query(account: "analytics-settings"), let data = Self.encodedSettings(settings) else { return false }
    let attributes: [String: Any] = [kSecValueData as String: data,
      kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
    let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
    if status == errSecItemNotFound { return SecItemAdd(query.merging(attributes) { _, value in value } as CFDictionary, nil) == errSecSuccess }
    return status == errSecSuccess
  }
  func selectMode(_ mode: WidgetAnalyticsMode) { var value = settings(); value.select(mode); saveSettings(value) }
  func cycleMode() {
    let value = settings(), modes = WidgetAnalyticsMode.allCases
    selectMode(modes[((modes.firstIndex(of: value.mode) ?? 0) + 1) % modes.count])
  }
  func cyclePeriod() { var value = settings(); value.period = value.period == .week ? .month : .week; saveSettings(value) }
  func toggleSignal(_ signal: WidgetAnalyticsSignal) { var value = settings(); value.toggle(signal); saveSettings(value) }
  func cycleSignals() { var value = settings(); value.cycleSignals(); saveSettings(value) }
}
