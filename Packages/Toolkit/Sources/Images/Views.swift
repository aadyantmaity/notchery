import Core
import SwiftUI

struct ConvertView: View {
    let files: [URL]
    @ViewState var batch = ImageBatch()
    @ViewState private var format = ImageFormat.jpg
    @ViewState private var removesLocation = false

    var body: some View {
        BatchPage("Image converter", button: "Convert", files: files, batch: batch,
                  recipe: ImageRecipe(action: .convert(format), removesLocation: removesLocation),
                  removesLocation: $removesLocation, note: Self.note(format, hasAnimation: batch.hasAnimation)) {
            EmptyView()
        } controls: {
            Self.choice($format)
        }
    }

    static func choice(_ format: Binding<ImageFormat>) -> some View {
        SegmentedChoice("New format", selection: format, options: ImageFormat.allCases.map { ($0, $0.name) })
    }

    nonisolated static func note(_ format: ImageFormat, hasAnimation: Bool) -> String? {
        let notes = [format == .jpg ? "JPG has no transparency, so clear areas become white." : nil,
                     hasAnimation ? "Animations keep only their first frame." : nil].compactMap(\.self)
        return notes.isEmpty ? nil : notes.joined(separator: " ")
    }
}

struct CompressView: View {
    let files: [URL]
    @ViewState var batch = ImageBatch()
    @ViewState private var level = CompressionLevel.balanced
    @ViewState private var removesLocation = false

    var body: some View {
        BatchPage("Compress", button: "Compress", files: files, batch: batch,
                  recipe: ImageRecipe(action: .compress(level), removesLocation: removesLocation),
                  removesLocation: $removesLocation,
                  note: "PNG keeps full quality. GIF and TIFF become PNG." + (batch.hasAnimation ? " Animations are left alone." : "")) {
            EmptyView()
        } controls: {
            Self.choice($level)
        }
    }

    static func choice(_ level: Binding<CompressionLevel>) -> some View {
        SegmentedChoice("Quality", selection: level, options: CompressionLevel.allCases.map { ($0, $0.rawValue) })
    }
}

struct ResizeView: View {
    enum Mode: String, CaseIterable { case same = "Same", longestSide = "Longest side", percent = "Percent", exact = "Exact" }

    let files: [URL]
    @ViewState var batch = ImageBatch()
    @ViewState var mode = Mode.longestSide
    @ViewState private var longestSide = 2048
    @ViewState private var percent = 50
    @ViewState private var width = 1920
    @ViewState private var height = 1080
    @ViewState var shape = Resizing.Shape.original
    @ViewState private var anchor = Resizing.Anchor.center
    @ViewState private var removesLocation = false

    private var resizing: Resizing {
        let size: Resizing.Size = switch mode {
        case .same: .same
        case .longestSide: .longestSide(longestSide)
        case .percent: .percent(percent)
        case .exact: .exact(PixelSize(width: width, height: height))
        }
        // Do not include settings that are not applicable. If not, a change to them would start the same work again.
        return Resizing(size: size, shape: mode == .exact ? .original : shape, anchor: isCropping ? anchor : .center)
    }

    private var isCropping: Bool { mode == .exact || shape != .original }

    var body: some View {
        BatchPage("Resize images", button: "Resize", files: files, batch: batch,
                  recipe: ImageRecipe(action: .resize(resizing), removesLocation: removesLocation),
                  removesLocation: $removesLocation, note: Self.note(mode, shape, hasAnimation: batch.hasAnimation)) {
            OptionRow("Size") {
                SegmentedChoice("Size", selection: $mode, options: Mode.allCases.map { ($0, $0.rawValue) })
            }
            if mode != .exact {
                OptionRow("Crop") {
                    SegmentedChoice("Crop", selection: $shape, options: Resizing.Shape.allCases.map { ($0, $0.rawValue) })
                }
            }
            if isCropping {
                OptionRow("Keep") {
                    SegmentedChoice("Part to keep", selection: $anchor,
                                    options: [(.start, "Top or left"), (.center, "Center"), (.end, "Bottom or right")])
                }
            }
        } controls: {
            fields
        }
    }

    @ViewBuilder var fields: some View {
        switch mode {
        case .same: EmptyView()
        case .longestSide:
            NumberField("Longest side in pixels", value: $longestSide, range: 1...30_000)
            UnitText("pixels")
        case .percent:
            NumberField("Percent of the original size", value: $percent, range: 1...400)
            UnitText("%")
        case .exact:
            NumberField("Width in pixels", value: $width, range: 1...30_000)
            UnitText("×")
            NumberField("Height in pixels", value: $height, range: 1...30_000)
            UnitText("pixels")
        }
    }

    nonisolated static func note(_ mode: Mode, _ shape: Resizing.Shape, hasAnimation: Bool) -> String? {
        var notes: [String] = []
        switch mode {
        case .longestSide: notes.append("Smaller images are never enlarged.")
        case .exact: notes.append("Images are cut to fit, never stretched.")
        case .same, .percent: break
        }
        if mode != .exact, shape.ratio.map({ $0 != 1 }) == true { notes.append("The shape turns for tall images.") }
        notes.append("GIF, TIFF and SVG become PNG.")
        if hasAnimation { notes.append("Animations keep only their first frame.") }
        return notes.joined(separator: " ")
    }
}

