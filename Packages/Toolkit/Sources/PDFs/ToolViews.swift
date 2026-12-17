import Core
import SwiftUI

struct SplitView: View {
    let offered: Int
    @ViewState private var file: PDFFile?
    @ViewState private var mode = SplitPlan.Mode.keep
    @ViewState private var text = ""
    @ViewState private var job = FileJob()

    init(input: [URL]) {
        offered = input.count(where: Suggestion.isPDF)
        _file = ViewState(initialValue: PDFFile.first(of: input))
    }

    var body: some View {
        OneFileTool(title: "Split PDF", file: $file, offered: offered, job: job, jobTitle: "Splitting") {
            SegmentedChoice("What to do with the pages", selection: $mode, options: [
                (.keep, "Keep"), (.remove, "Remove"), (.separate, "One per range"),
            ])
        } content: { file, info in
            PagePicker(file: file, pageCount: info.pageCount, text: $text, joinsRanges: mode != .separate)
        } footer: { file, info in
            let plan = Result { try outputs(info) }
            switch plan {
            case .success(let outputs): StatusLine(Self.summary(outputs))
            case .failure(let problem): StatusLine(problem.localizedDescription, text.isEmpty ? .plain : .failed)
            }
            Button("Split") { run(file, info) }
                .buttonStyle(.notchPrimary)
                .disabled(job.isRunning || (try? plan.get()) == nil)
        }
        .onChange(of: file?.id) { text = "" }
    }

    private func plan(_ info: PDFInfo) throws -> SplitPlan {
        SplitPlan(mode: mode, ranges: try PageRanges.parse(text, pageCount: info.pageCount))
    }

    private func outputs(_ info: PDFInfo) throws -> [SplitPlan.Output] { try plan(info).outputs(pageCount: info.pageCount) }

    static func summary(_ outputs: [SplitPlan.Output]) -> String {
        outputs.count == 1 ? "Makes a file with \(counted(outputs[0].pages.count, "page"))" : "Makes \(counted(outputs.count, "file"))"
    }

    private func run(_ file: PDFFile, _ info: PDFInfo) {
        guard let plan = try? plan(info) else { return }
        let input = file.input
        job.run { try await PDFJobs.split(input, plan: plan, context: $0) }
    }
}

struct RotateView: View {
    let offered: Int
    @ViewState private var file: PDFFile?
    @ViewState private var degrees = 90
    @ViewState private var isAll = true
    @ViewState private var text = ""
    @ViewState private var job = FileJob()

    init(input: [URL]) {
        offered = input.count(where: Suggestion.isPDF)
        _file = ViewState(initialValue: PDFFile.first(of: input))
    }

    var body: some View {
        OneFileTool(title: "Rotate PDF", file: $file, offered: offered, job: job, jobTitle: "Rotating") {
            SegmentedChoice("Direction", selection: $degrees, options: [(-90, "Left"), (90, "Right"), (180, "180°")])
        } content: { file, info in
            let ranges = Result { try PageRanges.parse(text, pageCount: info.pageCount) }
            let turns = { (page: Int) in isAll || PageRanges.contains((try? ranges.get()) ?? [], page) }
            SegmentedChoice("Pages", selection: $isAll, options: [(true, "All pages"), (false, "Chosen pages")])
            // A click on a page is also a choice. Thus it changes the setting to selected pages.
            PagePicker(
                file: file, pageCount: info.pageCount, text: Binding { text } set: { text = $0; isAll = false }, showsField: !isAll,
                turn: { turns($0) ? Double(degrees) : 0 }, isSelected: turns)
        } footer: { file, info in
            let problem = isAll ? nil : Self.problem(text, info)
            StatusLine(problem ?? "Adds to any rotation a page already has", problem != nil && !text.isEmpty ? .failed : .plain)
            Button("Rotate") { run(file, info) }.buttonStyle(.notchPrimary).disabled(job.isRunning || problem != nil)
        }
        .onChange(of: file?.id) { text = ""; isAll = true }
    }

    private static func problem(_ text: String, _ info: PDFInfo) -> String? {
        do { _ = try PageRanges.parse(text, pageCount: info.pageCount); return nil } catch { return error.localizedDescription }
    }

    private func run(_ file: PDFFile, _ info: PDFInfo) {
        let pages = isAll ? nil : try? PageRanges.parse(text, pageCount: info.pageCount)
        guard isAll || pages != nil else { return }
        let input = file.input, degrees = degrees
        job.run { [try await PDFJobs.rotate(input, pages: pages, by: degrees, context: $0)] }
    }
}

