import Core
import Foundation
import ImageIO
import Synchronization
import UniformTypeIdentifiers

enum CompressionLevel: String, CaseIterable, Sendable {
    case smaller = "Smaller", balanced = "Balanced", better = "Better"

    var quality: Double {
        switch self {
        case .smaller: 0.45
        case .balanced: 0.65
        case .better: 0.8
        }
    }
}

/// The work to do on a batch of images.
struct ImageRecipe: Equatable, Sendable {
    enum Action: Equatable, Sendable {
        case convert(ImageFormat)
        case compress(CompressionLevel)
        case resize(Resizing)
        /// The part to keep, in pixels from the top left corner of the upright image.
        case crop(CGRect)
    }
    var action: Action
    var removesLocation = false
}

/// The result for one image.
struct ImageOutcome: Equatable, Sendable {
    enum Result: Equatable, Sendable {
        case saved(URL, size: Int)
        /// There is no new file. This is the reason.
        case kept(String)
    }
    var result: Result
    var originalSize: Int
    /// Data that the work changed or removed.
    var notes: [String] = []

    var file: URL? { if case .saved(let url, _) = result { url } else { nil } }
}

enum ImageWork {
    /// All tools together process one large image, or two usual images, at a time.
    static let gate = Gate(places: 2)
    static let largeImage = 200 << 20

    static func run(_ file: URL, _ recipe: ImageRecipe, _ context: FileJobContext, gate: Gate = gate) async throws -> ImageOutcome {
        let places = try ImageInfo.read(file).memory > largeImage ? 2 : 1
        try await gate.enter(places)
        defer { gate.leave(places) }
        try context.checkCancelled()
        // The file can change during the wait.
        let info = try ImageInfo.read(file)
        context.report(0.05)

        switch recipe.action {
        case .convert(let format):
            let mustRemove = recipe.removesLocation && info.hasLocation
            if info.kind.format == format, !mustRemove {
                return ImageOutcome(result: .kept("Already \(format.name), so no new file was made."), originalSize: info.fileSize)
            }
            return try await save(file, info, recipe, plan: DrawingPlan(whole: info.size), as: format, suffix: "",
                                  quality: format.defaultQuality, context)
        case .compress(let level):
            if info.kind == .svg { throw Problem("An SVG has no pixels to compress. Convert it to PNG or WebP.") }
            if info.isAnimated {
                return ImageOutcome(result: .kept("Animated. Left alone, because only one frame would be kept."), originalSize: info.fileSize)
            }
            return try await save(file, info, recipe, plan: DrawingPlan(whole: info.size), as: info.kind.format ?? .png,
                                  suffix: "compressed", quality: level.quality, mustShrink: true, context)
        case .crop(let wanted):
            var plan = DrawingPlan(whole: info.size)
            plan.crop = wanted.integral.intersection(plan.crop)
            // The file can change after the user selected the part.
            guard !plan.crop.isEmpty else { throw Problem("This part is not in the image. Choose it again.") }
            plan.output = PixelSize(width: Int(plan.crop.width), height: Int(plan.crop.height))
            guard plan.crops(info.size) else {
                return ImageOutcome(result: .kept("This is the whole image. No new file was made."), originalSize: info.fileSize)
            }
            let format = info.kind.format ?? .png
            return try await save(file, info, recipe, plan: plan, as: format, suffix: "cropped", quality: format.defaultQuality, context)
        case .resize(let resizing):
            var info = info
            if info.kind == .svg, let size = vectorSize(try SVGFile(file), for: resizing) { info.storedSize = size }
            let plan = DrawingPlan(resizing, source: info.size)
            if info.kind != .svg, !plan.changes(info.size), !(recipe.removesLocation && info.hasLocation) {
                let reason = if case .longestSide = resizing.size { "Already small enough" } else { "Already this size" }
                return ImageOutcome(result: .kept("\(reason): \(info.size.text). No new file was made."), originalSize: info.fileSize)
            }
            guard ImageInfo.memory(plan.output, bitsPerComponent: info.bitsPerComponent) <= ImageInfo.memoryLimit else {
                throw Problem("The new size, \(plan.output.text), is too large.")
            }
            let isCrop = plan.output.width == Int(plan.crop.width) && plan.output.height == Int(plan.crop.height) && plan.crops(info.size)
            let format = info.kind.format ?? .png
            return try await save(file, info, recipe, plan: plan, as: format, suffix: isCrop ? "cropped" : "resized",
                                  quality: format.defaultQuality, context)
        }
    }

