import SwiftUI

struct NutritionView: View {
  @StateObject private var store = NutritionStore.shared
  @State private var draft: NutritionPreset?
  @State private var error: String?
  var body: some View {
    List {
      Section {
        Button("Enable Apple Health nutrition writing", systemImage: "heart.text.square") {
          Task { do { try await store.authorize() } catch { self.error = error.localizedDescription } }
        }
        Text("After enabling Health access, tap a preset once to log one serving. Use Siri or Shortcuts to log a saved preset. Values come from your recipe or label.").font(.caption)
      }
      Section("Quick add · one serving") {
        ForEach(store.presets) { preset in
          HStack {
            Button { Task { do { try await store.log(preset) } catch { self.error = error.localizedDescription } } } label: {
              VStack(alignment: .leading) {
                Label(preset.name, systemImage: "plus.circle.fill")
                Text("\(preset.kcal.formatted()) kcal · P \(preset.proteinGrams.formatted())g · C \(preset.carbohydrateGrams.formatted())g · F \(preset.fatGrams.formatted())g").font(.caption2.monospaced()).foregroundStyle(.secondary)
                if preset.creatineGrams > 0 { Text("Creatine \(preset.creatineGrams.formatted())g · food metadata").font(.caption2) }
              }
            }.buttonStyle(.borderless).disabled(store.saving)
            Spacer()
            Button { draft = preset } label: { Image(systemName: "pencil") }.buttonStyle(.borderless).accessibilityLabel("Edit \(preset.name)")
          }
        }
        Button("New preset", systemImage: "plus") { draft = NutritionPreset() }
      }
      if let message = store.message { Section { Text(message).foregroundStyle(.green).font(.caption) } }
      Section { Text("Creatine and ingredient details are stored as metadata on the Health food entry. Creatine has no dedicated Apple Health nutrient field. Presets are shared with your paired iPhone or Watch; each log writes a new food entry to Health.").font(.caption) }
    }.navigationTitle("Nutrition")
      .modifier(NutritionSurface())
      .onAppear { if let value = store.incoming { draft = value; store.incoming = nil } }
      .onChange(of: store.incoming) { _, value in if let value { draft = value; store.incoming = nil } }
      .sheet(item: $draft) { NutritionEditor(value: $0) }
      .alert("Nutrition", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) { Button("OK") { error = nil } } message: { Text(error ?? "") }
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
