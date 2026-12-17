import Foundation

enum Dimension: String, CaseIterable, Sendable {
    case length, mass, temperature, volume, area, speed, time, data, dataRate, energy, power, pressure, angle, fuel

    var title: String {
        switch self {
        case .dataRate: "Data rate"
        case .fuel: "Fuel use"
        default: rawValue.capitalized
        }
    }

    var units: [Unit] { Unit.all.filter { $0.dimension == self } }
}

struct Unit: Sendable, Hashable, Identifiable {
    /// The conversion to the base unit of the dimension. Fractions stay fractions, thus no early rounding occurs.
    enum Scale: Sendable {
        /// Multiply by `over / under`.
        case factor(over: Number, under: Number)
        /// Add `offset`, then multiply by `over / under`. The base is kelvin.
        case temperature(offset: Number, over: Number, under: Number)
        /// `amount` divided by the value, for L/100 km and km/L.
        case inverse(Number)
    }

    let symbol: String
    let name: String
    let dimension: Dimension
    let scale: Scale
    /// The target unit until the user selects one.
    let counterpart: String
    let aliases: [String]
    var note: String?

    var id: String { symbol }
    static func == (left: Unit, right: Unit) -> Bool { left.symbol == right.symbol }
    func hash(into hasher: inout Hasher) { hasher.combine(symbol) }

    static func named(_ symbol: String) -> Unit { all.first { $0.symbol == symbol }! }

    // MARK: Converting

    func convert(_ value: Number, to other: Unit) throws(InputProblem) -> Number {
        guard dimension == other.dimension else {
            throw InputProblem("\(name.capitalizedFirst) measure \(dimension.title.lowercased()), and \(other.name) measure \(other.dimension.title.lowercased()).")
        }
        guard self != other else { return value }
        // This does all multiplications before the divisions.
        var over = value, under = Number(1)
        switch scale {
        case .factor(let up, let down): over = try over * up; under = down
        case .temperature(let offset, let up, let down):
            over = try (over + offset) * up
            under = down
            guard !over.isNegative else { throw InputProblem("That is colder than absolute zero, which is −273.15 °C.") }
        case .inverse(let amount):
            guard !value.isZero else { throw InputProblem("Zero has no equivalent here.") }
            over = amount
            under = value
        }
        switch other.scale {
        case .factor(let up, let down): return try (over * down) / (under * up)
        case .temperature(let offset, let up, let down): return try (over * down) / (under * up) - offset
        case .inverse(let amount):
            guard !over.isZero else { throw InputProblem("Zero has no equivalent here.") }
            return try (amount * under) / over
        }
    }

    /// The number of base units in one of these units, to compare sizes.
    fileprivate var size: Double {
        guard case .factor(let over, let under) = scale else { return 0 }
        return over.double / under.double
    }

    func isLarger(than other: Unit) -> Bool { dimension == other.dimension && size > other.size }

    // MARK: Finding

    /// All units that a word can mean. The most probable unit is first. "oz" is a weight and also a volume.
    static func matching(_ text: String) -> [Unit] {
        let words = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .replacing("²", with: "2").replacing("³", with: "3").replacing("^", with: "").replacing("μ", with: "µ")
        // The case shows the difference between Mb and MB, but "KM" also means kilometers.
        if let exact = index[words] { return exact }
        let candidates = (spellings[words.lowercased()] ?? []).filter { !isDifferentUnit(words, $0.written, $0.unit) }
        return candidates.map(\.unit).reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }

    /// Usually the case is not important: LB, Mph and Min are correct. But mW is not MW, Mm is not mm, and Mb is not MB.
    private static func isDifferentUnit(_ text: String, _ written: String, _ unit: Unit) -> Bool {
        let lowercased = text.lowercased()
        if unit.dimension == .data || unit.dimension == .dataRate, !lowercased.contains("bit"), !lowercased.contains("byte"),
           zip(text, written).contains(where: { $0 != $1 && $0.lowercased() == "b" }) { return true }
        guard let typed = text.first, let expected = written.first, typed != expected, text.contains(where: \.isLowercase) else { return false }
        if typed == "m", expected == "M" { return true }
        // The symbols where mega would be a different unit. With only capital letters, as in MM, milli is meant.
        return typed == "M" && expected == "m" && ["mm", "mg", "ms", "ml"].contains(lowercased)
    }

