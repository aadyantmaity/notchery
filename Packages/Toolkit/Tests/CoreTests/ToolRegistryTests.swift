import SwiftUI
import Testing
@testable import Core

private func tool(_ id: String, _ name: String, keywords: [String] = [], score: Double = 0) -> Tool {
    Tool(id: id, name: name, summary: "", symbol: "star", category: .everyday, keywords: keywords,
         match: { _ in score }, makeView: { _ in AnyView(EmptyView()) })
}

@Test func suggestionsAreRankedAndFiltered() {
    let registry = ToolRegistry(tools: [tool("a", "A", score: 0.6), tool("b", "B", score: 1), tool("c", "C", score: 0.4)])
    #expect(registry.suggestions(for: .text("x")).map(\.id) == ["b", "a"])
    #expect(registry.suggestions(for: .text("x"), limit: 1).map(\.id) == ["b"])
    #expect(registry.suggestions(for: .text(" \n")).isEmpty)
    #expect(registry.suggestions(for: .none).isEmpty)
}

@Test func tiesKeepRegistrationOrder() {
    let registry = ToolRegistry(tools: [tool("z", "Z", score: 0.7), tool("a", "A", score: 0.7)])
    #expect(registry.suggestions(for: .text("x")).map(\.id) == ["z", "a"])
}

@Test func searchFindsNamesAndKeywords() {
    let registry = ToolRegistry(tools: [
        tool("json", "JSON Formatter", keywords: ["pretty", "minify"]), tool("csv", "JSON to CSV"), tool("qr", "QR Code"),
    ])
    #expect(registry.search("json").map(\.id) == ["json", "csv"])
    #expect(registry.search("form js").map(\.id) == ["json"])
    #expect(registry.search("MINI").map(\.id) == ["json"])
    #expect(registry.search("qrcode").map(\.id) == ["qr"])
    #expect(registry.search("zebra").isEmpty)
    #expect(registry.search("  ").isEmpty)
}

@Test func duplicateIDsAreDropped() {
    #expect(ToolRegistry(tools: [tool("a", "First"), tool("a", "Second")]).tools.map(\.name) == ["First"])
}

@Test func sampleToolIsSuggestedAndFound() {
    let registry = ToolRegistry(tools: SampleModule.tools)
    #expect(registry.suggestions(for: .text("hello")).map(\.id) == [SampleModule.toolID])
    #expect(registry.suggestions(for: .text("123")).isEmpty)
    #expect(registry.search("upper").map(\.id) == [SampleModule.toolID])
    #expect(SampleModule.Style.upper.apply(to: "straße") == "STRASSE")
}
