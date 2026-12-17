import Core
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// The history on the disk. Each item has its own small file, thus a damaged file loses only one item.
///
///   <id>.json     the item
///   <id>.payload  an image, or text that is too long for the item
///   <id>.thumb    a small PNG of an image
///
/// Changes run one at a time, in the sequence of the requests. Only the user can read the folder.
final class HistoryFiles: Sendable {
    struct Loaded: Sendable {
        var items: [ClipboardItem] = []
        var damaged = 0
        var settings = HistorySettings()
        var settingsAreDamaged = false
    }

    struct Prepared: Sendable {
        var item: ClipboardItem
        var payload: Data?
        var thumbnail: Data?
    }

    enum PrepareError: Error, Equatable { case tooLarge(bytes: Int, limit: Int), unreadableImage, tooManyFiles }

    private struct Record: Codable {
        static let version = 1
        var version = Record.version
        var item: ClipboardItem
    }
    private struct Version: Decodable { var version: Int }

    let folder: URL
    private let settingsFile: URL
    private let startsPaused: Bool
    private let queue = DispatchQueue(label: "io.github.aadyantmaity.notchery.clipboard", qos: .utility)

    /// `startsPaused` is for a new user. It has no effect after the user changes a setting.
    init(folder: URL, startsPaused: Bool = false) {
        self.startsPaused = startsPaused
        self.folder = folder.appending(path: "items", directoryHint: .isDirectory)
        settingsFile = folder.appending(path: "settings.json")
    }

    private func url(_ id: UUID, _ suffix: String) -> URL { folder.appending(path: "\(id.uuidString).\(suffix)") }

    /// Waits for all earlier requests. Tests use it, and the app uses it when it quits.
    func flush() { queue.sync {} }

