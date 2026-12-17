import Core
import Foundation
import Testing
@testable import Everyday

/// "8.04672 km" for "5 mi in km", or the error.
private func convert(_ text: String) -> String {
    do {
        let (reading, value) = try Conversion(text: text).result()
        return "\(value.text(places: 10, grouped: false)) \(reading.to.symbol)"
    } catch { return "error: \(error.message)" }
}

@Test(arguments: [
    ("5 mi in km", "8.04672 km"), ("5mi to km", "8.04672 km"), ("5 miles = ? kilometres", "8.04672 km"), ("Convert 5 MI to KM", "8.04672 km"), ("how many km in 5 mi?", "8.04672 km"),
    ("how many km are in 5 miles", "8.04672 km"), ("5 mi -> km", "8.04672 km"), ("5mi->km", "8.04672 km"), ("what is 5 mi in km", "8.04672 km"), ("1,000.5 m in km", "1.0005 km"), ("5 mi", "8.04672 km"), ("5", "8.04672 km"), ("10 km", "6.213711922 mi"),
    // The unit for inches is also the word "in".
    ("5 in in cm", "12.7 cm"), ("12.7 cm in in", "5 in"), ("5 in to cm", "12.7 cm"), ("5 in. to cm", "12.7 cm"), ("5 in", "12.7 cm"),
    ("5 ft 11 in in cm", "180.34 cm"), ("5'11\" in cm", "180.34 cm"), ("5'11 in cm", "180.34 cm"), ("5’11” to m", "1.8034 m"), ("5ft11in to cm", "180.34 cm"), ("5 feet, 11 inches in cm", "180.34 cm"), ("-5 ft 6 in in in", "-66 in"),
    ("6 lb 3 oz in kg", "2.806602789375 kg"), ("2 h 30 min in s", "9000 s"), ("1 h 1 min 1 s in s", "3661 s"), ("1/2 mi in km", "0.804672 km"), ("1 1/2 cups in ml", "354.88235475 ml"),
    // Temperatures
    ("32 f in c", "0 °C"), ("-40 °C to °F", "-40 °F"), ("−40 C to F", "-40 °F"), ("100 degrees celsius in fahrenheit", "212 °F"), ("98.6°F in °C", "37 °C"), ("0 K in C", "-273.15 °C"), ("20 c to k", "293.15 K"), ("100 f in c", "37.77777778 °C"),
    // The case is important for data.
    ("1 GB in MB", "1000 MB"), ("1 GiB in MiB", "1024 MiB"), ("1 gb in gib", "0.9313225746 GiB"), ("8 Mb in MB", "1 MB"), ("8 mb in kb", "8000 kB"), ("1 TB in TiB", "0.9094947018 TiB"), ("100 Mbps in MB/s", "12.5 MB/s"),
    // US or imperial
    ("1 gal in l", "3.785411784 l"), ("1 uk gal in l", "4.54609 l"), ("1 imperial pint in ml", "568.26125 ml"), ("1 pint in ml", "473.176473 ml"), ("1 US gal in imp gal", "0.8326741846 imp gal"), ("8 oz in ml", "236.5882365 ml"), ("8 oz in g", "226.796185 g"), ("8 fl. oz. in ml", "236.5882365 ml"),
    ("1 tbsp in tsp", "3 US tsp"),
    ("10 m2 in sq ft", "107.6391042 ft²"), ("10 m² in ft²", "107.6391042 ft²"), ("1 acre in ha", "0.40468564224 ha"), ("1 square mile in acres", "640 ac"), ("100 km/h in mph", "62.13711922 mph"), ("10 m/s in km/h", "36 km/h"), ("1 knot in km/h", "1.852 km/h"),
    ("1 year in days", "365.25 d"), ("1 week in hours", "168 h"), ("1 kWh in kJ", "3600 kJ"), ("500 kcal in kJ", "2092 kJ"), ("1 hp in kW", "0.7456998716 kW"), ("32 psi in bar", "2.206322334 bar"), ("180 degrees in radians", "3.141592654 rad"),
    ("30 mpg in L/100 km", "7.840486111 L/100 km"), ("5 L/100km in mpg", "47.04291667 US mpg"), ("1 light year in km", "9460730472580.8 km"), ("1 stone in lb", "14 lb"), ("1 tonne in kg", "1000 kg"), ("1 ton in lb", "2000 lb"),
])
func conversions(text: String, expected: String) { #expect(convert(text) == expected) }

@Test(arguments: [
    ("5 mi in kg", "Miles measure length, and kilograms measure mass."), ("5 foo in km", "“foo” is not a unit this tool knows."), ("5 km in foo", "“foo” is not a unit this tool knows."),
    ("-300 C in F", "That is colder than absolute zero, which is −273.15 °C."), ("mi in km", "Start with a number, as in 5 mi in km."), ("0 L/100km in mpg", "Zero has no equivalent here."),
    ("3 in 5", "That could not be read. Type something like 5 mi in km."), ("5 in 3 ft in cm", "That could not be read. Type something like 5 mi in km."), ("1.2.3 km in mi", "This has two decimal points."),
])
func conversionErrors(text: String, expected: String) { #expect(convert(text) == "error: " + expected) }

@Test func halfTypedConversionsAreNotErrors() {
    for text in ["", "5 mi in"] { #expect(throws: InputProblem.self) { try UnitQuery(text) } }
    do { _ = try UnitQuery("5 mi in") } catch { #expect(error.isUnfinished) }
}

@Test func unitsAreConsistent() throws {
    #expect(Set(Unit.all.map(\.symbol)).count == Unit.all.count)
    for unit in Unit.all {
        let other = try #require(Unit.all.first { $0.symbol == unit.counterpart }, "\(unit.symbol)")
        #expect(other.dimension == unit.dimension && other != unit, "\(unit.symbol)")
        // The tool can read its own output.
        #expect(Unit.matching(unit.symbol).contains(unit), "\(unit.symbol)")
        #expect(Unit.matching(unit.name).contains(unit), "\(unit.name)")
        for alias in unit.aliases { #expect(Unit.matching(alias).contains(unit), "\(alias)") }
        if unit.name.contains(" 100 ") || other.name.contains(" 100 ") { continue }
        #expect(try UnitQuery("7 \(unit.symbol) in \(other.symbol)") == UnitQuery("7 \(unit.name) to \(other.name)"), "\(unit.symbol)")
        for target in unit.dimension.units {
            let there = try unit.convert(Number(7), to: target)
            let back = try target.convert(there, to: unit)
            #expect(abs(back.double - 7) < 1e-12, "\(unit.symbol) \(target.symbol)")
        }
    }
}

/// Foundation also has many of these units.
@Test func factorsMatchFoundation() throws {
    let pairs: [(String, Foundation.Dimension, String, Foundation.Dimension)] = [
        ("mi", UnitLength.miles, "m", UnitLength.meters), ("nmi", UnitLength.nauticalMiles, "ft", UnitLength.feet), ("lb", UnitMass.pounds, "g", UnitMass.grams), ("st", UnitMass.stones, "kg", UnitMass.kilograms),
        ("ac", UnitArea.acres, "m²", UnitArea.squareMeters), ("mi²", UnitArea.squareMiles, "km²", UnitArea.squareKilometers), ("US gal", UnitVolume.gallons, "l", UnitVolume.liters),
        ("imp gal", UnitVolume.imperialGallons, "l", UnitVolume.liters), ("imp fl oz", UnitVolume.imperialFluidOunces, "ml", UnitVolume.milliliters), ("US tbsp", UnitVolume.tablespoons, "ml", UnitVolume.milliliters),
        ("ft³", UnitVolume.cubicFeet, "l", UnitVolume.liters), ("kn", UnitSpeed.knots, "m/s", UnitSpeed.metersPerSecond), ("°F", UnitTemperature.fahrenheit, "K", UnitTemperature.kelvin), ("psi", UnitPressure.poundsForcePerSquareInch, "Pa", UnitPressure.newtonsPerMetersSquared),
        ("inHg", UnitPressure.inchesOfMercury, "Pa", UnitPressure.newtonsPerMetersSquared), ("GiB", UnitInformationStorage.gibibytes, "MB", UnitInformationStorage.megabytes), ("kWh", UnitEnergy.kilowattHours, "J", UnitEnergy.joules),
        ("rad", UnitAngle.radians, "°", UnitAngle.degrees),
    ]
    for (from, theirFrom, to, theirTo) in pairs {
        let ours = try Unit.named(from).convert(Number(100), to: .named(to)).double
        let theirs = Measurement(value: 100, unit: theirFrom).converted(to: theirTo).value
        // Foundation rounds some factors to four digits.
        #expect(abs(ours / theirs - 1) < 1e-3, "\(from) \(ours) \(theirs)")
    }
}

@Test func menusAndTextAgree() throws {
    var conversion = Conversion(text: "5 ft 11 in to cm")
    #expect(conversion.shown.from.symbol == "in" && conversion.shown.to.symbol == "cm")
    conversion.choose(to: .named("m"))
    #expect(conversion.text == "71")
    #expect(try conversion.result().value.text() == "1.8034")
    conversion.swap()
    #expect(conversion.shown.from.symbol == "m" && conversion.shown.to.symbol == "in")
    conversion.choose(from: .named("in"))
    #expect(conversion.shown.from.symbol == "in" && conversion.shown.to.symbol == "m")
    conversion.choose(.temperature)
    #expect(conversion.shown.from.symbol == "°C" && conversion.shown.to.symbol == "°F")
    for dimension in Dimension.allCases {
        conversion.choose(dimension)
        #expect(conversion.shown.from.dimension == dimension && conversion.shown.to.dimension == dimension)
        #expect(throws: Never.self) { try conversion.result() }
    }
    var empty = Conversion(text: "")
    empty.choose(.mass)
    #expect(empty.text == "" && empty.shown.from.symbol == "kg")
    #expect(convert("5 to kg") == "2.26796185 kg")
}

@Test func nonsenseUnitsNeverCrash() {
    let pieces = ["5", "1", "/", "in", "to", "'", "\"", "ft", "°", "c", "km", "-", "->", ".", ",", "how many", "is", "L/100", "100", "km/h", "🙂", "=", "?", "oz", "0"]
    for _ in 0..<40_000 {
        _ = convert((0..<Int.random(in: 1...8)).map { _ in pieces.randomElement()! }.joined(separator: Bool.random() ? " " : ""))
    }
}

/// The case of b and m changes the result by a factor of 8 or more.
@Test func theCaseOfUnitsMatters() throws {
    func answer(_ text: String) -> String? {
        guard let (result, value) = try? Conversion(text: text).result() else { return nil }
        return "\(value.text(places: 10, grouped: false)) \(result.to.symbol)"
    }
    #expect(answer("100 MB/S in Mbit/s")?.hasPrefix("800 ") == true, "\(answer("100 MB/S in Mbit/s") ?? "error")")
    #expect(answer("500 KB/S in kbit/s")?.hasPrefix("4000 ") == true, "\(answer("500 KB/S in kbit/s") ?? "error")")
    #expect(answer("5 Mm in m") == nil)
    #expect(answer("5 KM in M") == "5000 m" && answer("60 MPH in km/h")?.hasPrefix("96.56064 ") == true)
    #expect(answer("3 Meters in cm") == "300 cm" && answer("2 Hours in min") == "120 min")
}
