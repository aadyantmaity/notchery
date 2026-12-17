import Core
import Foundation
import UniformTypeIdentifiers

extension Problem {
    static let notAnImage = Problem("Not an image. Choose another file.")
    static let damaged = Problem("This image is damaged or cut short. Try another copy.")
}

/// The formats that the tools can write.
enum ImageFormat: String, CaseIterable, Sendable {
    case jpg, png, heic, webp

    var name: String {
        switch self {
        case .jpg: "JPG"
        case .png: "PNG"
        case .heic: "HEIC"
        case .webp: "WebP"
        }
    }

    var type: UTType {
        switch self {
        case .jpg: .jpeg
        case .png: .png
        case .heic: .heic
        case .webp: .webP
        }
    }

    /// The maximum length of a side in this format.
    var longestSide: Int? {
        switch self {
        case .jpg: 65_500
        case .webp: 16_383
        case .png, .heic: nil
        }
    }

    /// The tool uses this if the user did not select a quality.
    var defaultQuality: Double { self == .heic ? 0.8 : 0.9 }
}

/// The formats that the tools can read.
enum ImageKind: Sendable, Equatable {
    case raster(UTType)
    case svg

    static let readable: [UTType] = [.heic, .heif, .jpeg, .png, .webP, .tiff, .gif, UTType("public.heics") ?? .heic]
    static let extensions: Set<String> = ["heic", "heif", "jpg", "jpeg", "jpe", "png", "webp", "tif", "tiff", "gif", "svg"]

    /// The same format for the output, if it exists.
    var format: ImageFormat? {
        switch self {
        case .svg: nil
        case .raster(.heif): .heic
        case .raster(let type): ImageFormat.allCases.first { $0.type == type }
        }
    }
}

enum Suggestion {
    /// This uses only file names, because it runs each time the panel opens.
    static func score(_ input: ToolInput, images: Double, mixed: Double) -> Double {
        guard case .files(let urls) = input, !urls.isEmpty else { return 0 }
        let count = urls.count { ImageKind.extensions.contains($0.pathExtension.lowercased()) }
        return count == 0 ? 0 : count == urls.count ? images : mixed
    }
}
