import Foundation
import Combine
import Security
import WidgetKit
#if !ROBUR_WIDGET
import WatchConnectivity
#endif
import HealthKit
import AppIntents

struct NutritionPreset: Codable, Identifiable, Hashable, Sendable {
  var id = UUID()
  var name = "Shake"
  var kcal = 0.0
  var proteinGrams = 0.0
  var carbohydrateGrams = 0.0
  var fatGrams = 0.0
  var creatineGrams = 0.0
  var ingredients = ""
  var isValid: Bool {
    !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && name.count <= 100 && ingredients.count <= 1000 &&
      [kcal, proteinGrams, carbohydrateGrams, fatGrams, creatineGrams].allSatisfy { $0.isFinite && $0 >= 0 && $0 <= 10000 } &&
      (kcal > 0 || proteinGrams > 0 || carbohydrateGrams > 0 || fatGrams > 0 || creatineGrams > 0)
  }
}
@MainActor
final class NutritionStore: ObservableObject {
  static let shared = NutritionStore()
  @Published private(set) var presets: [NutritionPreset] = []
  @Published private(set) var saving = false
  @Published var incoming: NutritionPreset?
  @Published var message: String?
  private let health = HKHealthStore()
  init() { presets = Self.readPresets() }
  nonisolated static func readPresets() -> [NutritionPreset] {
    guard let data = NutritionPresetStorage.read(), data.count <= 60000,
      let items = try? JSONDecoder().decode([NutritionPreset].self, from: data) else { return [] }
    var ids = Set<UUID>()
    return Array(items.filter { $0.isValid && ids.insert($0.id).inserted }.prefix(32))
  }
  func save(_ preset: NutritionPreset) throws {
    guard preset.isValid else { throw NutritionError.invalid }
    var next = presets.filter { $0.id != preset.id }; next.append(preset)
    guard next.count <= 32 else { throw NutritionError.invalid }
    try persist(next)
  }
  func remove(_ preset: NutritionPreset) throws { try persist(presets.filter { $0.id != preset.id }) }
  private func persist(_ next: [NutritionPreset]) throws {
    let data = try JSONEncoder().encode(next)
    guard data.count <= 60000 else { throw NutritionError.invalid }
    try NutritionPresetStorage.write(data)
    WidgetCenter.shared.reloadAllTimelines()
    presets = next
    UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: "RoburNutritionModified")
    refreshShortcutParameters()
    pushToCompanion()
  }
  private func refreshShortcutParameters() {
    #if !ROBUR_WIDGET
    #if os(watchOS)
    RoburWatchWorkoutShortcuts.updateAppShortcutParameters()
    #else
    RoburPhoneWorkoutShortcuts.updateAppShortcutParameters()
    #endif
    #endif
  }
  func pushToCompanion() {
    #if !ROBUR_WIDGET
    guard WCSession.isSupported(), WCSession.default.activationState == .activated,
      let data = NutritionPresetStorage.read(), let stamp = UserDefaults.standard.object(forKey: "RoburNutritionModified") as? Double else { return }
    guard !WCSession.default.outstandingUserInfoTransfers.contains(where: { ($0.userInfo["modified"] as? Double) == stamp && $0.userInfo["roburNutrition"] is Data }) else { return }
    WCSession.default.transferUserInfo(["roburNutrition": data, "modified": stamp])
    #endif
  }
  func receive(_ data: Data, modified: Double) {
    guard data.count <= 60000, modified.isFinite, modified <= Date().timeIntervalSince1970 + 60,
      modified > UserDefaults.standard.double(forKey: "RoburNutritionModified"),
      let values = try? JSONDecoder().decode([NutritionPreset].self, from: data), values.count <= 32,
      values.allSatisfy(\.isValid), Set(values.map(\.id)).count == values.count else { return }
    do { try NutritionPresetStorage.write(data); presets = values; UserDefaults.standard.set(modified, forKey: "RoburNutritionModified"); refreshShortcutParameters(); WidgetCenter.shared.reloadAllTimelines() }
    catch { message = error.localizedDescription }
  }
  func authorize() async throws {
    guard HKHealthStore.isHealthDataAvailable() else { throw NutritionError.unavailable }
    let types: Set<HKSampleType> = Set([HKQuantityTypeIdentifier.dietaryEnergyConsumed, .dietaryProtein, .dietaryCarbohydrates, .dietaryFatTotal].compactMap { HKQuantityType.quantityType(forIdentifier: $0) })
    try await health.requestAuthorization(toShare: types, read: Set(types.map { $0 as HKObjectType }))
  }
  func log(_ recipe: NutritionPreset, servings: Double = 1) async throws {
    guard let preset = NutritionAnalytics.scaled(recipe, servings: servings) else { throw NutritionError.invalid }
    guard preset.isValid else { throw NutritionError.invalid }
    guard !saving else { throw NutritionError.busy }
    saving = true; defer { saving = false }
    let fields: [(HKQuantityTypeIdentifier, HKUnit, Double)] = [(.dietaryEnergyConsumed, .kilocalorie(), preset.kcal),
      (.dietaryProtein, .gram(), preset.proteinGrams), (.dietaryCarbohydrates, .gram(), preset.carbohydrateGrams), (.dietaryFatTotal, .gram(), preset.fatGrams)]
    let included = fields.filter { $0.0 == .dietaryEnergyConsumed || $0.2 > 0 }
    guard HKHealthStore.isHealthDataAvailable(), included.allSatisfy({ field in
      HKQuantityType.quantityType(forIdentifier: field.0).map { health.authorizationStatus(for: $0) == .sharingAuthorized } ?? false
    }) else { throw NutritionError.permission }
    let now = Date(), entryID = UUID().uuidString
    let samples: Set<HKSample> = Set(included.compactMap { identifier, unit, value in
      guard let type = HKQuantityType.quantityType(forIdentifier: identifier) else { return nil }
      return HKQuantitySample(type: type, quantity: HKQuantity(unit: unit, doubleValue: value), start: now, end: now,
        metadata: [HKMetadataKeyWasUserEntered: true, HKMetadataKeySyncIdentifier: "robur.nutrition.\(entryID).\(identifier.rawValue)", HKMetadataKeySyncVersion: 1])
    })
    guard let type = HKCorrelationType.correlationType(forIdentifier: .food) else { throw NutritionError.unavailable }
    let entry = HKCorrelation(type: type, start: now, end: now, objects: samples, metadata: [HKMetadataKeyFoodType: preset.name,
      HKMetadataKeyWasUserEntered: true, "com.eojgroup.robur.ingredients": preset.ingredients,
      "com.eojgroup.robur.creatineGrams": preset.creatineGrams])
    try await health.save(entry)
    try? persist([recipe] + presets.filter { $0.id != recipe.id })
    UserDefaults.standard.set(recipe.id.uuidString, forKey: "RoburNutritionLastPreset")
    message = "Added \(servings.formatted()) × \(preset.name)."
    #if ROBUR_WIDGET || os(watchOS)
    let trends = await WidgetHealthReader().readNutrition()
    await WidgetOverviewStore.shared.updateNutrition(trends)
    #endif
    NotificationCenter.default.post(name: .roburNutritionLogged, object: nil)
    WidgetCenter.shared.reloadAllTimelines()
  }
}
enum NutritionError: LocalizedError {
  case invalid, permission, unavailable, busy
  var errorDescription: String? {
    switch self {
    case .invalid: return "Enter a name and at least one nutrient. Values must be finite, nonnegative and within 10,000 per serving."
    case .permission: return "Enable nutrition writing in Robur first. Allow each nutrient included in this preset in Apple Health settings."
    case .unavailable: return "Apple Health is unavailable on this device."
    case .busy: return "A nutrition entry is already being saved."
    }
  }
}
struct NutritionPresetEntity: AppEntity {
  static var typeDisplayRepresentation: TypeDisplayRepresentation = "Nutrition preset"
  static var defaultQuery = NutritionPresetQuery()
  let id: UUID
  let name: String
  var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}
