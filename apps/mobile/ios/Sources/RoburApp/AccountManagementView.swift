import AuthenticationServices
import CryptoKit
import Security
import SwiftUI

struct RoburAccountProfile: Codable { var displayName: String; var timeZone: String }
struct RoburAccountSessions: Decodable {
  struct Session: Decodable, Identifiable {
    let id: String; let deviceName: String; let sourceDeviceId: String; let createdAt: String; let expiresAt: String; let current: Bool
  }
  let sessions: [Session]
  let identities: [String]
  let securityUrl: URL?
}
struct ManagedAccountSignIn: View {
  @Environment(\.webAuthenticationSession) private var browser
  @StateObject private var cloud = CloudHealthSync.shared
  let shareHealth: Bool
  let detailed: Bool
  let reviews: Bool
  @State private var signingIn = false
  @State private var error: String?
  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      Button(cloud.connected ? "Link managed Robur account" : "Sign in or create account") {
        Task { await signIn() }
      }.buttonStyle(.borderedProminent).disabled(signingIn || cloud.working)
      if signingIn { ProgressView("Connecting your account…") }
      Text(cloud.connected ? "Linking keeps this account’s existing training and Health history. Accounts are never merged by email." : "Your training plan follows your account across devices. Apple Health sharing stays optional.")
        .font(.caption).foregroundStyle(.secondary)
      if let error { Text(error).font(.caption).foregroundStyle(.red) }
    }
  }
  private func signIn() async {
    signingIn = true; error = nil
    defer { signingIn = false }
    do {
      var bytes = [UInt8](repeating: 0, count: 32)
      guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { throw CloudHealthSyncError.keychain }
      let verifier = Data(bytes).base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
      let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
      let state = UUID().uuidString
      let url = try await cloud.beginManagedSignIn(challenge: challenge, state: state)
      let callback = try await browser.authenticate(using: url, callbackURLScheme: "robur")
      let parts = URLComponents(url: callback, resolvingAgainstBaseURL: false)
      guard callback.host == "account", parts?.queryItems?.first(where: { $0.name == "state" })?.value == state,
        let code = parts?.queryItems?.first(where: { $0.name == "handoff" })?.value else { throw CloudHealthSyncError.connection }
      await cloud.finishManagedSignIn(code: code, verifier: verifier, shareHealth: shareHealth, detailed: detailed, reviews: reviews)
    } catch { self.error = error.localizedDescription }
  }
}
struct AccountManagementView: View {
  @StateObject private var cloud = CloudHealthSync.shared
  @State private var profile = RoburAccountProfile(displayName: "", timeZone: TimeZone.current.identifier)
  @State private var sessions: RoburAccountSessions?
  @State private var error: String?
  @State private var status: String?
  @State private var working = false
  @State private var confirmLogout = false
  @State private var briefingRevision = 0
  var body: some View {
    Form {
      Section("Profile") {
        TextField("Display name", text: $profile.displayName)
        TextField("Time zone", text: $profile.timeZone).autocorrectionDisabled().textInputAutocapitalization(.never)
        Button("Save profile") { Task { await saveProfile() } }.disabled(working)
        if let status { Text(status).font(.caption).foregroundStyle(.secondary) }
      }
      Section("Identity & security") {
        ForEach(sessions?.identities ?? [], id: \.self) { Label($0, systemImage: "checkmark.shield") }
        if let url = sessions?.securityUrl {
          Link("Manage sign-in & two-step security", destination: url)
          Text("The secure identity console manages your password, two-step sign-in, linked providers and identity sessions.").font(.caption).foregroundStyle(.secondary)
        }
        if cloud.managedAccounts && !(sessions?.identities.contains("Robur account") ?? false) {
          ManagedAccountSignIn(shareHealth: false, detailed: cloud.detailedSamples, reviews: cloud.workoutReviews)
        }
      }
      DailyBriefingView().id(briefingRevision)
      Section("Connected Robur devices") {
        ForEach(sessions?.sessions ?? []) { session in
          VStack(alignment: .leading, spacing: 6) {
            Text(session.deviceName + (session.current ? " · this device" : "")).font(.subheadline.weight(.medium))
            Text("Device \(session.sourceDeviceId.suffix(8))").font(.caption).foregroundStyle(.secondary)
            Button("Revoke access", role: .destructive) { Task { await revoke(session) } }.disabled(working)
          }.padding(.vertical, 4)
        }
        Button("Sign out all Robur devices", role: .destructive) { confirmLogout = true }.disabled(working)
      }
      if let error { Section { Text(error).foregroundStyle(.red).font(.caption) } }
    }.navigationTitle("Account & security").task { await load() }
      .confirmationDialog("Sign out all connected Robur devices?", isPresented: $confirmLogout, titleVisibility: .visible) {
        Button("Sign out all devices", role: .destructive) {
          Task { do { _ = try await cloud.accountRequest(path: "/api/account/logout-all", method: "POST"); cloud.disconnect() } catch { self.error = error.localizedDescription } }
        }
      }
  }
  private func load() async {
    do {
      async let profileData = cloud.accountRequest(path: "/api/account/profile")
      async let sessionsData = cloud.accountRequest(path: "/api/account/sessions")
      profile = try await JSONDecoder().decode(RoburAccountProfile.self, from: profileData)
      sessions = try await JSONDecoder().decode(RoburAccountSessions.self, from: sessionsData)
    } catch { self.error = error.localizedDescription }
  }
  private func saveProfile() async {
    working = true; error = nil; defer { working = false }
    do { _ = try await cloud.accountRequest(path: "/api/account/profile", method: "POST", body: ["displayName": .string(profile.displayName), "timeZone": .string(profile.timeZone)]); status = "Profile saved across your devices."; briefingRevision += 1 }
    catch { self.error = error.localizedDescription }
  }
  private func revoke(_ session: RoburAccountSessions.Session) async {
    working = true; error = nil; defer { working = false }
    do { _ = try await cloud.accountRequest(path: "/api/account/sessions/\(session.id)", method: "DELETE"); if session.current { cloud.disconnect() } else { await load() } }
    catch { self.error = error.localizedDescription }
  }
}
