import Combine
import Foundation
import Security
import UIKit

private struct HealthSyncConnection: Codable {
  let origin: URL
  let deviceToken: String
  let sourceDeviceId: String
  let userId: String
  var provider: String? = nil
  // The same account identifier can exist on separate Robur deployments.
  var cacheIdentity: String { origin.absoluteString + "#" + userId }
}

private enum HealthSyncKeychain {
  private static let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
    kSecAttrService as String: "com.eojgroup.robur.health-sync", kSecAttrAccount as String: "connection"]

  static func read() throws -> Data? {
    var request = query
    request[kSecReturnData as String] = true
    request[kSecMatchLimit as String] = kSecMatchLimitOne
    var result: CFTypeRef?
    let status = SecItemCopyMatching(request as CFDictionary, &result)
    if status == errSecItemNotFound { return nil }
    guard status == errSecSuccess else { throw CloudHealthSyncError.keychain }
    return result as? Data
  }

  static func save(_ data: Data) throws {
    let attributes: [String: Any] = [kSecValueData as String: data,
      kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
    var status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
    if status == errSecItemNotFound {
      status = SecItemAdd(query.merging(attributes) { _, value in value } as CFDictionary, nil)
    }
    guard status == errSecSuccess else { throw CloudHealthSyncError.keychain }
  }

  static func remove() throws {
    let status = SecItemDelete(query as CFDictionary)
    guard status == errSecSuccess || status == errSecItemNotFound else { throw CloudHealthSyncError.keychain }
  }
}

/// Avoid redirecting a request containing Health data or an account token.
private final class HealthSyncRedirectPolicy: NSObject, URLSessionTaskDelegate {
  func urlSession(_ session: URLSession, task: URLSessionTask,
                  willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                  completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}

enum CloudHealthSyncError: LocalizedError {
  case accountMismatch, endpoint, connection, consent, unavailable(Int), keychain, history, deploymentPaused
  var errorDescription: String? {
    switch self {
    case .accountMismatch: return "This device’s training data is linked to another Robur account. Sign in with that account to avoid mixing private records."
    case .endpoint: return "Enter the HTTPS origin of your Robur dashboard, without a path, password or query."
    case .connection: return "Connect this device with a new code from your web dashboard."
    case .consent: return "Cloud consent is paused or changed. Review the upload choices before resuming."
    case .unavailable(let status):
      if status == 401 { return "Your account session expired or was revoked. Sign in again to reconnect this device." }
      if status == 403 { return "The server declined this upload. Review consent in the web dashboard." }
      if status == 429 { return "The server is busy. Wait a moment before retrying." }
      return "The server could not complete the request (HTTP \(status)). No retry will start automatically."
    case .keychain: return "The device could not securely read or save the connection. Unlock it and retry."
    case .history: return "Health history did not finish loading. Refresh Health access and retry."
    case .deploymentPaused: return "Web sync is paused while the cloud service is undeployed. Health data remains on this device."
    }
  }
}

@MainActor
final class CloudHealthSync: ObservableObject {
  static let shared = CloudHealthSync()
  static var deploymentEnabled: Bool { Bundle.main.object(forInfoDictionaryKey: "RoburCloudSyncEnabled") as? Bool == true }
  @Published var serverOrigin = Bundle.main.object(forInfoDictionaryKey: "RoburCloudSyncOrigin") as? String ?? ""
  @Published private(set) var connected = false
  @Published private(set) var uploading = false
  @Published private(set) var working = false
  @Published private(set) var status = "Cloud sync is off. Health data remains on this device."
  @Published private(set) var error: String?
  @Published private(set) var uploadedRecords = 0
  @Published private(set) var lastUpload: Date?
  @Published private(set) var enabled = false
  @Published private(set) var detailedSamples = false
  @Published private(set) var workoutReviews = false
  private var connection: HealthSyncConnection?
  private var uploadTask: Task<Void, Never>?
  @Published var automaticHealthSync = UserDefaults.standard.bool(forKey: "RoburAutomaticHealthSync") {
    didSet { UserDefaults.standard.set(automaticHealthSync, forKey: "RoburAutomaticHealthSync") }
  }
  private var lastUploadedHealthRevision: Date?
  private var lastAutomaticUpload: Date?
  @Published private(set) var accountHealth: CloudHealthDashboard?
  @Published private(set) var accountHealthCachedAt: Date?
  @Published private(set) var managedAccounts = false
  @Published private(set) var accountProvider = "Google"
  @Published private(set) var accountID: String?
  @Published private(set) var syncingAccount = false
  @Published private(set) var accountStatus = "Sign in to sync training across your devices."
  private var eventArchive = AccountEventArchive()
  private var eventArchiveReadable = true
  private let eventURL = URL.applicationSupportDirectory.appending(path: "Robur/account-events.json")
  private let session: URLSession

