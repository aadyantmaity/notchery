import Core
import SwiftUI

struct JSONFormatView: View {
    @ViewState var text: String
    @ViewState private var mode = JSONFormat.Mode.pretty

    var body: some View {
        ConvertTool(title: "JSON formatter", text: $text, mode: mode, convert: { JSONFormat.result($0, mode: $1) }) {
            SegmentedChoice("Layout", selection: $mode, options: [(.pretty, "Pretty"), (.minify, "Minify")])
        }
    }
}

struct JSONToCSVView: View {
    @ViewState var text: String

    var body: some View {
        ConvertTool(title: "JSON to CSV", text: $text, mode: 0, convert: { text, _ in JSONToCSV.result(text) }) { EmptyView() }
    }
}

struct YAMLToJSONView: View {
    @ViewState var text: String

    var body: some View {
        // Aliases can make short YAML slow to process.
        ConvertTool(title: "YAML to JSON", text: $text, mode: 0, alwaysInBackground: true, convert: { text, _ in YAMLToJSON.result(text) }) {
            EmptyView()
        }
    }
}

struct SQLFormatView: View {
    @ViewState var text: String
    @ViewState private var keywords = SQLFormat.Keywords.upper

    var body: some View {
        ConvertTool(title: "SQL formatter", text: $text, mode: keywords, convert: { SQLFormat.result($0, keywords: $1) }) {
            SegmentedChoice("Keywords", selection: $keywords, options: [(.upper, "UPPER"), (.keep, "Keep case")])
        }
    }
}

// MARK: Diff

struct DiffView: View {
    private struct Texts: Equatable { let old: String; let new: String }
    private enum Layout: Hashable { case inline, sideBySide }

    @ViewState var old: String
    @ViewState private var new = ""
    @ViewState private var layout = Layout.inline
    @ViewState private var isEditing = true
    @ViewState private var latest = LatestResult<DiffLayout>()

    var body: some View {
        ToolPage("Diff viewer") {
            if isEditing {
                VStack(alignment: .leading, spacing: 4) {
                    heading("Before")
                    TextBox("Before", text: $old, maxLines: 4)
                    heading("After").padding(.top, 4)
                    TextBox("After", text: $new, maxLines: 4)
                }
            } else if let result = latest.value, !result.output.rows.isEmpty {
                DiffRows(result: result, isSideBySide: layout == .sideBySide)
            }
        } controls: {
            if !isEditing {
                if latest.isWorking { Spinner(isSmall: true) }
                SegmentedChoice("Layout", selection: $layout, options: [(.inline, "Inline"), (.sideBySide, "Side by side")])
            }
        } footer: {
            if isEditing {
                StatusLine(old.isEmpty && new.isEmpty ? "Paste the two texts to compare" : "")
                Button("Compare", action: compare)
                    .buttonStyle(.notchPrimary)
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(old.isEmpty && new.isEmpty)
            } else {
                StatusLine(latest.value?.output.note ?? "Comparing")
                Button("Edit texts") { isEditing = true }.buttonStyle(.notchSecondary)
            }
        }
    }

    private func heading(_ text: String) -> some View {
        Text(text).font(Style.captionStrong).foregroundStyle(Style.textSecondary).padding(.leading, 6).accessibilityHidden(true)
    }

    private func compare() {
        isEditing = false
        let (old, new) = (old, new)
        latest.update(immediately: old.utf8.count + new.utf8.count <= TextLimit.immediate) {
            DiffLayout(Diff.compare(old, new))
        }
    }
}

/// A comparison with the rows for the two layouts.
struct DiffLayout: Sendable {
    let output: Diff.Output
    let inline: [Diff.InlineRow]
    init(_ output: Diff.Output) {
        self.output = output
        // Two equal texts do not need a list.
        inline = Diff.inline(output.rows)
    }
}

