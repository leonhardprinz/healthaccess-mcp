import HealthKit
import XCTest
@testable import HealthAccess

/// Small amounts in the day files. Nutrients are written in grams, and three decimals turned everything under half a
/// milligram into 0 (vitamin B12, folate, vitamin D, iodine…). Pull request #7 fixed the server's half of this.
final class SmallAmountTests: XCTestCase {
    private func export(_ name: String) throws -> HealthUnits.Export {
        let spec = try XCTUnwrap(HealthTypes.quantity.first { $0.name == name }, name)
        return try XCTUnwrap(HealthUnits.export(for: spec), name)
    }

    /// An adult's daily amounts in grams, from micrograms to tens of grams.
    private let daily: [String: Double] = [
        "DietaryVitaminB12": 0.0000024, "DietaryBiotin": 0.00003, "DietaryChromium": 0.000035, "DietaryMolybdenum": 0.000045,
        "DietarySelenium": 0.000055, "DietaryVitaminD": 0.000015, "DietaryVitaminK": 0.00012, "DietaryIodine": 0.00015,
        "DietaryFolate": 0.0004, "DietaryVitaminA": 0.0009, "DietaryCopper": 0.0009, "DietaryThiamin": 0.00123,
        "DietaryRiboflavin": 0.0013, "DietaryVitaminB6": 0.0017, "DietaryManganese": 0.0023, "DietaryPantothenicAcid": 0.005,
        "DietaryIron": 0.0082, "DietaryZinc": 0.0114, "DietaryVitaminE": 0.015, "DietaryNiacin": 0.016, "DietaryVitaminC": 0.0905,
        "DietaryCaffeine": 0.0955, "DietaryMagnesium": 0.417, "DietaryCalcium": 0.998, "DietarySodium": 2.301, "DietaryProtein": 84.547,
    ]

    func testEveryNutrientSurvivesTheFileWithinOnePercent() throws {
        for (name, grams) in daily {
            let value = try export(name).value(HKQuantity(unit: .gram(), doubleValue: grams))
            XCTAssertEqual(value, grams, accuracy: grams * 0.01, "\(name) was \(grams) g and is written as \(value)")
        }
    }

    func testAmountsOfAGramAndMoreKeepThreeDecimals() throws {
        XCTAssertEqual(try export("DietaryProtein").value(HKQuantity(unit: .gram(), doubleValue: 84.54712)), 84.547)
        XCTAssertEqual(try export("DietaryProtein").value(HKQuantity(unit: .gram(), doubleValue: 0)), 0)
    }

    func testSkinConductanceAndBloodAlcoholAreNotRoundedAway() throws {
        XCTAssertEqual(try export("ElectrodermalActivity").value(HKQuantity(unit: .siemen(), doubleValue: 0.0000052)), 0.0000052, accuracy: 1e-9)
        // HealthKit's percent is a fraction: 0.045 % is 0.00045
        XCTAssertEqual(try export("BloodAlcoholContent").value(HKQuantity(unit: .percent(), doubleValue: 0.00045)), 0.045, accuracy: 1e-9)
        // the other percentages keep one decimal
        XCTAssertEqual(try export("BodyFatPercentage").value(HKQuantity(unit: .percent(), doubleValue: 0.18234)), 18.2)
        XCTAssertEqual(try export("WalkingAsymmetryPercentage").value(HKQuantity(unit: .percent(), doubleValue: 0.0031234)), 0.3)
    }

    func testTheFileHoldsTheSameNumber() throws {
        let data = try JSONBuilder.data(["dietary_vitamin_b12_g": try export("DietaryVitaminB12").value(HKQuantity(unit: .gram(), doubleValue: 0.00000241))])
        let back = try XCTUnwrap(JSONBuilder.object(data)["dietary_vitamin_b12_g"] as? Double)
        XCTAssertEqual(back, 0.00000241, accuracy: 1e-12)
    }

    func testPastDaysAreCheckedAgainOnlyWhereItMatters() {
        XCTAssertTrue(AppModel.hasSmallAmounts(["HKQuantityTypeIdentifierStepCount", "HKQuantityTypeIdentifierDietaryIron"]))
        XCTAssertTrue(AppModel.hasSmallAmounts(["HKQuantityTypeIdentifierBloodAlcoholContent"]))
        XCTAssertFalse(AppModel.hasSmallAmounts(["HKQuantityTypeIdentifierStepCount", "HKQuantityTypeIdentifierDietaryWater", "HKQuantityTypeIdentifierDietaryEnergyConsumed"]))
        XCTAssertTrue(AppModel.hasSmallAmounts(nil), "without a catalog the app cannot know, so it checks")
        // 38 nutrients in grams, skin conductance, blood alcohol
        XCTAssertGreaterThan(HealthUnits.smallAmountTypes.count, 35)
    }
}
