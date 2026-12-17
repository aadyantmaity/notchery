import Core
import SwiftUI

/// Tools that make something new. They are in the Everyday category.
public enum EncodersModule: ToolModule {
    public static var tools: [Tool] {
        [
            Tool(
                id: "qr-code", name: "QR code generator", summary: "Text or link to PNG and SVG", inputLabel: "Link",
                symbol: "qrcode", category: .everyday,
                keywords: ["qr", "barcode", "link", "url", "scan", "svg", "png"],
                match: { Suggestion.qrCode($0) },
                makeView: { AnyView(QRCodeView(input: $0.text ?? "")) }
            ),
            // The other tools do not use input. Thus the clipboard never suggests them.
            Tool(
                id: "password-generator", name: "Password generator", summary: "Make one, or check its strength",
                symbol: "key", category: .everyday,
                keywords: ["strength", "checker", "secure", "passcode", "secret", "random"],
                makeView: { _ in AnyView(PasswordView()) }
            ),
            Tool(
                id: "random-string", name: "Random string generator", summary: "Letters, digits or hex",
                symbol: "shuffle", category: .everyday,
                keywords: ["token", "secret", "api key", "hex", "secure", "characters"],
                makeView: { _ in AnyView(RandomStringView()) }
            ),
            Tool(
                id: "lorem-ipsum", name: "Lorem ipsum", summary: "Placeholder text",
                symbol: "text.justify.left", category: .everyday,
                keywords: ["placeholder", "dummy", "filler", "text", "paragraphs", "words"],
                makeView: { _ in AnyView(LoremView()) }
            ),
            Tool(
                id: "fake-data", name: "Fake data and names", summary: "People as JSON or CSV",
                symbol: "person.2", category: .everyday,
                keywords: ["mock", "test data", "random", "people", "email", "phone", "json", "csv", "seed", "sample"],
                makeView: { _ in AnyView(FakeDataView()) }
            ),
        ]
    }
}
