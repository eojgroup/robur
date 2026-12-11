import CoreLocation
import HealthKit
import MapKit
import SwiftUI

struct WorkoutRoutePoint: Equatable, Sendable {
  let latitude: Double
  let longitude: Double
  let date: Date
  var segment = 0
  var coordinate: CLLocationCoordinate2D { .init(latitude: latitude, longitude: longitude) }
}
struct WorkoutRouteTrack: Sendable {
  let points: [WorkoutRoutePoint]
  let truncated: Bool
  var segments: [WorkoutRouteSegment] {
    let grouped = Dictionary(grouping: points, by: \.segment)
    return grouped.keys.sorted().map { WorkoutRouteSegment(id: $0, points: grouped[$0] ?? []) }
  }
}
struct WorkoutRouteSegment: Identifiable, Sendable {
  let id: Int
  let points: [WorkoutRoutePoint]
}

/// Route coordinates are requested only from the explicit map action. They
/// never enter Health summaries, account exports, widgets or persistent caches.
actor WorkoutRouteReader {
  static let shared = WorkoutRouteReader()
  private let store = HKHealthStore()
  private var cache: [String: WorkoutRouteTrack] = [:]
  func authorize() async throws {
    guard HKHealthStore.isHealthDataAvailable() else { return }
    try await store.requestAuthorization(toShare: [], read: [HKObjectType.workoutType(), HKSeriesType.workoutRoute()])
  }
  func read(workoutID: String, force: Bool = false, requestAccess: Bool = true) async throws -> WorkoutRouteTrack {
    if force { cache.removeValue(forKey: workoutID) }
    if !force, let cached = cache[workoutID] { return cached }
    guard HKHealthStore.isHealthDataAvailable(), let id = UUID(uuidString: workoutID) else { return .init(points: [], truncated: false) }
    let routeType = HKSeriesType.workoutRoute()
    if requestAccess { try await authorize() }
    try Task.checkCancellation()
    let workouts = try await samples(type: .workoutType(), predicate: HKQuery.predicateForObject(with: id), limit: 1)
    guard let workout = workouts.first as? HKWorkout else { return .init(points: [], truncated: false) }
    let routeSamples = try await samples(type: routeType, predicate: HKQuery.predicateForObjects(from: workout), limit: 16)
    var points: [WorkoutRoutePoint] = [], truncated = routeSamples.count == 16
    for (routeIndex, route) in routeSamples.compactMap({ $0 as? HKWorkoutRoute }).sorted(by: { $0.startDate < $1.startDate }).enumerated() {
      try Task.checkCancellation()
      let result = try await locations(route)
      points.append(contentsOf: result.points.map { point in
        var point = point; point.segment += routeIndex * 100_000; return point
      })
      truncated = truncated || result.truncated
      points = RoutePointBounds.downsample(points, limit: 1600)
    }
    let result = WorkoutRouteTrack(points: points.sorted { $0.date < $1.date }, truncated: truncated)
    if cache.count >= 8 { cache.removeAll() }
    if !result.points.isEmpty { cache[workoutID] = result }
    return result
  }
  private func samples(type: HKSampleType, predicate: NSPredicate, limit: Int) async throws -> [HKSample] {
    let store = store
    let cancellation = RouteQueryCancellation()
    return try await withTaskCancellationHandler { try await withCheckedThrowingContinuation { continuation in
      let gate = HealthQueryCompletionGate()
      let query = HKSampleQuery(sampleType: type, predicate: predicate, limit: limit, sortDescriptors: nil) { _, samples, error in
        guard gate.claim() else { return }
        if let error { continuation.resume(throwing: error) } else { continuation.resume(returning: samples ?? []) }
      }
      cancellation.start(query, store: store) {
        guard gate.claim() else { return }; continuation.resume(throwing: CancellationError())
      }
      DispatchQueue.global().asyncAfter(deadline: .now() + 20) {
        guard gate.claim() else { return }; store.stop(query)
        continuation.resume(throwing: NSError(domain: "Robur.Route", code: 1, userInfo: [NSLocalizedDescriptionKey: "The route did not finish loading. Retry when Health is available."]))
      }
    } } onCancel: { cancellation.cancel() }
  }
  private func locations(_ route: HKWorkoutRoute) async throws -> WorkoutRouteTrack {
    let store = store
    let cancellation = RouteQueryCancellation()
    return try await withTaskCancellationHandler { try await withCheckedThrowingContinuation { continuation in
      let accumulator = RouteAccumulator()
      let query = HKWorkoutRouteQuery(route: route) { query, locations, done, error in
        if let error {
          if accumulator.complete() { continuation.resume(throwing: error) }; return
        }
        let limited = accumulator.append(locations ?? [])
        if done || limited {
          guard let result = accumulator.finish(truncated: limited) else { return }
          if limited { store.stop(query) }
          continuation.resume(returning: result)
        }
      }
      cancellation.start(query, store: store) {
        if accumulator.complete() { continuation.resume(throwing: CancellationError()) }
      }
      DispatchQueue.global().asyncAfter(deadline: .now() + 25) {
        guard accumulator.complete() else { return }; store.stop(query)
        continuation.resume(throwing: NSError(domain: "Robur.Route", code: 2, userInfo: [NSLocalizedDescriptionKey: "Route loading timed out. Other app data remains available."]))
      }
    } } onCancel: { cancellation.cancel() }
  }
}

