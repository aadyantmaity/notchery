// swift-tools-version: 6.2
import PackageDescription

// LAME has the LGPL license. It is a separate dynamic library, thus the app does not link it statically. Any person
// can replace the dylib in the app bundle.
let package = Package(
    name: "LAME",
    platforms: [.macOS(.v26)],
    products: [.library(name: "LAME", type: .dynamic, targets: ["CLame"])],
    targets: [
        .target(
            name: "CLame",
            cSettings: [.define("HAVE_CONFIG_H"), .headerSearchPath("."), .unsafeFlags(["-w"])]
        )
    ]
)
