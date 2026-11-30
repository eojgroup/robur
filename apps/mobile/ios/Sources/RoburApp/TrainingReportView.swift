import SwiftUI
import Charts

struct TrainingReportView: View {
  @EnvironmentObject private var health: HealthKitClient
  @EnvironmentObject private var journal: WorkoutJournal
  @State private var category: TrainingCategory? = nil
  @State private var muscle: MuscleGroup? = nil
  private var sessions: [WorkoutRecord] {
    let lower = health.historyRange.startDate() ?? .distantPast
    return health.analyticsWorkouts.filter { $0.start >= lower && (category == nil || $0.activityType.category == category) && (muscle == nil || journal.annotations[$0.id]?.muscles.contains(muscle!) == true) }
  }
  private var totals: [(String, Double)] {
    Dictionary(grouping: sessions, by: { $0.activityType.category.rawValue }).map { ($0.key, $0.value.reduce(0) { $0 + $1.minutes }) }.sorted { $0.1 > $1.1 }
  }
  private var muscles: [(String, Int)] {
    MuscleGroup.allCases.map { muscle in (muscle.rawValue, sessions.filter { journal.annotations[$0.id]?.muscles.contains(muscle) == true }.count) }.filter { $0.1 > 0 }
  }
  private func mean(_ values: [Double]) -> String { values.isEmpty ? "—" : String(format: "%.1f", values.reduce(0, +) / Double(values.count)) }
  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      Text("Training at a glance").font(.title3.bold())
      Picker("Training type", selection: $category) {
        Text("All types").tag(TrainingCategory?.none)
        ForEach(TrainingCategory.allCases) { Text($0.title).tag(Optional($0)) }
      }
      Picker("Muscle group", selection: $muscle) {
        Text("All muscles").tag(MuscleGroup?.none)
        ForEach(MuscleGroup.allCases) { Text($0.rawValue).tag(Optional($0)) }
      }
      LazyVGrid(columns: [GridItem(.adaptive(minimum: 135), alignment: .leading)], alignment: .leading, spacing: 16) {
        metric("Sessions", "\(sessions.count)")
        metric("Training minutes", "\(Int(sessions.reduce(0) { $0 + $1.minutes }))")
        metric("Apple effort · /10", mean(sessions.compactMap(\.appleEffort)))
        metric("Your feeling · /10", mean(sessions.compactMap { journal.annotations[$0.id]?.quickReview?.feltEffort.map(Double.init) }))
      }
      if totals.isEmpty { Text("No recorded training in this range.").foregroundStyle(.secondary) }
      else {
        Chart(totals, id: \.0) { item in
          BarMark(x: .value("Minutes", item.1), y: .value("Type", item.0.capitalized))
            .foregroundStyle(MetricColors.color(item.0))
            .annotation(position: .trailing) { Text("\(Int(item.1)) min").font(.caption.monospacedDigit()) }
        }.frame(height: CGFloat(max(1, totals.count) * 42)).chartXAxisLabel("Recorded minutes")
      }
      Text("Muscle coverage · sessions").font(.subheadline.bold())
      LazyVGrid(columns: [GridItem(.adaptive(minimum: 125))], alignment: .leading) {
        ForEach(muscles, id: \.0) { muscle in
          HStack { Text(muscle.0); Spacer(); Text("\(muscle.1)").bold().monospacedDigit() }.font(.caption).padding(10)
            .background(RoburStyle.background, in: RoundedRectangle(cornerRadius: 10))
        }
      }
      Text("Muscles come from your reviews; untagged sessions remain unclassified. One session can train several groups. Apple effort and personal feeling stay separate.")
        .font(.caption).foregroundStyle(.secondary)
    }.roburCard()
  }
  private func metric(_ title: String, _ value: String) -> some View {
    VStack(alignment: .leading, spacing: 5) { Text(title).font(.caption).foregroundStyle(.secondary); Text(value).font(.title2.bold()).monospacedDigit() }
  }
}