    /// A drawing has no fixed size. Thus the app draws it at the final size and does not enlarge it.
    private static func vectorSize(_ svg: SVGFile, for resizing: Resizing) -> PixelSize? {
        let usual = svg.defaultSize
        let wanted: Int
        switch resizing.size {
        case .same, .percent: return nil
        case .longestSide(let side): wanted = side
        case .exact(let size): wanted = size.longest
        }
        let plan = DrawingPlan(resizing, source: usual)
        let scale = Double(wanted) / max(plan.crop.width, plan.crop.height)
        let size = svg.size(longestSide: Double(usual.longest) * max(scale, 1))
        return ImageInfo.memory(size, bitsPerComponent: 8) <= ImageInfo.memoryLimit ? size : nil
    }

    private struct NotSmaller: Error {}

    private static func save(
        _ file: URL, _ info: ImageInfo, _ recipe: ImageRecipe, plan: DrawingPlan, as format: ImageFormat, suffix: String,
        quality: Double, mustShrink: Bool = false, _ context: FileJobContext
    ) async throws -> ImageOutcome {
        if let limit = format.longestSide, plan.output.longest > limit {
            throw Problem("\(format.name) allows at most \(limit.formatted()) pixels per side. Resize it first.")
        }
        var outcome = ImageOutcome(result: .kept(""), originalSize: info.fileSize)
        var size = 0
        do {
            let url = try await context.write(nextTo: file, suffix: suffix, extension: format.rawValue) { temporary in
                outcome.notes = try autoreleasepool {
                    try make(file, info, recipe, plan: plan, as: format, quality: quality, context, at: temporary)
                }
                size = try FileManager.default.attributesOfItem(atPath: temporary.path)[.size] as? Int ?? 0
                if mustShrink, size >= info.fileSize { throw NotSmaller() }
            }
            context.report(1)
            outcome.result = .saved(url, size: size)
            return outcome
        } catch is NotSmaller {
            var reason = "The result was not smaller, so the original was kept"
            if recipe.removesLocation, info.hasLocation { reason += ", with its location" }
            if format == .png { reason += ". WebP may be smaller" }
            return ImageOutcome(result: .kept(reason + "."), originalSize: info.fileSize)
        }
    }

    /// Writes the new image to `target`. Returns the information for the user.
    private static func make(
        _ file: URL, _ info: ImageInfo, _ recipe: ImageRecipe, plan: DrawingPlan, as format: ImageFormat, quality: Double,
        _ context: FileJobContext, at target: URL
    ) throws -> [String] {
        let decoded = try decode(file, info, longestSide: plan.decodedSide(of: info.size))
        try context.checkCancelled()
        context.report(0.4)

        var notes: [String] = []
        if info.kind != .svg, info.kind.format != format, recipe.action.keepsFormat { notes.append("Saved as \(format.name)") }
        if info.kind == .svg { notes.append("Drawn at \(plan.output.text)") }
        if info.hasMissingLinks { notes.append("Linked pictures were not loaded") }
        if info.frames > 1 {
            notes.append(info.isAnimated ? "First frame only" : info.kind == .raster(.tiff) ? "First page only" : "Main picture only")
        }
        if format == .jpg, ImageDrawing.hasTransparentPixels(decoded.image) { notes.append("Transparent areas are now white") }
        if decoded.hasGainMap || decoded.image.isHDR { notes.append("HDR brightness was not kept") }
        if recipe.removesLocation, info.hasLocation { notes.append("Location removed") }

        var image = decoded.image
        let isAsStored = info.orientation == .up && plan == DrawingPlan(whole: PixelSize(width: image.width, height: image.height))
        // Always do this for JPG. If ImageIO gets an image directly from a HEIC, it removes unknown XMP.
        // ImageIO writes gray with transparency as an empty HEIC.
        let isGrayWithAlpha = format == .heic && image.hasAlpha && image.colorSpace?.model == .monochrome
        if !isAsStored || isGrayWithAlpha || image.isHDR || image.bitsPerComponent > 16 || format == .jpg {
            image = try ImageDrawing.draw(image, orientation: info.orientation, plan: plan, source: info.size, for: format)
        }
        try context.checkCancelled()
        context.report(0.6)

        let metadata = ImageMetadata.prepared(decoded.metadata, removingLocation: recipe.removesLocation)
        switch format {
        case .webp:
            try WebPWriter.encode(image, quality: quality, metadata: metadata) {
                context.report(0.6 + 0.35 * $0)
                return !Task.isCancelled
            }.write(to: target)
        case .png where recipe.action.isCompress: try writeSmallestPNG(image, metadata, context, to: target)
        case .jpg, .png, .heic:
            try encode(image, as: format, quality: quality, metadata: metadata).write(to: target)
        }
        context.report(0.95)
        return notes
    }

