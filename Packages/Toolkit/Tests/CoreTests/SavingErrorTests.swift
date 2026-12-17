import Foundation
import Testing
@testable import Core

@Suite struct SavingErrorTests {
    private func run(_ body: @escaping @Sendable (URL) async throws -> Void) async -> any Error {
        let folder = FileManager.default.temporaryDirectory.appending(path: "notch-saving-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        do { _ = try await FileJobContext().write(nextTo: folder.appending(path: "a.txt"), suffix: "x", body: body); return Problem("no error") } catch { return error }
    }

    @Test func aCancelStaysACancel() async {
        #expect(await run { _ in throw CancellationError() } is CancellationError)
        #expect(await run { _ in throw Problem("own words") } as? Problem == Problem("own words"))
        let job = await FileJob()
        await job.run { context in [try await context.write(in: .temporaryDirectory, name: "notch-none-\(UUID().uuidString)", extension: "txt") { _ in try await Task.sleep(for: .seconds(60)) }] }
        try? await Task.sleep(for: .milliseconds(100))
        await job.cancel()
        for _ in 0..<200 where await job.isRunning { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(await job.state == .cancelled)
    }

    /// The app cannot read the original. The folder is not read-only, thus it does not help to move the file.
    @Test func anUnreadableOriginalIsNotAReadOnlyFolder() async throws {
        let secret = FileManager.default.temporaryDirectory.appending(path: "notch-unreadable-\(UUID().uuidString)")
        try Data("x".utf8).write(to: secret)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: secret.path)
        defer { try? FileManager.default.removeItem(at: secret) }
        let error = await run { try Data(contentsOf: secret).write(to: $0) }
        #expect(!error.localizedDescription.contains("read-only"), "\(error.localizedDescription)")
    }

    @Test @MainActor func activeJobsAreCountedExactly() async throws {
        var jobs = (0..<60).map { _ in FileJob() }
        var g = SystemRandomNumberGenerator()
        for _ in 0..<5_000 {
            let index = Int.random(in: 0..<jobs.count, using: &g)
            switch Int.random(in: 0..<6, using: &g) {
            case 0: jobs[index].cancel()
            case 1: jobs[index].reset()
            case 2: jobs[index] = FileJob()
            case 3: await Task.yield()
            default: jobs[index].run { _ in try await Task.sleep(for: .microseconds(Int.random(in: 0...3_000))); return [] }
            }
            let missing = jobs.filter { $0.isRunning != FileJob.active.contains(ObjectIdentifier($0)) }
            if !missing.isEmpty { Issue.record("\(missing.count) jobs are wrong"); return }
        }
        jobs = []
        try await Task.sleep(for: .milliseconds(300))
    }
}