private struct DiffRows: View {
    let result: DiffLayout
    let isSideBySide: Bool

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if isSideBySide {
                    ForEach(result.output.rows.indices, id: \.self) { sides(result.output.rows[$0]) }
                } else {
                    ForEach(result.inline.indices, id: \.self) { index in
                        let row = result.inline[index]
                        if row.kind == .skipped { skipped(row.line.number) } else { cell(row.line, row.kind) }
                    }
                }
            }
        }
        .frame(height: min(CGFloat(max(isSideBySide ? result.output.rows.count * 2 : result.inline.count, 3)) * 18, 198))
        .padding(.vertical, 8)
        .fieldBox()
        .clipShape(.rect(cornerRadius: 12))
        .accessibilityLabel("Differences")
    }

    /// Each side has 184 points, or approximately 24 characters. Thus the lines wrap and have no numbers.
    @ViewBuilder private func sides(_ row: Diff.Row) -> some View {
        switch row {
        case .skipped(let count): skipped(count)
        case .same(let old, let new): pair(old, new, .same, .same)
        case .changed(let old, let new): pair(old, new, .removed, .added)
        }
    }

    private func pair(_ old: Diff.Line?, _ new: Diff.Line?, _ oldKind: Diff.InlineRow.Kind, _ newKind: Diff.InlineRow.Kind) -> some View {
        HStack(alignment: .top, spacing: 0) {
            side(old, oldKind)
            Rectangle().fill(Style.separator).frame(width: 1)
            side(new, newKind)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func side(_ line: Diff.Line?, _ kind: Diff.InlineRow.Kind) -> some View {
        Group {
            if let line { text(line, kind) } else { Text(" ").font(Style.code) }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(line == nil ? .clear : background(kind))
        .accessibilityLabel(line.map { label($0, kind) } ?? "Nothing on this side")
    }

    private func cell(_ line: Diff.Line, _ kind: Diff.InlineRow.Kind) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Text(verbatim: "\(line.number)").foregroundStyle(Style.textSecondary).frame(minWidth: 24, alignment: .trailing)
            Text(kind == .removed ? "−" : kind == .added ? "+" : " ").foregroundStyle(color(kind))
            text(line, kind).frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(Style.code)
        .padding(.horizontal, 8)
        .padding(.vertical, 2)
        .background(background(kind))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label(line, kind))
    }

    private func skipped(_ count: Int) -> some View {
        Text(counted(count, "unchanged line"))
            .font(Style.caption).foregroundStyle(Style.textSecondary)
            .frame(maxWidth: .infinity).padding(.vertical, 4)
    }

    private func text(_ line: Diff.Line, _ kind: Diff.InlineRow.Kind) -> some View {
        var styled = AttributedString()
        for piece in line.pieces {
            var part = AttributedString(piece.text)
            if piece.isChanged {
                part.backgroundColor = color(kind).opacity(0.4)
                part.underlineStyle = .single
            }
            styled += part
        }
        if styled.characters.isEmpty { styled = AttributedString(" ") }
        return Text(styled).font(Style.code).foregroundStyle(Style.textPrimary).textSelection(.enabled)
    }

    private func label(_ line: Diff.Line, _ kind: Diff.InlineRow.Kind) -> String {
        let text = line.pieces.map(\.text).joined()
        let name = kind == .removed ? "Removed" : kind == .added ? "Added" : "Unchanged"
        return "\(name), line \(line.number): \(text.isEmpty ? "empty" : text)"
    }

    private func color(_ kind: Diff.InlineRow.Kind) -> Color {
        switch kind {
        case .removed: Style.textFailed
        case .added: Style.textDone
        case .same, .skipped: Style.textSecondary
        }
    }

    private func background(_ kind: Diff.InlineRow.Kind) -> Color {
        kind == .same || kind == .skipped ? .clear : color(kind).opacity(0.14)
    }
}

// MARK: Regex

struct RegexView: View {
    private static let runner = RegexRunner()
    private static let flagNames: [(flag: RegexSearch.Flags, title: String, label: String)] = [
        (.ignoreCase, "Ignore case", "Ignore case"),
        (.lineAnchors, "^ $ per line", "Caret and dollar match at every line"),
        (.dotMatchesLineBreaks, ". matches breaks", "Dot matches line breaks"),
    ]

    /// The text of the search. Thus an old result never shows for new text.
    private struct Answer { let request: RegexSearch.Request; let outcome: RegexSearch.Outcome; let lines: [[RegexSearch.Piece]] }

    @ViewState var text: String
    @ViewState private var pattern = ""
    @ViewState private var flags: RegexSearch.Flags = []
    @ViewState private var isEditingText = false
    @ViewState private var answer: Answer?
    @FocusState private var isPatternFocused: Bool

    private var request: RegexSearch.Request { .init(pattern: pattern, flags: flags, text: text) }
    private var showsEditor: Bool { isEditingText || text.isEmpty }

    var body: some View {
        ToolPage("Regex tester") {
            VStack(alignment: .leading, spacing: 8) {
                TextField("Pattern, such as (\\w+)@(\\w+)", text: $pattern)
                    .textFieldStyle(.plain)
                    .font(Style.code)
                    .foregroundStyle(Style.textPrimary)
                    .focused($isPatternFocused)
                    .padding(.horizontal, 12)
                    .frame(height: 32)
                    .fieldBox()
                    .accessibilityLabel("Pattern")
                HStack(spacing: 6) {
                    ForEach(Self.flagNames, id: \.title) { name in flagButton(name.flag, name.title, name.label) }
                }
                if showsEditor {
                    TextBox("Text to search", text: $text, maxLines: 6)
                } else {
                    highlights
                    if let found, !found.matches.isEmpty, found.matches.contains(where: { !$0.groups.isEmpty || $0.text.isEmpty }) { groups(found) }
                }
            }
        } footer: {
            status
            if showsEditor {
                Button("Show matches") { isEditingText = false }.buttonStyle(.notchPrimary).disabled(text.isEmpty)
            } else {
                Button("Edit text") { isEditingText = true }.buttonStyle(.notchSecondary)
            }
        }
        .onAppear { isPatternFocused = true }
        // When the user types in an empty box, the view must not change to the matches after one letter.
        .onChange(of: text.isEmpty, initial: true) { _, isEmpty in if isEmpty { isEditingText = true } }
        .onDisappear { Self.runner.stop() }
        .task(id: request) { await search(request) }
    }

