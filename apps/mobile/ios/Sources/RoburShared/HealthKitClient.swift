import Combine
import Foundation
import HealthKit
import WidgetKit

@MainActor
final class HealthKitClient: ObservableObject {
  @Published private(set) var snapshot: FitnessSnapshot?
  @Published private(set) var authorizationRequested: Bool
  @Published private(set) var isRefreshing = false
  @Published private(set) var hasHealthData = false
  @Published private(set) var lastUpdated: Date?
  @Published private(set) var lastError: String?
  @Published private(set) var healthRecoveryRequired = false

  #if os(iOS)
  private var refreshingNutrition = false
  #if DEBUG
  private var usesPreviewData = false
  #endif
  private var nutritionRefreshPending = false
  @Published private(set) var analyticsWorkouts: [WorkoutRecord] = []
  @Published private(set) var dailyMetrics: [DailyHealthMetrics] = []
  @Published var accountWorkouts: [WorkoutRecord] = [] { didSet { rebuildAccountWorkouts() } }
  @Published var accountDays: [DailyHealthMetrics] = [] { didSet { rebuildAccountDays() } }
  var availableWorkouts: [WorkoutRecord] {
    let start = historyRange.startDate() ?? .distantPast
    return analyticsWorkouts.filter { $0.start >= start }
  }
  // Export only values from successful live queries, never stale fallback fields.
  var healthUploadDays: [DailyHealthMetrics] { localUploadDays }
  var healthUploadWorkouts: [WorkoutRecord] { localAnalyticsWorkouts }
  @Published private(set) var healthHistoryRevision: Date?
  private func rebuildAccountWorkouts() {
    var records = Dictionary(accountWorkouts.map { ($0.id, $0) }, uniquingKeysWith: { _, value in value })
    for record in localAnalyticsWorkouts { records[record.id] = record }
    let combined = records.values.sorted { $0.start > $1.start }
    if analyticsWorkouts != combined { analyticsWorkouts = combined }
  }
  private func rebuildAccountDays() {
    var records = Dictionary(accountDays.map { ($0.date, $0) }, uniquingKeysWith: { _, value in value })
    for record in localDailyMetrics { records[record.date] = records[record.date].map { record.fillingMissing(from: $0) } ?? record }
    let combined = records.values.sorted { $0.date < $1.date }
    if dailyMetrics != combined { dailyMetrics = combined }
  }
  @Published private(set) var workouts: [WorkoutRecord] = []
  private var localAnalyticsWorkouts: [WorkoutRecord] = [] { didSet { rebuildAccountWorkouts() } }
  @Published private(set) var analyticsHistoryStart: Date?
  @Published private(set) var effortImportStatus: String?
  @Published private(set) var effortImportError: String?
  @Published private(set) var needsHealthAuthorizationReview = false
  private var effortCandidates: [String: [WorkoutEffortCandidate]] = [:]
  @Published private(set) var fitnessReadings: [FitnessReading] = []
  private var localDailyMetrics: [DailyHealthMetrics] = [] { didSet { rebuildAccountDays() } }
  private var localUploadDays: [DailyHealthMetrics] = []
  @Published private(set) var profile = HealthProfile()
  @Published private(set) var fitnessReference = FitnessReference(value: nil, establishedAt: .distantFuture)
  @Published private(set) var workoutDetailsLoading: Set<String> = []
  @Published private(set) var workoutDetailsError: String?
  private var rawWorkouts: [String: HKWorkout] = [:]
  private var loadedWorkoutDetails: Set<String> = []
  @Published private(set) var historyRange: HistoryRange = .quarter
  @Published private(set) var isLoadingHistory = false
  @Published private(set) var historyError: String?
  private var historyRequest = UUID()
  private let historyImports = HistoryImportController()
  private var completedFreshHistory = false
  private var historyFreshness = HealthHistoryFreshness()
  @Published private(set) var cachedHistoryDate: Date?
  func clearSavedHealthHistory() async { await HealthHistoryCache.shared.clear(); cachedHistoryDate = nil; historyFreshness = HealthHistoryFreshness() }
  #endif

  private static let authorizationRequestKey = "RoburHealthKitAuthorizationRequested"

  private let store: HKHealthStore
  private let defaults: UserDefaults

  init(store: HKHealthStore = HKHealthStore(), defaults: UserDefaults = .standard) {
    self.store = store
    self.defaults = defaults
    authorizationRequested = defaults.bool(forKey: Self.authorizationRequestKey)
    #if os(iOS)
    healthRecoveryRequired = defaults.bool(forKey: "RoburHealthImportInProgress") || defaults.bool(forKey: "RoburHomeWorkInProgress")
    if healthRecoveryRequired {
      let previous = defaults.bool(forKey: "RoburHomeWorkInProgress") ? (defaults.string(forKey: "RoburHomeLastStage") ?? "home analysis") : (defaults.string(forKey: "RoburHealthImportStage") ?? "Health loading")
      defaults.set(previous, forKey: "RoburHealthPreviousImportStage")
      lastError = "The previous Health refresh was interrupted at \(previous). Saved data stays available. Retry when ready."
    }
    #endif
    #if os(iOS)
    if authorizationRequested {
      Task {
        guard let cached = await HealthHistoryCache.shared.read(), !completedFreshHistory, localDailyMetrics.isEmpty else { return }
        localDailyMetrics = cached.days; localAnalyticsWorkouts = cached.workouts
        workouts = cached.workouts.filter { $0.start >= (historyRange.startDate() ?? .distantPast) }
        fitnessReadings = HealthHistoryReadings.make(days: cached.days).filter { $0.date >= Calendar.current.startOfDay(for: historyRange.startDate() ?? .distantPast) }
        fitnessReference = cached.reference; cachedHistoryDate = cached.savedAt
        analyticsHistoryStart = cached.workouts.map(\.start).min()
        hasHealthData = !cached.days.isEmpty || !cached.workouts.isEmpty
      }
    }
    #endif
  }

  var statusText: String {
    if isRefreshing {
      return "Updating Apple Health…"
    }

    if let lastError {
      return lastError
    }

    if hasHealthData, let lastUpdated {
      return "Apple Health updated (\(lastUpdated.formatted(date: .omitted, time: .shortened)))"
    }

    if authorizationRequested {
      return "No approved Apple Health data found yet"
    }

    return "Apple Health ready"
  }

  var promptTitle: String {
    authorizationRequested ? "Refresh Apple Health" : "Connect Apple Health"
  }

  var promptMessage: String {
    if authorizationRequested {
      return "Robur reads approved Health data on this device. Use Access to share effort, steps, exercise, stand time, body measurements and other newly supported categories. Manage existing permissions and history in the Health app."
    }

    return "Robur reads workouts, Fitness effort, sleep, heart metrics, steps, exercise, stand time, body measurements and shared profile information to show your training and progress. Choose which categories and history to share."
  }

  func requestAuthorization() {
    guard !isRefreshing else { return }
    guard HKHealthStore.isHealthDataAvailable() else {
      lastError = "Apple Health is unavailable on this device."
      return
    }

    healthRecoveryRequired = false
    Task {
      do {
        try await store.requestAuthorization(toShare: Set<HKSampleType>(), read: readTypes)
        authorizationRequested = true
        defaults.set(true, forKey: Self.authorizationRequestKey)
        lastError = nil
        await refreshTodaySnapshot()
      } catch {
        lastError = "Unable to request Apple Health access: \(error.localizedDescription)"
      }
    }
  }

  func refreshTodaySnapshot() async {
    guard authorizationRequested, !isRefreshing, !healthRecoveryRequired else { return }
    guard HKHealthStore.isHealthDataAvailable() else {
      snapshot = RoburData.noHealthData
      hasHealthData = false
      lastError = "Apple Health is unavailable on this device."
      return
    }

    await refreshAvailableHealth(read: { try await self.readMetrics() }, loadHistory: {
      #if os(iOS)
      await self.loadHistory(range: self.historyRange)
      #endif
    })
  }

