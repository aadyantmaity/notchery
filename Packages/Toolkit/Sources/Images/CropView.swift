import Core
import ImageIO
import SwiftUI

/// A small upright version of an image for the screen.
struct CropPreview: Sendable {
    var image: CGImage
    var info: ImageInfo

    @concurrent static func load(_ file: URL) async throws -> CropPreview {
        let info = try ImageInfo.read(file)
        let side = min(1_200, info.size.longest)
        if info.kind == .svg {
            let svg = try SVGFile(file)
            return CropPreview(image: try svg.draw(svg.size(longestSide: Double(side))), info: info)
        }
        guard let source = CGImageSourceCreateWithURL(file as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let image = CGImageSourceCreateThumbnailAtIndex(source, info.index, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: side,
                  kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceShouldCacheImmediately: true,
              ] as CFDictionary) else { throw Problem.damaged }
        return CropPreview(image: image, info: info)
    }
}

/// Cuts one image. The user drags the edges and corners of a box on the picture.
struct CropView: View {
    let offered: Int
    @ViewState private var file: URL?
    @ViewState private var preview: CropPreview?
    @ViewState private var box: CropBox?
    @ViewState private var shape = Resizing.Shape.original
    @ViewState private var problem: String?
    @ViewState private var outcome: ImageOutcome?
    @ViewState private var job = FileJob()

    init(files: [URL]) {
        offered = files.count
        _file = ViewState(initialValue: files.first)
    }

    var body: some View {
        ToolPage("Crop image") {
            if let file {
                if let preview, box != nil {
                    CropCanvas(image: preview.image, box: Binding { box ?? CropBox(image: preview.info.size) } set: { change($0) })
                        .disabled(job.isRunning)
                } else if let problem {
                    ErrorRow(problem)
                } else {
                    StatusLine("Reading \(file.lastPathComponent)")
                }
                if offered > 1 { StatusLine("This works on one image at a time, so only the first of \(offered) is used") }
                if preview != nil { SaveRow(job, originals: [file]).disabled(job.isRunning) }
                if job.state != .finished([]) { FileJobStatus(job, title: "Cropping") }
            } else {
                FileDropArea("Drop an image here", pasteTypes: [.image], allowsMultiple: false) { file = $0.first }
            }
        } controls: {
            if box != nil {
                SegmentedChoice("Shape", selection: Binding { shape } set: { setShape($0) },
                                options: Resizing.Shape.allCases.map { ($0, $0 == .original ? "Free" : $0.rawValue) })
                    .disabled(job.isRunning)
            }
        } footer: {
            footer
        }
        .task(id: file) { await load() }
    }

    @ViewBuilder private var footer: some View {
        if file == nil {
            StatusLine("Drag the edges to choose the part to keep")
        } else {
            StatusLine(note)
            Button("Change image") { file = nil }.buttonStyle(.notchSecondary).disabled(job.isRunning)
            if let box {
                Button("Reset", action: reset).buttonStyle(.notchSecondary).disabled(box.isWhole || job.isRunning)
                Button("Crop", action: crop).buttonStyle(.notchPrimary).disabled(box.isWhole || job.isRunning)
                    .keyboardShortcut(.return, modifiers: .command)
            }
        }
    }

    private var note: String {
        if case .finished = job.state, let outcome {
            if case .kept(let reason) = outcome.result { return reason }
            if !outcome.notes.isEmpty { return outcome.notes.joined(separator: ". ") }
        }
        guard let box else { return "" }
        return PixelSize(width: Int(box.pixels.width), height: Int(box.pixels.height)).text
    }

    private func load() async {
        (preview, box, problem, outcome, shape) = (nil, nil, nil, nil, .original)
        job.reset()
        guard let file else { return }
        do {
            let loaded = try await CropPreview.load(file)
            guard !Task.isCancelled else { return }
            preview = loaded
            box = CropBox(image: loaded.info.size)
        } catch {
            if !Task.isCancelled { problem = error.localizedDescription }
        }
    }

