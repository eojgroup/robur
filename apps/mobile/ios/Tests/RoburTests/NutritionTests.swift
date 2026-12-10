import XCTest
@testable import Robur
final class NutritionTests: XCTestCase {
  func testUserConfiguredServingAndCreatineOnlyPresetAreValid() {
    var shake = NutritionPreset(); shake.kcal = 180; shake.proteinGrams = 25; shake.creatineGrams = 5
    XCTAssertTrue(shake.isValid)
    var creatine = NutritionPreset(); creatine.creatineGrams = 5
    XCTAssertTrue(creatine.isValid)
  }
  func testInvalidAndEmptyPresetsCannotReachHealthKit() {
    var value = NutritionPreset(); XCTAssertFalse(value.isValid)
    value.kcal = .nan; XCTAssertFalse(value.isValid)
    value.kcal = 100; value.proteinGrams = -1; XCTAssertFalse(value.isValid)
    value.proteinGrams = 20; value.name = " "; XCTAssertFalse(value.isValid)
  }
  func testTemplateRoundTripPreservesUserValues() throws {
    var value = NutritionPreset(); value.kcal = 123.5; value.proteinGrams = 23.2; value.creatineGrams = 3
    XCTAssertEqual(try JSONDecoder().decode(NutritionPreset.self, from: JSONEncoder().encode(value)), value)
  }
}