// MARK: Shared

/// The page of the three tools. It has options, an area for images, a row for each image, and one button.
private struct BatchPage<Options: View, Controls: View>: View {
    private let title: String
    private let button: String
    private let files: [URL]
    private let batch: ImageBatch
    private let recipe: ImageRecipe
    @Binding private var removesLocation: Bool
    private let note: String?
    private let options: Options
    private let controls: Controls

    init(_ title: String, button: String, files: [URL], batch: ImageBatch, recipe: ImageRecipe, removesLocation: Binding<Bool>,
         note: String?,
         @ViewBuilder options: () -> Options, @ViewBuilder controls: () -> Controls) {
        self.title = title
        self.button = button
        self.files = files
        self.batch = batch
        self.recipe = recipe
        _removesLocation = removesLocation
        self.note = note
        self.options = options()
        self.controls = controls()
    }

    var body: some View {
        ToolPage(title) {
            options
            FileDropArea(batch.items.isEmpty ? "Drop images here" : "Drop more images here",
                         pasteTypes: [.image], current: batch.items.map(\.file)) { batch.add($0) }
            // The button is above the rows. Thus the user can always use it when there are many rows.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) {
                    locationToggle
                    Spacer(minLength: 0)
                    buttons
                }
                VStack(alignment: .leading, spacing: 6) {
                    locationToggle
                    HStack(spacing: 6) {
                        Spacer(minLength: 0)
                        buttons
                    }
                }
            }
            .padding(.leading, 6)
            if !batch.items.isEmpty {
                SaveRow(Binding { batch.folderOnce } set: { batch.folderOnce = $0 }, usual: SaveRow.place(of: batch.items.map(\.file)))
                // Only the visible rows exist. Thus a list of 1,000 images is also fast.
                LazyVStack(spacing: 2) {
                    ForEach(batch.items) { ImageRow(item: $0, batch: batch) }
                }
            }
        } controls: {
            controls
        } footer: {
            if let note { StatusLine(note) }
        }
        .onAppear { batch.load(files) }
    }

    private var locationToggle: some View {
        Toggle("Remove location", isOn: $removesLocation)
            .toggleStyle(.checkbox).font(Style.caption).foregroundStyle(Style.textPrimary).fixedSize()
            .help("Leaves out GPS, place names and other location data")
    }

    @ViewBuilder private var buttons: some View {
        let pending = batch.pending(recipe).count
        if batch.isRunning {
            Button("Cancel all") { batch.cancelAll() }.buttonStyle(.notchSecondary)
        } else if !batch.items.isEmpty {
            Button("Clear") { batch.clear() }.buttonStyle(.notchSecondary)
        }
        if pending > 0 || !batch.isRunning {
            Button(Self.buttonTitle(button, count: pending)) { batch.start(recipe) }
                .buttonStyle(.notchPrimary)
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(pending == 0)
        }
    }

    static func buttonTitle(_ verb: String, count: Int) -> String {
        count == 0 ? verb : "\(verb) \(count.formatted()) image\(count == 1 ? "" : "s")"
    }
}

private struct ImageRow: View {
    let item: ImageItem
    let batch: ImageBatch

    var body: some View {
        let line = item.line
        FileRow(name: line.name, detail: line.detail, state: line.state, actionTitle: line.action.rawValue) {
            item.act(line.action, in: batch)
        }
        .help(line.detail)
    }
}

private struct OptionRow<Content: View>: View {
    private let label: String
    private let content: Content

    init(_ label: String, @ViewBuilder content: () -> Content) {
        self.label = label
        self.content = content()
    }

    var body: some View {
        HStack(spacing: 8) {
            Text(label).font(Style.caption).foregroundStyle(Style.textSecondary).frame(width: 34, alignment: .leading)
                .accessibilityHidden(true)
            content
        }
        .padding(.leading, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct UnitText: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(text).font(Style.caption).foregroundStyle(Style.textSecondary).accessibilityHidden(true) }
}

/// A full number that the user types. It stays in `range`.
private struct NumberField: View {
    private let label: String
    @Binding private var value: Int
    private let range: ClosedRange<Int>

    init(_ label: String, value: Binding<Int>, range: ClosedRange<Int>) {
        self.label = label
        _value = value
        self.range = range
    }

    var body: some View {
        TextField(label, value: Binding { value } set: { value = min(max($0, range.lowerBound), range.upperBound) },
                  format: .number.grouping(.never))
            .textFieldStyle(.plain)
            .font(Style.code)
            .multilineTextAlignment(.trailing)
            .foregroundStyle(Style.textPrimary)
            .padding(.horizontal, 8)
            .frame(width: 56, height: 24)
            .fieldBox()
    }
}