    /// The last result is not for the new box.
    private func change(_ new: CropBox) {
        box = new
        if !job.isRunning, job.state != .idle { job.reset(); outcome = nil }
    }

    private func setShape(_ new: Resizing.Shape) {
        guard var box else { return }
        shape = new
        box.setShape(new)
        change(box)
    }

    private func reset() {
        guard var box else { return }
        shape = .original
        box.reset()
        change(box)
    }

    private func crop() {
        guard let file, let box else { return }
        let recipe = ImageRecipe(action: .crop(box.pixels))
        outcome = nil
        job.run { context in
            let made = try await ImageWork.run(file, recipe, context)
            await MainActor.run { outcome = made }
            return made.file.map { [$0] } ?? []
        }
    }
}

/// The picture with the box on it.
struct CropCanvas: View {
    static let height: CGFloat = 280
    /// The space around the picture. The user can thus also hold an edge that is at the side of the picture.
    private static let border: CGFloat = 8
    private static let touch: CGFloat = 26

    let image: CGImage
    @Binding var box: CropBox
    @Environment(ToolkitContext.self) private var context
    @ViewState private var start: CGRect?

    var body: some View {
        GeometryReader { area in
            let scale = min((area.size.width - 2 * Self.border) / box.image.width, (area.size.height - 2 * Self.border) / box.image.height)
            let size = CGSize(width: box.image.width * scale, height: box.image.height * scale)
            ZStack(alignment: .topLeading) {
                Image(decorative: image, scale: 1).resizable().interpolation(.high).frame(width: size.width, height: size.height)
                let frame = CGRect(x: box.rect.minX * scale, y: box.rect.minY * scale, width: box.rect.width * scale, height: box.rect.height * scale)
                Path { path in
                    path.addRect(CGRect(origin: .zero, size: size))
                    path.addRect(frame)
                }
                .fill(.black.opacity(start == nil ? 0.6 : 0.45), style: FillStyle(eoFill: true))
                .allowsHitTesting(false)
                Color.clear.contentShape(.rect)
                    .frame(width: frame.width, height: frame.height)
                    .pointerStyle(start == nil ? .grabIdle : .grabActive)
                    .gesture(drag { $0.move(from: $1, by: scaled($2, scale)) })
                    .offset(x: frame.minX, y: frame.minY)
                    .accessibilityHidden(true)
                CropFrame(isActive: start != nil).frame(width: frame.width, height: frame.height).offset(x: frame.minX, y: frame.minY)
                    .allowsHitTesting(false).accessibilityHidden(true)
                ForEach(CropBox.Edges.all, id: \.self) { handle($0, frame, scale) }
            }
            .frame(width: size.width, height: size.height)
            .position(x: area.size.width / 2, y: area.size.height / 2)
        }
        .frame(height: Self.height)
        .background(Style.fillField, in: .rect(cornerRadius: 12))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Picture")
        .onDisappear { if start != nil { end() } }
    }

    private func scaled(_ drag: CGSize, _ scale: CGFloat) -> CGSize { CGSize(width: drag.width / scale, height: drag.height / scale) }

    /// An area that is larger than the visible line.
    private func handle(_ edges: CropBox.Edges, _ frame: CGRect, _ scale: CGFloat) -> some View {
        let touch = Self.touch
        let width = edges.isCorner || edges.isHorizontal ? touch : max(frame.width - touch, 8)
        let height = edges.isCorner || !edges.isHorizontal ? touch : max(frame.height - touch, 8)
        let x = edges.contains(.left) ? frame.minX : edges.contains(.right) ? frame.maxX : frame.midX
        let y = edges.contains(.top) ? frame.minY : edges.contains(.bottom) ? frame.maxY : frame.midY
        let minimum = 32 / scale
        return Color.clear.contentShape(.rect)
            .frame(width: width, height: height)
            .pointerStyle(.frameResize(position: Self.position(edges)))
            .gesture(drag { $0.resize(from: $1, edges, by: scaled($2, scale), minimum: minimum) })
            .offset(x: x - width / 2, y: y - height / 2)
            .accessibilityHidden(edges.isCorner)
            .accessibilityElement()
            .accessibilityLabel(Self.name(edges))
            .accessibilityValue("\(Int(box.pixels.width)) by \(Int(box.pixels.height)) pixels")
            .accessibilityAdjustableAction { direction in
                let step = max(box.image.width, box.image.height) / 50 * (direction == .increment ? 1 : -1)
                let outward = edges.contains(.left) || edges.contains(.top) ? -step : step
                box.resize(from: box.rect, edges, by: CGSize(width: outward, height: outward), minimum: minimum)
            }
    }

