import AppKit
import Core
import Foundation
import Testing
@testable import Encoders

@Test func thereAreFiveToolsWithUniqueIDsAndRealSymbols() {
    let tools = EncodersModule.tools
    #expect(tools.map(\.id) == ["qr-code", "password-generator", "random-string", "lorem-ipsum", "fake-data"])
    #expect(tools.allSatisfy { $0.category == .everyday })
    for tool in tools { #expect(NSImage(systemSymbolName: tool.symbol, accessibilityDescription: nil) != nil, "\(tool.symbol)") }
}

@Test func onlyALinkSuggestsTheQRCode() {
    func suggested(_ text: String) -> [String] { EncodersModule.tools.filter { $0.match(.text(text)) >= 0.5 }.map(\.id) }
    for link in ["https://example.com/about", " http://example.com\n"] { #expect(suggested(link) == ["qr-code"], "\(link)") }
    for text in ["hello world", "password", "42", "example.com", "ftp://example.com/file", "https://", "see https://example.com", "#123"] {
        #expect(suggested(text) == [], "\(text)")
    }
}

@Test func filesAndNothingAreIgnored() {
    for tool in EncodersModule.tools {
        for input in [ToolInput.none, .text(" \n "), .files([URL(filePath: "/tmp/a.txt")])] { #expect(tool.match(input) == 0) }
    }
}

@Test(arguments: ["a", "The quick brown fox. ", "\n"]) func hugeClipboardsAreQuick(piece: String) {
    let native = String(repeating: piece, count: 10_000_000 / piece.utf8.count)
    // The clipboard supplies bridged strings, which are slower to read.
    for text in [native, NSMutableString(string: native) as String] {
        let time = ContinuousClock().measure { for tool in EncodersModule.tools { _ = tool.match(.text(text)) } }
        #expect(time < .seconds(2), "\(piece): \(time)")
    }
}