private final class RouteQueryCancellation: @unchecked Sendable {
  private let lock = NSLock()
  private var cancelled = false
  private var action: (() -> Void)?
  func start(_ query: HKQuery, store: HKHealthStore, onCancel: @escaping () -> Void) {
    lock.lock()
    if cancelled { lock.unlock(); onCancel(); return }
    action = { store.stop(query); onCancel() }
    store.execute(query)
    lock.unlock()
  }
  func cancel() {
    lock.lock(); cancelled = true; let action = action; self.action = nil; lock.unlock()
    action?()
  }
}

enum RoutePointBounds {
  static func valid(_ point: WorkoutRoutePoint) -> Bool {
    point.latitude.isFinite && point.longitude.isFinite && (-90...90).contains(point.latitude) && (-180...180).contains(point.longitude) && point.date.timeIntervalSince1970.isFinite
  }
  static func downsample(_ points: [WorkoutRoutePoint], limit: Int) -> [WorkoutRoutePoint] {
    let safe = points.filter(valid)
    guard limit >= 2, safe.count > limit else { return limit >= 2 ? safe : [] }
    return (0..<limit).map { safe[Int((Double($0) * Double(safe.count - 1) / Double(limit - 1)).rounded())] }
  }
}
private final class RouteAccumulator: @unchecked Sendable {
  private let lock = NSLock()
  private var points: [WorkoutRoutePoint] = []
  private var count = 0
  private var finished = false
  private var segment = 0
  private var lastDate: Date?
  func append(_ locations: [CLLocation]) -> Bool {
    lock.lock(); defer { lock.unlock() }
    guard !finished else { return false }
    count += locations.count
    for location in locations where location.horizontalAccuracy >= 0 && location.horizontalAccuracy <= 100 {
      if let lastDate, location.timestamp.timeIntervalSince(lastDate) > 90 { segment += 1 }
      let point = WorkoutRoutePoint(latitude: location.coordinate.latitude, longitude: location.coordinate.longitude, date: location.timestamp, segment: segment)
      if RoutePointBounds.valid(point) { points.append(point); lastDate = location.timestamp }
    }
    points = RoutePointBounds.downsample(points, limit: 1600)
    return count >= 100_000
  }
  func complete() -> Bool { lock.lock(); defer { lock.unlock() }; guard !finished else { return false }; finished = true; return true }
  func finish(truncated: Bool) -> WorkoutRouteTrack? {
    lock.lock(); defer { lock.unlock() }
    guard !finished else { return nil }; finished = true
    return .init(points: points, truncated: truncated)
  }
}

@MainActor
struct WorkoutRouteView: View {
  let workout: WorkoutRecord
  @State private var track: WorkoutRouteTrack?
  @State private var loading = false
  @State private var error: String?
  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack { Label(workout.title, systemImage: workout.symbol).font(.headline); Spacer(); Text("\(workout.minutes.formatted(.number.precision(.fractionLength(0))))m").font(.caption.monospaced()) }
      Text(workout.start, format: .dateTime.day().month().year().hour().minute()).font(.caption).foregroundStyle(.secondary)
      mapContent
      if loading { ProgressView("Reading approved route…") }
      if let error { Text(error).font(.caption).foregroundStyle(.secondary) }
      if let track, track.points.isEmpty { Text("No readable route was returned. This workout may have no route, or route access may not be shared.").font(.caption).foregroundStyle(.secondary) }
      Button(track == nil ? "Read route from Apple Health" : "Reload route", systemImage: "map") { Task { await load() } }
        .buttonStyle(.bordered).disabled(loading)
      Text("Routes are loaded only when requested and stay on this device. Map tiles use Apple Maps. This does not enable background location tracking.")
        .font(.caption2).foregroundStyle(.secondary)
    }.padding().background(RoburStyle.background).navigationTitle("Workout route").navigationBarTitleDisplayMode(.inline)
  }
  @ViewBuilder private var mapContent: some View {
    if let track, track.points.count >= 2 {
      Map {
        ForEach(track.segments.filter { $0.points.count >= 2 }) { segment in
          MapPolyline(coordinates: segment.points.map(\.coordinate)).stroke(RoburStyle.orange, lineWidth: 3)
        }
        if let first = track.points.first { Annotation("Start", coordinate: first.coordinate) { Image(systemName: "circle.fill").foregroundStyle(RoburStyle.green) } }
        if let last = track.points.last { Annotation("End", coordinate: last.coordinate) { Image(systemName: "flag.fill").foregroundStyle(RoburStyle.orange) } }
      }.mapStyle(.standard(elevation: .flat)).frame(maxHeight: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: 8)).accessibilityLabel("Recorded workout route with start and end")
      Text("\(track.points.count) display points\(track.truncated ? " · limited route" : "")").font(.caption2.monospaced()).foregroundStyle(.secondary)
    } else {
      ContentUnavailableView("Route analysis", systemImage: "map", description: Text("Read a recorded workout route to see its geography."))
        .frame(maxHeight: .infinity)
    }
  }
  private func load() async {
    loading = true; error = nil
    defer { loading = false }
    do { track = try await WorkoutRouteReader.shared.read(workoutID: workout.id, force: track != nil) }
    catch is CancellationError { }
    catch { self.error = error.localizedDescription }
  }
}
