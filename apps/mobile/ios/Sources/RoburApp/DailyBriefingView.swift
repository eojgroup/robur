import SwiftUI

private struct BriefingSettings: Decodable {
  let enabled: Bool
  let email: String?
  let verified: Bool
  let timeZone: String
}
struct DailyBriefingView: View {
  @State private var settings: BriefingSettings?
  @State private var enabled = false
  @State private var busy = false
  @State private var error: String?
  @State private var status: String?
  @State private var preview: String?
  @State private var showPreview = false
  var body: some View {
    Section("Daily briefing") {
      Toggle("Email my daily briefing", isOn: $enabled).disabled(settings?.verified != true || busy)
      Text("08:00 in \(settings?.timeZone ?? "your account timezone"). Includes today's plan, seven-day training changes, latest synced recovery signals and data freshness.").font(.caption).foregroundStyle(.secondary)
      Text("Enabling this emails the Health summaries you have shared with Robur. Every email includes an unsubscribe link.").font(.caption).foregroundStyle(.secondary)
      if let settings, settings.verified, let email = settings.email { Text("Send to \(email). Change timezone in your profile.").font(.caption) }
      else { Text("Sign in again with a verified Robur account email to enable delivery.").font(.caption) }
      Button("Save email preference") { Task { await save() } }.disabled(settings == nil || busy)
      Button("Preview briefing") { Task { await loadPreview() } }.disabled(busy)
      if let status { Text(status).font(.caption) }
      if let error { Text(error).font(.caption).foregroundStyle(.red) }
    }.task { await load() }
      .sheet(isPresented: $showPreview) {
        NavigationStack {
          ScrollView { Text(preview ?? "").font(.callout.monospaced()).frame(maxWidth: .infinity, alignment: .leading).padding() }
            .background(RoburStyle.background).navigationTitle("Briefing preview")
            .toolbar { Button("Done") { showPreview = false } }
        }
      }
  }
  private func load() async {
    do { let data = try await CloudHealthSync.shared.accountRequest(path: "/api/account/briefing"); settings = try JSONDecoder().decode(BriefingSettings.self, from: data); enabled = settings?.enabled ?? false }
    catch { self.error = error.localizedDescription }
  }
  private func save() async {
    busy = true; error = nil; defer { busy = false }
    do { let data = try await CloudHealthSync.shared.accountRequest(path: "/api/account/briefing", method: "POST", body: ["enabled": .bool(enabled)]); settings = try JSONDecoder().decode(BriefingSettings.self, from: data); status = enabled ? "Daily briefing enabled." : "Daily briefing disabled." }
    catch { self.error = error.localizedDescription }
  }
  private func loadPreview() async {
    busy = true; error = nil; defer { busy = false }
    do { struct Preview: Decodable { let text: String }; let data = try await CloudHealthSync.shared.accountRequest(path: "/api/account/briefing/preview"); preview = try JSONDecoder().decode(Preview.self, from: data).text; showPreview = true }
    catch { self.error = error.localizedDescription }
  }
}
