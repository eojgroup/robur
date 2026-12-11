import CryptoKit
import AuthenticationServices
import SwiftUI

struct HealthSyncSettingsView: View {
  @Environment(\.webAuthenticationSession) private var authenticationSession
  @EnvironmentObject private var health: HealthKitClient
  @EnvironmentObject private var journal: WorkoutJournal
  @StateObject private var cloud = CloudHealthSync.shared
  @AppStorage("RoburNutritionCloud") private var nutritionCloud = false
  @State private var appleNonce: String?
  @State private var code = ""
  @State private var accepted = false
  @State private var detailed = false
  @State private var reviews = false
  @State private var signInError: String?
  @State private var deleting = false

  private var choicesMatch: Bool { detailed == cloud.detailedSamples && reviews == cloud.workoutReviews }
  private var origin: URL? { try? CloudHealthSync.origin(cloud.serverOrigin) }

  var body: some View {
    Form {
      if !CloudHealthSync.deploymentEnabled {
        Section("Web sync paused") {
          Text("The web service has not been deployed. Cloud uploads are disabled in this build; all Health data stays on this device.")
          Text("Recovery, fitness history and all other on-device features remain available.").font(.caption).foregroundStyle(.secondary)
        }
      } else {
        Section("Robur account") {
          if cloud.connected {
            Label("\(cloud.accountProvider) account connected", systemImage: "person.crop.circle.badge.checkmark")
            NavigationLink("Profile, security & connected devices") { AccountManagementView() }
            Text(cloud.accountStatus).font(.caption).foregroundStyle(.secondary)
          } else if cloud.managedAccounts {
            ManagedAccountSignIn(shareHealth: accepted, detailed: detailed, reviews: reviews)
          }
        }
        Section("Other connection options") {
          DisclosureGroup("Existing Google, Apple or device pairing") {
            legacyConnection
          }
        }
        Section("Choose what can leave this device") {
          Text("Approved daily sleep, HRV (SDNN), resting heart rate, respiratory rate, oxygen saturation, steps, exercise, stand minutes, active energy, VO₂ max and body measurements; workout types, times, duration, distance, energy and effort; versioned score history and its components.")
            .font(.caption)
          Toggle("Include daily nutrition totals", isOn: $nutritionCloud)
          Text("Optional energy intake, protein, carbohydrate and fat totals. Off by default on each device. Turning this off stops new nutrition uploads; previously shared values remain until cloud data is deleted.").font(.caption).foregroundStyle(.secondary)
          Toggle("Include workout reviews", isOn: $reviews)
          Text("Optional muscle groups, personal ratings and notes can contain sensitive free text.")
            .font(.caption).foregroundStyle(.secondary)
          Toggle("Include workout observations", isOn: $detailed)
          Text("Optional workout heart-rate observations take longer to read and upload. This is not a full raw Apple Health archive. GPS routes, Medical ID, blood type and clinical records are excluded.")
            .font(.caption).foregroundStyle(.secondary)
          Toggle("I allow these selected datasets to be stored in my private Robur cloud account", isOn: $accepted)
          Text("Review the destination above. Training plans sync automatically while the app is open. Health uploads use HTTPS and the automatic-sync choice below. Read access in Apple Health does not itself authorize cloud uploads.")
            .font(.caption).foregroundStyle(.secondary)
        }.disabled(cloud.working)
        if cloud.connected {
          Section("Health sync") {
            Toggle("Automatically sync recent Health summaries", isOn: $cloud.automaticHealthSync)
            Text("When enabled, the last 90 days of approved summaries sync while Robur is open. Detailed observations and a full historical backfill use the manual upload below. Other devices can read uploaded summaries for the past year.").font(.caption).foregroundStyle(.secondary)
            Button("Save upload choices / resume") { Task { await cloud.resume(detailed: detailed, reviews: reviews) } }
              .disabled(!accepted || cloud.working)
            Button("Upload all available approved history") { cloud.startUpload(health: health, journal: journal) }
              .disabled(!accepted || !cloud.enabled || !choicesMatch || cloud.working || !health.authorizationRequested)
            if cloud.uploading { Button("Cancel upload") { cloud.cancelUpload() } }
            if !health.authorizationRequested { Button("Connect Apple Health first") { health.requestAuthorization() } }
            Text("Uploads include available history and update matching records on repeat. Missing categories stay missing. Deletions in Apple Health are not automatically propagated; delete cloud data here to clear the saved dataset.")
              .font(.caption).foregroundStyle(.secondary)
            Button("Pause cloud consent") { Task { await cloud.pause(); accepted = false } }
              .disabled(cloud.working && !cloud.uploading)
            Button("Disconnect this device") { Task { await cloud.disconnectDevice(); accepted = false } }.disabled(cloud.working)
            Button("Delete cloud health data", role: .destructive) { deleting = true }.disabled(cloud.working)
          }
        }
        Section("Health loading diagnostics") {
          Text(health.healthDiagnosticSummary).font(.caption).textSelection(.enabled)
          ShareLink("Share loading diagnostics", item: health.healthDiagnosticSummary)
          if health.healthRecoveryRequired {
            Button("Retry Health loading") { Task { await health.retryInterruptedHealthImport() } }
          }
        }
        Section("Status") {
          Button("Clear saved Health startup cache") { Task { await health.clearSavedHealthHistory() } }
          Text("Recent summaries are cached only on this device for up to seven days to open charts quickly. Clearing the cache does not delete Apple Health records.").font(.caption).foregroundStyle(.secondary)
          if let origin { Link("Privacy & data retention", destination: origin.appending(path: "privacy")) }
          Text(cloud.status).font(.subheadline)
          if cloud.working { ProgressView() }
          if let date = cloud.lastUpload { LabeledContent("Last upload", value: date.formatted(date: .abbreviated, time: .shortened)) }
          if let error = cloud.error { Text(error).font(.caption).foregroundStyle(.red) }
        }
      }
    }
    .navigationTitle("Account & sync")
    .scrollContentBackground(.hidden).background(RoburStyle.background)
    .task { await cloud.refreshAccountConfiguration() }
    .onAppear { detailed = cloud.detailedSamples; reviews = cloud.workoutReviews; accepted = cloud.enabled }
    .confirmationDialog("Delete all cloud health records?", isPresented: $deleting, titleVisibility: .visible) {
      Button("Delete cloud data and revoke devices", role: .destructive) { Task { await cloud.deleteCloudData(); accepted = false } }
    } message: {
      Text("This removes your saved cloud health dataset and revokes connected devices. Your cloud training schedule and reviews are also deleted. Local Apple Health records and Robur reviews remain on this device. Backup copies expire under the service’s retention policy.")
    }
  }
  private var legacyConnection: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text("Use an existing sign-in to keep your current history, then link a managed Robur account in Account & security.")
        .font(.caption).foregroundStyle(.secondary)
      TextField("Dashboard HTTPS address", text: $cloud.serverOrigin)
        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled().disabled(cloud.connected || cloud.working)
      if let origin { Link("Open web dashboard", destination: origin) }
      if !cloud.connected {
        Button("Continue with existing Google account") { Task { await googleSignIn() } }
          .disabled(!accepted || cloud.working || origin == nil)
        TextField("One-use device code", text: $code).textInputAutocapitalization(.characters).autocorrectionDisabled()
        Button("Connect device code") { Task { await cloud.connect(code: code, detailed: detailed, reviews: reviews); code = "" } }
          .disabled(!accepted || code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || origin == nil || cloud.working)
      }
      SignInWithAppleButton(cloud.connected ? .continue : .signIn) { request in
        request.requestedScopes = [.email]
        if let appleNonce { request.nonce = SHA256.hash(data: Data(appleNonce.utf8)).map { String(format: "%02x", $0) }.joined() }
      } onCompletion: { result in
        let nonce = appleNonce; appleNonce = nil
        Task {
          defer { Task { appleNonce = try? await cloud.appleChallenge() } }
          do {
            let authorization = try result.get()
            guard let credential = authorization.credential as? ASAuthorizationAppleIDCredential,
              let token = credential.identityToken, let nonce else { return }
            await cloud.connectApple(identityToken: token, nonce: nonce, detailed: detailed, reviews: reviews)
          } catch { signInError = error.localizedDescription }
        }
      }.signInWithAppleButtonStyle(.black).frame(height: 46)
        .disabled(appleNonce == nil || (!cloud.connected && !accepted) || cloud.working)
      if let signInError { Text(signInError).font(.caption).foregroundStyle(.red) }
    }.padding(.vertical, 10).task { appleNonce = try? await cloud.appleChallenge() }
  }
  private func googleSignIn() async {
    do {
      let state = UUID().uuidString
      let origin = try CloudHealthSync.origin(cloud.serverOrigin)
      guard var url = URLComponents(url: origin.appending(path: "connect"), resolvingAgainstBaseURL: false) else { return }
      url.queryItems = [URLQueryItem(name: "state", value: state)]
      guard let startURL = url.url else { return }
      let callback = try await authenticationSession.authenticate(using: startURL, callbackURLScheme: "robur")
      let result = URLComponents(url: callback, resolvingAgainstBaseURL: false)
      guard callback.host == "account", result?.queryItems?.first(where: { $0.name == "state" })?.value == state,
        let code = result?.queryItems?.first(where: { $0.name == "code" })?.value else { return }
      await cloud.connect(code: code, detailed: detailed, reviews: reviews)
    } catch { signInError = error.localizedDescription }
  }

}