  /// A summary failure must never prevent independent history queries.
  func refreshAvailableHealth(read: () async throws -> HealthMetrics, loadHistory: () async -> Void) async {
    guard !isRefreshing else { return }
    isRefreshing = true
    importStage("daily summary")
    defer { isRefreshing = false; defaults.set(false, forKey: "RoburHealthImportInProgress") }
    do {
      let metrics = try await read()
      snapshot = HealthSnapshotBuilder.makeSnapshot(from: metrics)
      hasHealthData = metrics.hasData
      lastUpdated = Date()
      WidgetCenter.shared.reloadAllTimelines()
      lastError = nil
    } catch {
      lastError = "The summary could not refresh: \(error.localizedDescription). Available history is still loaded below."
    }
    await loadHistory()
  }

  private func importStage(_ stage: String) {
    defaults.set(true, forKey: "RoburHealthImportInProgress")
    defaults.set(stage, forKey: "RoburHealthImportStage")
  }
  func retryInterruptedHealthImport() async {
    healthRecoveryRequired = false
    await refreshTodaySnapshot()
  }
  var healthDiagnosticSummary: String {
    let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown"
    let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown"
    return "Robur \(version) (\(build))\nOS: \(ProcessInfo.processInfo.operatingSystemVersionString)\nHome stage: \(defaults.string(forKey: "RoburHomeLastStage") ?? "none")\nPrevious interrupted stage: \(defaults.string(forKey: "RoburHealthPreviousImportStage") ?? "none")\nLast loading stage: \(defaults.string(forKey: "RoburHealthImportStage") ?? "none")\nNo Health records or account credentials are included."
  }

  private nonisolated static func queryDeadline(_ query: HKQuery, store: HKHealthStore,
    gate: HealthQueryCompletionGate, timeout: @escaping @Sendable () -> Void) {
    DispatchQueue.global().asyncAfter(deadline: .now() + 15) {
      guard gate.claim() else { return }
      store.stop(query)
      timeout()
    }
  }

