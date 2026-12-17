import Clipboard
import Core
import DevText
import Encoders
import Everyday
import Images
import Media
import PDFs

enum Modules {
    static let all: [any ToolModule.Type] = [
        ClipboardModule.self, DevTextModule.self, EverydayModule.self, EncodersModule.self,
        ImagesModule.self, PDFsModule.self, MediaModule.self,
    ]
}
