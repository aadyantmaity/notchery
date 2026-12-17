import Foundation

/// Holds all tools and ranks them for searches and suggestions.
public struct ToolRegistry: Sendable {
    /// The app does not suggest a match below this score.
    public static let suggestionThreshold = 0.5

    public let tools: [Tool]

    /// If an id is already in use, this ignores the later tool.
    public init(tools: [Tool]) {
        var seen = Set<String>()
        self.tools = tools.filter { seen.insert($0.id).inserted }
    }

    public func tool(id: String) -> Tool? { tools.first { $0.id == id } }

    public func tools(in category: ToolCategory) -> [Tool] { tools.filter { $0.category == category } }

    public func suggestions(for input: ToolInput, limit: Int = 4) -> [Tool] {
        guard !input.isEmpty else { return [] }
        return ranked(limit: limit) { tool in
            let score = tool.match(input)
            return score >= Self.suggestionThreshold ? score : 0
        }
    }

    public func search(_ query: String, limit: Int = 12) -> [Tool] {
        let words = Self.words(query)
        guard !words.isEmpty else { return [] }
        return ranked(limit: limit) { Self.searchScore(words: words, tool: $0) }
    }

    private func ranked(limit: Int, score: (Tool) -> Double) -> [Tool] {
        tools.enumerated()
            .map { (tool: $0.element, order: $0.offset, score: score($0.element)) }
            .filter { $0.score > 0 }
            .sorted { ($0.score, $1.order) > ($1.score, $0.order) }
            .prefix(limit)
            .map(\.tool)
    }

    /// Each word of the search must match. The word with the lowest score sets the result.
    static func searchScore(words: [String], tool: Tool) -> Double {
        let name = Self.words(tool.name)
        let keywords = tool.keywords.flatMap(Self.words)
        let joinedName = name.joined()
        var total = 0.0
        for word in words {
            let score: Double
            if name.contains(word) { score = 1 }
            else if name.first?.hasPrefix(word) == true { score = 0.9 }
            else if name.contains(where: { $0.hasPrefix(word) }) { score = 0.8 }
            else if keywords.contains(word) { score = 0.7 }
            else if keywords.contains(where: { $0.hasPrefix(word) }) { score = 0.6 }
            else if joinedName.contains(word) { score = 0.4 }
            else { return 0 }
            total += score
        }
        return total / Double(words.count)
    }

    static func words(_ text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .split { !$0.isLetter && !$0.isNumber }
            .map(String.init)
    }
}
