import Core
import CoreGraphics
import Observation
import PDFKit
import SwiftUI

func sizeText(_ bytes: Int) -> String { Int64(bytes).formatted(.byteCount(style: .file)) }

/// A PDF that the user selected, and its state. The app reads it off the main thread.
@MainActor @Observable
final class PDFFile: Identifiable {
    enum State: Equatable { case reading, locked(PasswordNeeded), ready(PDFInfo), failed(String) }

    nonisolated let id = UUID()
    let url: URL
    private(set) var state = State.reading
    /// This stays only in memory. It goes away with the tool.
    @ObservationIgnored private var password: String?
    @ObservationIgnored private var attempts = 0

    init(_ url: URL) {
        self.url = url
        read(nil)
    }

    var name: String { url.lastPathComponent }
    var info: PDFInfo? { if case .ready(let info) = state { info } else { nil } }
    var input: PDFInput { PDFInput(url: url, password: password) }

    func unlock(_ password: String) { read(password) }

    private func read(_ password: String?) {
        attempts += 1
        let attempt = attempts
        Task {
            let result = await Self.result(url, password)
            guard attempt == attempts else { return }
            if case .ready = result { self.password = password }
            state = result
        }
    }

    @concurrent private static func result(_ url: URL, _ password: String?) async -> State {
        do { return .ready(try PDFOpener.info(url, password: password)) }
        catch let needed as PasswordNeeded { return .locked(needed) }
        catch { return .failed(error.localizedDescription) }
    }

    var detail: String {
        switch state {
        case .reading: "Reading"
        case .locked(let needed): needed.localizedDescription
        case .failed(let message): message
        case .ready(let info): "\(counted(info.pageCount, "page")), \(sizeText(info.byteCount))"
        }
    }

    var rowState: FileRow.State {
        switch state {
        case .failed, .locked(.wrong): .failed
        default: .waiting
        }
    }

    /// The differences of the new file, if there are any.
    static func warning(_ infos: [PDFInfo]) -> String? {
        var parts: [String] = []
        if infos.contains(where: \.isProtected) { parts.append("The new file will not have a password.") }
        if infos.contains(where: \.isSigned) { parts.append("Its digital signature will no longer be valid.") }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }
}

/// Small pictures of pages. This is an actor, because a `PDFDocument` must stay in one place.
actor PageImages {
    private let input: PDFInput
    private var document: PDFDocument?

    init(_ input: PDFInput) { self.input = input }

    /// The first `page` is 1.
    func image(page: Int, fitting size: CGSize) -> CGImage? {
        // When the user scrolls across many pages, the app cancels most of them.
        guard !Task.isCancelled else { return nil }
        if document == nil {
            document = PDFDocument(url: input.url)
            if let password = input.password { _ = document?.unlock(withPassword: password) }
        }
        return autoreleasepool {
            document?.page(at: page - 1)?.thumbnail(of: size, for: .cropBox).cgImage(forProposedRect: nil, context: nil, hints: nil)
        }
    }
}