    /// All correct spellings for each lowercase form.
    private static let spellings: [String: [(written: String, unit: Unit)]] = {
        var spellings: [String: [(written: String, unit: Unit)]] = [:]
        for unit in all {
            let plain = unit.symbol.replacing("²", with: "2").replacing("³", with: "3")
            for key in [plain, unit.name] + unit.aliases { spellings[key.lowercased(), default: []].append((key, unit)) }
        }
        return spellings
    }()

    private static let index: [String: [Unit]] = {
        var index: [String: [Unit]] = [:]
        func add(_ key: String, _ unit: Unit) { if index[key]?.contains(unit) != true { index[key, default: []].append(unit) } }
        for unit in all {
            let plain = unit.symbol.replacing("²", with: "2").replacing("³", with: "3")
            for key in [plain, unit.name] + unit.aliases { add(key, unit) }
        }
        // Lowercase forms come second. Thus they never replace the correct word of a different unit.
        for unit in all {
            let plain = unit.symbol.replacing("²", with: "2").replacing("³", with: "3")
            for key in [plain, unit.name] + unit.aliases where index[key.lowercased()] == nil { add(key.lowercased(), unit) }
        }
        return index
    }()

    // MARK: The list

    private init(_ dimension: Dimension, _ symbol: String, _ name: String, scale: Scale, to counterpart: String, _ aliases: String, note: String? = nil) {
        self.dimension = dimension
        self.symbol = symbol
        self.name = name
        self.scale = scale
        self.counterpart = counterpart
        self.aliases = aliases.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        self.note = note
    }

    private init(_ dimension: Dimension, _ symbol: String, _ name: String, _ over: String, per under: String = "1", to counterpart: String,
                 _ aliases: String, note: String? = nil) {
        self.init(dimension, symbol, name, scale: .factor(over: Number(literal: over), under: Number(literal: under)), to: counterpart, aliases, note: note)
    }

    private static func temperature(_ symbol: String, _ name: String, offset: String, over: String = "1", per under: String = "1", to counterpart: String, _ letter: String, _ word: String) -> Unit {
        Unit(.temperature, symbol, name,
             scale: .temperature(offset: Number(literal: offset), over: Number(literal: over), under: Number(literal: under)), to: counterpart,
             "\(letter), °\(letter), deg \(letter), degree \(letter), degrees \(letter), ° \(letter), \(word), deg \(word), degree \(word), degrees \(word)")
    }

    private static let us = "US measures. Imperial ones differ."
    private static let imperial = "Imperial measures. US ones differ."
    private static let thousands = "kB, MB and GB step by 1000. KiB, MiB and GiB step by 1024."
    private static let year = "A year is taken as 365.25 days, and a month as a twelfth of that."