    private func drag(_ change: @escaping (inout CropBox, CGRect, CGSize) -> Void) -> some Gesture {
        DragGesture(minimumDistance: 1, coordinateSpace: .global)
            .onChanged { value in
                if start == nil {
                    start = box.rect
                    context.notch.hold(NotchStore.drag)
                }
                var new = box
                change(&new, start ?? box.rect, value.translation)
                if new != box { box = new }
            }
            .onEnded { _ in end() }
    }

    private func end() {
        start = nil
        context.notch.release(NotchStore.drag)
    }

    private static func name(_ edges: CropBox.Edges) -> String {
        switch edges {
        case .left: "Left edge"
        case .right: "Right edge"
        case .top: "Top edge"
        default: "Bottom edge"
        }
    }

    private static func position(_ edges: CropBox.Edges) -> FrameResizePosition {
        switch edges {
        case .left: .leading
        case .right: .trailing
        case .top: .top
        case .bottom: .bottom
        case [.left, .top]: .topLeading
        case [.right, .top]: .topTrailing
        case [.left, .bottom]: .bottomLeading
        default: .bottomTrailing
        }
    }
}

/// A thin line, thick corners and edges to hold, and lines at each third during a drag.
private struct CropFrame: View {
    let isActive: Bool

    var body: some View {
        Canvas { canvas, size in
            let inset: CGFloat = 6
            let frame = CGRect(x: inset, y: inset, width: size.width - 2 * inset, height: size.height - 2 * inset)
            if isActive {
                var thirds = Path()
                for part in [1.0 / 3, 2.0 / 3] {
                    thirds.move(to: CGPoint(x: frame.minX + frame.width * part, y: frame.minY))
                    thirds.addLine(to: CGPoint(x: frame.minX + frame.width * part, y: frame.maxY))
                    thirds.move(to: CGPoint(x: frame.minX, y: frame.minY + frame.height * part))
                    thirds.addLine(to: CGPoint(x: frame.maxX, y: frame.minY + frame.height * part))
                }
                canvas.stroke(thirds, with: .color(.white.opacity(0.5)), lineWidth: 0.5)
            }
            canvas.stroke(Path(frame), with: .color(.white.opacity(0.85)), lineWidth: 1)
            let long = min(18, frame.width / 3, frame.height / 3), outer = frame.insetBy(dx: -1.5, dy: -1.5)
            var marks = Path()
            for (x, dx) in [(outer.minX, long), (outer.maxX, -long)] {
                for (y, dy) in [(outer.minY, long), (outer.maxY, -long)] {
                    marks.move(to: CGPoint(x: x, y: y + dy))
                    marks.addLine(to: CGPoint(x: x, y: y))
                    marks.addLine(to: CGPoint(x: x + dx, y: y))
                }
                marks.move(to: CGPoint(x: x, y: outer.midY - long / 2))
                marks.addLine(to: CGPoint(x: x, y: outer.midY + long / 2))
            }
            for y in [outer.minY, outer.maxY] {
                marks.move(to: CGPoint(x: outer.midX - long / 2, y: y))
                marks.addLine(to: CGPoint(x: outer.midX + long / 2, y: y))
            }
            canvas.stroke(marks, with: .color(.white), style: StrokeStyle(lineWidth: 3, lineJoin: .miter))
        }
        .padding(-6)
    }
}