  init() {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.urlCache = nil; configuration.httpCookieStorage = nil
    configuration.timeoutIntervalForRequest = 45
    configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
    session = URLSession(configuration: configuration, delegate: HealthSyncRedirectPolicy(), delegateQueue: nil)
    do {
      eventArchive = try JSONDecoder().decode(AccountEventArchive.self, from: Data(contentsOf: eventURL))
    } catch let error as CocoaError where error.code == .fileReadNoSuchFile { }
    catch { eventArchiveReadable = false; self.error = "The offline sync queue could not be read. Its file has been preserved." }
    guard Self.deploymentEnabled else {
      status = CloudHealthSyncError.deploymentPaused.localizedDescription
      return
    }
    do {
      if let data = try HealthSyncKeychain.read() {
        let saved = try JSONDecoder().decode(HealthSyncConnection.self, from: data)
        connection = saved; accountProvider = saved.provider ?? "Google"; accountID = saved.userId; serverOrigin = saved.origin.absoluteString; connected = true
        Task {
          guard let cached = await AccountHealthCache.shared.read(owner: saved.cacheIdentity),
            self.connection?.deviceToken == saved.deviceToken, accountHealth == nil else { return }
          accountHealth = cached.dashboard; accountHealthCachedAt = cached.savedAt
          accountStatus = "Saved account history loaded. Checking for updates when connected."
        }
        // Reopening the app never silently resumes an upload.
        status = "Connected. Review consent and upload manually when ready."
      }
    } catch { self.error = error.localizedDescription }
  }

