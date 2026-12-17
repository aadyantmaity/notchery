import Core
import SwiftUI

public enum ImagesModule: ToolModule {
    public static var tools: [Tool] {
        [
            Tool(
                id: "image-converter", name: "Image converter", summary: "JPG, PNG, HEIC or WebP", inputLabel: "Image",
                symbol: "photo.on.rectangle", category: .images,
                keywords: ["convert", "photo", "picture", "jpeg", "heif", "svg", "tiff", "gif", "format", "location", "gps"],
                match: { Suggestion.score($0, images: 0.95, mixed: 0.6) },
                makeView: { AnyView(ConvertView(files: $0.files)) }
            ),
            Tool(
                id: "image-resizer", name: "Resize and crop images", summary: "Change size or shape", inputLabel: "Image",
                symbol: "crop", category: .images,
                keywords: ["photo", "picture", "scale", "smaller", "pixels", "dimensions", "square", "aspect ratio", "cut"],
                match: { Suggestion.score($0, images: 0.9, mixed: 0.55) },
                makeView: { AnyView(ResizeView(files: $0.files)) }
            ),
            Tool(
                id: "image-compressor", name: "Compress images", summary: "Make files smaller", inputLabel: "Image",
                symbol: "arrow.down.right.and.arrow.up.left", category: .images,
                keywords: ["photo", "picture", "shrink", "optimize", "reduce", "file size", "quality", "jpeg"],
                match: { Suggestion.score($0, images: 0.85, mixed: 0.5) },
                makeView: { AnyView(CompressView(files: $0.files)) }
            ),
        ]
    }
}
