import Core
import SwiftUI

struct WordCountView: View {
    @ViewState var text: String
    /// The last complete count. Nil until the first count is complete.
    @ViewState private var count: WordCount?
    @ViewState private var isCounting = false

    var body: some View {
        ToolPage("Word counter") {
            TextBox("Text", text: $text, monospaced: false, maxLines: 6)
            if let count {
                VStack(spacing: 2) {
                    FactRow(label: "Words", value: Number(count.words).text())
                    FactRow(label: "Characters", value: "\(Number(count.characters).text()), or \(Number(count.charactersWithoutSpaces).text()) without spaces")
                    FactRow(label: "Lines", value: Number(count.lines).text())
                    FactRow(label: "Reading time", value: count.readingTime)
                }
                .opacity(isCounting ? 0.5 : 1)
            }
        } footer: {
            if isCounting {
                Spinner(isSmall: true)
                StatusLine("Counting")
            } else {
                StatusLine(text.isEmpty ? "Type or paste text" : "Reading time is for 238 words a minute")
                if let count { CopyButton(text: Self.summary(count)) }
            }
        }
        .task(id: text) {
            // The count of shorter texts is too quick for the user to see.
            isCounting = text.utf8.count > 200_000
            // When the text changes, the app cancels this task and the next task continues.
            guard let new = await WordCount.count(text) else { return }
            count = new
            isCounting = false
        }
    }

    nonisolated static func summary(_ count: WordCount) -> String {
        "\(counted(count.words, "word")), \(counted(count.characters, "character")), \(counted(count.lines, "line")), \(count.readingTime) to read"
    }
}
