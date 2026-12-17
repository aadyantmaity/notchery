import Foundation
@testable import Core

func temporaryPaths(_ name: String = "Notchery's test") throws -> ToolkitPaths {
    let folder = FileManager.default.temporaryDirectory.appending(path: "notch-\(UUID().uuidString)/\(name)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return ToolkitPaths(support: folder)
}