    // MARK: Reading

    private struct Decoded {
        var image: CGImage
        var metadata: CGImageMetadata?
        var hasGainMap = false
    }

    private static func decode(_ file: URL, _ info: ImageInfo, longestSide: Int?) throws -> Decoded {
        guard case .raster(let type) = info.kind else {
            let size = longestSide.map { side in
                let scale = Double(side) / Double(info.size.longest)
                return PixelSize(width: max(Int((Double(info.size.width) * scale).rounded()), 1),
                                 height: max(Int((Double(info.size.height) * scale).rounded()), 1))
            }
            return Decoded(image: try SVGFile(file).draw(size ?? info.size))
        }
        let data = try Data(contentsOf: file, options: .mappedIfSafe)
        guard !CompletenessCheck.isCutShort(data, type: type) else { throw Problem.damaged }
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else {
            throw Problem.damaged
        }
        // Use a separate source. After ImageIO makes a smaller version of a WebP, it loses the EXIF and XMP.
        let metadata = CGImageSourceCreateWithData(data as CFData, nil).flatMap { CGImageSourceCopyMetadataAtIndex($0, info.index, nil) }
        let image = if type == .webP, info.frames > 1 {
            // This does not decode pixels. The code uses only the color profile.
            CGImageSourceCreateImageAtIndex(source, info.index, nil)?.colorSpace.flatMap { WebPReader.firstFrame(data, space: $0) }
        } else if let longestSide {
            CGImageSourceCreateThumbnailAtIndex(source, info.index, [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: longestSide,
                kCGImageSourceCreateThumbnailWithTransform: false, kCGImageSourceShouldCacheImmediately: true,
            ] as CFDictionary)
        } else {
            CGImageSourceCreateImageAtIndex(source, info.index, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
        }
        // The status of the source is not useful here. It changes with the earlier reads and not only with the file.
        guard let image else { throw Problem.damaged }
        let gainMaps = [kCGImageAuxiliaryDataTypeHDRGainMap, kCGImageAuxiliaryDataTypeISOGainMap]
        return Decoded(image: image, metadata: metadata,
                       hasGainMap: gainMaps.contains { CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, info.index, $0) != nil })
    }

    // MARK: Writing

