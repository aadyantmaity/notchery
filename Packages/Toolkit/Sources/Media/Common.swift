import Core
import Foundation
import SwiftUI
import Synchronization

/// Times as people write them: "1:02.5", "62.5" or "1:00:02.250".
enum MediaTime {
    /// To the millisecond, such as "1:02.500".
    static func exact(_ seconds: Double) -> String {
        let milliseconds = Int((max(seconds, 0) * 1000).rounded())
        return clock(milliseconds / 1000) + String(format: ".%03d", milliseconds % 1000)
    }

    /// Full seconds, such as "1:02" or "1:00:02".
    static func clock(_ seconds: Int) -> String {
        let seconds = max(seconds, 0)
        let (hours, minutes, rest) = (seconds / 3600, seconds / 60 % 60, seconds % 60)
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, rest) : String(format: "%d:%02d", minutes, rest)
    }

    /// For the closed notch, which has space for approximately six characters.
    static func short(_ seconds: Int) -> String {
        seconds < 3600 ? clock(seconds) : String(format: "%dh%02dm", seconds / 3600, seconds / 60 % 60)
    }

    static func parse(_ text: String) -> Double? {
        let parts = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
            .split(separator: ":", omittingEmptySubsequences: false)
        guard (1...3).contains(parts.count) else { return nil }
        var total = 0.0
        for (index, part) in parts.enumerated() {
            let isLast = index == parts.count - 1
            guard !part.isEmpty, part.allSatisfy({ $0.isASCII && $0.isNumber || isLast && $0 == "." }), let value = Double(part) else { return nil }
            // Only the first part can be more than 59.
            if index > 0, value >= 60 { return nil }
            total = total * 60 + value
        }
        return total
    }
}

/// Runs work that waits, such as reads with `AVAssetReader`, on a thread outside the small thread pool of Swift.
/// If work waits in that pool, the system can have no thread for the data that the work waits for. Then all work
/// stops.
/// `work` must call `checkCancelled` at intervals.
func onOwnThread<T: Sendable>(_ work: @escaping @Sendable (_ checkCancelled: () throws -> Void) throws -> T) async throws -> T {
    let isCancelled = CancelFlag()
    return try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { done in
            DispatchQueue(label: "io.github.aadyantmaity.notchery.media", qos: .userInitiated).async {
                done.resume(with: Result { try work { if isCancelled.value.withLock({ $0 }) { throw CancellationError() } } })
            }
        }
    } onCancel: {
        isCancelled.value.withLock { $0 = true }
    }
}

private final class CancelFlag: Sendable { let value = Mutex(false) }

extension FileJobContext {
    /// Runs `convert` for each file. One incorrect file does not stop the other files. The result gives its name at
    /// the end.
    func each(_ files: [URL], convert: (URL, FileJobContext) async throws -> URL) async throws -> [URL] {
        var made: [URL] = []
        var problems: [String] = []
        for (index, file) in files.enumerated() {
            try checkCancelled()
            let part = FileJobContext(folder: folder) { report((Double(index) + $0) / Double(files.count)) }
            do {
                made.append(try await convert(file, part))
            } catch {
                if error is CancellationError || Task.isCancelled { throw CancellationError() }
                problems.append(files.count == 1 ? error.localizedDescription : "\(file.lastPathComponent): \(error.localizedDescription)")
            }
        }
        guard !problems.isEmpty else { return made }
        let saved = made.isEmpty ? "" : "\(made.count) of \(files.count) saved. "
        throw Problem(saved + problems.joined(separator: " "))
    }
}
