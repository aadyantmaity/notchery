import Core
import Foundation
import Testing
@testable import Encoders

/// Returns fixed numbers, to show which values the code ignores.
private struct Scripted: RandomNumberGenerator {
    var values: [UInt64]
    mutating func next() -> UInt64 { values.removeFirst() }
}

@Test func numbersHaveNoModuloBias() {
    // 2^64 divided by 10 has a remainder of 6. Thus the code must ignore the top 6 values.
    for rejected in (UInt64.max - 5)...UInt64.max {
        var generator = Scripted(values: [rejected, 7])
        #expect(generator.number(below: 10) == 7)
        #expect(generator.values.isEmpty)
    }
    var last = Scripted(values: [UInt64.max - 6])
    #expect(last.number(below: 10) == 9)
    // The division of a power of two has no remainder. Thus the code ignores no values.
    var even = Scripted(values: [UInt64.max])
    #expect(even.number(below: 16) == 15)
}

@Test func secureCharactersAreEvenlySpread() {
    var generator = SystemRandomNumberGenerator()
    let characters = RandomString.Alphabet.alphanumeric.characters(custom: "")
    let text = RandomString.make(length: 124_000, from: characters, using: &generator)
    let counts = Dictionary(text.map { ($0, 1) }, uniquingKeysWith: +)
    #expect(counts.count == 62)
    let spread = counts.values.reduce(0.0) { $0 + pow(Double($1) - 2000, 2) / 2000 }
    // Chi-squared with 61 degrees of freedom. A value above 150 occurs by chance less than one time in a billion
    // runs.
    #expect(spread < 150, "\(spread)")
}

