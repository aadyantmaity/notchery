import Core
import Foundation
import SwiftUI

public enum PDFsModule: ToolModule {
    public static var tools: [Tool] {
        [
            Tool(
                id: "pdf-merge", name: "Merge PDF", summary: "Combine files", inputLabel: "PDFs",
                symbol: "doc.on.doc", category: .pdfs,
                keywords: ["join", "combine", "append", "files", "pages", "reorder"],
                match: { Suggestion.score($0, one: 0.55, several: 0.95) },
                makeView: { AnyView(MergeView(input: $0.files)) }
            ),
            Tool(
                id: "pdf-compress", name: "Compress PDF", summary: "Make the file smaller", inputLabel: "PDF",
                symbol: "arrow.down.right.and.arrow.up.left", category: .pdfs,
                keywords: ["reduce", "shrink", "size", "smaller", "optimize", "email"],
                match: { Suggestion.score($0, one: 0.95, several: 0.7) },
                makeView: { AnyView(CompressView(input: $0.files)) }
            ),
            Tool(
                id: "pdf-split", name: "Split PDF", summary: "Keep the pages you need", inputLabel: "PDF",
                symbol: "scissors", category: .pdfs,
                keywords: ["extract", "remove", "delete", "separate", "pages", "range"],
                match: { Suggestion.score($0, one: 0.92, several: 0.65) },
                makeView: { AnyView(SplitView(input: $0.files)) }
            ),
            Tool(
                id: "pdf-rotate", name: "Rotate PDF", summary: "Turn pages", inputLabel: "PDF",
                symbol: "rotate.right", category: .pdfs,
                keywords: ["turn", "sideways", "upside down", "landscape", "portrait", "pages"],
                match: { Suggestion.score($0, one: 0.85, several: 0.6) },
                makeView: { AnyView(RotateView(input: $0.files)) }
            ),
            Tool(
                id: "pdf-page-numbers", name: "Add page numbers", summary: "Choose where they go", inputLabel: "PDF",
                symbol: "number", category: .pdfs,
                keywords: ["pdf", "numbering", "footer", "header", "paginate", "stamp"],
                match: { Suggestion.score($0, one: 0.8, several: 0.55) },
                makeView: { AnyView(PageNumbersView(input: $0.files)) }
            ),
        ]
    }
}

enum Suggestion {
    /// This uses only names. It runs each time the panel opens, thus it must not read the files.
    static func score(_ input: ToolInput, one: Double, several: Double) -> Double {
        let files = input.files
        let count = files.count { isPDF($0) }
        guard count > 0 else { return 0 }
        // If there are also other files, the user probably wants a different tool.
        return (count == 1 ? one : several) * (count == files.count ? 1 : 0.6)
    }

    static func isPDF(_ url: URL) -> Bool { url.isFileURL && url.pathExtension.lowercased() == "pdf" }
}