  static func origin(_ text: String) throws -> URL {
    guard let parts = URLComponents(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
      parts.scheme?.lowercased() == "https", let host = parts.host, !host.isEmpty, parts.user == nil, parts.password == nil,
      parts.query == nil, parts.fragment == nil, parts.path.isEmpty || parts.path == "/",
      let url = parts.url else { throw CloudHealthSyncError.endpoint }
    return url
  }

  func connect(code: String, detailed: Bool, reviews: Bool) async {
    guard !working else { return }
    working = true; error = nil
    defer { working = false }
    do {
      let origin = try Self.origin(serverOrigin)
      let sourceId = UUID().uuidString
      let body: [String: HealthSyncValue] = ["code": .string(code.trimmingCharacters(in: .whitespacesAndNewlines)),
        "sourceDeviceId": .string(sourceId), "deviceName": .string(UIDevice.current.name)]
      let response = try await request(origin: origin, path: "/api/pairings/redeem", method: "POST", body: body)
      struct Pairing: Decodable { let deviceToken: String; let userId: String }
      let pairing = try JSONDecoder().decode(Pairing.self, from: response)
      guard eventArchive.owner.isEmpty || eventArchive.owner == pairing.userId else { throw CloudHealthSyncError.accountMismatch }
      let saved = HealthSyncConnection(origin: origin, deviceToken: pairing.deviceToken, sourceDeviceId: sourceId, userId: pairing.userId)
      try HealthSyncKeychain.save(JSONEncoder().encode(saved))
      replaceConnection(saved); connected = true; accountProvider = "Google"; accountID = saved.userId
      try await consent(detailed: detailed, reviews: reviews)
      status = "Connected and consent saved. Choose Upload to share approved history."
    } catch { self.error = error.localizedDescription }
  }

  func refreshAccountConfiguration() async {
    do {
      struct Config: Decodable { let managedAccounts: Bool? }
      let origin = try Self.origin(serverOrigin)
      let data = try await request(origin: origin, path: "/api/config")
      managedAccounts = try JSONDecoder().decode(Config.self, from: data).managedAccounts ?? false
    } catch { /* Offline clients retain their existing account and pending edits. */ }
  }
  func accountRequest(path: String, method: String = "GET", body: [String: HealthSyncValue]? = nil) async throws -> Data {
    guard let connection else { throw CloudHealthSyncError.connection }
    return try await request(origin: connection.origin, path: path, method: method, token: connection.deviceToken, body: body)
  }
  func beginManagedSignIn(challenge: String, state: String) async throws -> URL {
    let origin = try Self.origin(serverOrigin)
    let data = try await request(origin: origin, path: "/api/auth/oidc/native/start", method: "POST", token: connection?.deviceToken,
      body: ["challenge": .string(challenge), "state": .string(state)])
    struct Start: Decodable { let url: URL }
    let result = try JSONDecoder().decode(Start.self, from: data)
    guard result.url.scheme == "https", result.url.host == origin.host else { throw CloudHealthSyncError.endpoint }
    return result.url
  }
  func finishManagedSignIn(code: String, verifier: String, shareHealth: Bool, detailed: Bool, reviews: Bool) async {
    guard !working else { return }
    working = true; error = nil; defer { working = false }
    do {
      let origin = try Self.origin(serverOrigin), sourceId = UUID().uuidString
      let wasConnected = connected
      let data = try await request(origin: origin, path: "/api/auth/oidc/native/redeem", method: "POST",
        body: ["code": .string(code), "verifier": .string(verifier), "sourceDeviceId": .string(sourceId), "deviceName": .string(UIDevice.current.name)])
      struct Session: Decodable { let deviceToken: String; let userId: String }
      let result = try JSONDecoder().decode(Session.self, from: data)
      guard eventArchive.owner.isEmpty || eventArchive.owner == result.userId else { throw CloudHealthSyncError.accountMismatch }
      let saved = HealthSyncConnection(origin: origin, deviceToken: result.deviceToken, sourceDeviceId: sourceId, userId: result.userId, provider: "Robur")
      try HealthSyncKeychain.save(JSONEncoder().encode(saved))
      replaceConnection(saved); connected = true; accountID = saved.userId; accountProvider = "Robur"
      if !wasConnected && shareHealth { try await consent(detailed: detailed, reviews: reviews) }
      status = "Your Robur account is connected. Training follows this account across devices."
    } catch { self.error = error.localizedDescription }
  }

  func appleChallenge() async throws -> String {
    let origin = try Self.origin(serverOrigin)
    let data = try await request(origin: origin, path: "/api/auth/apple/challenge", method: "POST")
    struct Challenge: Decodable { let nonce: String }
    return try JSONDecoder().decode(Challenge.self, from: data).nonce
  }
  func connectApple(identityToken: Data, nonce: String, detailed: Bool, reviews: Bool) async {
    guard !working else { return }
    working = true; error = nil
    defer { working = false }
    do {
      let origin = try Self.origin(serverOrigin), sourceId = UUID().uuidString
      guard let token = String(data: identityToken, encoding: .utf8) else { throw CloudHealthSyncError.connection }
      let linking = connection != nil
      let body: [String: HealthSyncValue] = ["identityToken": .string(token), "nonce": .string(nonce), "platform": .string("native"),
        "sourceDeviceId": .string(sourceId), "link": .bool(linking)]
      let data = try await request(origin: origin, path: "/api/auth/apple/session", method: "POST", token: connection?.deviceToken, body: body)
      struct Session: Decodable { let deviceToken: String; let userId: String }
      let result = try JSONDecoder().decode(Session.self, from: data)
      guard eventArchive.owner.isEmpty || eventArchive.owner == result.userId else { throw CloudHealthSyncError.accountMismatch }
      let saved = HealthSyncConnection(origin: origin, deviceToken: result.deviceToken, sourceDeviceId: sourceId, userId: result.userId, provider: "Apple")
      try HealthSyncKeychain.save(JSONEncoder().encode(saved))
      replaceConnection(saved); connected = true; accountID = saved.userId; accountProvider = "Apple"
      if !linking { try await consent(detailed: detailed, reviews: reviews) }
      status = linking ? "Apple ID linked to your existing Robur account." : "Signed in with Apple. Training sync is connected."
    } catch { self.error = error.localizedDescription }
  }

  func resume(detailed: Bool, reviews: Bool) async {
    guard !working else { return }
    working = true; error = nil
    defer { working = false }
    do {
      try await consent(detailed: detailed, reviews: reviews)
      status = "Consent saved. Uploads start only when you choose Upload."
    } catch { self.error = error.localizedDescription }
  }

  private func consent(detailed: Bool, reviews: Bool) async throws {
    guard let connection else { throw CloudHealthSyncError.connection }
    _ = try await request(origin: connection.origin, path: "/api/health/consent", method: "POST", token: connection.deviceToken,
      body: ["version": .string("health-sync-v1"), "detailedSamples": .bool(detailed), "workoutReviews": .bool(reviews)])
    enabled = true; detailedSamples = detailed; workoutReviews = reviews
  }

  private func replaceConnection(_ saved: HealthSyncConnection) {
    if connection?.cacheIdentity != saved.cacheIdentity {
      if let previous = connection?.cacheIdentity { Task { await AccountHealthCache.shared.clear(owner: previous) } }
      accountHealth = nil; accountHealthCachedAt = nil
      lastUploadedHealthRevision = nil; lastUpload = nil; lastAutomaticUpload = nil
      enabled = false; detailedSamples = false; workoutReviews = false
    }
    connection = saved
  }

  func pause() async {
    let stopping = uploadTask
    stopping?.cancel(); enabled = false; error = nil
    await stopping?.value
    working = true
    defer { working = false }
    status = "Uploads paused on this device."
    guard let connection else { return }
    do {
      _ = try await request(origin: connection.origin, path: "/api/health/consent", method: "DELETE", token: connection.deviceToken)
      status = "Cloud consent paused. Existing cloud records are retained until you delete them."
    } catch { self.error = "This device is paused; server pause could not be confirmed. \(error.localizedDescription)" }
  }

  func disconnect() {
    uploadTask?.cancel(); enabled = false
    do {
      try HealthSyncKeychain.remove()
      if let owner = connection?.cacheIdentity { Task { await AccountHealthCache.shared.clear(owner: owner) } }
      connection = nil; connected = false; accountHealth = nil; accountID = nil; lastUpload = nil
      accountHealthCachedAt = nil; lastUploadedHealthRevision = nil
      status = "Disconnected on this device. Cloud records remain until you delete them in the web dashboard."
      error = nil
    } catch { self.error = error.localizedDescription }
  }

  func disconnectDevice() async {
    guard !working else { return }
    working = true
    defer { working = false }
    if let connection {
      do {
        _ = try await request(origin: connection.origin, path: "/api/health/device", method: "DELETE", token: connection.deviceToken)
      } catch {
        disconnect()
        self.error = "Disconnected locally; server revocation could not be confirmed. \(error.localizedDescription)"
        return
      }
    }
    disconnect()
  }

  func deleteCloudData() async {
    guard let connection, !working else { return }
    working = true; error = nil
    defer { working = false }
    do {
      _ = try await request(origin: connection.origin, path: "/api/health/data", method: "DELETE", token: connection.deviceToken)
      disconnect()
      status = "Cloud health records deleted and device access revoked. Local Apple Health records are unchanged."
    } catch { self.error = error.localizedDescription }
  }

  func startUpload(health: HealthKitClient, journal: WorkoutJournal) {
    guard !working, enabled else { return }
    uploadTask = Task { await upload(health: health, journal: journal) }
  }

  func startAutomaticUpload(health: HealthKitClient, journal: WorkoutJournal) {
    guard automaticHealthSync, let revision = health.healthHistoryRevision, revision != lastUploadedHealthRevision, enabled, !working, health.authorizationRequested, !health.isLoadingHistory,
      health.historyError == nil, !health.healthUploadDays.isEmpty || !health.healthUploadWorkouts.isEmpty,
      lastAutomaticUpload.map({ Date().timeIntervalSince($0) >= 60 }) ?? true else { return }
    lastAutomaticUpload = Date()
    uploadTask = Task { await upload(health: health, journal: journal, fullHistory: false) }
  }

  func cancelUpload() { uploadTask?.cancel() }

  private func upload(health: HealthKitClient, journal: WorkoutJournal, fullHistory: Bool = true) async {
    guard let connection, enabled else { error = CloudHealthSyncError.connection.localizedDescription; return }
    working = true; uploading = true; error = nil; uploadedRecords = 0
    defer { working = false; uploading = false; uploadTask = nil }
    do {
      struct Status: Decodable {
        struct Consent: Decodable { let detailedSamples: Bool; let workoutReviews: Bool?; let enabled: Bool? }
        let consent: Consent?
      }
      let data = try await request(origin: connection.origin, path: "/api/health/status", token: connection.deviceToken)
      let server = try JSONDecoder().decode(Status.self, from: data)
      guard let consent = server.consent, consent.enabled != false, consent.detailedSamples == detailedSamples,
        (consent.workoutReviews ?? false) == workoutReviews else { enabled = false; throw CloudHealthSyncError.consent }
      status = fullHistory ? "Reading all available approved Health history…" : "Syncing recent approved Health summaries…"
      guard health.authorizationRequested, !health.healthRecoveryRequired else { throw CloudHealthSyncError.history }
      if fullHistory { await health.loadHistory(range: .all) }
      try Task.checkCancellation()
      guard health.historyError == nil, !health.isLoadingHistory else { throw CloudHealthSyncError.history }
      if detailedSamples && fullHistory {
        let ids = health.workouts.map(\.id)
        for (index, id) in ids.enumerated() {
          try Task.checkCancellation()
          status = "Reading workout observations \(index + 1) / \(ids.count)…"
          await health.loadWorkoutDetails(id: id)
        }
      }
      let defaults = UserDefaults.standard
      let capturedRevision = health.healthHistoryRevision
      let analysisRequest = TrainingAnalysisRequest(days: health.healthUploadDays, workouts: health.healthUploadWorkouts,
        annotations: journal.annotations, maxHR: defaults.object(forKey: "RoburMaxHeartRate") as? Double ?? 190,
        stepsGoal: defaults.object(forKey: "RoburStepsGoal") as? Double ?? 8000,
        exerciseGoal: defaults.object(forKey: "RoburExerciseGoal") as? Double ?? 30,
        historyStart: health.analyticsHistoryStart,
        fitnessReference: health.fitnessReference)
      let cutoff = fullHistory ? Date.distantPast : Date().addingTimeInterval(-90 * 86_400)
      let workouts = health.healthUploadWorkouts.filter { $0.start >= cutoff }, readings = HealthHistoryReadings.make(days: analysisRequest.days).filter { $0.date >= cutoff }
      let analysis = try await TrainingAnalysisWorker.shared.make(analysisRequest).recoveryAnalysis
      let records = try await HealthExportWorker.shared.make(days: analysisRequest.days.filter { $0.date >= cutoff }, workouts: workouts,
        readings: readings, annotations: analysisRequest.annotations, analysis: analysis,
        includeReviews: workoutReviews && fullHistory, includeDetails: detailedSamples && fullHistory,
        includeNutrition: defaults.bool(forKey: "RoburNutritionCloud"))
      let batches = try HealthSyncBatch.split(records.filter { $0.observedAt >= cutoff }, sourceDeviceId: connection.sourceDeviceId)
      for (index, batch) in batches.enumerated() {
        try Task.checkCancellation()
        guard enabled else { throw CloudHealthSyncError.consent }
        status = "Uploading batch \(index + 1) / \(batches.count)…"
        _ = try await request(origin: connection.origin, path: "/api/health/sync", method: "POST", token: connection.deviceToken,
          encodedBody: HealthSyncBatch.encoder().encode(batch))
        uploadedRecords += batch.records.count
      }
      lastUploadedHealthRevision = capturedRevision
      lastUpload = Date()
      status = "Uploaded \(uploadedRecords) records. Repeated uploads update existing records."
    } catch is CancellationError { status = "Upload cancelled. Completed batches remain saved; retrying will update them." }
    catch { self.error = error.localizedDescription }
  }

  private func accountValues(planner: TrainingPlannerStore, journal: WorkoutJournal) throws -> [String: (String, [String: HealthSyncValue])] {
    func object<T: Encodable>(_ value: T) throws -> [String: HealthSyncValue] {
      var data = try JSONDecoder().decode([String: HealthSyncValue].self, from: HealthSyncBatch.encoder().encode(value))
      if case .array(let muscles) = data["muscles"] {
        data["muscles"] = .array(muscles.sorted { String(describing: $0) < String(describing: $1) })
      }
      if case .object(var quick) = data["quickReview"], case .array(let focus) = quick["sportFocus"] {
        quick["sportFocus"] = .array(focus.sorted { String(describing: $0) < String(describing: $1) }); data["quickReview"] = .object(quick)
      }
      return data
    }
    var values: [String: (String, [String: HealthSyncValue])] = [:]
    for entry in planner.entries { values["plan:\(entry.id.uuidString)"] = ("plan", try object(AccountPlan(entry))) }
    if workoutReviews {
      for (id, review) in journal.annotations {
        if let id = UUID(uuidString: id)?.uuidString { values["review:\(id)"] = ("review", try object(review)) }
      }
    }
    return values
  }
  private func persistAccountQueue() throws {
    guard eventArchiveReadable else { throw CloudHealthSyncError.history }
    try FileManager.default.createDirectory(at: eventURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    try JSONEncoder().encode(eventArchive).write(to: eventURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
  }
  func captureAccountChanges(planner: TrainingPlannerStore, journal: WorkoutJournal) {
    guard let connection, eventArchiveReadable else { return }
    do {
      if eventArchive.owner != connection.userId { eventArchive = AccountEventArchive(owner: connection.userId) }
      eventArchive.capture(try accountValues(planner: planner, journal: journal))
      try persistAccountQueue()
    } catch { self.error = error.localizedDescription }
  }
  func syncAccount(planner: TrainingPlannerStore, journal: WorkoutJournal) async {
    guard let connection, !syncingAccount, eventArchiveReadable else { return }
    syncingAccount = true
    defer { syncingAccount = false }
    do {
      // Restore account-level choices without re-granting revoked Health consent.
      struct Status: Decodable { struct Consent: Decodable { let workoutReviews: Bool; let detailedSamples: Bool }; let consent: Consent? }
      let statusData = try await request(origin: connection.origin, path: "/api/health/status", token: connection.deviceToken)
      let consent = try JSONDecoder().decode(Status.self, from: statusData).consent
      guard self.connection?.deviceToken == connection.deviceToken else { return }
      enabled = consent != nil
      workoutReviews = consent?.workoutReviews ?? false; detailedSamples = consent?.detailedSamples ?? false
      let healthData = try await request(origin: connection.origin, path: "/api/health/dashboard?days=365", token: connection.deviceToken)
      guard self.connection?.deviceToken == connection.deviceToken else { return }
      let dashboard = try HealthSyncBatch.decoder().decode(CloudHealthDashboard.self, from: healthData)
      if accountHealth != dashboard { accountHealth = dashboard }
      accountHealthCachedAt = nil
      try? await AccountHealthCache.shared.save(owner: connection.cacheIdentity, dashboard: dashboard)
      guard self.connection?.deviceToken == connection.deviceToken else {
        await AccountHealthCache.shared.clear(owner: connection.cacheIdentity)
        return
      }
      captureAccountChanges(planner: planner, journal: journal)
      // Review uploads always respect the current account consent, including queued edits.
      let pending = eventArchive.pending.values.filter { $0.kind != "review" || workoutReviews }
      var received: [AccountEvent] = []
      if pending.isEmpty {
        let data = try await request(origin: connection.origin, path: "/api/account/events", token: connection.deviceToken)
        received = try JSONDecoder().decode(AccountEventResponse.self, from: data).events
      } else {
        let items = Array(pending)
        for offset in stride(from: 0, to: items.count, by: 200) {
          let batch = Array(items[offset..<min(offset + 200, items.count)])
          let data = try await request(origin: connection.origin, path: "/api/account/events", method: "POST", token: connection.deviceToken,
            encodedBody: JSONEncoder().encode(AccountEventResponse(events: batch)))
          guard self.connection?.deviceToken == connection.deviceToken else { return }
          received = try JSONDecoder().decode(AccountEventResponse.self, from: data).events
          eventArchive.acknowledge(batch); try persistAccountQueue()
        }
      }
      guard self.connection?.deviceToken == connection.deviceToken else { return }
      for event in received {
        // Edits made while this request was running stay in the durable outbox.
        guard eventArchive.pending[event.key] == nil else { continue }
        if eventArchive.events[event.key] != event {
          let applied: Bool
          if event.kind == "plan" { applied = try await planner.applyAccountEvent(event) }
          else { applied = try journal.applyAccountReview(event) }
          guard applied else { throw CloudHealthSyncError.history }
          eventArchive.events[event.key] = event
        }
      }
      eventArchive.snapshots = try accountValues(planner: planner, journal: journal).mapValues { $0.1 }
      try persistAccountQueue()
      accountStatus = "Training synced · \(Date().formatted(date: .omitted, time: .shortened))"
    } catch is CancellationError { }
    catch { accountStatus = "Offline or sync unavailable. Saved edits will retry."; self.error = error.localizedDescription }
  }

  private func request(origin: URL, path: String, method: String = "GET", token: String? = nil,
                       body: [String: HealthSyncValue]? = nil, encodedBody: Data? = nil) async throws -> Data {
    guard Self.deploymentEnabled else { throw CloudHealthSyncError.deploymentPaused }
    guard let url = URL(string: path, relativeTo: origin)?.absoluteURL else { throw CloudHealthSyncError.endpoint }
    var request = URLRequest(url: url)
    request.httpMethod = method
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
    if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
    request.httpBody = try encodedBody ?? body.map { try JSONEncoder().encode($0) }
    let (data, response) = try await session.data(for: request)
    if let response = response as? HTTPURLResponse, response.statusCode == 401,
      let token, token == connection?.deviceToken {
      disconnect()
      accountStatus = "Sign in again. Your saved training edits remain on this device."
    }
    guard let response = response as? HTTPURLResponse, (200..<300).contains(response.statusCode) else {
      throw CloudHealthSyncError.unavailable((response as? HTTPURLResponse)?.statusCode ?? 0)
    }
    return data
  }
}
