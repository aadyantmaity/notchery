import Core
import Foundation

/// A day on the calendar, without a time or a time zone. Thus daylight saving time cannot add or remove a day.
struct Day: Hashable, Comparable, Sendable {
    let year: Int, month: Int, day: Int

    static let years = 1...9999
    static let months = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"]

    /// Nil if this day does not exist.
    init?(_ year: Int, _ month: Int, _ day: Int) {
        guard Self.years.contains(year), (1...12).contains(month), day >= 1, day <= Self.length(of: month, in: year) else { return nil }
        (self.year, self.month, self.day) = (year, month, day)
    }

    static func isLeap(_ year: Int) -> Bool { year.isMultiple(of: 4) && (!year.isMultiple(of: 100) || year.isMultiple(of: 400)) }
    static func length(of month: Int, in year: Int) -> Int { month == 2 ? (isLeap(year) ? 29 : 28) : [4, 6, 9, 11].contains(month) ? 30 : 31 }

    static func < (left: Day, right: Day) -> Bool { (left.year, left.month, left.day) < (right.year, right.month, right.day) }

    var isLeapDay: Bool { month == 2 && day == 29 }

    /// The days from 1 March of the year 0. If the year starts in March, the leap day is the last day.
    var number: Int {
        let year = month > 2 ? year : year - 1, month = month > 2 ? month - 3 : month + 9
        return year * 365 + year / 4 - year / 100 + year / 400 + (month * 153 + 2) / 5 + day - 1
    }

    // MARK: Dates

    /// Noon in Greenwich. The date fields hold a day in this form.
    var date: Date { Date(timeIntervalSince1970: Double(number - Self.epoch) * 86400 + 43200) }
    private static let epoch = Day(1970, 1, 1)!.number

    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }()

    /// The day at `date` in the time zone `zone`.
    init(_ date: Date, zone: TimeZone = .gmt) {
        var calendar = Self.calendar
        calendar.timeZone = zone
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        self = Day(parts.year ?? 1970, parts.month ?? 1, parts.day ?? 1) ?? Day(1970, 1, 1)!
    }

    static func today(_ now: Date = .now, zone: TimeZone = .current) -> Day { Day(now, zone: zone) }

    var text: String { "\(day) \(Self.months[month - 1]) \(year)" }

    // MARK: Adding

    /// The date of a 29 February birthday in a year without that day.
    enum LeapRule: Hashable, Sendable { case march1, february28 }

    /// The same day of a later month. If that month is shorter, this gives its last day. Nil after the year 9999.
    func adding(months count: Int, leapRule: LeapRule = .february28) -> Day? {
        let total = year * 12 + month - 1 + count
        let year = total / 12, month = total % 12 + 1
        if isLeapDay, leapRule == .march1, month == 2, !Self.isLeap(year) { return Day(year, 3, 1) }
        guard Self.years.contains(year) else { return nil }
        return Day(year, month, min(day, Self.length(of: month, in: year)))
    }

    // MARK: Reading

    /// Reads "2024-01-15", "15 January 2024", "Jan 15, 2024" and "1/15/2024". Nil for 1/2/2024, because it can be
    /// two different days.
    init?(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.utf8.count <= 40 else { return nil }
        func month(_ word: Substring) -> Int? {
            let word = word.lowercased()
            return word.count < 3 ? nil : Self.months.firstIndex { $0.lowercased() == word || $0.prefix(3).lowercased() == word || (word == "sept" && $0 == "September") }.map { $0 + 1 }
        }
        if let match = text.wholeMatch(of: /([0-9]{4})[-\/.]([0-9]{1,2})[-\/.]([0-9]{1,2})/) {
            self.init(Int(match.1)!, Int(match.2)!, Int(match.3)!)
        } else if let match = text.wholeMatch(of: /([0-9]{1,2})(?:st|nd|rd|th)? ([A-Za-z]+)\.?,? ([0-9]{4})/), let month = month(match.2) {
            self.init(Int(match.3)!, month, Int(match.1)!)
        } else if let match = text.wholeMatch(of: /([A-Za-z]+)\.? ([0-9]{1,2})(?:st|nd|rd|th)?,? ([0-9]{4})/), let month = month(match.1) {
            self.init(Int(match.3)!, month, Int(match.2)!)
        } else if let match = text.wholeMatch(of: /([0-9]{1,2})[\/.]([0-9]{1,2})[\/.]([0-9]{4})/) {
            let first = Int(match.1)!, second = Int(match.2)!, year = Int(match.3)!
            guard first > 12 || second > 12 || first == second else { return nil }
            if first > 12 { self.init(year, second, first) } else { self.init(year, first, second) }
        } else {
            return nil
        }
    }

    /// "2024-01-15 to 2024-03-01", with or without "days between" or "from" at the start.
    static func pair(_ text: String) -> (Day, Day)? {
        guard text.utf8.count <= 120 else { return nil }
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        for opening in ["days between ", "days from ", "between ", "from "] where text.lowercased().hasPrefix(opening) {
            text = String(text.dropFirst(opening.count))
            break
        }
        for separator in [" to ", " and ", " until ", " – ", " - ", " — ", " → ", "\n", "–"] {
            let parts = text.components(separatedBy: separator)
            if parts.count == 2, let first = Day(parts[0]), let second = Day(parts[1]) { return (first, second) }
        }
        return nil
    }
}

/// The time between two days. Each day can be the first.
struct Span: Equatable, Sendable {
    let years: Int, months: Int, days: Int
    /// The full time in days.
    let totalDays: Int
    let isBackwards: Bool

    init(from first: Day, to second: Day, leapRule: Day.LeapRule = .february28) {
        isBackwards = second < first
        let (start, end) = isBackwards ? (second, first) : (first, second)
        totalDays = end.number - start.number
        // This always counts from the start. Thus a short month in between does not lose days.
        var count = (end.year - start.year) * 12 + end.month - start.month + 1
        while count > 0, start.adding(months: count, leapRule: leapRule).map({ $0 > end }) ?? true { count -= 1 }
        years = count / 12
        months = count % 12
        days = end.number - (start.adding(months: count, leapRule: leapRule) ?? start).number
    }

    var text: String {
        let parts = [(years, "year"), (months, "month"), (days, "day")].filter { $0.0 > 0 }.map { counted($0.0, $0.1) }
        return parts.isEmpty ? "0 days" : parts.joined(separator: ", ")
    }

    static func weeks(_ days: Int) -> String {
        days < 7 ? counted(days, "day") : counted(days / 7, "week") + (days % 7 == 0 ? "" : ", " + counted(days % 7, "day"))
    }
}

struct Age: Equatable, Sendable {
    let span: Span
    /// If the birthday is today, this counts today.
    let nextBirthday: Day?
    let daysToBirthday: Int

    init(born: Day, on day: Day, leapRule: Day.LeapRule) throws(InputProblem) {
        guard born <= day else { throw InputProblem("The date of birth is after the other date.") }
        span = Span(from: born, to: day, leapRule: leapRule)
        let isToday = span.months == 0 && span.days == 0 && span.years > 0
        nextBirthday = isToday ? day : born.adding(months: (span.years + 1) * 12, leapRule: leapRule)
        daysToBirthday = (nextBirthday ?? day).number - day.number
    }
}