struct PageNumbersView: View {
    static let starts = 0...99_999
    let offered: Int
    @ViewState private var file: PDFFile?
    @ViewState private var numbering = PageNumbering()
    @ViewState private var job = FileJob()

    init(input: [URL]) {
        offered = input.count(where: Suggestion.isPDF)
        _file = ViewState(initialValue: PDFFile.first(of: input))
    }

    var body: some View {
        OneFileTool(title: "Add page numbers", file: $file, offered: offered, job: job, jobTitle: "Adding page numbers") {
            EmptyView()
        } content: { _, _ in
            HStack(spacing: 8) {
                SegmentedChoice("Edge", selection: $numbering.edge, options: [(.top, "Top"), (.bottom, "Bottom")])
                SegmentedChoice("Side", selection: $numbering.side, options: [(.left, "Left"), (.center, "Center"), (.right, "Right")])
            }
            HStack(spacing: 8) {
                let start = Binding { numbering.start } set: { numbering.start = min(max($0, Self.starts.lowerBound), Self.starts.upperBound) }
                Text("First page is").font(Style.caption).foregroundStyle(Style.textSecondary).accessibilityHidden(true)
                TextField("Number of the first page", value: start, format: .number.grouping(.never))
                    .textFieldStyle(.plain)
                    .font(Style.code)
                    .multilineTextAlignment(.trailing)
                    .foregroundStyle(Style.textPrimary)
                    .padding(.horizontal, 8)
                    .frame(width: 60, height: 24)
                    .fieldBox()
                Stepper("Number of the first page", value: start, in: Self.starts).labelsHidden()
                Checkbox("Skip the first page", isOn: $numbering.skipsFirst)
            }
            .padding(.leading, 6)
        } footer: { file, info in
            StatusLine(Self.summary(numbering, pageCount: info.pageCount))
            Button("Add numbers") { run(file) }
                .buttonStyle(.notchPrimary)
                .disabled(job.isRunning || numbering.skipsFirst && info.pageCount == 1)
        }
    }

    static func summary(_ numbering: PageNumbering, pageCount: Int) -> String {
        guard numbering.skipsFirst else {
            return pageCount == 1 ? "Adds the number \(numbering.start)" : "Numbers run from \(numbering.start) to \(numbering.start + pageCount - 1)"
        }
        return pageCount == 1 ? "There is only one page, and it is skipped" : "Page 1 stays blank, and page 2 gets \(numbering.start + 1)"
    }

    private func run(_ file: PDFFile) {
        let input = file.input, numbering = numbering
        job.run { [try await PDFJobs.addPageNumbers(input, numbering, context: $0)] }
    }
}

struct CompressView: View {
    let offered: Int
    @ViewState private var file: PDFFile?
    @ViewState private var level = CompressionLevel.balanced
    @ViewState private var result: CompressionResult?
    @ViewState private var job = FileJob()

    init(input: [URL]) {
        offered = input.count(where: Suggestion.isPDF)
        _file = ViewState(initialValue: PDFFile.first(of: input))
    }

    var body: some View {
        OneFileTool(title: "Compress PDF", file: $file, offered: offered, job: job, jobTitle: "Compressing") {
            SegmentedChoice("How small", selection: $level, options: [(.balanced, "Balanced"), (.smallest, "Smallest")])
        } content: { _, _ in
            StatusLine(level == .balanced
                ? "Pictures stay sharp enough to print. Text is not changed."
                : "Pictures are made for reading on a screen. Text is not changed.")
        } footer: { file, _ in
            if case .finished = job.state, let result {
                StatusLine(Self.summary(result), result.file == nil ? .plain : .done)
            } else {
                Spacer(minLength: 0)
            }
            Button("Compress") { run(file) }.buttonStyle(.notchPrimary).disabled(job.isRunning)
        }
        .onChange(of: file?.id) { result = nil }
    }

    static func summary(_ result: CompressionResult) -> String {
        guard result.file != nil else {
            return "It would not get noticeably smaller than \(sizeText(result.before)), so nothing was saved and the original is still the best copy"
        }
        let saved = Double(result.before - result.after) / Double(max(result.before, 1))
        return "From \(sizeText(result.before)) to \(sizeText(result.after)), \(saved.formatted(.percent.precision(.fractionLength(0)))) smaller"
    }

    private func run(_ file: PDFFile) {
        let input = file.input, level = level
        result = nil
        job.run { context in
            let made = try await PDFJobs.compress(input, level: level, context: context)
            await MainActor.run { result = made }
            return made.file.map { [$0] } ?? []
        }
    }
}
