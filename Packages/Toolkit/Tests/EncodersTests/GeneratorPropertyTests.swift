import Core
import CoreImage
import Foundation
import Testing
@testable import Encoders

private func decode(_ code: QRCode) -> String? {
    guard let image = code.image(minimumSide: 600) else { return nil }
    let detector = CIDetector(ofType: CIDetectorTypeQRCode, context: nil, options: [CIDetectorAccuracy: CIDetectorAccuracyHigh])
    return (detector?.features(in: CIImage(cgImage: image)).first as? CIQRCodeFeature)?.messageString
}

@Test(.timeLimit(.minutes(5))) func qrCodesDecodeToTheInput() throws {
    var g = SeededGenerator(seed: 9)
    let sets: [(String, [String])] = [
        ("digits", "0123456789".map(String.init)), ("alnum", "ABCDEFGHIJ0123456789 $%*+-./:".map(String.init)), ("ascii", (32..<127).map { String(UnicodeScalar($0)!) }), ("latin", "éàüñßøåçÉ¿¡£".map(String.init)), ("mixed latin", "abcdefghéü €".map(String.init)),
        ("cjk", "日本語漢字中文한국어".map(String.init)), ("emoji", ["😀", "👩‍👩‍👧", "🇳🇴", "a", " "]), ("rtl", "שלוםمرحبا ab".map(String.init)), ("cyrillic", "привет мир".map(String.init)), ("control", ["\n", "\r\n", "\t", "a", "b", "\u{1}"]),
    ]
    var failures: [String: (Int, String)] = [:]
    for (name, set) in sets {
        for round in 0..<60 {
            let text = (0..<(round < 40 ? round / 2 + 1 : g.number(in: 1...300))).map { _ in g.pick(set) }.joined()
            guard text.utf8.count <= 2_900 else { continue }
            let found = decode(try QRCode(text))
            if found.map({ Array($0.utf8) }) != Array(text.utf8) { failures[name] = ((failures[name]?.0 ?? 0) + 1, "\(text.prefix(30).debugDescription) -> \(found?.prefix(30).debugDescription ?? "nil")") }
        }
    }
    for length in [1, 14, 15, 106, 107, 2_330, 2_331, 2_332, 2_952, 2_953] {
        let text = String((0..<length).map { _ in g.pick(Array("abcXYZ123-/")) })
        if decode(try QRCode(text)) != text { failures["length \(length)", default: (0, "")].0 += 1 }
    }
    print("QR", failures)
    #expect(failures.isEmpty, "\(failures)")
}

/// Public lists of leaked passwords contain all of these. A "strong" answer is the mistake that causes damage.
@Test(arguments: ["1q2w3e4r5t6y7u8i9o0p", "1qaz2wsx3edc4rfv", "1qaz2wsx3edc", "qazwsxedcrfvtgb", "1q2w3e4r5t6y", "zaq1xsw2cde3vfr4", "!QAZ2wsx#EDC4rfv", "q1w2e3r4t5y6u7i8"])
func keyboardPatternsAreNotStrong(_ password: String) {
    let strength = PasswordStrength(of: password)
    print("STRENGTH", password, strength.bits, strength.summary)
    #expect(strength.level < .fair, "\(strength.summary) \(strength.bits)")
}

@Test(arguments: ["MyDogHasFleas2!", "myDogHasFleas2!", "ILoveMyMother1"]) func joinedWordsAreNotStrong(_ password: String) {
    #expect(PasswordStrength(of: password).level < .strong)
}

@Test func passwordsAreUniformAndComplete() {
    var g = SystemRandomNumberGenerator()
    for avoids in [false, true] {
        let recipe = PasswordRecipe(length: 64, hasUppercase: true, hasLowercase: true, hasDigits: true, hasSymbols: true, avoidsLookalikes: avoids)
        let all = recipe.kinds.flatMap { $0 }
        var counts: [Character: Int] = [:]
        let rounds = 4_000
        for _ in 0..<rounds { for c in recipe.password(using: &g)! { counts[c, default: 0] += 1 } }
        #expect(Set(counts.keys) == Set(all))
        let expected = Double(rounds * 64) / Double(all.count)
        let chi = all.reduce(0.0) { $0 + pow(Double(counts[$1] ?? 0) - expected, 2) / expected }
        let freedom = Double(all.count - 1)
        #expect(chi < freedom + 6 * (2 * freedom).squareRoot(), "\(chi) of \(freedom)")
        if avoids { #expect(Set(all).isDisjoint(with: Set("Il1|O0o"))) }
    }
    for alphabet in RandomString.Alphabet.allCases {
        let set = alphabet.characters(custom: "aabbc dé😀")
        var counts: [Character: Int] = [:]
        for c in RandomString.make(length: 200_000, from: set, using: &g) { counts[c, default: 0] += 1 }
        let expected = 200_000.0 / Double(set.count), freedom = Double(set.count - 1)
        let chi = set.reduce(0.0) { $0 + pow(Double(counts[$1] ?? 0) - expected, 2) / expected }
        #expect(chi < freedom + 6 * (2 * freedom).squareRoot() && counts.count == set.count, "\(alphabet) \(chi)")
    }
    // The exact number of random bits, from a count of all short passwords.
    for mask in 1..<16 {
        let recipe = PasswordRecipe(length: 8, hasUppercase: mask & 1 > 0, hasLowercase: mask & 2 > 0, hasDigits: mask & 4 > 0, hasSymbols: mask & 8 > 0)
        var ways: [Double] = [1] + Array(repeating: 0, count: 15)   // Dynamic count over the set of kinds already used.
        for _ in 0..<8 {
            var next = [Double](repeating: 0, count: 16)
            for used in 0..<16 where ways[used] > 0 { for (i, kind) in recipe.kinds.enumerated() { next[used | 1 << i] += ways[used] * Double(kind.count) } }
            ways = next
        }
        #expect(abs(log2(ways[(1 << recipe.kinds.count) - 1]) - recipe.bits) < 1e-6, "\(mask)")
    }
}

@Test func fakeDataIsValid() throws {
    for seed in 0..<300 {
        var g = SeededGenerator(seed: "s\(seed)")
        let people = FakeData.people(g.number(in: 1...200), using: &g)
        let json = try #require(try JSONSerialization.jsonObject(with: Data(FakeData.text(people, fields: Set(FakeData.Field.allCases), format: .json).utf8)) as? [[String: Any]])
        #expect(json.count == people.count && Set(people.map(\.email)).count == people.count)
        var a = SeededGenerator(seed: UInt64(seed)), b = a
        #expect(FakeData.people(50, using: &a) == Array(FakeData.people(90, using: &b).prefix(50)))
        for unit in [Lorem.Unit.words, .sentences, .paragraphs] {
            let count = g.number(in: 1...50), text = Lorem.text(count, unit, startsWithLorem: seed % 2 == 0, using: &g)
            let found = switch unit { case .words: text.split(separator: " ").count; case .sentences: text.filter { $0 == "." }.count; case .paragraphs: text.components(separatedBy: "\n\n").count }
            #expect(found == count)
        }
    }
}