    static let all: [Unit] = [
        // Meters
        Unit(.length, "nm", "nanometers", "1e-9", to: "µm", "nanometer, nanometre, nanometres"),
        Unit(.length, "µm", "micrometers", "1e-6", to: "mm", "um, micrometer, micrometre, micrometres, micron, microns"),
        Unit(.length, "mm", "millimeters", "0.001", to: "in", "millimeter, millimetre, millimetres"),
        Unit(.length, "cm", "centimeters", "0.01", to: "in", "centimeter, centimetre, centimetres"),
        Unit(.length, "m", "meters", "1", to: "ft", "meter, metre, metres"),
        Unit(.length, "km", "kilometers", "1000", to: "mi", "kms, kilometer, kilometre, kilometres"),
        Unit(.length, "in", "inches", "0.0254", to: "cm", "inch, \", ″, ”, ''"),
        Unit(.length, "ft", "feet", "0.3048", to: "m", "foot, ', ′, ’"),
        Unit(.length, "yd", "yards", "0.9144", to: "m", "yard, yds"),
        Unit(.length, "mi", "miles", "1609.344", to: "km", "mile"),
        Unit(.length, "nmi", "nautical miles", "1852", to: "km", "NM, nautical mile"),
        Unit(.length, "au", "astronomical units", "149597870700", to: "km", "AU, astronomical unit"),
        Unit(.length, "ly", "light-years", "9460730472580800", to: "km", "light-year, light year, light years, lightyear, lightyears"),
        // Grams
        Unit(.mass, "µg", "micrograms", "1e-6", to: "mg", "ug, mcg, microgram"),
        Unit(.mass, "mg", "milligrams", "0.001", to: "g", "milligram"),
        Unit(.mass, "g", "grams", "1", to: "oz", "gram, gr, gramme, grammes"),
        Unit(.mass, "kg", "kilograms", "1000", to: "lb", "kgs, kilo, kilos, kilogram"),
        Unit(.mass, "t", "tonnes", "1000000", to: "lb", "tonne, metric ton, metric tons"),
        Unit(.mass, "oz", "ounces", "28.349523125", to: "g", "ounce"),
        Unit(.mass, "lb", "pounds", "453.59237", to: "kg", "lbs, pound"),
        Unit(.mass, "st", "stone", "6350.29318", to: "kg", "stones"),
        Unit(.mass, "US ton", "US tons", "907184.74", to: "t", "ton, tons, short ton, short tons", note: "A US ton is 2000 lb. A tonne is 1000 kg."),
        Unit(.mass, "long ton", "imperial tons", "1016046.9088", to: "t", "long tons, imperial ton, uk ton, uk tons", note: "An imperial ton is 2240 lb. A tonne is 1000 kg."),
        // Kelvin
        temperature("°C", "Celsius", offset: "273.15", to: "°F", "C", "celsius, centigrade"),
        temperature("°F", "Fahrenheit", offset: "459.67", over: "5", per: "9", to: "°C", "F", "fahrenheit"),
        temperature("K", "kelvin", offset: "0", to: "°C", "K", "kelvin"),
        // Milliliters
        Unit(.volume, "ml", "milliliters", "1", to: "US fl oz", "mL, milliliter, millilitre, millilitres, cc"),
        Unit(.volume, "cl", "centiliters", "10", to: "US fl oz", "cL, centiliter, centilitre, centilitres"),
        Unit(.volume, "l", "liters", "1000", to: "US gal", "L, liter, litre, litres, ltr"),
        Unit(.volume, "cm³", "cubic centimeters", "1", to: "in³", "cubic centimeter, cubic centimetre, cubic centimetres, cubic cm, cu cm"),
        Unit(.volume, "m³", "cubic meters", "1000000", to: "ft³", "cubic meter, cubic metre, cubic metres, cubic m, cu m"),
        Unit(.volume, "in³", "cubic inches", "16.387064", to: "ml", "cubic inch, cubic in, cu in"),
        Unit(.volume, "ft³", "cubic feet", "28316.846592", to: "m³", "cubic foot, cubic ft, cu ft"),
        Unit(.volume, "US tsp", "US teaspoons", "4.92892159375", to: "ml", "tsp, tsps, teaspoon, teaspoons, us teaspoon", note: us),
        Unit(.volume, "US tbsp", "US tablespoons", "14.78676478125", to: "ml", "tbsp, tbsps, tablespoon, tablespoons, us tablespoon", note: us),
        Unit(.volume, "US fl oz", "US fluid ounces", "29.5735295625", to: "ml", "fl oz, floz, oz, ounce, ounces, fluid ounce, fluid ounces, us fluid ounce, us oz", note: us),
        Unit(.volume, "US cup", "US cups", "236.5882365", to: "ml", "cup, cups", note: us),
        Unit(.volume, "US pt", "US pints", "473.176473", to: "ml", "pt, pint, pints, us pint", note: us),
        Unit(.volume, "US qt", "US quarts", "946.352946", to: "l", "qt, qts, quart, quarts, us quart", note: us),
        Unit(.volume, "US gal", "US gallons", "3785.411784", to: "l", "gal, gals, gallon, gallons, us gallon", note: us),
        Unit(.volume, "imp tsp", "imperial teaspoons", "5.91938802083333333333", to: "ml", "imperial teaspoon, uk tsp, uk teaspoon, uk teaspoons", note: imperial),
        Unit(.volume, "imp tbsp", "imperial tablespoons", "17.7581640625", to: "ml", "imperial tablespoon, uk tbsp, uk tablespoon, uk tablespoons", note: imperial),
        Unit(.volume, "imp fl oz", "imperial fluid ounces", "28.4130625", to: "ml", "imperial fluid ounce, uk fl oz, uk fluid ounce, uk fluid ounces", note: imperial),
        Unit(.volume, "imp pt", "imperial pints", "568.26125", to: "ml", "imperial pint, uk pt, uk pint, uk pints", note: imperial),
        Unit(.volume, "imp qt", "imperial quarts", "1136.5225", to: "l", "imperial quart, uk qt, uk quart, uk quarts", note: imperial),
        Unit(.volume, "imp gal", "imperial gallons", "4546.09", to: "l", "imperial gallon, uk gal, uk gallon, uk gallons", note: imperial),
        // Square meters
        Unit(.area, "mm²", "square millimeters", "1e-6", to: "in²", "sq mm, square millimeter, square millimetre, square millimetres"),
        Unit(.area, "cm²", "square centimeters", "0.0001", to: "in²", "sq cm, square cm, square centimeter, square centimetre, square centimetres"),
        Unit(.area, "m²", "square meters", "1", to: "ft²", "sqm, sq m, square m, square meter, square metre, square metres"),
        Unit(.area, "ha", "hectares", "10000", to: "ac", "hectare"),
        Unit(.area, "km²", "square kilometers", "1000000", to: "mi²", "sq km, square km, square kilometer, square kilometre, square kilometres"),
        Unit(.area, "in²", "square inches", "0.00064516", to: "cm²", "sq in, square in, square inch"),
        Unit(.area, "ft²", "square feet", "0.09290304", to: "m²", "sqft, sq ft, square ft, square foot"),
        Unit(.area, "yd²", "square yards", "0.83612736", to: "m²", "sq yd, square yard"),
        Unit(.area, "ac", "acres", "4046.8564224", to: "ha", "acre"),
        Unit(.area, "mi²", "square miles", "2589988.110336", to: "km²", "sq mi, square mi, square mile"),
        // Meters per second
        Unit(.speed, "m/s", "meters per second", "1", to: "km/h", "mps, metres per second, meter per second"),
        Unit(.speed, "km/h", "kilometers per hour", "1000", per: "3600", to: "mph", "kph, kmh, kmph, kilometres per hour, km per hour"),
        Unit(.speed, "mph", "miles per hour", "0.44704", to: "km/h", "mi/h, miles an hour"),
        Unit(.speed, "ft/s", "feet per second", "0.3048", to: "m/s", "fps, foot per second"),
        Unit(.speed, "kn", "knots", "1852", per: "3600", to: "km/h", "kt, kts, knot"),
        // Seconds
        Unit(.time, "ns", "nanoseconds", "1e-9", to: "µs", "nanosecond"),
        Unit(.time, "µs", "microseconds", "1e-6", to: "ms", "us, microsecond"),
        Unit(.time, "ms", "milliseconds", "0.001", to: "s", "msec, millisecond"),
        Unit(.time, "s", "seconds", "1", to: "min", "sec, secs, second"),
        Unit(.time, "min", "minutes", "60", to: "h", "mins, minute"),
        Unit(.time, "h", "hours", "3600", to: "min", "hr, hrs, hour"),
        Unit(.time, "d", "days", "86400", to: "h", "day"),
        Unit(.time, "wk", "weeks", "604800", to: "d", "wks, week"),
        Unit(.time, "mo", "months", "2629800", to: "d", "month", note: year),
        Unit(.time, "yr", "years", "31557600", to: "d", "y, yrs, year", note: year),
        // Bytes
        Unit(.data, "bit", "bits", "0.125", to: "B", "b"),
        Unit(.data, "kbit", "kilobits", "125", to: "kB", "Kb, kilobit"),
        Unit(.data, "Mbit", "megabits", "125000", to: "MB", "Mb, megabit"),
        Unit(.data, "Gbit", "gigabits", "125000000", to: "GB", "Gb, gigabit"),
        Unit(.data, "B", "bytes", "1", to: "kB", "byte"),
        Unit(.data, "kB", "kilobytes", "1000", to: "KiB", "KB, kb, kilobyte", note: thousands),
        Unit(.data, "MB", "megabytes", "1000000", to: "MiB", "mb, megabyte", note: thousands),
        Unit(.data, "GB", "gigabytes", "1000000000", to: "GiB", "gb, gigabyte", note: thousands),
        Unit(.data, "TB", "terabytes", "1000000000000", to: "TiB", "terabyte", note: thousands),
        Unit(.data, "PB", "petabytes", "1000000000000000", to: "PiB", "petabyte", note: thousands),
        Unit(.data, "KiB", "kibibytes", "1024", to: "kB", "kibibyte", note: thousands),
        Unit(.data, "MiB", "mebibytes", "1048576", to: "MB", "mebibyte", note: thousands),
        Unit(.data, "GiB", "gibibytes", "1073741824", to: "GB", "gibibyte", note: thousands),
        Unit(.data, "TiB", "tebibytes", "1099511627776", to: "TB", "tebibyte", note: thousands),
        Unit(.data, "PiB", "pebibytes", "1125899906842624", to: "PB", "pebibyte", note: thousands),
        // Bytes per second
        Unit(.dataRate, "kbit/s", "kilobits per second", "125", to: "kB/s", "kbps, Kbps, kb/s"),
        Unit(.dataRate, "Mbit/s", "megabits per second", "125000", to: "MB/s", "Mbps, Mb/s"),
        Unit(.dataRate, "Gbit/s", "gigabits per second", "125000000", to: "MB/s", "Gbps, Gb/s"),
        Unit(.dataRate, "kB/s", "kilobytes per second", "1000", to: "kbit/s", "KB/s, kBps, KBps"),
        Unit(.dataRate, "MB/s", "megabytes per second", "1000000", to: "Mbit/s", "MBps"),
        Unit(.dataRate, "GB/s", "gigabytes per second", "1000000000", to: "Gbit/s", "GBps"),
        Unit(.dataRate, "MiB/s", "mebibytes per second", "1048576", to: "MB/s", "MiBps"),
        // Joules
        Unit(.energy, "J", "joules", "1", to: "cal", "joule"),
        Unit(.energy, "kJ", "kilojoules", "1000", to: "kcal", "kilojoule"),
        Unit(.energy, "cal", "calories", "4.184", to: "J", "calorie", note: "Food labels write kcal as Calories."),
        Unit(.energy, "kcal", "kilocalories", "4184", to: "kJ", "Cal, kilocalorie"),
        Unit(.energy, "Wh", "watt-hours", "3600", to: "kJ", "watt hour, watt hours"),
        Unit(.energy, "kWh", "kilowatt-hours", "3600000", to: "kJ", "kilowatt hour, kilowatt hours"),
        Unit(.energy, "BTU", "British thermal units", "1055.05585262", to: "kJ", "btus"),
        // Watts
        Unit(.power, "W", "watts", "1", to: "hp", "watt"),
        Unit(.power, "kW", "kilowatts", "1000", to: "hp", "kilowatt"),
        Unit(.power, "MW", "megawatts", "1000000", to: "kW", "megawatt"),
        Unit(.power, "hp", "horsepower", "745.69987158227022", to: "kW", "bhp"),
        Unit(.power, "PS", "metric horsepower", "735.49875", to: "kW", ""),
        // Pascals
        Unit(.pressure, "Pa", "pascals", "1", to: "psi", "pascal"),
        Unit(.pressure, "hPa", "hectopascals", "100", to: "inHg", "hectopascal, mbar, millibar, millibars"),
        Unit(.pressure, "kPa", "kilopascals", "1000", to: "psi", "kilopascal"),
        Unit(.pressure, "bar", "bars", "100000", to: "psi", ""),
        Unit(.pressure, "psi", "pounds per square inch", "44482216152.605", per: "6451600", to: "bar", "pound per square inch"),
        Unit(.pressure, "atm", "atmospheres", "101325", to: "kPa", "atmosphere"),
        Unit(.pressure, "mmHg", "millimeters of mercury", "133.322387415", to: "kPa", "millimetres of mercury"),
        Unit(.pressure, "inHg", "inches of mercury", "3386.388640341", to: "hPa", ""),
        // Turns
        Unit(.angle, "°", "degrees", "1", per: "360", to: "rad", "deg, degree"),
        Unit(.angle, "rad", "radians", "1", per: "6.2831853071795864769252867665590057684", to: "°", "radian"),
        Unit(.angle, "grad", "gradians", "1", per: "400", to: "°", "gon, gradian"),
        Unit(.angle, "turn", "turns", "1", to: "°", "revolution, revolutions, rev"),
        // Kilometers per liter
        Unit(.fuel, "L/100 km", "liters per 100 km", scale: .inverse(Number(100)), to: "US mpg", "l/100km, litres per 100 km"),
        Unit(.fuel, "km/L", "kilometers per liter", "1", to: "L/100 km", "kmpl, kilometres per litre"),
        Unit(.fuel, "US mpg", "US miles per gallon", "1.609344", per: "3.785411784", to: "L/100 km", "mpg, miles per gallon", note: us),
        Unit(.fuel, "imp mpg", "imperial miles per gallon", "1.609344", per: "4.54609", to: "L/100 km", "uk mpg", note: imperial),
    ]
}

extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}

/// A quantity as people type it: "5 mi in km", "5 ft 11 in to cm", "how many km in 5 mi", or only "5".
struct UnitQuery: Equatable, Sendable {
    var amount: Number
    var from: Unit?
    var to: Unit?

    static let maximumLength = 200
    private static let separators: Set<String> = ["in", "to", "as", "into", "=", "->", "→", "equals"]

    private struct Piece { let text: String; let number: Number? }

    init(_ text: String) throws(InputProblem) {
        guard text.utf8.count <= Self.maximumLength else { throw InputProblem("That is too long. Type something like 5 mi in km.") }
        var pieces = try Self.pieces(text)
        guard !pieces.isEmpty else { throw InputProblem("Type an amount, such as 5 mi in km.", isUnfinished: true) }
        func opens(_ words: [String]) -> Bool { pieces.count >= words.count && zip(pieces, words).allSatisfy { $0.text.lowercased() == $1 } }

        // Changes "How many km are in 5 mi" into "5 mi in km".
        let asksForAmount = opens(["how", "much", "is"]) && pieces.count > 3 && pieces[3].number != nil
        if !asksForAmount, opens(["how", "many"]) || opens(["how", "much"]) {
            let rest = pieces.dropFirst(2)
            guard let split = rest.firstIndex(where: { $0.text == "in" || $0.text == "is" }), split < rest.endIndex - 1 else { throw Self.notUnderstood }
            let wanted = rest[..<split].filter { !["are", "is", "there"].contains($0.text.lowercased()) }
            pieces = Array(rest[(split + 1)...]) + [Piece(text: "to", number: nil)] + wanted
        } else {
            for words in [["how", "much", "is"], ["convert"], ["what", "is"], ["what's"], ["whats"]] where opens(words) {
                pieces.removeFirst(words.count)
                break
            }
        }

        // "5 mi is how many km" is "5 mi to km".
        if let how = pieces.indices.dropLast(2).first(where: { pieces[$0].text == "is" && pieces[$0 + 1].text == "how" && ["many", "much"].contains(pieces[$0 + 2].text) }) {
            pieces.replaceSubrange(how...(how + 2), with: [Piece(text: "to", number: nil)])
        }

        var isNegative = false
        if let sign = pieces.first?.text, ["-", "−", "+"].contains(sign) {
            isNegative = sign != "+"
            pieces.removeFirst()
        }
        guard pieces.first?.number != nil else { throw InputProblem("Start with a number, as in 5 mi in km.") }

        // Each number with the words after it.
        var parts: [(number: Number, words: [String])] = []
        for piece in pieces {
            if let number = piece.number { parts.append((number, [])) } else { parts[parts.count - 1].words.append(piece.text) }
        }
        // 1/2 and 1 1/2.
        while let slash = parts.firstIndex(where: { $0.words == ["/"] }), slash + 1 < parts.count {
            var number = try parts[slash].number / parts[slash + 1].number
            let words = parts[slash + 1].words
            let isMixed = slash > 0 && parts[slash - 1].words.isEmpty
            if isMixed { number = try parts[slash - 1].number + number }
            parts.replaceSubrange((isMixed ? slash - 1 : slash)...(slash + 1), with: [(number, words)])
        }

        // 5'11 means 5 ft 11 in.
        if parts.count == 2, ["'", "′", "’"].contains(parts[0].words.joined()), !Self.hasUnit(parts[1].words) { parts[1].words.insert("\"", at: 0) }

        let (sources, targets) = try Self.units(parts[parts.count - 1].words)
        guard parts.count > 1 else {
            amount = isNegative ? -parts[0].number : parts[0].number
            (from, to) = Self.pair(sources, targets)
            return
        }

        // 5 ft 11 in: each unit is smaller than the previous unit.
        var total = Number.zero
        var smaller: Unit?
        let last = targets.isEmpty ? sources : sources.filter { source in targets.contains { $0.dimension == source.dimension } } + sources
        for part in parts.dropLast() {
            guard let unit = Unit.matching(part.words.joined(separator: " ")).first(where: { unit in last.contains { unit.isLarger(than: $0) } }),
                  smaller.map({ $0.isLarger(than: unit) }) ?? true,
                  let end = last.first(where: { unit.isLarger(than: $0) }) else { throw Self.notUnderstood }
            total = try total + unit.convert(part.number, to: end)
            smaller = unit
        }
        guard let end = last.first(where: { smaller!.isLarger(than: $0) }) else { throw Self.notUnderstood }
        total = try total + parts[parts.count - 1].number
        amount = isNegative ? -total : total
        (from, to) = Self.pair([end], targets)
    }