  private var readTypes: Set<HKObjectType> {
    var types: Set<HKObjectType> = [
      HKObjectType.workoutType(),
      HKObjectType.quantityType(forIdentifier: .restingHeartRate)!,
      HKObjectType.quantityType(forIdentifier: .heartRateVariabilitySDNN)!,
      HKObjectType.quantityType(forIdentifier: .distanceCycling)!,
      HKObjectType.quantityType(forIdentifier: .stepCount)!,
      HKObjectType.quantityType(forIdentifier: .appleExerciseTime)!,
      HKObjectType.quantityType(forIdentifier: .vo2Max)!,
      HKObjectType.categoryType(forIdentifier: .sleepAnalysis)!
    ]
    #if os(iOS)
    types.insert(HKObjectType.quantityType(forIdentifier: .heartRate)!)
    types.insert(HKObjectType.quantityType(forIdentifier: .activeEnergyBurned)!)
    let quantityIdentifiers: [HKQuantityTypeIdentifier] = [
      .vo2Max, .stepCount, .appleExerciseTime, .appleStandTime, .bodyMass,
      .height, .bodyMassIndex, .bodyFatPercentage, .respiratoryRate, .oxygenSaturation,
      .distanceWalkingRunning, .runningStrideLength,
      .dietaryEnergyConsumed, .dietaryProtein, .dietaryCarbohydrates, .dietaryFatTotal
    ]
    for identifier in quantityIdentifiers {
      if let type = HKObjectType.quantityType(forIdentifier: identifier) { types.insert(type) }
    }
    let characteristics: [HKCharacteristicTypeIdentifier] = [.dateOfBirth, .biologicalSex, .bloodType]
    for identifier in characteristics {
      if let type = HKObjectType.characteristicType(forIdentifier: identifier) { types.insert(type) }
    }
    if #available(iOS 18.0, *) {
      types.insert(HKObjectType.quantityType(forIdentifier: .workoutEffortScore)!)
      types.insert(HKObjectType.quantityType(forIdentifier: .estimatedWorkoutEffortScore)!)
    }
    #endif
    return types
  }

  private func readMetrics() async throws -> HealthMetrics {
    let now = Date()
    var calendar = Calendar(identifier: .iso8601)
    calendar.timeZone = .current
    let weekStart = calendar.dateInterval(of: .weekOfYear, for: now)?.start ?? now
    let sleepStart = calendar.date(byAdding: .hour, value: -36, to: now) ?? now
    let heartMetricStart = calendar.date(byAdding: .day, value: -7, to: now) ?? now

    async let restingHeartRate = try? latestQuantity(
      identifier: .restingHeartRate,
      unit: HKUnit.count().unitDivided(by: HKUnit.minute()),
      start: heartMetricStart,
      end: now
    )
    async let heartRateVariability = try? latestQuantity(
      identifier: .heartRateVariabilitySDNN,
      unit: HKUnit.secondUnit(with: .milli),
      start: heartMetricStart,
      end: now
    )
    async let sleep = try? sleepMinutes(from: sleepStart, to: now)
    async let cyclingDistance = try? cumulativeQuantity(
      identifier: .distanceCycling,
      start: weekStart,
      end: now,
      unit: HKUnit.meterUnit(with: .kilo)
    )
    async let workouts = try? weeklyWorkoutMetrics(from: weekStart, to: now)

    let workoutMetrics = await workouts ?? WeeklyWorkoutMetrics(runningKm: 0, cyclingKm: 0, strengthSessions: 0, trainingMinutes: 0, workoutCount: 0)
    let cyclingKm = workoutMetrics.cyclingKm > 0
      ? workoutMetrics.cyclingKm
      : await cyclingDistance

    return HealthMetrics(
      sleepMinutes: await sleep,
      restingHeartRateBpm: await restingHeartRate,
      heartRateVariabilityMs: await heartRateVariability,
      runningKm: workoutMetrics.runningKm,
      cyclingKm: cyclingKm,
      strengthSessions: workoutMetrics.strengthSessions,
      trainingMinutes: workoutMetrics.trainingMinutes,
      workoutCount: workoutMetrics.workoutCount
    )
  }

  // HealthKit delivers these callbacks on background queues. Explicit Sendable
  // handlers keep them independent of this observable client's MainActor.
  private func latestQuantity(
    identifier: HKQuantityTypeIdentifier,
    unit: HKUnit,
    start: Date,
    end: Date
  ) async throws -> Double? {
    guard let sampleType = HKQuantityType.quantityType(forIdentifier: identifier) else {
      return nil
    }

    let predicate = HKQuery.predicateForSamples(
      withStart: start,
      end: end,
      options: [.strictStartDate, .strictEndDate]
    )
    let sortDescriptors = [NSSortDescriptor(key: HKSampleSortIdentifierEndDate, ascending: false)]

    let healthStore = store
    return try await withCheckedThrowingContinuation { continuation in
      let completion = HealthQueryCompletionGate()
      let query = HKSampleQuery(
        sampleType: sampleType,
        predicate: predicate,
        limit: 1,
        sortDescriptors: sortDescriptors
      ) { @Sendable _, samples, error in
        guard completion.claim() else { return }
        if let error {
          continuation.resume(throwing: error)
          return
        }

        let quantity = (samples?.first as? HKQuantitySample)?.quantity
        continuation.resume(returning: HealthNumericSafety.reading(quantity?.doubleValue(for: unit)))
      }
      healthStore.execute(query)
      Self.queryDeadline(query, store: healthStore, gate: completion) {
        continuation.resume(throwing: NSError(domain: "Robur.Health", code: 1, userInfo: [NSLocalizedDescriptionKey: "Health query timed out. Available categories can still load."]))
      }
    }
  }

  private func cumulativeQuantity(
    identifier: HKQuantityTypeIdentifier,
    start: Date,
    end: Date,
    unit: HKUnit
  ) async throws -> Double? {
    guard let quantityType = HKQuantityType.quantityType(forIdentifier: identifier) else {
      return nil
    }

    let predicate = HKQuery.predicateForSamples(withStart: start, end: end, options: .strictStartDate)

    let healthStore = store
    return try await withCheckedThrowingContinuation { continuation in
      let completion = HealthQueryCompletionGate()
      let query = HKStatisticsQuery(
        quantityType: quantityType,
        quantitySamplePredicate: predicate,
        options: .cumulativeSum
      ) { @Sendable _, result, error in
        guard completion.claim() else { return }
        if let error {
          continuation.resume(throwing: error)
          return
        }

        continuation.resume(returning: HealthNumericSafety.reading(result?.sumQuantity()?.doubleValue(for: unit)))
      }
      healthStore.execute(query)
      Self.queryDeadline(query, store: healthStore, gate: completion) {
        continuation.resume(throwing: NSError(domain: "Robur.Health", code: 1, userInfo: [NSLocalizedDescriptionKey: "Health query timed out. Available categories can still load."]))
      }
    }
  }

  private func sleepMinutes(from start: Date, to end: Date) async throws -> Int? {
    let sampleType = HKObjectType.categoryType(forIdentifier: .sleepAnalysis)!
    let predicate = HKQuery.predicateForSamples(withStart: start, end: end, options: [])
    let asleepValues: Set<Int> = [
      HKCategoryValueSleepAnalysis.asleepUnspecified.rawValue,
      HKCategoryValueSleepAnalysis.asleepCore.rawValue,
      HKCategoryValueSleepAnalysis.asleepDeep.rawValue,
      HKCategoryValueSleepAnalysis.asleepREM.rawValue
    ]

    let healthStore = store
    let intervals: [DateInterval] = try await withCheckedThrowingContinuation { continuation in
      let completion = HealthQueryCompletionGate()
      let query = HKSampleQuery(
        sampleType: sampleType,
        predicate: predicate,
        limit: HKObjectQueryNoLimit,
        sortDescriptors: [NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: true)]
      ) { @Sendable _, samples, error in
        guard completion.claim() else { return }
        if let error {
          continuation.resume(throwing: error)
          return
        }

        let intervals = (samples ?? []).compactMap { sample -> DateInterval? in
          guard let category = sample as? HKCategorySample,
                asleepValues.contains(category.value) else {
            return nil
          }

          let intervalStart = max(category.startDate, start)
          let intervalEnd = min(category.endDate, end)
          guard intervalEnd > intervalStart else {
            return nil
          }

          return DateInterval(start: intervalStart, end: intervalEnd)
        }
        continuation.resume(returning: intervals)
      }
      healthStore.execute(query)
      Self.queryDeadline(query, store: healthStore, gate: completion) {
        continuation.resume(throwing: NSError(domain: "Robur.Health", code: 1, userInfo: [NSLocalizedDescriptionKey: "Health query timed out. Available categories can still load."]))
      }
    }

    let mergedIntervals = merge(intervals: intervals)
    let minutes = Int((mergedIntervals.reduce(0) { $0 + $1.duration } / 60).rounded())
    return minutes > 0 ? minutes : nil
  }

  private func weeklyWorkoutMetrics(from start: Date, to end: Date) async throws -> WeeklyWorkoutMetrics {
    let predicate = HKQuery.predicateForSamples(withStart: start, end: end, options: .strictStartDate)
    let sortDescriptors = [NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: false)]

    let healthStore = store
    return try await withCheckedThrowingContinuation { continuation in
      let completion = HealthQueryCompletionGate()
      let query = HKSampleQuery(
        sampleType: HKObjectType.workoutType(),
        predicate: predicate,
        limit: 10000,
        sortDescriptors: sortDescriptors
      ) { @Sendable _, samples, error in
        guard completion.claim() else { return }
        if let error {
          continuation.resume(throwing: error)
          return
        }

        guard (samples?.count ?? 0) < 10000 else {
          continuation.resume(throwing: NSError(domain: "Robur.Health", code: 2, userInfo: [NSLocalizedDescriptionKey: "Weekly workout data exceeds the summary limit. Saved history remains available."]))
          return
        }
        let workouts = (samples ?? []).compactMap { $0 as? HKWorkout }.filter { $0.duration.isFinite && $0.duration > 0 && $0.duration <= 31536000 }
        let runningWorkouts = workouts.filter { $0.workoutActivityType == .running }
        let cyclingWorkouts = workouts.filter { $0.workoutActivityType == .cycling }
        let strengthSessions = workouts.filter {
          $0.workoutActivityType == .traditionalStrengthTraining ||
            $0.workoutActivityType == .functionalStrengthTraining
        }.count
        let distanceUnit = HKUnit.meterUnit(with: .kilo)

        continuation.resume(
          returning: WeeklyWorkoutMetrics(
            runningKm: runningWorkouts.reduce(0) { total, workout in
              total + (workout.totalDistance?.doubleValue(for: distanceUnit) ?? 0)
            },
            cyclingKm: cyclingWorkouts.reduce(0) { total, workout in
              total + (workout.totalDistance?.doubleValue(for: distanceUnit) ?? 0)
            },
            strengthSessions: strengthSessions,
            trainingMinutes: Int((workouts.reduce(0) { $0 + $1.duration } / 60).rounded()),
            workoutCount: workouts.count
          )
        )
      }
      healthStore.execute(query)
      Self.queryDeadline(query, store: healthStore, gate: completion) {
        continuation.resume(throwing: NSError(domain: "Robur.Health", code: 1, userInfo: [NSLocalizedDescriptionKey: "Health query timed out. Available categories can still load."]))
      }
    }
  }

  private func merge(intervals: [DateInterval]) -> [DateInterval] {
    let sortedIntervals = intervals.sorted { $0.start < $1.start }
    guard var current = sortedIntervals.first else {
      return []
    }

    var merged: [DateInterval] = []
    for interval in sortedIntervals.dropFirst() {
      if interval.start <= current.end {
        current = DateInterval(start: current.start, end: max(current.end, interval.end))
      } else {
        merged.append(current)
        current = interval
      }
    }
    merged.append(current)
    return merged
  }
}

private struct WeeklyWorkoutMetrics {
  let runningKm: Double
  let cyclingKm: Double
  let strengthSessions: Int
  let trainingMinutes: Int
  let workoutCount: Int
}

#if os(iOS)
extension HealthKitClient {
  #if DEBUG
  // Explicitly injected data for simulator presentation tests; the app uses the default initializer.
  convenience init(previewWorkouts: [WorkoutRecord], previewReadings: [FitnessReading], defaults: UserDefaults,
                   previewDays: [DailyHealthMetrics] = [], previewProfile: HealthProfile = HealthProfile()) {
    self.init(defaults: defaults)
    usesPreviewData = true
    workouts = previewWorkouts
    localAnalyticsWorkouts = previewWorkouts
    analyticsHistoryStart = previewWorkouts.map(\.start).min()
    fitnessReadings = previewReadings
    localDailyMetrics = previewDays
    profile = previewProfile
    rebuildAccountDays()
    rebuildAccountWorkouts()
  }
  #endif

  func loadHistory(range: HistoryRange) async {
    guard authorizationRequested, HKHealthStore.isHealthDataAvailable(), !healthRecoveryRequired else { return }
    if historyFreshness.canReuse(range: range, now: Date()) {
      historyRange = range
      let firstDay = Calendar.current.startOfDay(for: range.startDate() ?? .distantPast)
      workouts = localAnalyticsWorkouts.filter { $0.start >= firstDay }
      fitnessReadings = HealthHistoryReadings.make(days: localDailyMetrics).filter { $0.date >= firstDay }
      return
    }
    await historyImports.run(range: range) { selectedRange in
      await self.performHistoryImport(range: selectedRange)
    }
  }