struct NutritionPresetQuery: EntityStringQuery {
  func entities(for identifiers: [UUID]) async throws -> [NutritionPresetEntity] { values().filter { identifiers.contains($0.id) } }
  func entities(matching string: String) async throws -> [NutritionPresetEntity] { values().filter { $0.name.localizedCaseInsensitiveContains(string) } }
  func suggestedEntities() async throws -> [NutritionPresetEntity] { values() }
  private func values() -> [NutritionPresetEntity] { NutritionStore.readPresets().map { .init(id: $0.id, name: $0.name) } }
}
struct LogRoburNutritionIntent: AppIntent {
  static var title: LocalizedStringResource = "Log nutrition"
  static var description = IntentDescription("Log a saved nutrition serving. Configure presets and Health access in Robur first.")
  @Parameter(title: "Preset") var preset: NutritionPresetEntity
  @Parameter(title: "Servings", default: 1) var servings: Double
  init() {}
  init(preset: NutritionPresetEntity) { self.preset = preset }
  static var parameterSummary: some ParameterSummary { Summary("Log \(\.$servings) servings of \(\.$preset)") }
  @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
    guard let value = NutritionStore.readPresets().first(where: { $0.id == preset.id }) else { throw NutritionError.invalid }
    try await NutritionStore.shared.log(value, servings: servings)
    return .result(dialog: "Added \(servings.formatted()) servings of \(value.name).")
  }
}

enum NutritionPresetStorage {
  private static var query: [String: Any]? {
    guard let group = Bundle.main.object(forInfoDictionaryKey: "RoburOverviewKeychainGroup") as? String, !group.contains("$("), group.hasSuffix(".com.eojgroup.robur.overview") else { return nil }
    return [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "com.eojgroup.robur.nutrition", kSecAttrAccount as String: "presets", kSecAttrAccessGroup as String: group, kSecAttrSynchronizable as String: false]
  }
  static func read() -> Data? {
    guard var query else { return nil }
    query[kSecReturnData as String] = true; query[kSecMatchLimit as String] = kSecMatchLimitOne
    var result: CFTypeRef?
    guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess else { return nil }
    return result as? Data
  }
  static func write(_ data: Data) throws {
    guard let query else { throw NutritionError.unavailable }
    let attrs: [String: Any] = [kSecValueData as String: data, kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
    let status = SecItemUpdate(query as CFDictionary, attrs as CFDictionary)
    let result = status == errSecItemNotFound ? SecItemAdd(query.merging(attrs) { _, value in value } as CFDictionary, nil) : status
    guard result == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(result)) }
  }
}

struct CycleRoburNutritionIntent: AppIntent {
  static var title: LocalizedStringResource = "Next nutrition preset"
  func perform() async throws -> some IntentResult {
    var values = NutritionStore.readPresets()
    if values.count > 1 { values.append(values.removeFirst()); try NutritionPresetStorage.write(JSONEncoder().encode(values)); WidgetCenter.shared.reloadAllTimelines() }
    return .result()
  }
}

extension Notification.Name {
  static let roburNutritionLogged = Notification.Name("RoburNutritionLogged")
}