    private static let notUnderstood = InputProblem("That could not be read. Type something like 5 mi in km.")

    private static func hasUnit(_ words: [String]) -> Bool {
        guard let first = words.first else { return false }
        return first == "\"" || first == "″" || first == "”" || (!separators.contains(first.lowercased()) && !Unit.matching(first).isEmpty)
            || (first.lowercased() == "in" && words.count > 1 && separators.contains(words[1].lowercased()))
            || (first.lowercased() == "in" && words.count == 1)
    }

    /// The two units that measure the same property. If there are none, this gives the most probable units for the
    /// error message.
    private static func pair(_ from: [Unit], _ to: [Unit]) -> (Unit?, Unit?) {
        for source in from { if let target = to.first(where: { $0.dimension == source.dimension }) { return (source, target) } }
        return (from.first, to.first)
    }

    /// Divides "mi in km". The word "in" can also be a unit. Thus this tries each possible position.
    private static func units(_ words: [String]) throws(InputProblem) -> (from: [Unit], to: [Unit]) {
        guard !words.isEmpty else { return ([], []) }
        let whole = Unit.matching(words.joined(separator: " "))
        if !whole.isEmpty { return (whole, []) }
        var problem: InputProblem?
        for index in words.indices where separators.contains(words[index].lowercased()) {
            let left = words[..<index].joined(separator: " "), right = words[(index + 1)...].joined(separator: " ")
            let from = Unit.matching(left), to = Unit.matching(right)
            if from.isEmpty && !left.isEmpty { problem = problem ?? unknown(left); continue }
            if right.isEmpty { problem = InputProblem("Say what to convert to, as in 5 mi in km.", isUnfinished: true); continue }
            if to.isEmpty { problem = unknown(right); continue }
            return (from, to)
        }
        throw problem ?? unknown(words.joined(separator: " "))
    }

