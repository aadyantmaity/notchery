import Core
import Foundation
import Testing
@testable import Everyday

private func d(_ year: Int, _ month: Int, _ day: Int) -> Day { Day(year, month, day)! }

@Test func dayNumbersMatchTheSystemCalendar() {
    var date = d(1600, 1, 1).date
    var number = d(1600, 1, 1).number
    while date < d(2400, 3, 2).date {
        let day = Day(date)
        if day.number != number || day.date != date { Issue.record("\(day)"); return }
        date += 86400
        number += 1
    }
}

@Test func daysAreCounted() {
    #expect(Span(from: d(2024, 1, 15), to: d(2024, 3, 1)).totalDays == 46)
    #expect(Span(from: d(2023, 1, 15), to: d(2023, 3, 1)).totalDays == 45)
    #expect(Span(from: d(2024, 1, 1), to: d(2024, 1, 1)).totalDays == 0)
    #expect(Span(from: d(2000, 1, 1), to: d(2100, 1, 1)).totalDays == 36525)
    let backwards = Span(from: d(2024, 3, 1), to: d(2024, 1, 15))
    #expect(backwards.totalDays == 46 && backwards.isBackwards)
    #expect(Span.weeks(46) == "6 weeks, 4 days")
    #expect(Span.weeks(7) == "1 week")
}

/// The clocks change on these nights. Thus a difference in seconds would lose one day.
@Test(arguments: ["America/New_York", "Europe/London", "Australia/Lord_Howe", "Pacific/Apia", "America/Sao_Paulo", "Asia/Kathmandu"])
func timeZonesDoNotMatter(name: String) throws {
    let zone = try #require(TimeZone(identifier: name))
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = zone
    for (year, month, day) in [(2025, 3, 8), (2025, 3, 9), (2025, 3, 30), (2025, 11, 2), (2025, 10, 5), (2018, 11, 4), (2025, 12, 31)] {
        for hour in [0, 1, 12, 23] {
            let date = try #require(calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: 59)))
            #expect(Day.today(date, zone: zone) == d(year, month, day), "\(name) \(hour)")
        }
    }
    #expect(Span(from: d(2025, 3, 8), to: d(2025, 3, 10)).totalDays == 2)
}

@Test func monthsAndYears() {
    #expect(Span(from: d(2024, 1, 31), to: d(2024, 2, 29)).text == "1 month")
    #expect(Span(from: d(2024, 1, 31), to: d(2024, 3, 31)).text == "2 months")
    #expect(Span(from: d(2023, 1, 31), to: d(2023, 3, 1)).text == "1 month, 1 day")
    #expect(Span(from: d(1990, 6, 15), to: d(2026, 12, 16)).text == "36 years, 6 months, 1 day")
    #expect(Span(from: d(2024, 5, 5), to: d(2024, 5, 5)).text == "0 days")
    #expect(Span(from: d(1, 1, 1), to: d(9999, 12, 31)).text == "9,998 years, 11 months, 30 days")
}

@Test func ages() throws {
    let before = try Age(born: d(1990, 6, 15), on: d(2026, 6, 14), leapRule: .march1)
    #expect(before.span.years == 35 && before.daysToBirthday == 1 && before.nextBirthday == d(2026, 6, 15))
    let today = try Age(born: d(1990, 6, 15), on: d(2026, 6, 15), leapRule: .march1)
    #expect(today.span.text == "36 years" && today.daysToBirthday == 0)
    let newborn = try Age(born: d(2026, 6, 15), on: d(2026, 6, 15), leapRule: .march1)
    #expect(newborn.span.text == "0 days" && newborn.daysToBirthday == 365)
    #expect(throws: InputProblem.self) { try Age(born: d(2026, 6, 15), on: d(2026, 6, 14), leapRule: .march1) }
    #expect(try Age(born: d(2000, 1, 2), on: d(9999, 12, 31), leapRule: .march1).nextBirthday == nil)
}

@Test func leapDayBirthdays() throws {
    let born = d(2004, 2, 29)
    func years(_ day: Day, _ rule: Day.LeapRule) throws -> Int { try Age(born: born, on: day, leapRule: rule).span.years }
    #expect(try years(d(2022, 2, 28), .march1) == 17)
    #expect(try years(d(2022, 3, 1), .march1) == 18)
    #expect(try years(d(2022, 2, 27), .february28) == 17)
    #expect(try years(d(2022, 2, 28), .february28) == 18)
    // With a 29 February, this is the same day for the two choices.
    for rule in [Day.LeapRule.march1, .february28] {
        #expect(try years(d(2024, 2, 28), rule) == 19)
        #expect(try years(d(2024, 2, 29), rule) == 20)
    }
    #expect(try Age(born: born, on: d(2025, 1, 1), leapRule: .march1).nextBirthday == d(2025, 3, 1))
    #expect(try Age(born: born, on: d(2025, 1, 1), leapRule: .february28).nextBirthday == d(2025, 2, 28))
    #expect(try Age(born: born, on: d(2027, 6, 1), leapRule: .march1).nextBirthday == d(2028, 2, 29))
    #expect(Day(1900, 2, 29) == nil && Day(2000, 2, 29) != nil)
}

@Test(arguments: [
    ("2024-01-15", d(2024, 1, 15)), ("2024/1/5", d(2024, 1, 5)), ("15 January 2024", d(2024, 1, 15)), ("Jan 15, 2024", d(2024, 1, 15)), ("January 1st, 2024", d(2024, 1, 1)), ("3rd Sept 2024", d(2024, 9, 3)),
    ("1/15/2024", d(2024, 1, 15)), ("15/1/2024", d(2024, 1, 15)), ("15.1.2024", d(2024, 1, 15)), ("5/5/2024", d(2024, 5, 5)), (" may 9 2024 ", d(2024, 5, 9)),
])
func datesAreRead(text: String, expected: Day) { #expect(Day(text) == expected) }

@Test(arguments: ["", "2024-02-30", "1/2/2024", "13/13/2024", "2024", "Ma 5, 2024", "hello", "0000-01-01", "1.2.3"])
func otherTextIsNotADate(text: String) { #expect(Day(text) == nil) }

@Test func pairsOfDates() throws {
    for text in ["2024-01-15 to 2024-03-01", "days between 2024-01-15 and 2024-03-01", "15 Jan 2024 - 1 March 2024", "from Jan 15, 2024 until Mar 1, 2024", "2024-01-15\n2024-03-01"] {
        let pair = try #require(Day.pair(text), "\(text)")
        #expect(pair.0 == d(2024, 1, 15) && pair.1 == d(2024, 3, 1))
    }
    #expect(Day.pair("2024-01-15") == nil && Day.pair("bread and butter") == nil)
}
