import MapKit
import SwiftUI

enum TrainingMapSelection {
  static func scoped(_ workouts: [WorkoutRecord], days: Int?, now: Date = Date()) -> [WorkoutRecord] {
    let cutoff = days.flatMap { Calendar.current.date(byAdding: .day, value: -$0, to: now) } ?? .distantPast
    var seen = Set<String>()
    return workouts.filter { $0.start >= cutoff && $0.start <= now && $0.end <= now && $0.end >= $0.start && $0.minutes.isFinite && $0.minutes > 0 && UUID(uuidString: $0.id) != nil }
      .sorted { $0.start > $1.start }.filter { seen.insert($0.id.uppercased()).inserted }
  }
  static func candidates(_ workouts: [WorkoutRecord], days: Int?, now: Date = Date()) -> [WorkoutRecord] {
    Array(scoped(workouts, days: days, now: now).prefix(24))
  }
}
private struct MappedTraining: Identifiable {
  let workout: WorkoutRecord
  let track: WorkoutRouteTrack
  var id: String { workout.id }
}

/// A bounded, explicit Health read. Coordinates remain in memory on this device.
@MainActor
struct TrainingMapOverview: View {
  let workouts: [WorkoutRecord]
  var embedded = false
  var onSelectDate: ((Date) -> Void)?
  private let isPreview: Bool
  private let injectedTracks: [String: WorkoutRouteTrack]
  @Environment(\.colorScheme) private var colorScheme
  @State private var days = 30
  @State private var activity: WorkoutActivity?
  @State private var routes: [MappedTraining] = []
  @State private var loading = false
  @State private var examined = 0
  @State private var unreadable = 0
  @State private var status: String?
  @State private var selectedID: String?
  @State private var loadID = UUID()
  @State private var task: Task<Void, Never>?
  @State private var camera = MapCameraPosition.automatic
  @State private var detail: WorkoutRecord?
  init(workouts: [WorkoutRecord], embedded: Bool = false, onSelectDate: ((Date) -> Void)? = nil, previewTracks: [String: WorkoutRouteTrack] = [:]) {
    self.workouts = workouts
    self.embedded = embedded
    self.onSelectDate = onSelectDate
    self.isPreview = !previewTracks.isEmpty
    self.injectedTracks = previewTracks
    _routes = State(initialValue: workouts.compactMap { workout in previewTracks[workout.id].map { MappedTraining(workout: workout, track: $0) } })
  }
  private var scopedWorkouts: [WorkoutRecord] { TrainingMapSelection.scoped(workouts, days: embedded ? nil : days) }
  private var candidates: [WorkoutRecord] { Array(visibleWorkouts.prefix(24)) }
  private var visible: [MappedTraining] { routes.filter { activity == nil || $0.workout.activityType == activity } }
  private var visibleWorkouts: [WorkoutRecord] { scopedWorkouts.filter { activity == nil || $0.activityType == activity } }
  private var activities: [WorkoutActivity] { Array(Set(scopedWorkouts.map(\.activityType))).sorted { $0.title < $1.title } }
  private var selected: MappedTraining? { visible.first { $0.id == selectedID } }
  var body: some View {
    layout.padding(embedded ? 4 : 12).background(RoburStyle.background).foregroundStyle(RoburStyle.ink).tint(RoburStyle.orange)
      .onChange(of: days) { _, _ in routes = []; examined = 0; unreadable = 0; status = "Load routes for the selected period."; activity = nil; selectedID = nil }
      .task(id: candidates.map(\.id).joined(separator: ",")) {
        if isPreview { routes = candidates.compactMap { workout in injectedTracks[workout.id].map { MappedTraining(workout: workout, track: $0) } } }
        else if embedded && !candidates.isEmpty { startLoading(force: false) }
      }
      .onChange(of: activity) { _, _ in selectedID = nil; camera = .automatic }
      .onDisappear { task?.cancel() }
      .sheet(item: $detail) { workout in NavigationStack { WorkoutDetailView(workout: workout) } }
  }
  private var layout: some View {
    VStack(alignment: .leading, spacing: 9) {
      if !embedded { header }
      activityFilters
      statistics
      map.frame(minHeight: embedded ? 100 : 180, maxHeight: .infinity).clipShape(RoundedRectangle(cornerRadius: 10))
      selectedCard
      if !embedded { sessionTable }
      loadControls
      if let status { Text(status).font(.caption2).foregroundStyle(.secondary) }
      Text("Up to 24 recent matching routes · \(unreadable) without a readable route. Colours identify training type. Routes stay on this device; map tiles use Apple Maps.")
        .font(.system(size: embedded ? 8 : 10)).foregroundStyle(.secondary)
    }
  }
  private var header: some View {
    HStack {
      Image("BrandMark").resizable().frame(width: 24, height: 24).clipShape(RoundedRectangle(cornerRadius: 5))
      Text("TRAINING / GEOGRAPHY").font(.caption.monospaced().weight(.semibold)).lineLimit(1).minimumScaleFactor(0.7)
      Spacer()
      Picker("Period", selection: $days) { Text("7D").tag(7); Text("30D").tag(30); Text("90D").tag(90) }
        .pickerStyle(.segmented).frame(maxWidth: 180).disabled(loading)
    }
  }
  private var activityFilters: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: 6) {
        filter("All", value: nil)
        ForEach(activities) { type in filter(activityTitle(type), value: type) }
      }
    }
  }
  private func activityTitle(_ type: WorkoutActivity) -> String {
    "\(type.title) \(scopedWorkouts.filter { $0.activityType == type }.count)"
  }
  private var statistics: some View {
    HStack(spacing: 14) {
      reading("SESSIONS", "\(visibleWorkouts.count)")
      reading("ROUTES", "\(visible.count)")
      reading("TRAINING MIN", visibleWorkouts.reduce(0) { $0 + $1.minutes }.formatted(.number.precision(.fractionLength(0))))
      Spacer(minLength: 0)
    }
  }
  @ViewBuilder private var selectedCard: some View {
    if let selected {
      Button { detail = selected.workout } label: {
        HStack {
          Image(systemName: selected.workout.activityType.symbol).foregroundStyle(color(selected.workout.activityType))
          Text(selected.workout.activityType.title).font(.subheadline.weight(.semibold))
          Text(selected.workout.start, format: .dateTime.day().month()).font(.caption)
          Spacer()
          Text(selected.workout.minutes.formatted(.number.precision(.fractionLength(0))) + "m").font(.caption.monospaced())
          Image(systemName: "arrow.up.right")
        }.padding(9).background(RoburStyle.surface, in: RoundedRectangle(cornerRadius: 7))
      }.buttonStyle(.plain).accessibilityLabel("Open selected workout details")
    }
  }
  @ViewBuilder private var sessionTable: some View {
    if !visibleWorkouts.isEmpty {
      ScrollView {
        LazyVStack(spacing: 0) {
          ForEach(visibleWorkouts) { workout in sessionRow(workout) }
        }
      }.frame(maxHeight: 125)
    }
  }
  private func sessionRow(_ workout: WorkoutRecord) -> some View {
    let hasRoute = routes.contains { $0.id == workout.id }
    return Button { if hasRoute { selectedID = workout.id; onSelectDate?(workout.start) } else { detail = workout } } label: {
      HStack {
        Circle().fill(color(workout.activityType)).frame(width: 6, height: 6)
        Text(workout.start, format: .dateTime.day().month()).frame(width: 54, alignment: .leading)
        Text(workout.activityType.title).lineLimit(1)
        Spacer()
        Text(workout.minutes.formatted(.number.precision(.fractionLength(0))) + "m").monospacedDigit()
        Image(systemName: hasRoute ? "map.fill" : "arrow.up.right").accessibilityLabel(hasRoute ? "Route loaded" : "Open workout")
      }.font(.caption).padding(.vertical, 7).padding(.horizontal, 4)
        .background(selectedID == workout.id ? RoburStyle.orange.opacity(0.12) : .clear)
    }.buttonStyle(.plain)
  }
  private var loadControls: some View {
    HStack {
      if loading {
        ProgressView().controlSize(.small)
        Text("\(examined)/\(candidates.count) sessions read").font(.caption.monospaced())
        Spacer()
        Button("Stop") { task?.cancel() }
      } else {
        Button(routes.isEmpty ? "Connect routes" : "Refresh", systemImage: "arrow.clockwise") { startLoading(force: true) }
          .buttonStyle(.borderedProminent).foregroundStyle(markerInk).disabled(candidates.isEmpty)
        Spacer()
        Button("Fit all", systemImage: "arrow.up.left.and.arrow.down.right") { camera = .automatic }
          .labelStyle(.iconOnly).disabled(visible.isEmpty)
      }
    }
  }
  @ViewBuilder private var map: some View {
    if visible.isEmpty {
      ContentUnavailableView("Training geography", systemImage: "map", description: Text(routes.isEmpty ? "Load routes recorded in Apple Health to compare where and how you train." : "No mapped sessions match this training type."))
        .background(RoburStyle.surface)
    } else {
      Map(position: $camera) {
        ForEach(visible) { route in
          ForEach(route.track.segments.filter { $0.points.count >= 2 }) { segment in
            MapPolyline(coordinates: segment.points.map(\.coordinate))
              .stroke(color(route.workout.activityType).opacity(selectedID == nil || selectedID == route.id ? 0.9 : 0.25), lineWidth: selectedID == route.id ? 5 : 3)
          }
          if let first = route.track.points.first {
            Annotation(route.workout.activityType.title, coordinate: first.coordinate) {
              Button { selectedID = route.id; onSelectDate?(route.workout.start) } label: {
                Image(systemName: route.workout.activityType.symbol).font(.system(size: 12, weight: .semibold))
                  .padding(7).background(color(route.workout.activityType), in: Circle()).foregroundStyle(markerInk)
              }.buttonStyle(.plain).accessibilityLabel("Select \(route.workout.activityType.title), \(route.workout.start.formatted(date: .abbreviated, time: .omitted))")
            }
          }
        }
      }.mapStyle(.standard(elevation: .flat, pointsOfInterest: .excludingAll))
        .mapControls { MapCompass(); MapScaleView() }
        .accessibilityLabel("Overview of recorded training routes, coloured by activity type")
    }
  }
  private func filter(_ title: String, value: WorkoutActivity?) -> some View {
    Button { activity = value } label: {
      HStack(spacing: 4) {
        if let value { Circle().fill(color(value)).frame(width: 6, height: 6) }
        Text(title)
      }.font(.caption.weight(.medium)).padding(.horizontal, 10).padding(.vertical, 7)
        .background(activity == value ? RoburStyle.orange.opacity(0.18) : RoburStyle.surface, in: Capsule())
    }.buttonStyle(.plain).accessibilityAddTraits(activity == value ? [.isSelected] : [])
  }
  private func reading(_ title: String, _ value: String) -> some View {
    VStack(alignment: .leading, spacing: 1) { Text(title).font(.system(size: 8, design: .monospaced)).foregroundStyle(.secondary); Text(value).font(.system(embedded ? .caption : .title3, design: .monospaced).weight(.semibold)) }
  }
  private func color(_ type: WorkoutActivity) -> Color {
    switch type {
    case .running: return RoburStyle.orange
    case .cycling: return RoburStyle.green
    case .walking, .hiking: return MetricColors.color("mobility")
    case .swimming, .rowing: return MetricColors.color("cardio")
    case .functionalStrength, .traditionalStrength: return RoburStyle.blue
    default: return MetricColors.training(type.category)
    }
  }
  private var markerInk: Color { colorScheme == .dark ? RoburStyle.navy : RoburStyle.beige }
  private func startLoading(force: Bool) {
    let forceRefresh = force
    task?.cancel(); loading = true; status = nil; routes = []; examined = 0; unreadable = 0; selectedID = nil
    let items = candidates, id = UUID(); loadID = id
    task = Task {
      defer { if loadID == id { loading = false; camera = .automatic } }
      do {
        try await WorkoutRouteReader.shared.authorize()
        let deadline = Date().addingTimeInterval(90)
        for workout in items {
          try Task.checkCancellation()
          if Date() >= deadline { status = "Stopped at the time limit. Loaded routes remain available."; break }
          do {
            let result = try await WorkoutRouteReader.shared.read(workoutID: workout.id, force: forceRefresh, requestAccess: false)
            try Task.checkCancellation()
            if result.points.count >= 2 {
              routes.append(.init(workout: workout, track: .init(points: RoutePointBounds.downsample(result.points, limit: 800), truncated: result.truncated)))
            } else { unreadable += 1 }
          } catch is CancellationError { throw CancellationError() }
          catch { guard loadID == id, !Task.isCancelled else { return }; unreadable += 1; status = "Some routes could not be read. You can retry without reloading other app data." }
          examined += 1
        }
      } catch is CancellationError { if loadID == id { status = "Loading stopped. Already loaded routes remain available." } }
      catch { if loadID == id { status = error.localizedDescription } }
    }
  }
}