  private func performHistoryImport(range: HistoryRange) async {
    historyRange = range
    importStage("history lookup")
    let request = UUID()
    historyRequest = request
    isLoadingHistory = true
    historyError = nil
    effortImportError = nil
    defer {
      if historyRequest == request { isLoadingHistory = false; defaults.set(false, forKey: "RoburHealthImportInProgress") }
    }
    await refreshHealthAuthorizationReview()
    let now = Date()
    let visibleStart: Date
    if let bounded = range.startDate(now: now) { visibleStart = bounded }
    else { visibleStart = await earliestAvailableHistoryDate(now: now) }
    guard historyRequest == request else { return }
    // Analytics always retain enough data for independent 7/28/30/90-day baselines.
    let baselineStart = Calendar.current.date(byAdding: .day, value: -91, to: now) ?? visibleStart
    // Include a prior baseline before the visible range for sleep/HRV comparisons.
    let contextStart = Calendar.current.date(byAdding: .day, value: -31, to: visibleStart) ?? visibleStart
    let healthStart = max(store.earliestPermittedSampleDate(), min(contextStart, baselineStart))
    // Keep training impulses independent of the displayed chart range: resetting
    // a 42-day EWMA when the range changes would also change today's recovery.
    let workoutStart = await earliestHistorySample(type: HKObjectType.workoutType(), now: now) ?? healthStart
    let workoutReadStart = HealthHistoryReadings.workoutQueryStart(range: range, earliest: workoutStart, healthStart: healthStart, now: now)
    do {
      async let workoutSamples = historySamples(type: HKObjectType.workoutType(), start: workoutReadStart, end: now)
      async let referenceResult = readFitnessReference(now: now)
      async let healthHistory = readDailyHealth(from: healthStart, to: now)
      async let userProfile = readProfile(now: now)

      importStage("daily history")
      let history = try await healthHistory
      guard historyRequest == request else { return }
      localUploadDays = history.days.filter { $0.date <= now }
      let days = HealthHistoryReadings.retainingUnavailableMetrics(in: history.days, previous: localDailyMetrics,
        unavailable: history.unavailable, start: healthStart, end: now).filter { $0.date <= now }
      localDailyMetrics = days
      // Mark the live query as authoritative before any later cache read can finish.
      completedFreshHistory = true
      cachedHistoryDate = nil
      healthHistoryRevision = Date()
      fitnessReadings = HealthHistoryReadings.make(days: days).filter { $0.date >= Calendar.current.startOfDay(for: visibleStart) }
      importStage("workout summaries")
      let samples = try await workoutSamples
      let profileResult = await userProfile
      let reference = await referenceResult
      guard historyRequest == request else { return }
      var seenWorkoutIDs: Set<UUID> = []
      let imported = samples.compactMap { $0 as? HKWorkout }.filter { seenWorkoutIDs.insert($0.uuid).inserted }
      guard historyRequest == request else { return }
      // Keep heavy HealthKit objects only for workouts available for on-demand detail.
      rawWorkouts = Dictionary(imported.filter { $0.startDate >= visibleStart }.map { ($0.uuid.uuidString, $0) }, uniquingKeysWith: { _, latest in latest })
      loadedWorkoutDetails = []
      analyticsHistoryStart = workoutStart
      fitnessReference = reference
      let previous = Dictionary(localAnalyticsWorkouts.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
      let summaries = imported.map { workout in
        let heartType = HKQuantityType.quantityType(forIdentifier: .heartRate)!
        let energyType = HKQuantityType.quantityType(forIdentifier: .activeEnergyBurned)!
        let info = Self.workoutPresentation(workout.workoutActivityType)
        return WorkoutRecord(id: workout.uuid.uuidString, start: workout.startDate, end: workout.endDate,
          title: info.0, symbol: info.1, minutes: workout.duration / 60,
          distanceKm: workout.totalDistance?.doubleValue(for: .meterUnit(with: .kilo)),
          energyKcal: workout.statistics(for: energyType)?.sumQuantity()?.doubleValue(for: .kilocalorie()),
          averageHeartRate: workout.statistics(for: heartType)?.averageQuantity()?.doubleValue(for: HKUnit.count().unitDivided(by: .minute())),
          source: workout.sourceRevision.source.name, appleEffort: previous[workout.uuid.uuidString]?.appleEffort,
          heartRateSamples: [],
          effortSource: previous[workout.uuid.uuidString]?.effortSource,
          activityType: Self.workoutActivity(workout.workoutActivityType))
      }
      localAnalyticsWorkouts = HealthHistoryReadings.mergingWorkouts(imported: summaries, previous: localAnalyticsWorkouts,
        since: workoutReadStart, fullHistory: range == .all)
      workouts = localAnalyticsWorkouts.filter { $0.start >= visibleStart }
      updateEffortStatus()
      fitnessReadings = HealthHistoryReadings.make(days: days).filter { $0.date >= Calendar.current.startOfDay(for: visibleStart) }
      localDailyMetrics = days
      profile = profileResult
      completedFreshHistory = true
      cachedHistoryDate = nil
      healthHistoryRevision = Date()
      await saveHistorySummaries(now: now)
      WidgetCenter.shared.reloadAllTimelines()
      // Optional effort must not block publication or persistence of the basic history.
      importStage("workout effort")
      let effort = await readWorkoutEffort(from: workoutReadStart, to: now)
      guard historyRequest == request else { return }
      effortCandidates = effort.candidates; effortImportError = effort.error
      if effort.error == nil {
        localAnalyticsWorkouts = localAnalyticsWorkouts.map { record in
          guard record.start >= workoutReadStart else { return record }
          var updated = record
          updated.appleEffort = effort.values[record.id]?.score
          updated.effortSource = effort.values[record.id]?.source
          return updated
        }
        workouts = localAnalyticsWorkouts.filter { $0.start >= visibleStart }
      }
      updateEffortStatus()
      if history.unavailable.isEmpty {
        historyFreshness = HealthHistoryFreshness(loadedAt: Date(), start: healthStart, includesAll: range == .all)
      } else { historyFreshness = HealthHistoryFreshness() }
      healthHistoryRevision = Date()
      await saveHistorySummaries(now: Date())
    } catch is CancellationError {
      // Cancellation is control flow, never a Health permission or data error.
    } catch {
      guard historyRequest == request else { return }
      historyError = "Unable to load history: \(error.localizedDescription). Pull to refresh to retry."
    }
  }

  private func saveHistorySummaries(now: Date) async {
    let summaries = localAnalyticsWorkouts.prefix(20000).map { record in
      var summary = record; summary.heartRateSamples = []; summary.splits = []; return summary
    }
    try? await HealthHistoryCache.shared.save(.init(savedAt: now, days: Array(localDailyMetrics.suffix(20000)), workouts: summaries, reference: fitnessReference))
  }

  /// Bound all-history statistics to real approved records, rather than enumerating
  /// every calendar day since HealthKit's earliest permitted save date.
  private func earliestAvailableHistoryDate(now: Date) async -> Date {
    let types = readTypes.compactMap { $0 as? HKSampleType }
    let earliest = await withTaskGroup(of: Date?.self, returning: Date?.self) { group in
      for type in types { group.addTask { await self.earliestHistorySample(type: type, now: now) } }
      var result: Date?
      for await date in group {
        if let date, date <= now { result = min(result ?? date, date) }
      }
      return result
    }
    return earliest ?? Calendar.current.date(byAdding: .day, value: -91, to: now)!
  }

  private func earliestHistorySample(type: HKSampleType, now: Date) async -> Date? {
    let healthStore = store
    return await withCheckedContinuation { continuation in
      let gate = HealthQueryCompletionGate()
      let predicate = HKQuery.predicateForSamples(withStart: healthStore.earliestPermittedSampleDate(), end: now, options: [])
      let query = HKSampleQuery(sampleType: type, predicate: predicate, limit: 1,
        sortDescriptors: [NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: true)]) { @Sendable query, samples, _ in
        guard gate.claim() else { return }; healthStore.stop(query)
        continuation.resume(returning: samples?.first?.startDate)
      }
      healthStore.execute(query)
      DispatchQueue.global().asyncAfter(deadline: .now() + 8) {
        guard gate.claim() else { return }; healthStore.stop(query); continuation.resume(returning: nil)
      }
    }
  }

