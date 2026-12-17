import Core
import Foundation
import Testing
@testable import Everyday

private func answer(_ text: String) -> String {
    do { let (reading, value) = try Conversion(text: text).result(); return "\(value.text(grouped: false)) \(reading.to.symbol)" } catch { return error.message }
}

/// People write units in capitals, and the keyboard of an iPhone starts a word with a capital letter.
@Test(arguments: [
    ("5 LB in KG", "2.26796185 kg"), ("150 LBS to KG", "68.0388555 kg"), ("1024 Bytes in KiB", "1 KiB"), ("8 Bits in Bytes", "1 B"),
    ("2 TBSP in ML", "29.5735295625 ml"), ("60 Mph in km/h", "96.56064 km/h"), ("5 Mi in km", "8.04672 km"), ("90 Min in hours", "1.5 h"),
    ("2 Bar in kPa", "200 kPa"), ("1 BTU in J", "1055.05585262 J"), ("30 Mpg in km/L", "12.7543111 km/L"), ("5 CUBIC FEET in l", "141.58423296 l"),
]) func capitalsStillWork(_ text: String, _ expected: String) {
    #expect(answer(text).prefix(8) == expected.prefix(8), "\(answer(text))")
}

/// No spelling in capitals can stop the tool, if it has only one meaning.
@Test func everySpellingWorksInCapitals() {
    var lost: Set<String> = []
    var count = 0
    for unit in Unit.all {
        for key in [unit.name] + unit.aliases where key.count > 3 {
            for form in [key.uppercased(), key.prefix(1).uppercased() + key.dropFirst()] {
                count += 1
                if Unit.matching(form).isEmpty { lost.insert(form) }
            }
        }
    }
    #expect(lost.isEmpty, "\(lost.count) of \(count): \(lost.sorted().joined(separator: ", "))")
}
