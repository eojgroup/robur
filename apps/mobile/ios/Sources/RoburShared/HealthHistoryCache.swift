#if os(iOS)
import Foundation

struct HealthHistorySnapshot: Codable, Sendable {
  let savedAt: Date
  let days: [DailyHealthMetrics]
  let workouts: [WorkoutRecord]
  let reference: FitnessReference
}

/// Device-local summaries only. Encoding and disk I/O never block the UI actor.
actor HealthHistoryCache {
  static let shared = HealthHistoryCache()
  private let url: URL
  init(url: URL = URL.cachesDirectory.appending(path: "Robur/health-history-v1.json")) { self.url = url }
  func clear() { try? FileManager.default.removeItem(at: url) }
  func read(now: Date = Date()) -> HealthHistorySnapshot? {
    guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size < 20_000_000,
      let data = try? Data(contentsOf: url), let value = try? JSONDecoder().decode(HealthHistorySnapshot.self, from: data),
      value.savedAt <= now, now.timeIntervalSince(value.savedAt) < 7 * 86400 else { return nil }
    return value
  }
  func save(_ value: HealthHistorySnapshot) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let data = try JSONEncoder().encode(value)
    guard data.count < 20_000_000 else { return }
    try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
  }
}
#endif