  private func readFitnessReference(now: Date) async -> FitnessReference {
    let unavailable = FitnessReference(value: nil, establishedAt: .distantFuture)
    guard let type = HKObjectType.quantityType(forIdentifier: .vo2Max),
      let first = await earliestHistorySample(type: type, now: now),
      let end = Calendar.current.date(byAdding: .day, value: 28, to: Calendar.current.startOfDay(for: first)) else { return unavailable }
    guard end <= now else { return FitnessReference(value: nil, establishedAt: end) }
    guard let samples = try? await historySamples(type: type, start: first, end: end) else { return unavailable }
    let values = samples.compactMap { ($0 as? HKQuantitySample)?.quantity.doubleValue(for: HKUnit(from: "ml/kg*min")) }
      .filter { $0.isFinite && $0 > 0 }
    guard values.count >= 2 else { return unavailable }
    return FitnessReference(value: values.reduce(0, +) / Double(values.count), establishedAt: end)
  }

  func refreshHealthAuthorizationReview() async {
    // The old authorizationRequested flag only records that a sheet was shown.
    // It does not mean newly introduced read types have ever been requested.
    let status = try? await store.statusForAuthorizationRequest(toShare: [], read: readTypes)
    needsHealthAuthorizationReview = status == .shouldRequest
  }

  private struct EffortImportResult {
    var values: [String: WorkoutEffortSelection] = [:]
    var candidates: [String: [WorkoutEffortCandidate]] = [:]
    var error: String? = nil
  }

