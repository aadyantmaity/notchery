import AppKit
import Foundation
import Testing
import UniformTypeIdentifiers
@testable import Core

@Suite(.serialized) struct FileJobRobustnessTests {
    private func folder() throws -> URL { try temporaryPaths().support }

    @Test func manyJobsNeverReplaceAFile() async throws {
        // Set NOTCH_VOLUME to a folder on a disk without exclusive rename, such as exFAT.
        let places = [try folder()] + (ProcessInfo.processInfo.environment["NOTCH_VOLUME"].map { [URL(filePath: $0)] } ?? [])
        for place in places {
            let original = place.appending(path: "Photo.jpg")
            try Data("original".utf8).write(to: original)
            let made = try await withThrowingTaskGroup(of: (Int, URL).self) { group in
                for index in 0..<200 {
                    group.addTask { (index, try await FileJobContext().write(nextTo: original) { try Data("\(index)".utf8).write(to: $0) }) }
                }
                return try await group.reduce(into: [(Int, URL)]()) { $0.append($1) }
            }
            print("PLACE", place.path, Set(made.map(\.1)).count)
            #expect(Set(made.map(\.1)).count == 200, "\(place.path)")
            let wrong = made.filter { (try? String(contentsOf: $0.1, encoding: .utf8)) != "\($0.0)" }
            #expect(wrong.isEmpty, "\(wrong.count) files were replaced on \(place.path)")
            #expect(try String(contentsOf: original, encoding: .utf8) == "original")
        }
    }

    @Test func jobsInBadFolders() async throws {
        let place = try folder()
        let long = place.appending(path: String(repeating: "n", count: 251) + ".jpg")
        try Data().write(to: long)
        let short = try await FileJobContext().write(nextTo: long, suffix: "small") { try Data().write(to: $0) }
        #expect(short.lastPathComponent.hasSuffix("n small.jpg"))
        let locked = place.appending(path: "locked")
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        let file = locked.appending(path: "a.jpg")
        try Data().write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: locked.path) }
        await #expect(throws: (any Error).self) { try await FileJobContext().write(nextTo: file, suffix: "x") { try Data("a".utf8).write(to: $0) } }
        #expect(try FileManager.default.contentsOfDirectory(atPath: locked.path) == ["a.jpg"])
        // A link that points nowhere also has the name.
        let link = place.appending(path: "b x.jpg")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: place.appending(path: "missing"))
        let made = try await FileJobContext().write(nextTo: place.appending(path: "b.jpg"), suffix: "x") { try Data("a".utf8).write(to: $0) }
        #expect(made.lastPathComponent == "b x 2.jpg")
    }

    @Test @MainActor func quickRestartsKeepTheLastResult() async throws {
        let job = FileJob()
        for index in 0..<500 {
            job.run { context in
                context.report(0.5)
                try await Task.sleep(for: .microseconds(Int.random(in: 0...500)))
                return [URL(filePath: "/tmp/\(index)")]
            }
            if index % 5 == 0 { job.cancel() }
            if index % 7 == 0 { job.reset() }
            if index % 3 == 0 { await Task.yield() }
        }
        job.run { _ in [URL(filePath: "/tmp/last")] }
        for _ in 0..<200 where job.isRunning { try await Task.sleep(for: .milliseconds(10)) }
        try await Task.sleep(for: .milliseconds(100))
        #expect(job.state == .finished([URL(filePath: "/tmp/last")]))
    }

    /// A folder can have the name of a picture.
    @Test func thePasteButtonOnlyShowsForFilesThatTheAreaAccepts() throws {
        let place = try folder()
        let directory = place.appending(path: "holiday.png", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let shown = FileDropArea.pasteable(.files([directory]), types: [.image], current: [])
        #expect(shown.isEmpty || !FileDropArea.accepted(shown, types: [.image]).isEmpty)
    }

}
