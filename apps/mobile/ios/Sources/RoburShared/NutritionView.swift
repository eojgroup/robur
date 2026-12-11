import SwiftUI

struct NutritionView: View {
  #if os(iOS)
  @EnvironmentObject private var health: HealthKitClient
  #endif
  @StateObject private var store = NutritionStore.shared
  @State private var servingPreset: NutritionPreset?
  @State private var draft: NutritionPreset?
  @State private var error: String?
  @State private var watchTrends: [WidgetMetricTrend] = []
  @State private var refreshing = false
  @AppStorage("RoburNutritionLastPreset") private var lastPreset = ""
  private var trends: [WidgetMetricTrend] {
    #if os(iOS)
    NutritionAnalytics.trends(days: health.dailyMetrics)
    #else
    watchTrends
    #endif
  }
  var body: some View {
    List {
      Section {
        NutritionTrendsView(trends: trends)
      }
      Section {
        if let recent = store.presets.first(where: { $0.id.uuidString == lastPreset }) {
          Button { log(recent) } label: { Label("Repeat \(recent.name)", systemImage: "arrow.clockwise.circle.fill") }
            .disabled(store.saving)
        }
        ForEach(store.presets) { preset in presetRow(preset) }
        Button("New preset", systemImage: "plus.circle") { draft = NutritionPreset() }
      } header: { Text("Quick add · 1 serving") }
      if let message = store.message { Section { Text(message).foregroundStyle(.green).font(.caption) } }
      Section {
        Button("Connect nutrition", systemImage: "heart.text.square") {
          Task { do { try await store.authorize(); await refresh() } catch { self.error = error.localizedDescription } }
        }
        NutritionDisclosure("Health access & ingredients") {
          Text("Tap + to log one serving. Use the menu for half or double servings. Saved presets also work with Siri, Shortcuts and the widget.").font(.caption)
          Text("Charts show approved Health energy, protein, carbohydrate and fat entries, including other apps. Missing data stays unknown; logged days may be incomplete.").font(.caption)
          Text("Creatine and ingredients are stored as food metadata; Health has no dedicated creatine nutrient. Presets sync with your paired iPhone or Watch.").font(.caption)
        }
      }
    }.navigationTitle("Nutrition")
      .modifier(NutritionSurface())
      .task { await refresh() }
      .refreshable { await refresh() }
      .onAppear { if let value = store.incoming { draft = value; store.incoming = nil } }
      .onChange(of: store.incoming) { _, value in if let value { draft = value; store.incoming = nil } }
      .confirmationDialog("Serving options", isPresented: Binding(get: { servingPreset != nil }, set: { if !$0 { servingPreset = nil } })) {
        if let preset = servingPreset {
          Button("½ serving") { log(preset, servings: 0.5); servingPreset = nil }
          Button("2 servings") { log(preset, servings: 2); servingPreset = nil }
          Button("Edit preset") { draft = preset; servingPreset = nil }
        }
      }
      .sheet(item: $draft) { NutritionEditor(value: $0) }
      .alert("Nutrition", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) { Button("OK") { error = nil } } message: { Text(error ?? "") }
  }
  private func presetRow(_ preset: NutritionPreset) -> some View {
    HStack(spacing: 8) {
      Button { log(preset) } label: {
        HStack {
          Image(systemName: "plus.circle.fill").font(.title2)
          VStack(alignment: .leading, spacing: 3) {
            Text(preset.name).font(.headline)
            Text("\(preset.kcal.formatted()) kcal · P \(preset.proteinGrams.formatted()) · C \(preset.carbohydrateGrams.formatted()) · F \(preset.fatGrams.formatted()) g").font(.caption2.monospaced()).foregroundStyle(.secondary)
            if preset.creatineGrams > 0 { Text("Cr \(preset.creatineGrams.formatted()) g").font(.caption2).foregroundStyle(.secondary) }
          }
        }
      }.buttonStyle(.borderless).disabled(store.saving).accessibilityLabel("Log one serving of \(preset.name)")
      Spacer(minLength: 0)
      #if os(watchOS)
      Button { servingPreset = preset } label: { Image(systemName: "ellipsis.circle") }.disabled(store.saving).accessibilityLabel("Serving options for \(preset.name)")
      #else
      Menu {
        Button("½ serving") { log(preset, servings: 0.5) }
        Button("2 servings") { log(preset, servings: 2) }
        Button("Edit preset", systemImage: "pencil") { draft = preset }
      } label: { Image(systemName: "ellipsis.circle").padding(5) }.disabled(store.saving).accessibilityLabel("Serving options for \(preset.name)")
      #endif
    }
  }
  private func log(_ preset: NutritionPreset, servings: Double = 1) {
    Task { do { try await store.log(preset, servings: servings); await refresh() } catch { self.error = error.localizedDescription } }
  }
  private func refresh() async {
    guard !refreshing else { return }; refreshing = true; defer { refreshing = false }
    #if os(iOS)
    await health.refreshNutritionHistory()
    #else
    let summary = await WidgetHealthReader().read()
    watchTrends = summary.signalTrends.filter { [.dietaryEnergy, .protein, .carbohydrates, .fat].contains($0.signal) }
    #endif
  }
}
private struct NutritionEditor: View {
  @State var value: NutritionPreset
  @Environment(\.dismiss) private var dismiss
  @State private var error: String?
  var body: some View {
    NavigationStack {
      Form {
        TextField("Name, e.g. Shake", text: $value.name)
        TextField("Ingredients / product names", text: $value.ingredients)
        field("Energy (kcal)", value: $value.kcal)
        field("Protein (g)", value: $value.proteinGrams)
        field("Carbohydrates (g)", value: $value.carbohydrateGrams)
        field("Fat (g)", value: $value.fatGrams)
        field("Creatine (g, metadata)", value: $value.creatineGrams)
        if let error { Text(error).foregroundStyle(.red) }
        Button("Save preset") { do { try NutritionStore.shared.save(value); dismiss() } catch { self.error = error.localizedDescription } }.disabled(!value.isValid)
        Button("Delete preset", role: .destructive) { do { try NutritionStore.shared.remove(value); dismiss() } catch { self.error = error.localizedDescription } }
      }.modifier(NutritionSurface()).navigationTitle("Preset · one serving").toolbar { Button("Cancel") { dismiss() } }
    }
  }
  private func field(_ title: String, value: Binding<Double>) -> some View {
    HStack { Text(title); Spacer(); TextField(title, value: value, format: .number).multilineTextAlignment(.trailing) }
  }
}

private struct NutritionSurface: ViewModifier {
  func body(content: Content) -> some View {
    #if os(iOS)
    content.scrollContentBackground(.hidden).background(RoburStyle.background)
      .tint(RoburStyle.orange).foregroundStyle(RoburStyle.ink)
    #else
    content.tint(Color(red: 1, green: 0.65, blue: 0.35))
    #endif
  }
}