    static func encode(
        _ image: CGImage, as format: ImageFormat, quality: Double, metadata: CGImageMetadata, pngFilter: Int32? = nil
    ) throws -> Data {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, format.type.identifier as CFString, 1, nil) else { throw failure(format) }
        try finish(destination, image, as: format, quality: quality, metadata: metadata, pngFilter: pngFilter)
        return data as Data
    }

    private static func failure(_ format: ImageFormat) -> Problem { Problem("This image could not be saved as \(format.name).") }

    private static func finish(
        _ destination: CGImageDestination, _ image: CGImage, as format: ImageFormat, quality: Double, metadata: CGImageMetadata,
        pngFilter: Int32? = nil
    ) throws {
        var options: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality]
        if let pngFilter { options[kCGImagePropertyPNGDictionary] = [kCGImagePropertyPNGCompressionFilter: pngFilter] }
        CGImageDestinationAddImageAndMetadata(destination, image, metadata, options as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw failure(format) }
    }

    /// PNG never loses quality. Thus only the method to pack the rows can make the file smaller. No method is always
    /// the best, thus this tries all of them at the same time. Files use much less memory than data.
    private static func writeSmallestPNG(_ image: CGImage, _ metadata: CGImageMetadata, _ context: FileJobContext, to target: URL) throws {
        let filters = [nil, IMAGEIO_PNG_FILTER_NONE, IMAGEIO_PNG_FILTER_SUB, IMAGEIO_PNG_FILTER_UP, IMAGEIO_PNG_FILTER_PAETH]
        let files = filters.indices.map { target.deletingLastPathComponent().appending(path: "try \($0).png") }
        defer { files.forEach { try? FileManager.default.removeItem(at: $0) } }
        let problem = Mutex<(any Error)?>(nil)
        // No code changes the metadata, thus all threads can read it.
        nonisolated(unsafe) let metadata = metadata
        DispatchQueue.concurrentPerform(iterations: filters.count) { index in
            autoreleasepool {
                do {
                    guard let destination = CGImageDestinationCreateWithURL(files[index] as CFURL, ImageFormat.png.type.identifier as CFString, 1, nil)
                    else { throw failure(.png) }
                    try finish(destination, image, as: .png, quality: 1, metadata: metadata, pngFilter: filters[index])
                } catch { problem.withLock { $0 = $0 ?? error } }
            }
        }
        try context.checkCancelled()
        if let problem = problem.withLock({ $0 }) { throw problem }
        func size(_ file: URL) -> Int { (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int) ?? .max }
        guard let smallest = files.min(by: { size($0) < size($1) }) else { throw failure(.png) }
        try FileManager.default.moveItem(at: smallest, to: target)
    }
}

extension ImageRecipe.Action {
    var isCompress: Bool { if case .compress = self { true } else { false } }
    /// Tells if the user wants the same file type as the original.
    var keepsFormat: Bool { if case .convert = self { false } else { true } }
}

/// Lets a limited quantity of work run at the same time, in sequence.
final class Gate: Sendable {
    private struct Waiting {
        let id: Int
        let places: Int
        let continuation: CheckedContinuation<Void, any Error>
    }
    private struct State {
        var free: Int
        var nextID = 0
        var queue: [Waiting] = []
    }
    private let places: Int
    private let state: Mutex<State>

    init(places: Int) {
        self.places = places
        state = Mutex(State(free: places))
    }

    /// Call `leave` with the same number when the work is complete. This throws an error if a cancel occurs during
    /// the wait.
    func enter(_ count: Int) async throws {
        let count = min(count, places)
        let id = state.withLock { state in
            state.nextID += 1
            return state.nextID
        }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let result: Result<Void, any Error>? = state.withLock { state in
                    if Task.isCancelled { return .failure(CancellationError()) }
                    if state.queue.isEmpty, state.free >= count {
                        state.free -= count
                        return .success(())
                    }
                    state.queue.append(Waiting(id: id, places: count, continuation: continuation))
                    return nil
                }
                if let result { continuation.resume(with: result) }
            }
        } onCancel: {
            let (cancelled, ready) = state.withLock { state -> (Waiting?, [Waiting]) in
                guard let index = state.queue.firstIndex(where: { $0.id == id }) else { return (nil, []) }
                let cancelled = state.queue.remove(at: index)
                return (cancelled, Self.admit(&state))
            }
            cancelled?.continuation.resume(throwing: CancellationError())
            for waiting in ready { waiting.continuation.resume() }
        }
    }

    func leave(_ count: Int) {
        let ready = state.withLock { state in
            state.free += min(count, places)
            return Self.admit(&state)
        }
        for waiting in ready { waiting.continuation.resume() }
    }

    private static func admit(_ state: inout State) -> [Waiting] {
        var ready: [Waiting] = []
        while let first = state.queue.first, state.free >= first.places {
            state.free -= first.places
            ready.append(state.queue.removeFirst())
        }
        return ready
    }
}
