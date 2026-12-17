import Core
import Foundation

/// Example people. Emails use example.com, and phone numbers use 555-0100 to 555-0199. These are reserved, thus no
/// person can have them.
struct FakePerson: Equatable, Sendable {
    var id: Int
    var name: String
    var email: String
    var phone: String
    var company: String
    var city: String
    var birthDate: String
}

enum FakeData {
    enum Format: Hashable, Sendable { case json, csv }

    enum Field: String, CaseIterable, Sendable {
        case id, name, email, phone, company, city, birthDate

        var title: String {
            switch self {
            case .id: "ID"
            case .birthDate: "Birth date"
            default: rawValue.prefix(1).uppercased() + rawValue.dropFirst()
            }
        }

        func value(of person: FakePerson) -> JSONValue {
            switch self {
            case .id: .int(person.id)
            case .name: .string(person.name)
            case .email: .string(person.email)
            case .phone: .string(person.phone)
            case .company: .string(person.company)
            case .city: .string(person.city)
            case .birthDate: .string(person.birthDate)
            }
        }
    }

    static let counts = 1...1000

    /// With the same seed, a larger number of people keeps the first people.
    static func people(_ count: Int, using generator: inout some RandomNumberGenerator) -> [FakePerson] {
        var timesUsed: [String: Int] = [:]
        return (0..<min(max(count, counts.lowerBound), counts.upperBound)).map { index in
            // This makes all fields each time. Thus a hidden column does not change the other columns.
            let first = generator.pick(firstNames), last = generator.pick(lastNames)
            let phone = "(\(generator.pick(areaCodes))) 555-01" + padded(generator.number(below: 100))
            let company = "\(generator.pick(companyStarts)) \(generator.pick(companyEnds))"
            let city = generator.pick(cities)
            let birthDate = "\(generator.number(in: 1950...2005))-\(padded(generator.number(in: 1...12)))-\(padded(generator.number(in: 1...28)))"
            let address = "\(first).\(last)".lowercased()
            let uses = timesUsed[address, default: 0] + 1
            timesUsed[address] = uses
            return FakePerson(id: index + 1, name: "\(first) \(last)", email: "\(address)\(uses == 1 ? "" : String(uses))@example.com",
                              phone: phone, company: company, city: city, birthDate: birthDate)
        }
    }

    static func text(_ people: [FakePerson], fields: Set<Field>, format: Format) -> String {
        let columns = Field.allCases.filter(fields.contains)
        guard !columns.isEmpty else { return "" }
        switch format {
        case .json:
            return JSONValue.array(people.map { person in
                .object(columns.map { .init($0.rawValue, $0.value(of: person)) })
            }).serialized()
        case .csv:
            let rows = people.map { person in
                columns.map { field in
                    let value = field.value(of: person)
                    return CSV.field(value.stringValue ?? value.serialized())
                }
            }
            return ([columns.map(\.rawValue)] + rows).map { $0.joined(separator: ",") }.joined(separator: "\n")
        }
    }

    private static func padded(_ value: Int) -> String { value < 10 ? "0\(value)" : String(value) }

    // A change to one of these lists changes the result of all seeds.
    private static let firstNames = """
        Aaliyah Adam Aisha Alex Amara Ana Arjun Astrid Ben Bianca Carlos Chen Chloe Daniel Diego Elena Emma Fatima Felix Grace \
        Hana Hugo Ibrahim Ines Isaac Ivy Jonas Julia Kai Kofi Lars Layla Leo Lina Lucas Maya Mei Milan Mina Nadia Noah Nora \
        Olivia Omar Priya Rafael Ravi Rosa Ruth Sam Sana Sofia Tariq Theo Uma Victor Wei Yara Yuki Zoe
        """.split(separator: " ").map(String.init)
    private static let lastNames = """
        Abbott Ahmed Alvarez Andersen Baker Banerjee Bauer Becker Brooks Carter Castro Chen Costa Diaz Dubois Edwards Evans \
        Fischer Flores Fraser Garcia Green Gupta Haddad Hansen Hughes Ito Ivanov Jansen Johnson Kaur Kim Kowalski Larsen Lee \
        Lopez Martin Mensah Meyer Morales Murphy Nguyen Novak Okafor Olsen Park Patel Perez Reed Rossi Santos Sato Schmidt \
        Silva Singh Tanaka Turner Walker Wong Young
        """.split(separator: " ").map(String.init)
    private static let areaCodes = ["202", "206", "212", "303", "305", "312", "404", "415", "503", "512", "617", "702", "713", "808", "907"]
    private static let companyStarts = ["Example", "Sample", "Placeholder", "Fictional", "Imaginary", "Mockup", "Pretend", "Demo"]
    private static let companyEnds = [
        "Bakery", "Books", "Coffee, Inc.", "Design", "Energy", "Farms", "Films", "Foods, LLC", "Garden", "Labs", "Logistics", "Media",
        "Robotics", "Software", "Travel",
    ]
    private static let cities = [
        "Accra", "Amsterdam", "Athens", "Austin", "Berlin", "Bogotá", "Boston", "Cairo", "Chicago", "Copenhagen", "Denver", "Dublin",
        "Hanoi", "Helsinki", "Jakarta", "Lagos", "Lima", "Lisbon", "London", "Madrid", "Melbourne", "Montréal", "Mumbai", "Nairobi",
        "Oslo", "Paris", "Portland", "Prague", "São Paulo", "Seattle", "Seoul", "Singapore", "Tokyo", "Toronto", "Vienna", "Warsaw",
    ]
}
