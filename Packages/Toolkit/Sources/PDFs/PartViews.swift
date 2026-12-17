import Core
import SwiftUI

/// The frame of each tool for one PDF. `content` and the button show when the tool can use the file.
struct OneFileTool<Controls: View, Content: View, Footer: View>: View {
    let title: String
    @Binding var file: PDFFile?
    /// The number of PDFs in the input. The tool uses only the first.
    let offered: Int
    let job: FileJob
    let jobTitle: String
    @ViewBuilder let controls: Controls
    @ViewBuilder let content: (PDFFile, PDFInfo) -> Content
    @ViewBuilder let footer: (PDFFile, PDFInfo) -> Footer

    var body: some View {
        ToolPage(title) {
            if let file {
                FileRow(name: file.name, detail: file.detail, state: file.rowState, actionTitle: "Change") {
                    job.reset()
                    self.file = nil
                }
                if offered > 1 { StatusLine("This works on one file at a time, so only the first of \(offered) is used") }
                if case .locked = file.state { PasswordField(file: file) }
                if let info = file.info {
                    content(file, info)
                    if let warning = PDFFile.warning([info]) { StatusLine(warning) }
                }
                if file.info != nil { SaveRow(job, originals: [file.url]).disabled(job.isRunning) }
                // An empty list means that the tool shows the result in its own way.
                if job.state != .finished([]) { FileJobStatus(job, title: jobTitle) }
            } else {
                FileDropArea("Drop a PDF here", types: [.pdf], allowsMultiple: false) { urls in
                    if let url = urls.first { file = PDFFile(url) }
                }
            }
        } controls: {
            controls
        } footer: {
            if let file, let info = file.info { footer(file, info) }
        }
    }
}

extension PDFFile {
    static func first(of input: [URL]) -> PDFFile? { input.first(where: Suggestion.isPDF).map(PDFFile.init) }
}

/// Asks for the password of a file. The user cannot copy from a secure field. Thus the clipboard history never gets
/// the password.
struct PasswordField: View {
    let file: PDFFile
    @ViewState private var password = ""

    var body: some View {
        HStack(spacing: 6) {
            SecureField("Password for \(file.name)", text: $password, prompt: Text("Password").foregroundStyle(Style.textSecondary))
                .textFieldStyle(.plain)
                .font(Style.code)
                .foregroundStyle(Style.textPrimary)
                .padding(.horizontal, 12)
                .frame(height: 30)
                .fieldBox()
                .onSubmit(unlock)
            Button("Unlock", action: unlock).buttonStyle(.notchSecondary).disabled(password.isEmpty)
        }
        StatusLine("Used only to open the file, and never saved")
    }

    private func unlock() {
        guard !password.isEmpty else { return }
        file.unlock(password)
        password = ""
    }
}

/// Page ranges to type and pages to click. The two controls change the same text.
struct PagePicker: View {
    let file: PDFFile
    let pageCount: Int
    @Binding var text: String
    /// Off when each range becomes a file. Thus a click does not join the ranges.
    var joinsRanges = true
    var showsField = true
    /// The rotation of a page in the preview, in degrees.
    var turn: (_ page: Int) -> Double = { _ in 0 }
    var isSelected: ((_ page: Int) -> Bool)?
    @ViewState private var images: PageImages?
    @ViewState private var scrollBarHeight: CGFloat = 0
    nonisolated private static let stripHeight = PageThumbnail.height + 12

    private var ranges: [ClosedRange<Int>] { (try? PageRanges.parse(text, pageCount: pageCount)) ?? [] }

    var body: some View {
        let ranges = ranges
        if showsField {
            TextField("Pages", text: $text, prompt: Text("Such as 1-3, 5, 8-").foregroundStyle(Style.textSecondary))
                .textFieldStyle(.plain)
                .autocorrectionDisabled()
                .font(Style.code)
                .foregroundStyle(Style.textPrimary)
                .padding(.horizontal, 12)
                .frame(height: 30)
                .fieldBox()
        }
        ScrollView(.horizontal) {
            LazyHStack(spacing: 6) {
                ForEach(1...pageCount, id: \.self) { page in
                    PageThumbnail(
                        page: page, images: images, isSelected: isSelected?(page) ?? PageRanges.contains(ranges, page), turn: turn(page)
                    ) {
                        text = PageRanges.text(PageRanges.toggling(page, in: ranges, joining: joinsRanges))
                    }
                }
            }
            .padding(6)
            .frame(maxHeight: .infinity)
            // A scroll bar that always shows uses height of the pages. The system setting does not always tell if
            // there is a scroll bar.
            .onGeometryChange(for: CGFloat.self) { Self.stripHeight - $0.size.height } action: { missing in
                if missing > 0 { scrollBarHeight += missing }
            }
        }
        .frame(height: Self.stripHeight + scrollBarHeight)
        .fieldBox()
        .accessibilityLabel("Pages to choose")
        .onAppear { if images == nil { images = PageImages(file.input) } }
    }
}

private struct PageThumbnail: View {
    nonisolated static let size: CGFloat = 60
    nonisolated static let height: CGFloat = size + 18

    let page: Int
    let images: PageImages?
    let isSelected: Bool
    let turn: Double
    let action: () -> Void
    @ViewState private var picture: CGImage?
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            VStack(spacing: 2) {
                Group {
                    if let picture {
                        Image(decorative: picture, scale: 1).resizable().scaledToFit()
                    } else {
                        RoundedRectangle(cornerRadius: 2).fill(Style.fillControl).aspectRatio(0.7, contentMode: .fit)
                    }
                }
                .padding(5)
                .frame(width: Self.size, height: Self.size)
                .rotationEffect(.degrees(turn))
                .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: turn)
                .background(isSelected ? Style.fillSelected : .clear, in: .rect(cornerRadius: 8))
                .overlay { if isSelected { RoundedRectangle(cornerRadius: 8).strokeBorder(Style.textAccent) } }
                Text(String(page)).font(Style.caption).foregroundStyle(isSelected ? Style.textPrimary : Style.textSecondary)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Page \(page)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .task(id: images == nil) {
            guard picture == nil, let images else { return }
            let side = Self.size * displayScale
            picture = await images.image(page: page, fitting: CGSize(width: side, height: side))
        }
    }
}