@Test func passwordsFollowTheRecipe() throws {
    var generator = SystemRandomNumberGenerator()
    for length in [8, 20, 64] {
        for _ in 0..<200 {
            let recipe = PasswordRecipe(length: length, avoidsLookalikes: true)
            let password = try #require(recipe.password(using: &generator))
            #expect(password.count == length)
            for kind in recipe.kinds { #expect(password.contains { kind.contains($0) }) }
            #expect(!password.contains { PasswordRecipe.lookalikes.contains($0) })
        }
    }
    let digits = PasswordRecipe(length: 12, hasUppercase: false, hasLowercase: false, hasSymbols: false)
    #expect(try #require(digits.password(using: &generator)).allSatisfy(\.isNumber))
    #expect(abs(digits.bits - 12 * log2(10)) < 0.001)
    #expect(PasswordRecipe(hasUppercase: false, hasLowercase: false, hasDigits: false, hasSymbols: false).password(using: &generator) == nil)
    #expect(Set((0..<500).compactMap { _ in PasswordRecipe().password(using: &generator) }).count == 500)
}

@Test func recipeBitsCountOnlyAllowedPasswords() {
    // Two types, ten digits and 26 letters, with a length of 8: 36^8 - 26^8 - 10^8.
    let recipe = PasswordRecipe(length: 8, hasUppercase: false, hasSymbols: false)
    #expect(abs(recipe.bits - log2(pow(36.0, 8) - pow(26.0, 8) - pow(10.0, 8))) < 0.000_1)
}

@Test func randomStringsUseOnlyTheirCharacters() {
    var generator = SystemRandomNumberGenerator()
    let hex = RandomString.make(length: 500, from: RandomString.Alphabet.hex.characters(custom: ""), using: &generator)
    #expect(hex.count == 500 && hex.allSatisfy { "0123456789abcdef".contains($0) })
    #expect(RandomString.distinct("aab b👋👋") == ["a", "b", "👋"])
    #expect(RandomString.make(length: 5, from: [], using: &generator) == "")
    #expect(RandomString.bits(length: 32, characters: 16) == 128)
}

@Test(arguments: [
    ("password", PasswordStrength.Level.veryWeak), ("P@ssw0rd", .veryWeak), ("12345678", .veryWeak), ("qwertyuiop", .veryWeak),
    ("aaaaaaaaaaaaaaaaaaaa", .veryWeak), ("Summer2024!", .veryWeak), ("abcabcabcabcabc", .veryWeak), ("letmein123", .veryWeak),
    ("passwordpassword", .veryWeak), ("a", .veryWeak), ("k7#Qm", .weak), ("Margaret1962", .veryWeak),
    ("correct horse battery staple", .fair), ("x9$Kq2!vRz7&Lw4@Tn8m", .strong),
])
func strengthIsJudgedCarefully(password: String, level: PasswordStrength.Level) {
    let strength = PasswordStrength(of: password)
    #expect(strength.level == level, "\(password): \(strength.bits)")
}

@Test func strengthSaysWhyWithoutOverclaiming() {
    #expect(PasswordStrength(of: "").bits == 0)
    #expect(PasswordStrength(of: "Summer2024!").weaknesses == [.common, .year])
    #expect(PasswordStrength(of: "aaaaaaaa").weaknesses == [.repeats])
    #expect(PasswordStrength(of: "Summer2024!").summary == "Very easy to guess. Has a very common password or word and a year.")
    #expect(PasswordStrength(of: "x9$Kq2!vRz7&Lw4@Tn8m").summary == "Looks hard to guess.")
    #expect(SecretNote.text(bits: 128.9) == "128 random bits, very hard to guess")
    #expect(SecretNote.text(bits: 30).contains("too few"))
}

@Test func generatedPasswordsAreJudgedStrongAndLongOnesAreQuick() {
    var generator = SystemRandomNumberGenerator()
    for _ in 0..<100 { #expect(PasswordStrength(of: PasswordRecipe().password(using: &generator)!).level == .strong) }
    let long = String(repeating: "abcDEF123!", count: 5000) + "x"
    let time = ContinuousClock().measure { _ = PasswordStrength(of: long) }
    #expect(time < .seconds(2), "\(time)")
}

// MARK: Lorem ipsum

@Test func loremHasTheRightAmount() {
    var generator = SeededGenerator(seed: 3)
    for count in [1, 5, 8, 100, 2000] {
        #expect(Lorem.text(count, .words, using: &generator).split(separator: " ").count == count)
    }
    for count in [1, 7, 200] {
        #expect(Lorem.text(count, .sentences, using: &generator).count { $0 == "." } == count)
        #expect(Lorem.text(min(count, 50), .paragraphs, using: &generator).components(separatedBy: "\n\n").count == min(count, 50))
    }
    #expect(Lorem.text(3, .words, using: &generator) == "Lorem ipsum dolor")
    #expect(Lorem.text(1, .paragraphs, using: &generator).hasPrefix("Lorem ipsum dolor sit amet, "))
    #expect(Lorem.text(-5, .words, using: &generator) == "Lorem")
    #expect(Lorem.text(1_000_000, .paragraphs, using: &generator).components(separatedBy: "\n\n").count == 50)
}

// MARK: Fake data

private func people(_ count: Int, seed: String) -> [FakePerson] {
    var generator = SeededGenerator(seed: seed)
    return FakeData.people(count, using: &generator)
}

@Test func seedsAlwaysGiveTheSameResult() {
    #expect(people(50, seed: "demo") == people(50, seed: "demo"))
    #expect(people(50, seed: "demo") != people(50, seed: "demo2"))
    #expect(people(50, seed: "demo").prefix(10) == people(10, seed: "demo")[...])
    // The known answer of SplitMix64 for seed 0. The test fails if the generator changes.
    var generator = SeededGenerator(seed: 0)
    #expect(generator.next() == 0xE220_A839_7B1D_CDAF)
}

@Test func fakeContactsCannotBelongToAnyone() {
    let people = people(1000, seed: "x")
    #expect(people.count == 1000)
    for person in people {
        #expect(person.email.wholeMatch(of: /[a-z]+\.[a-z]+[0-9]*@example\.com/) != nil, "\(person.email)")
        #expect(person.phone.wholeMatch(of: /\([2-9][0-9]{2}\) 555-01[0-9]{2}/) != nil, "\(person.phone)")
        #expect(person.birthDate.wholeMatch(of: /(19|20)[0-9]{2}-[01][0-9]-[0-3][0-9]/) != nil)
    }
    #expect(Set(people.map(\.email)).count == 1000)
}

@Test func fakeDataIsValidJSONAndCSV() throws {
    let people = people(200, seed: "x")
    let json = try JSONValue(parsing: FakeData.text(people, fields: [.email, .name, .id], format: .json))
    #expect(json.arrayValue?.count == 200)
    #expect(json.arrayValue?[0].members?.map(\.key) == ["id", "name", "email"])
    #expect(json.arrayValue?[0]["id"] == .int(1))

    let csv = FakeData.text(people, fields: Set(FakeData.Field.allCases), format: .csv).split(separator: "\n")
    #expect(csv.count == 201)
    #expect(csv[0] == "id,name,email,phone,company,city,birthDate")
    let withComma = try #require(people.first { $0.company.contains(",") })
    #expect(csv[withComma.id].contains("\"\(withComma.company)\""))
    #expect(FakeData.text(people, fields: [.name], format: .csv).hasPrefix("name\n\(people[0].name)\n"))
    #expect(FakeData.text(people, fields: [], format: .json) == "")
    #expect(CSV.field("a \"b\"\n") == "\"a \"\"b\"\"\n\"")
}
