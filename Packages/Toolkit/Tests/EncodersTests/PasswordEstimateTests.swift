import Core
import Foundation
import Testing
@testable import Encoders

/// The share of passwords from the generator of the app that the checker calls weak.
private func shareCalledWeak(_ recipe: PasswordRecipe, count: Int = 3_000) -> (weak: Double, notStrong: Double) {
    var g = SeededGenerator(seed: 9)
    let levels = (0..<count).map { _ in PasswordStrength(of: recipe.password(using: &g)!).level }
    return (Double(levels.count { $0 <= .weak }) / Double(count), Double(levels.count { $0 < .strong }) / Double(count))
}

@Test func theUsualRecipeIsAlwaysStrong() {
    #expect(shareCalledWeak(PasswordRecipe()).weak == 0)
    #expect(shareCalledWeak(PasswordRecipe(length: 16)).weak == 0)
}

/// 14 random letters have 79 bits, which is strong. Random letters look like joined words too frequently.
@Test func randomLettersAreNotCalledWeak() {
    let share = shareCalledWeak(PasswordRecipe(length: 14, hasDigits: false, hasSymbols: false))
    #expect(share.weak < 0.025, "\(share.weak * 100) percent of strong passwords are called easy to guess")
}
