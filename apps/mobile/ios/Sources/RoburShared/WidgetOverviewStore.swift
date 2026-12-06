import Foundation
import Security

/// A device-only, bounded projection shared with the iOS widget extension.
/// Uses a dedicated access group, never the account credential service/group.
actor WidgetOverviewStore {
  static let shared = WidgetOverviewStore()
  static let byteLimit = 65_536
  private var group: String? {
    guard let value = Bundle.main.object(forInfoDictionaryKey: "RoburOverviewKeychainGroup") as? String,
      !value.isEmpty, !value.contains("$("), value.hasSuffix(".com.eojgroup.robur.overview") else { return nil }
    return value
  }
  private var query: [String: Any]? {
    guard let group else { return nil }
    return [kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: "com.eojgroup.robur.widget-overview.v1",
      kSecAttrAccount as String: "summary", kSecAttrAccessGroup as String: group,
      kSecAttrSynchronizable as String: false]
  }
  static func encoded(_ summary: WidgetHealthSummary) -> Data? {
    guard summary.recoveryTrend.count <= 60, summary.fitnessTrend.count <= 60,
      summary.cardioTrend.count <= 60, summary.activityTrend.count <= 60,
      summary.healthReadings.count <= 20, summary.trainingMix.count <= 5,
      (summary.muscleTraining?.exposure.count ?? 0) <= 9,
      let data = try? JSONEncoder().encode(summary), data.count <= byteLimit else { return nil }
    return data
  }
  @discardableResult
  func save(_ summary: WidgetHealthSummary) -> Bool {
    guard let query, let data = Self.encoded(summary) else { return false }
    let attributes: [String: Any] = [kSecValueData as String: data,
      kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
    let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
    if status == errSecItemNotFound {
      return SecItemAdd(query.merging(attributes) { _, value in value } as CFDictionary, nil) == errSecSuccess
    }
    return status == errSecSuccess
  }
  func read(now: Date = Date()) -> WidgetHealthSummary? {
    guard var query else { return nil }
    query[kSecReturnData as String] = true
    query[kSecMatchLimit as String] = kSecMatchLimitOne
    var result: CFTypeRef?
    guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
      let data = result as? Data, data.count <= Self.byteLimit,
      let summary = try? JSONDecoder().decode(WidgetHealthSummary.self, from: data),
      summary.refreshedAt <= now.addingTimeInterval(60), now.timeIntervalSince(summary.refreshedAt) < 86_400 else { return nil }
    return summary
  }
  func clear() {
    guard let query else { return }
    SecItemDelete(query as CFDictionary)
  }
}
