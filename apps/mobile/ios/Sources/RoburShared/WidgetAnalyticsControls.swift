import AppIntents
import WidgetKit

extension WidgetAnalyticsMode: AppEnum {
  static var typeDisplayRepresentation: TypeDisplayRepresentation { "Analytics view" }
  static var caseDisplayRepresentations: [Self: DisplayRepresentation] {
    [.nutrition: "Nutrition", .actions: "Actions", .recovery: "Recovery", .fitness: "Fitness", .activity: "Activity", .signals: "Health signals", .muscles: "Muscles"]
  }
}
extension WidgetAnalyticsSignal: AppEnum {
  static var typeDisplayRepresentation: TypeDisplayRepresentation { "Metric" }
  static var caseDisplayRepresentations: [Self: DisplayRepresentation] {
    [.dietaryEnergy: "Energy intake", .protein: "Protein", .carbohydrates: "Carbohydrates", .fat: "Fat",
     .recovery: "Recovery", .fitness: "Fitness", .training: "Training", .sleep: "Sleep", .hrv: "HRV", .restingHR: "Resting HR",
     .steps: "Steps", .exercise: "Exercise", .stand: "Stand", .energy: "Energy", .cardio: "VO₂ max", .respiratoryRate: "Respiration",
     .oxygen: "Oxygen", .weight: "Body mass", .bodyFat: "Body fat", .bmi: "BMI", .height: "Height"]
  }
}
struct SelectRoburAnalyticsMode: AppIntent {
  static var title: LocalizedStringResource = "Choose analytics view"
  static var isDiscoverable = false
  @Parameter(title: "View") var mode: WidgetAnalyticsMode
  init() { mode = .recovery }
  init(mode: WidgetAnalyticsMode) { self.mode = mode }
  func perform() async throws -> some IntentResult {
    await WidgetOverviewStore.shared.selectMode(mode)
    WidgetCenter.shared.reloadTimelines(ofKind: WidgetAnalyticsSettings.widgetKind)
    return .result()
  }
}
struct CycleRoburAnalyticsMode: AppIntent {
  static var title: LocalizedStringResource = "Next analytics view"
  static var isDiscoverable = false
  func perform() async throws -> some IntentResult {
    await WidgetOverviewStore.shared.cycleMode()
    WidgetCenter.shared.reloadTimelines(ofKind: WidgetAnalyticsSettings.widgetKind)
    return .result()
  }
}
struct CycleRoburAnalyticsPeriod: AppIntent {
  static var title: LocalizedStringResource = "Change analytics period"
  static var isDiscoverable = false
  func perform() async throws -> some IntentResult {
    await WidgetOverviewStore.shared.cyclePeriod()
    WidgetCenter.shared.reloadTimelines(ofKind: WidgetAnalyticsSettings.widgetKind)
    return .result()
  }
}
struct CycleRoburAnalyticsSignals: AppIntent {
  static var title: LocalizedStringResource = "Next metric overlays"
  static var isDiscoverable = false
  func perform() async throws -> some IntentResult {
    await WidgetOverviewStore.shared.cycleSignals()
    WidgetCenter.shared.reloadTimelines(ofKind: WidgetAnalyticsSettings.widgetKind)
    return .result()
  }
}
struct ToggleRoburAnalyticsSignal: AppIntent {
  static var title: LocalizedStringResource = "Toggle analytics metric"
  static var isDiscoverable = false
  @Parameter(title: "Metric") var signal: WidgetAnalyticsSignal
  init() { signal = .recovery }
  init(signal: WidgetAnalyticsSignal) { self.signal = signal }
  func perform() async throws -> some IntentResult {
    await WidgetOverviewStore.shared.toggleSignal(signal)
    WidgetCenter.shared.reloadTimelines(ofKind: WidgetAnalyticsSettings.widgetKind)
    return .result()
  }
}