    private func search(_ request: RegexSearch.Request) async {
        guard !request.pattern.isEmpty, !request.text.isEmpty else { answer = nil; return }
        // Waits until the user stops typing.
        try? await Task.sleep(for: .milliseconds(120))
        guard !Task.isCancelled else { return }
        let outcome = await Self.runner.run(request)
        var lines: [[RegexSearch.Piece]] = []
        if case .found(let found) = outcome { lines = RegexSearch.highlighted(found) }
        guard !Task.isCancelled else { return }
        answer = Answer(request: request, outcome: outcome, lines: lines)
    }

    private var found: RegexSearch.Found? {
        guard let answer, answer.request.text == text, case .found(let found) = answer.outcome else { return nil }
        return found
    }

    @ViewBuilder private var status: some View {
        if pattern.isEmpty || text.isEmpty {
            StatusLine("Uses Swift regex, as in Swift code")
        } else if let answer, answer.request == request {
            switch answer.outcome {
            case .found(let found):
                let cut = found.isCut ? " in the first \(RegexSearch.maximumText.formatted()) characters" : ""
                let shown = found.count > found.matches.count ? ". The first \(found.matches.count) are marked" : ""
                StatusLine((found.count == 0 ? "No matches" : counted(found.count, "match", "matches")) + cut + shown + " · Swift regex", found.count > 0 ? .done : .plain)
            case .invalid(let message): StatusLine(message, .failed)
            case .tooSlow: StatusLine("This pattern takes too long on this text, so it was stopped. Nested repeats such as (a+)+ are the usual cause.", .failed)
            case .busy: StatusLine("Earlier patterns are still running. Wait a moment, or quit and reopen the app.", .failed)
            case .replaced: StatusLine("Searching")
            }
        } else {
            StatusLine("Searching")
        }
    }

    private func flagButton(_ flag: RegexSearch.Flags, _ title: String, _ label: String) -> some View {
        let isOn = flags.contains(flag)
        return Button { flags.formSymmetricDifference(flag) } label: {
            Text(title)
                .font(Style.button)
                .foregroundStyle(Style.textPrimary)
                .padding(.horizontal, 10)
                .frame(height: 24)
                .background(isOn ? Style.fillSelected : Style.fillControl, in: .capsule)
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(isOn ? [.isToggle, .isSelected] : .isToggle)
    }

    private var highlights: some View {
        let lines = found == nil ? plainLines : answer?.lines ?? []
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(lines.indices, id: \.self) { index in
                    Text(styled(lines[index])).font(Style.code).foregroundStyle(Style.textPrimary).textSelection(.enabled)
                        .padding(.vertical, 1.5)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.horizontal, 12)
        }
        .frame(height: CGFloat(min(max(lines.reduce(0) { $0 + 1 + $1.reduce(0) { $0 + $1.text.utf16.count } / 50 }, 2), 7)) * 17)
        .padding(.vertical, 8)
        .fieldBox()
        .accessibilityLabel("Text with matches marked")
    }

    private var plainLines: [[RegexSearch.Piece]] {
        RegexSearch.highlighted(.init(matches: [], count: 0, text: String(decoding: text.utf8.prefix(10_000), as: UTF8.self), isCut: false))
    }

    private func styled(_ line: [RegexSearch.Piece]) -> AttributedString {
        var styled = AttributedString()
        for piece in line {
            var part = AttributedString(piece.text)
            if let shade = piece.shade { part.backgroundColor = Style.textAccent.opacity(shade == 0 ? 0.45 : 0.25) }
            styled += part
        }
        return styled.characters.isEmpty ? AttributedString(" ") : styled
    }

    private static let maximumListed = 30

    private func groups(_ found: RegexSearch.Found) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(found.matches.prefix(Self.maximumListed).indices, id: \.self) { index in
                let match = found.matches[index]
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(index + 1). \(match.text.isEmpty ? "Empty match" : String(match.text.prefix(200)))")
                        .foregroundStyle(Style.textPrimary).lineLimit(1)
                    ForEach(match.groups.indices, id: \.self) { number in
                        let group = match.groups[number]
                        Text("\(group.name): \(group.text.map { $0.isEmpty ? "empty" : String($0.prefix(200)) } ?? "no match")")
                            .foregroundStyle(Style.textSecondary).lineLimit(1).padding(.leading, 18)
                    }
                }
                .font(Style.code)
            }
            if found.matches.count > Self.maximumListed {
                Text("Groups are listed for the first \(Self.maximumListed) matches").font(Style.caption).foregroundStyle(Style.textSecondary)
            }
        }
        .padding(.horizontal, 6)
        .textSelection(.enabled)
    }
}