  /// Import all scopes, including the workout's default activity. Older versions
  /// discarded non-nil activities, which silently omitted real Fitness ratings.
  private func readWorkoutEffort(from start: Date, to end: Date) async -> EffortImportResult {
    guard #available(iOS 18.0, *) else {
      return EffortImportResult(error: "Apple Fitness effort requires iOS 18 or later.")
    }
    do {
      let healthStore = store
      let relationships: [HKWorkoutEffortRelationship] = try await withCheckedThrowingContinuation { continuation in
        let completion = HealthQueryCompletionGate()
        let query = HKWorkoutEffortRelationshipQuery(predicate: HKQuery.predicateForSamples(withStart: start, end: end, options: .strictStartDate), anchor: nil, options: .mostRelevant) { @Sendable query, relationships, _, error in
          guard completion.claim() else { return }
          // This is a long-running query. Stop before resuming the snapshot so a
          // later Health edit cannot resume the checked continuation a second time.
          healthStore.stop(query)
          if let error { continuation.resume(throwing: error) }
          else { continuation.resume(returning: relationships ?? []) }
        }
        healthStore.execute(query)
        Self.queryDeadline(query, store: healthStore, gate: completion) {
          continuation.resume(throwing: NSError(domain: "Robur.Health", code: 1, userInfo: [NSLocalizedDescriptionKey: "Health query timed out. Available categories can still load."]))
        }
      }
      var result = EffortImportResult()
      for relationship in relationships {
        let id = relationship.workout.uuid.uuidString
        let values = effortValues(samples: relationship.samples ?? [], activity: relationship.activity)
        result.candidates[id, default: []].append(contentsOf: values)
      }
      result.values = result.candidates.compactMapValues { HealthImportMath.effort($0) }
      if result.candidates.values.contains(where: { HealthImportMath.hasAmbiguousEffort($0) }) {
        result.error = "Some Health effort ratings conflict at the same measurement time. Those scores were left unavailable rather than guessing which rating is current."
      }
      return result
    } catch {
      return EffortImportResult(error: "Effort relationships could not be read: \(error.localizedDescription). Review Health access or open a workout to retry its effort.")
    }
  }

  @available(iOS 18.0, *)
  private func effortValues(samples: [HKSample], activity: HKWorkoutActivity?) -> [WorkoutEffortCandidate] {
    samples.compactMap { sample in
      guard let quantity = sample as? HKQuantitySample else { return nil }
      let source: WorkoutEffortSource
      switch quantity.quantityType.identifier {
      case HKQuantityTypeIdentifier.workoutEffortScore.rawValue: source = .reported
      case HKQuantityTypeIdentifier.estimatedWorkoutEffortScore.rawValue: source = .estimated
      default: return nil
      }
      return WorkoutEffortCandidate(score: quantity.quantity.doubleValue(for: .appleEffortScore()),
        source: source, date: quantity.endDate, activityID: activity?.uuid.uuidString,
        durationMinutes: activity.map { $0.duration / 60 }, sampleID: quantity.uuid.uuidString)
    }
  }

  private func refreshRelatedEffort(for workout: HKWorkout) async {
    guard #available(iOS 18.0, *) else { return }
    let id = workout.uuid.uuidString
    let cachedCandidates = effortCandidates[id] ?? []
    let cached = HealthImportMath.effort(cachedCandidates)
    // Apple's mostRelevant relationship result is authoritative. A broad sample
    // fallback must not reintroduce older ratings with the same workout endDate.
    guard cached?.source != .reported else { updateEffortStatus(); return }
    var candidates = cachedCandidates
    var failures = 0
    // Association predicates, not timestamps, recover scores missing from the
    // relationship query. Activity scores can live on any constituent activity.
    let scopes: [HKWorkoutActivity?] = [nil] + workout.workoutActivities.map { Optional($0) }
    for activity in scopes {
      let predicate = HKQuery.predicateForWorkoutEffortSamplesRelated(workout: workout, activity: activity)
      let identifiers: [HKQuantityTypeIdentifier] = [.workoutEffortScore, .estimatedWorkoutEffortScore]
      for identifier in identifiers {
        do {
          let samples = try await associatedSamples(identifier: identifier, predicate: predicate)
          candidates.append(contentsOf: effortValues(samples: samples, activity: activity))
        } catch { failures += 1 }
      }
    }
    candidates = Array(Set(candidates))
    if HealthImportMath.hasAmbiguousEffort(candidates) {
      effortImportError = "Conflicting associated effort ratings have the same measurement time. Refresh Health data to request Fitness's current rating; Robur has not guessed which edit is latest."
      updateEffortStatus()
      return
    }
    effortCandidates[id] = candidates
    if let selection = HealthImportMath.fallbackEffort(cached: cached, candidates: candidates) {
      if let index = workouts.firstIndex(where: { $0.id == id }) {
        workouts[index].appleEffort = selection.score
        workouts[index].effortSource = selection.source
      }
      if let index = localAnalyticsWorkouts.firstIndex(where: { $0.id == id }) {
        localAnalyticsWorkouts[index].appleEffort = selection.score
        localAnalyticsWorkouts[index].effortSource = selection.source
      }
    }
    if failures > 0 {
      effortImportError = "Some associated effort data could not be read. Available ratings are still shown; review Robur's Health access and retry."
    }
    updateEffortStatus()
  }

  private func updateEffortStatus() {
    guard #available(iOS 18.0, *) else {
      effortImportStatus = "Apple Fitness effort requires iOS 18 or later."
      return
    }
    let reported = workouts.filter { $0.effortSource == .reported }.count
    let estimated = workouts.filter { $0.effortSource == .estimated }.count
    if reported + estimated > 0 {
      effortImportStatus = "\(reported) Fitness ratings · \(estimated) Apple estimates. Recorded ratings take priority over estimates."
    } else {
      let review = needsHealthAuthorizationReview ? "New Health categories need review. Use Access to request workout effort, then refresh. " : ""
      effortImportStatus = review + "No Apple Fitness effort shared for these workouts. Review workout effort in Robur's Health access, then refresh. Opening a workout retries its associated ratings."
    }
  }

  func loadWorkoutDetails(id: String) async {
    guard !workoutDetailsLoading.contains(id), let workout = rawWorkouts[id] else { return }
    let previousSummary = localAnalyticsWorkouts.first { $0.id == id }
    workoutDetailsLoading.insert(id)
    defer {
      workoutDetailsLoading.remove(id)
      if previousSummary != localAnalyticsWorkouts.first(where: { $0.id == id }) { healthHistoryRevision = Date() }
    }
    workoutDetailsError = nil
    await refreshRelatedEffort(for: workout)
    guard !loadedWorkoutDetails.contains(id) else { return }
    do {
      let associated = HKQuery.predicateForObjects(from: workout)
      async let heart = try? associatedSamples(identifier: .heartRate, predicate: associated)
      async let steps = try? associatedSamples(identifier: .stepCount, predicate: associated)
      async let distances = try? associatedSamples(identifier: workout.workoutActivityType == .cycling ? .distanceCycling : .distanceWalkingRunning, predicate: associated)
      let heartResult = await heart
      let stepsResult = await steps
      let distanceResult = await distances
      let heartSamples = heartResult ?? []
      let stepSamples = stepsResult ?? []
      let distanceSamples = distanceResult ?? []
      let bpm = HKUnit.count().unitDivided(by: .minute())
      let heartValues = heartSamples.map { WorkoutHeartSample(date: $0.startDate, bpm: $0.quantity.doubleValue(for: bpm)) }
      let totalSteps = stepSamples.reduce(0) { $0 + $1.quantity.doubleValue(for: .count()) }
      var splits: [WorkoutSplit] = []
      var coveredKm = 0.0
      var splitStart = workout.startDate
      for sample in distanceSamples {
        let distance = sample.quantity.doubleValue(for: .meterUnit(with: .kilo))
        guard distance > 0, sample.endDate > sample.startDate else { continue }
        var remaining = distance
        var cursor = sample.startDate
        let secondsPerKm = sample.endDate.timeIntervalSince(sample.startDate) / distance
        while coveredKm + remaining >= 1 {
          let needed = 1 - coveredKm
          let boundary = cursor.addingTimeInterval(needed * secondsPerKm)
          splits.append(WorkoutSplit(index: splits.count + 1, minutes: boundary.timeIntervalSince(splitStart) / 60, distanceKm: 1))
          splitStart = boundary
          cursor = boundary
          remaining -= needed
          coveredKm = 0
        }
        coveredKm += remaining
      }
      if let index = workouts.firstIndex(where: { $0.id == id }) {
        workouts[index].heartRateSamples = heartValues
        workouts[index].splits = splits
        if totalSteps > 0 && workout.duration > 0 { workouts[index].cadence = totalSteps / (workout.duration / 60) }
      }
      if let index = localAnalyticsWorkouts.firstIndex(where: { $0.id == id }) {
        localAnalyticsWorkouts[index].heartRateSamples = heartValues
        localAnalyticsWorkouts[index].splits = splits
        if totalSteps > 0 && workout.duration > 0 { localAnalyticsWorkouts[index].cadence = totalSteps / (workout.duration / 60) }
      }
      if heartResult != nil && stepsResult != nil && distanceResult != nil { loadedWorkoutDetails.insert(id) }
      else { workoutDetailsError = "Some workout details are unavailable. Approved data is still shown; reopen to retry." }
    }
  }

  private func associatedSamples(identifier: HKQuantityTypeIdentifier, predicate: NSPredicate) async throws -> [HKQuantitySample] {
    guard let type = HKQuantityType.quantityType(forIdentifier: identifier) else { return [] }
    let healthStore = store
    return try await withCheckedThrowingContinuation { continuation in
      let completion = HealthQueryCompletionGate()
      let query = HKSampleQuery(sampleType: type, predicate: predicate, limit: HKObjectQueryNoLimit,
        sortDescriptors: [NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: true)]) { @Sendable _, samples, error in
        guard completion.claim() else { return }
        if let error { continuation.resume(throwing: error) }
        else { continuation.resume(returning: (samples ?? []).compactMap { $0 as? HKQuantitySample }) }
      }
      healthStore.execute(query)
      Self.queryDeadline(query, store: healthStore, gate: completion) {
        continuation.resume(throwing: NSError(domain: "Robur.Health", code: 1, userInfo: [NSLocalizedDescriptionKey: "Health query timed out. Available categories can still load."]))
      }
    }
  }

  private struct DailyQuantitySpec: Sendable {
    let metric: FitnessMetric
    let identifier: HKQuantityTypeIdentifier
    let unit: HKUnit
    let cumulative: Bool
  }

  private func readDailyHealth(from start: Date, to end: Date) async throws -> (days: [DailyHealthMetrics], unavailable: Set<FitnessMetric>) {
    let specs: [DailyQuantitySpec] = [
      DailyQuantitySpec(metric: .steps, identifier: .stepCount, unit: .count(), cumulative: true),
      DailyQuantitySpec(metric: .exercise, identifier: .appleExerciseTime, unit: .minute(), cumulative: true),
      DailyQuantitySpec(metric: .stand, identifier: .appleStandTime, unit: .minute(), cumulative: true),
      DailyQuantitySpec(metric: .dietaryEnergy, identifier: .dietaryEnergyConsumed, unit: .kilocalorie(), cumulative: true),
      DailyQuantitySpec(metric: .protein, identifier: .dietaryProtein, unit: .gram(), cumulative: true),
      DailyQuantitySpec(metric: .carbohydrates, identifier: .dietaryCarbohydrates, unit: .gram(), cumulative: true),
      DailyQuantitySpec(metric: .fat, identifier: .dietaryFatTotal, unit: .gram(), cumulative: true),
      DailyQuantitySpec(metric: .energy, identifier: .activeEnergyBurned, unit: .kilocalorie(), cumulative: true),
      DailyQuantitySpec(metric: .restingHR, identifier: .restingHeartRate, unit: HKUnit.count().unitDivided(by: .minute()), cumulative: false),
      DailyQuantitySpec(metric: .hrv, identifier: .heartRateVariabilitySDNN, unit: .secondUnit(with: .milli), cumulative: false),
      DailyQuantitySpec(metric: .cardio, identifier: .vo2Max, unit: HKUnit(from: "ml/kg*min"), cumulative: false),
      DailyQuantitySpec(metric: .weight, identifier: .bodyMass, unit: .gramUnit(with: .kilo), cumulative: false),
      DailyQuantitySpec(metric: .bodyFat, identifier: .bodyFatPercentage, unit: .percent(), cumulative: false),
      DailyQuantitySpec(metric: .bmi, identifier: .bodyMassIndex, unit: .count(), cumulative: false),
      DailyQuantitySpec(metric: .height, identifier: .height, unit: .meterUnit(with: .centi), cumulative: false),
      DailyQuantitySpec(metric: .respiratoryRate, identifier: .respiratoryRate, unit: HKUnit.count().unitDivided(by: .minute()), cumulative: false),
      DailyQuantitySpec(metric: .oxygenSaturation, identifier: .oxygenSaturation, unit: .percent(), cumulative: false)
    ]
    var values: [FitnessMetric: [Date: Double]] = [:]
    // Keep simultaneous collections bounded, especially for decades of history.
    var successfulQueries = 0
    var unavailable: Set<FitnessMetric> = []
    await withTaskGroup(of: (FitnessMetric, [Date: Double], Bool).self) { group in
      var iterator = specs.makeIterator()
      let query: @Sendable (DailyQuantitySpec) async -> (FitnessMetric, [Date: Double], Bool) = { [self] spec in
        do { return (spec.metric, try await dailyQuantities(spec: spec, start: start, end: end), true) }
        catch { return (spec.metric, [:], false) }
      }
      for _ in 0..<3 { if let spec = iterator.next() { group.addTask { await query(spec) } } }
      for await (metric, daily, succeeded) in group {
        values[metric] = daily
        if succeeded { successfulQueries += 1 }
        else { unavailable.insert(metric) }
        if let spec = iterator.next() { group.addTask { await query(spec) } }
      }
    }
    do { values[.sleep] = try await dailySleep(from: start, to: end); successfulQueries += 1 }
    catch { values[.sleep] = [:]; unavailable.insert(.sleep) }
    guard successfulQueries > 0 else {
      throw NSError(domain: "Robur.Health", code: 3, userInfo: [NSLocalizedDescriptionKey: "Health is temporarily unavailable. Saved history has been retained; unlock your device and retry."])
    }
    let dates = Set(values.values.flatMap { $0.keys }).sorted()
    let days = dates.map { date in
      DailyHealthMetrics(date: date, sleepMinutes: values[.sleep]?[date], steps: values[.steps]?[date],
        exerciseMinutes: values[.exercise]?[date], standMinutes: values[.stand]?[date],
        activeEnergyKcal: values[.energy]?[date], restingHR: values[.restingHR]?[date],
        hrv: values[.hrv]?[date], vo2Max: values[.cardio]?[date], weightKg: values[.weight]?[date],
        respiratoryRate: values[.respiratoryRate]?[date], oxygenSaturation: values[.oxygenSaturation]?[date],
        bodyFatPercent: values[.bodyFat]?[date], bmi: values[.bmi]?[date], heightCm: values[.height]?[date],
        dietaryEnergyKcal: values[.dietaryEnergy]?[date], proteinGrams: values[.protein]?[date], carbohydrateGrams: values[.carbohydrates]?[date], fatGrams: values[.fat]?[date])
    }
    return (days, unavailable)
  }

  /// A serving write refreshes only four bounded aggregate queries, never workout details.
  func refreshNutritionHistory() async {
    #if DEBUG
    if usesPreviewData { return }
    #endif
    guard HKHealthStore.isHealthDataAvailable() else { return }
    if refreshingNutrition { nutritionRefreshPending = true; return }
    refreshingNutrition = true
    defer {
      refreshingNutrition = false
      if nutritionRefreshPending { nutritionRefreshPending = false; Task { await refreshNutritionHistory() } }
    }
    let now = Date(), start = Calendar.current.date(byAdding: .day, value: -90, to: Calendar.current.startOfDay(for: Date()))!
    let specs: [DailyQuantitySpec] = [
      .init(metric: .dietaryEnergy, identifier: .dietaryEnergyConsumed, unit: .kilocalorie(), cumulative: true),
      .init(metric: .protein, identifier: .dietaryProtein, unit: .gram(), cumulative: true),
      .init(metric: .carbohydrates, identifier: .dietaryCarbohydrates, unit: .gram(), cumulative: true),
      .init(metric: .fat, identifier: .dietaryFatTotal, unit: .gram(), cumulative: true)
    ]
    let paths: [FitnessMetric: WritableKeyPath<DailyHealthMetrics, Double?>] = [.dietaryEnergy: \.dietaryEnergyKcal,
      .protein: \.proteinGrams, .carbohydrates: \.carbohydrateGrams, .fat: \.fatGrams]
    var values: [FitnessMetric: [Date: Double]] = [:]
    await withTaskGroup(of: (FitnessMetric, [Date: Double]?).self) { group in
      for spec in specs { group.addTask { [self] in (spec.metric, try? await dailyQuantities(spec: spec, start: start, end: now)) } }
      for await (metric, readings) in group { if let readings { values[metric] = readings } }
    }
    guard !values.isEmpty, !Task.isCancelled else { return }
    func merging(_ source: [DailyHealthMetrics]) -> [DailyHealthMetrics] {
      var byDate = Dictionary(source.map { ($0.date, $0) }, uniquingKeysWith: { _, latest in latest })
      for (metric, readings) in values {
        guard let path = paths[metric] else { continue }
        for date in Array(byDate.keys) where date >= start && date <= now { byDate[date]?[keyPath: path] = nil }
        for (date, value) in readings {
          var day = byDate[date] ?? DailyHealthMetrics(date: date); day[keyPath: path] = value; byDate[date] = day
        }
      }
      return byDate.values.sorted { $0.date < $1.date }
    }
    localDailyMetrics = merging(localDailyMetrics); localUploadDays = merging(localUploadDays)
    fitnessReadings = HealthHistoryReadings.make(days: localDailyMetrics)
    healthHistoryRevision = now
    await saveHistorySummaries(now: now)
    WidgetCenter.shared.reloadAllTimelines()
  }

  private func dailyQuantities(spec: DailyQuantitySpec, start: Date, end: Date) async throws -> [Date: Double] {
    guard let type = HKQuantityType.quantityType(forIdentifier: spec.identifier) else { return [:] }
    let predicate = HKQuery.predicateForSamples(withStart: start, end: end, options: .strictStartDate)
    let healthStore = store
    return try await withCheckedThrowingContinuation { continuation in
      let completion = HealthQueryCompletionGate()
      let query = HKStatisticsCollectionQuery(quantityType: type, quantitySamplePredicate: predicate,
        options: spec.cumulative ? .cumulativeSum : .discreteAverage,
        anchorDate: Calendar.current.startOfDay(for: end), intervalComponents: DateComponents(day: 1))
      query.initialResultsHandler = { @Sendable query, collection, error in
        guard completion.claim() else { return }
        healthStore.stop(query)
        if let error { continuation.resume(throwing: error); return }
        var result: [Date: Double] = [:]
        collection?.enumerateStatistics(from: start, to: end) { statistics, _ in
          let quantity = spec.cumulative ? statistics.sumQuantity() : statistics.averageQuantity()
          if var value = quantity?.doubleValue(for: spec.unit), value.isFinite, value >= 0 {
            if spec.metric == .bodyFat || spec.metric == .oxygenSaturation { value *= 100 }
            result[statistics.startDate] = value
          }
        }
        continuation.resume(returning: result)
      }
      healthStore.execute(query)
      Self.queryDeadline(query, store: healthStore, gate: completion) {
        continuation.resume(throwing: NSError(domain: "Robur.Health", code: 1, userInfo: [NSLocalizedDescriptionKey: "Health query timed out. Available categories can still load."]))
      }
    }
  }

  private func dailySleep(from start: Date, to end: Date) async throws -> [Date: Double] {
    let samples = try await historySamples(type: HKObjectType.categoryType(forIdentifier: .sleepAnalysis)!, start: start, end: end, options: [])
    let asleep: Set<Int> = [HKCategoryValueSleepAnalysis.asleepUnspecified.rawValue,
      HKCategoryValueSleepAnalysis.asleepCore.rawValue, HKCategoryValueSleepAnalysis.asleepDeep.rawValue,
      HKCategoryValueSleepAnalysis.asleepREM.rawValue]
    let intervals = samples.compactMap { sample -> DateInterval? in
      guard let sample = sample as? HKCategorySample, asleep.contains(sample.value) else { return nil }
      let clippedStart = max(start, sample.startDate)
      let clippedEnd = min(end, sample.endDate)
      return clippedEnd > clippedStart ? DateInterval(start: clippedStart, end: clippedEnd) : nil
    }
    return HealthImportMath.sleepMinutes(intervals: intervals, calendar: .current, wakingDay: true)
  }

  private func readProfile(now: Date) async -> HealthProfile {
    let start = store.earliestPermittedSampleDate()
    async let weight = try? latestQuantity(identifier: .bodyMass, unit: .gramUnit(with: .kilo), start: start, end: now)
    async let height = try? latestQuantity(identifier: .height, unit: .meterUnit(with: .centi), start: start, end: now)
    async let fat = try? latestQuantity(identifier: .bodyFatPercentage, unit: .percent(), start: start, end: now)
    async let bmi = try? latestQuantity(identifier: .bodyMassIndex, unit: .count(), start: start, end: now)
    var result = HealthProfile()
    if let birth = try? store.dateOfBirthComponents(), birth.year != nil, birth.month != nil, birth.day != nil,
       let date = Calendar.current.date(from: birth) {
      result.age = Calendar.current.dateComponents([.year], from: date, to: now).year
    }
    if let sex = try? store.biologicalSex().biologicalSex {
      switch sex {
      case .female: result.biologicalSex = "Female"
      case .male: result.biologicalSex = "Male"
      case .other: result.biologicalSex = "Other"
      default: break
      }
    }
    if let blood = try? store.bloodType().bloodType {
      switch blood {
      case .aPositive: result.bloodType = "A+"
      case .aNegative: result.bloodType = "A−"
      case .bPositive: result.bloodType = "B+"
      case .bNegative: result.bloodType = "B−"
      case .abPositive: result.bloodType = "AB+"
      case .abNegative: result.bloodType = "AB−"
      case .oPositive: result.bloodType = "O+"
      case .oNegative: result.bloodType = "O−"
      default: break
      }
    }
    result.weightKg = await weight
    result.heightCm = await height
    result.bodyFatPercent = (await fat).map { $0 * 100 }
    result.bmi = await bmi
    return result
  }

  private func historySamples(type: HKSampleType, start: Date, end: Date, options: HKQueryOptions = .strictStartDate) async throws -> [HKSample] {
    let predicate = HKQuery.predicateForSamples(withStart: start, end: end, options: options)
    var anchor: HKQueryAnchor?, result: [HKSample] = []
    let healthStore = store
    while true {
      try Task.checkCancellation()
      let currentAnchor = anchor
      let page: ([HKSample], HKQueryAnchor?, Int) = try await withCheckedThrowingContinuation { continuation in
        let gate = HealthQueryCompletionGate()
        let query = HKAnchoredObjectQuery(type: type, predicate: predicate, anchor: currentAnchor, limit: 1000) { @Sendable query, samples, deleted, next, error in
          guard gate.claim() else { return }; healthStore.stop(query)
          if let error { continuation.resume(throwing: error) }
          else { continuation.resume(returning: (samples ?? [], next, deleted?.count ?? 0)) }
        }
        healthStore.execute(query)
        DispatchQueue.global().asyncAfter(deadline: .now() + 30) {
          guard gate.claim() else { return }; healthStore.stop(query)
          continuation.resume(throwing: NSError(domain: "Robur.Health", code: 1, userInfo: [NSLocalizedDescriptionKey: "Health query timed out"]))
        }
      }
      result.append(contentsOf: page.0)
      guard result.count <= 20000 else { throw NSError(domain: "Robur.Health", code: 2, userInfo: [NSLocalizedDescriptionKey: "Health history exceeds this device’s import limit. Existing summaries remain available."]) }
      if page.0.count + page.2 < 1000 || page.1 == nil { return result.sorted { $0.startDate > $1.startDate } }
      anchor = page.1
    }
  }

  private func historyReadings(identifier: HKQuantityTypeIdentifier, metric: FitnessMetric,
                               unit: HKUnit, start: Date, end: Date) async throws -> [FitnessReading] {
    let samples = try await historySamples(type: HKQuantityType.quantityType(forIdentifier: identifier)!, start: start, end: end)
    return samples.compactMap { sample in
      guard let quantity = sample as? HKQuantitySample else { return nil }
      return FitnessReading(id: quantity.uuid.uuidString, date: quantity.startDate,
                            value: quantity.quantity.doubleValue(for: unit), metric: metric)
    }
  }

  static func workoutActivity(_ type: HKWorkoutActivityType) -> WorkoutActivity {
    switch type {
    case .running: return .running
    case .cycling: return .cycling
    case .walking: return .walking
    case .swimming: return .swimming
    case .tennis: return .tennis
    case .badminton, .pickleball, .racquetball, .squash, .tableTennis: return .racketSports
    case .traditionalStrengthTraining: return .traditionalStrength
    case .functionalStrengthTraining: return .functionalStrength
    case .highIntensityIntervalTraining: return .hiit
    case .yoga, .pilates, .flexibility, .mindAndBody, .taiChi, .barre, .preparationAndRecovery, .cooldown: return .mobility
    case .hiking: return .hiking
    case .rowing: return .rowing
    default: return .other
    }
  }

  static func workoutPresentation(_ type: HKWorkoutActivityType) -> (String, String) {
    switch type {
    case .running: return ("Run", "figure.run")
    case .cycling: return ("Cycle", "figure.outdoor.cycle")
    case .traditionalStrengthTraining: return ("Strength", "dumbbell.fill")
    case .functionalStrengthTraining: return ("Functional strength", "figure.strengthtraining.functional")
    case .walking: return ("Walk", "figure.walk")
    case .hiking: return ("Hike", "figure.hiking")
    case .swimming: return ("Swim", "figure.pool.swim")
    case .tennis: return ("Tennis", "figure.tennis")
    case .badminton: return ("Badminton", "figure.badminton")
    case .pickleball: return ("Pickleball", "figure.pickleball")
    case .racquetball: return ("Racquetball", "figure.racquetball")
    case .squash: return ("Squash", "figure.squash")
    case .tableTennis: return ("Table tennis", "figure.table.tennis")
    case .yoga: return ("Yoga", "figure.yoga")
    case .pilates: return ("Pilates", "figure.pilates")
    case .highIntensityIntervalTraining: return ("Intervals", "bolt.heart.fill")
    case .rowing: return ("Row", "figure.rower")
    case .elliptical: return ("Elliptical", "figure.elliptical")
    case .stairClimbing, .stairs, .stepTraining: return ("Stairs", "figure.stair.stepper")
    case .dance, .cardioDance, .socialDance: return ("Dance", "figure.dance")
    case .coreTraining: return ("Core", "figure.core.training")
    case .flexibility: return ("Flexibility", "figure.flexibility")
    case .taiChi: return ("Tai chi", "figure.taichi")
    case .barre: return ("Barre", "figure.barre")
    case .mindAndBody: return ("Mind and body", "figure.mind.and.body")
    case .preparationAndRecovery, .cooldown: return ("Recovery", "figure.cooldown")
    case .mixedCardio, .crossTraining: return ("Mixed cardio", "figure.mixed.cardio")
    case .soccer: return ("Football", "figure.soccer")
    case .basketball: return ("Basketball", "figure.basketball")
    case .volleyball: return ("Volleyball", "figure.volleyball")
    case .baseball: return ("Baseball", "figure.baseball")
    case .softball: return ("Softball", "figure.softball")
    case .golf: return ("Golf", "figure.golf")
    case .boxing: return ("Boxing", "figure.boxing")
    case .kickboxing: return ("Kickboxing", "figure.kickboxing")
    case .martialArts: return ("Martial arts", "figure.martial.arts")
    case .wrestling: return ("Wrestling", "figure.wrestling")
    case .climbing: return ("Climbing", "figure.climbing")
    case .skatingSports: return ("Skating", "figure.skating")
    case .snowboarding: return ("Snowboarding", "figure.snowboarding")
    case .downhillSkiing: return ("Downhill skiing", "figure.skiing.downhill")
    case .crossCountrySkiing: return ("Cross-country skiing", "figure.skiing.crosscountry")
    case .paddleSports: return ("Paddling", "figure.rower")
    case .surfingSports: return ("Surfing", "figure.surfing")
    case .waterFitness: return ("Water fitness", "figure.water.fitness")
    case .waterPolo: return ("Water polo", "figure.waterpolo")
    case .waterSports: return ("Water sport", "figure.water.fitness")
    case .jumpRope: return ("Jump rope", "figure.jumprope")
    case .trackAndField: return ("Track and field", "figure.track.and.field")
    case .handball: return ("Handball", "figure.handball")
    case .rugby: return ("Rugby", "figure.rugby")
    case .americanFootball: return ("American football", "figure.american.football")
    case .australianFootball: return ("Australian football", "figure.australian.football")
    case .hockey: return ("Hockey", "figure.hockey")
    case .gymnastics: return ("Gymnastics", "figure.gymnastics")
    case .equestrianSports: return ("Equestrian", "figure.equestrian.sports")
    case .fitnessGaming: return ("Fitness gaming", "figure.play")
    default: return ("Other workout", "figure.mixed.cardio")
    }
  }
}
#endif