    private func run<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in queue.async { continuation.resume(returning: work()) } }
    }

    // MARK: Load

    func load() async throws -> Loaded { try await run { Result { try self.loadNow() } }.get() }

    private func loadNow() throws -> Loaded {
        try ToolkitPaths.makePrivateFolder(folder.deletingLastPathComponent())
        try ToolkitPaths.makePrivateFolder(folder)
        var loaded = Loaded()
        if FileManager.default.fileExists(atPath: settingsFile.path) {
            if let data = try? Data(contentsOf: settingsFile), let settings = try? JSONDecoder().decode(HistorySettings.self, from: data) {
                loaded.settings = settings
            } else {
                // The list of excluded apps is missing. Thus the app saves nothing until the user examines the
                // settings.
                loaded.settings.isPaused = true
                loaded.settingsAreDamaged = true
            }
        }

        var sizes: [String: Int] = [:]
        for file in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey]) {
            sizes[file.lastPathComponent] = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        }
        var keep: Set<String> = []
        for name in sizes.keys where name.hasSuffix(".json") && !name.hasPrefix(".") {
            // The app cannot read this file now, but that does not show damage. Do not change the file or its
            // payload.
            let stem = String(name.dropLast(5))
            guard let data = try? Data(contentsOf: folder.appending(path: name)) else { keep.insert(stem); continue }
            if let version = try? JSONDecoder().decode(Version.self, from: data), version.version > Record.version {
                keep.insert(stem)
                continue
            }
            guard let item = try? JSONDecoder().decode(Record.self, from: data).item, item.id.uuidString == stem,
                  (0...HistoryRules.maximumTotalBytes).contains(item.byteCount),
                  !item.hasPayload || sizes["\(stem).payload"] == item.byteCount, item.kind != .image || item.hasPayload
            else { loaded.damaged += 1; continue }
            keep.insert(stem)
            loaded.items.append(item)
        }
        // Damaged items, and incomplete files from a crash.
        for name in sizes.keys where !keep.contains(name.split(separator: ".").first.map(String.init) ?? "") || name.hasPrefix(".") {
            try? FileManager.default.removeItem(at: folder.appending(path: name))
        }
        loaded.items = HistoryRules.sorted(loaded.items)
        if startsPaused, !FileManager.default.fileExists(atPath: settingsFile.path) {
            // Saved items show that the user had the history on in an earlier version. Then it stays on, also after the user
            // clears it.
            loaded.settings.isPaused = keep.isEmpty
            if !keep.isEmpty { try? ToolkitPaths.writePrivately(JSONEncoder().encode(loaded.settings), to: settingsFile) }
        }
        return loaded
    }

    // MARK: Prepare

    /// Examines the size, makes the digest and makes images smaller. This is slow for large images, thus never run
    /// it on the main thread.
    func prepare(_ capture: Capture) async -> Result<Prepared, PrepareError> { await run { Self.prepare(capture) } }

    static func prepare(_ capture: Capture) -> Result<Prepared, PrepareError> {
        func item(_ kind: ClipboardItem.Kind, _ data: Data) -> ClipboardItem {
            ClipboardItem(kind: kind, byteCount: data.count, digest: ClipboardItem.digest(kind, data),
                          types: Array(capture.types.prefix(60)), source: capture.source, copiedAt: capture.date)
        }
        switch capture.content {
        case .text(let text):
            let size = text.utf8.count
            guard size <= HistoryRules.maximumTextBytes else {
                return .failure(.tooLarge(bytes: size, limit: HistoryRules.maximumTextBytes))
            }
            let data = Data(text.utf8)
            var item = item(HistoryRules.isLink(text) ? .link : .text, data)
            item.text = String(text.prefix(ClipboardItem.headLength))
            // This compares bytes, because one character can have thousands of bytes.
            item.hasPayload = item.text.utf8.count < size
            return .success(Prepared(item: item, payload: item.hasPayload ? data : nil))
        case .files(let urls):
            guard urls.count <= HistoryRules.maximumFiles else { return .failure(.tooManyFiles) }
            let paths = urls.map { $0.path(percentEncoded: false) }
            var item = item(.files, Data(paths.joined(separator: "\0").utf8))
            item.paths = paths
            return .success(Prepared(item: item))
        case .image(let raw, let type):
            guard raw.count <= HistoryRules.maximumRawImageBytes else {
                return .failure(.tooLarge(bytes: raw.count, limit: HistoryRules.maximumImageBytes))
            }
            guard let source = CGImageSourceCreateWithData(raw as CFData, nil), CGImageSourceGetCount(source) > 0,
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let thumbnail = thumbnail(source, maximumPixels: 96).flatMap(png) else { return .failure(.unreadableImage) }
            var data = raw
            var storedType = type
            if type == "public.tiff" {
                guard let converted = convertToPNG(source) else { return .failure(.unreadableImage) }
                data = converted
                storedType = "public.png"
            }
            guard data.count <= HistoryRules.maximumImageBytes else {
                return .failure(.tooLarge(bytes: data.count, limit: HistoryRules.maximumImageBytes))
            }
            var item = item(.image, raw)
            item.byteCount = data.count
            item.imageType = storedType
            item.hasPayload = true
            item.pixelWidth = properties[kCGImagePropertyPixelWidth] as? Int
            item.pixelHeight = properties[kCGImagePropertyPixelHeight] as? Int
            return .success(Prepared(item: item, payload: data, thumbnail: thumbnail))
        }
    }

    private static func thumbnail(_ source: CGImageSource, maximumPixels: Int) -> CGImage? {
        CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maximumPixels,
        ] as CFDictionary)
    }

    private static func encodePNG(_ add: (CGImageDestination) -> Void) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        add(destination)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }

    private static func png(_ image: CGImage) -> Data? { encodePNG { CGImageDestinationAddImage($0, image, nil) } }

    /// Keeps the color profile and the resolution.
    private static func convertToPNG(_ source: CGImageSource) -> Data? {
        encodePNG { CGImageDestinationAddImageFromSource($0, source, 0, nil) }
    }

    // MARK: Change

    /// If the disk gives an error, this calls `failed` on the main thread.
    func save(_ prepared: Prepared, failed: @escaping @MainActor @Sendable (String) -> Void) {
        write(failed) { [self] in
            let id = prepared.item.id
            do {
                // Write the item last. Thus it never refers to a missing file.
                if let payload = prepared.payload { try ToolkitPaths.writePrivately(payload, to: url(id, "payload")) }
                if let thumbnail = prepared.thumbnail { try ToolkitPaths.writePrivately(thumbnail, to: url(id, "thumb")) }
                try writeItem(prepared.item)
            } catch {
                remove(id)
                throw error
            }
        }
    }

    /// Writes the item again after a new pin or a new date.
    func update(_ item: ClipboardItem, failed: @escaping @MainActor @Sendable (String) -> Void) {
        write(failed) { [self] in try writeItem(item) }
    }

    func save(_ settings: HistorySettings, failed: @escaping @MainActor @Sendable (String) -> Void) {
        write(failed) { [self] in try ToolkitPaths.writePrivately(JSONEncoder().encode(settings), to: settingsFile) }
    }

    func delete(_ ids: Set<UUID>, failed: @escaping @MainActor @Sendable (String) -> Void) {
        guard !ids.isEmpty else { return }
        write(failed) { [self] in
            ids.forEach(remove)
            if let id = ids.first(where: { FileManager.default.fileExists(atPath: url($0, "json").path) }) {
                try FileManager.default.removeItem(at: url(id, "json"))
            }
        }
    }

    private func write(_ failed: @escaping @MainActor @Sendable (String) -> Void, _ work: @escaping @Sendable () throws -> Void) {
        queue.async {
            do { try work() } catch {
                let message = error.localizedDescription
                Task { @MainActor in failed(message) }
            }
        }
    }

    private func writeItem(_ item: ClipboardItem) throws {
        try ToolkitPaths.writePrivately(JSONEncoder().encode(Record(item: item)), to: url(item.id, "json"))
    }

    private func remove(_ id: UUID) {
        for suffix in ["json", "payload", "thumb"] { try? FileManager.default.removeItem(at: url(id, suffix)) }
    }

    // MARK: Read

    func payload(_ item: ClipboardItem) async -> Data? {
        await run { self.payloadNow(item) }
    }

    private func payloadNow(_ item: ClipboardItem) -> Data? {
        guard let data = try? Data(contentsOf: url(item.id, "payload")), data.count == item.byteCount else { return nil }
        return data
    }

    func fullText(_ item: ClipboardItem) async -> String? {
        guard item.hasPayload else { return item.text }
        return await payload(item).map { String(decoding: $0, as: UTF8.self) }
    }

    /// A small image for a row, or a larger image for the page of the item.
    func image(_ item: ClipboardItem, maximumPixels: Int? = nil) async -> CGImage? {
        await run {
            guard let maximumPixels else {
                guard let data = try? Data(contentsOf: self.url(item.id, "thumb")),
                      let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
                return CGImageSourceCreateImageAtIndex(source, 0, nil)
            }
            guard let data = self.payloadNow(item), let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
            return Self.thumbnail(source, maximumPixels: maximumPixels)
        }
    }

    /// Searches full texts, also texts that are too long for memory.
    @concurrent func search(_ items: [ClipboardItem], for query: String) async -> Set<UUID> {
        let words = HistoryRules.words(query)
        var found: Set<UUID> = []
        for item in items {
            if Task.isCancelled { break }
            if HistoryRules.matches(item.searchText, words: words) {
                found.insert(item.id)
            } else if item.hasPayload, item.kind != .image, let data = payloadNow(item),
                      HistoryRules.matches(item.searchText + "\n" + String(decoding: data, as: UTF8.self), words: words) {
                found.insert(item.id)
            }
        }
        return found
    }
}
