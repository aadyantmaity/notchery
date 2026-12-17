import Foundation

enum Lorem {
    enum Unit: Hashable, Sendable {
        case words, sentences, paragraphs
        var range: ClosedRange<Int> {
            switch self {
            case .words: 1...2000
            case .sentences: 1...200
            case .paragraphs: 1...50
            }
        }
    }

    static let opening = ["lorem", "ipsum", "dolor", "sit", "amet", "consectetur", "adipiscing", "elit"]

    /// Exactly `count` units, with the limit of `unit`.
    static func text(_ count: Int, _ unit: Unit, startsWithLorem: Bool = true, using generator: inout some RandomNumberGenerator) -> String {
        let count = min(max(count, unit.range.lowerBound), unit.range.upperBound)
        switch unit {
        case .words:
            let start = startsWithLorem ? Array(opening.prefix(count)) : []
            return capitalized(words(count, start: start, using: &generator).joined(separator: " "))
        case .sentences:
            return sentences(count, startsWithLorem: startsWithLorem, using: &generator)
        case .paragraphs:
            return (0..<count).map { index in
                sentences(generator.number(in: 3...6), startsWithLorem: startsWithLorem && index == 0, using: &generator)
            }.joined(separator: "\n\n")
        }
    }

    private static func sentences(_ count: Int, startsWithLorem: Bool, using generator: inout some RandomNumberGenerator) -> String {
        (0..<count).map { index in
            if index == 0, startsWithLorem { return "Lorem ipsum dolor sit amet, consectetur adipiscing elit." }
            let length = generator.number(in: 6...14)
            var sentence = words(length, start: [], using: &generator)
            if length >= 9 { sentence[generator.number(in: 3...5)] += "," }
            return capitalized(sentence.joined(separator: " ")) + "."
        }.joined(separator: " ")
    }

    private static func words(_ count: Int, start: [String], using generator: inout some RandomNumberGenerator) -> [String] {
        var words = start
        while words.count < count {
            let word = generator.pick(vocabulary)
            if word != words.last { words.append(word) }
        }
        return words
    }

    private static func capitalized(_ text: String) -> String { text.prefix(1).uppercased() + text.dropFirst() }

    private static let vocabulary = """
        lorem ipsum dolor sit amet consectetur adipiscing elit sed do eiusmod tempor incididunt ut labore et dolore magna aliqua \
        enim ad minim veniam quis nostrud exercitation ullamco laboris nisi aliquip ex ea commodo consequat duis aute irure in \
        reprehenderit voluptate velit esse cillum eu fugiat nulla pariatur excepteur sint occaecat cupidatat non proident sunt \
        culpa qui officia deserunt mollit anim id est laborum at vero eos accusamus iusto odio dignissimos ducimus blanditiis \
        praesentium voluptatum deleniti atque corrupti quos dolores quas molestias excepturi
        """.split(separator: " ").map(String.init)
}