    private static func unknown(_ text: String) -> InputProblem { InputProblem("“\(text.prefix(30))” is not a unit this tool knows.") }

    private static func pieces(_ text: String) throws(InputProblem) -> [Piece] {
        let characters = Array(text)
        var pieces: [Piece] = []
        var index = 0
        func isDigit(_ place: Int) -> Bool { place < characters.count && Number.isDigit(characters[place]) }
        while index < characters.count {
            let character = characters[index]
            if character.isWhitespace || character == "?" || (character == "," && !isDigit(index + 1)) { index += 1; continue }
            if isDigit(index) || (character == "." && isDigit(index + 1)) {
                let start = index
                let number = try Number.scan(characters, at: &index)
                pieces.append(Piece(text: String(characters[start..<index]), number: number))
                continue
            }
            let start = index
            index += 1
            // Signs are separate. Thus this can divide 5'11" and 5mi->km.
            if character.isLetter || character == "°" {
                while index < characters.count {
                    let next = characters[index]
                    // The 2 in m2, but not the 2 in 5ft2in. The 100 in L/100km.
                    let isPower = (next == "2" || next == "3") && !(index + 1 < characters.count && (characters[index + 1].isLetter || isDigit(index + 1)))
                    let isPartOfRate = next == "1" && characters[index...].starts(with: "100") && characters[index - 1] == "/"
                    if isPartOfRate { index += 3; continue }
                    guard next.isLetter || "/^²³°-'".contains(next) || isPower else { break }
                    if next == "-", !(index + 1 < characters.count && characters[index + 1].isLetter) { break }
                    if next == "'", !(index + 1 < characters.count && characters[index + 1].isLetter) { break }
                    index += 1
                }
            } else if character == "-", index < characters.count, characters[index] == ">" {
                index += 1
            } else if character == "'", index < characters.count, characters[index] == "'" {
                index += 1
            }
            var word = String(characters[start..<index])
            // "fl. oz." and "in."
            if index < characters.count, characters[index] == ".", !isDigit(index + 1) { index += 1 }
            // "L/100 km" is one unit.
            if word.lowercased() == "l/100" {
                let rest = characters[index...].drop(while: \.isWhitespace)
                if rest.starts(with: "km") { index = rest.startIndex + 2; word = "l/100km" }
            }
            pieces.append(Piece(text: word, number: nil))
        }
        return pieces
    }
}
