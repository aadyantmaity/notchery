import SwiftUI

/// A small example tool. Only the tests use it.
public enum SampleModule: ToolModule {
    public static let toolID = "sample-change-case"

    public static var tools: [Tool] {
        [
            Tool(
                id: toolID, name: "Change case", summary: "UPPER, lower or Title", inputLabel: "Text", symbol: "textformat", category: .everyday,
                keywords: ["uppercase", "lowercase", "capitalize", "title", "text", "sample"],
                match: { input in
                    guard let text = input.text, text.contains(where: \.isLetter) else { return 0 }
                    return 0.5
                },
                makeView: { AnyView(ChangeCaseView(text: $0.text ?? "")) }
            )
        ]
    }

    enum Style: String, CaseIterable, Identifiable {
        case upper = "UPPER", lower = "lower", title = "Title"
        var id: Self { self }

        func apply(to text: String) -> String {
            switch self {
            case .upper: text.uppercased()
            case .lower: text.lowercased()
            case .title: text.capitalized
            }
        }
    }
}

private struct ChangeCaseView: View {
    @ViewState var text: String
    @ViewState private var style = SampleModule.Style.upper

    private var result: TextToolResult {
        let words = text.split(whereSeparator: \.isWhitespace).count
        return .success(style.apply(to: text), note: words == 1 ? "1 word" : "\(words) words")
    }

    var body: some View {
        TextTool("Change case", input: $text, result: result, monospaced: false) {
            SegmentedChoice("Style", selection: $style, options: SampleModule.Style.allCases.map { ($0, $0.rawValue) })
        }
    }
}
