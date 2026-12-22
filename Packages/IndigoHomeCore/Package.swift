// swift-tools-version: 6.0
import PackageDescription

/// House Touch's model layer: the connection to Indigo, the companion plugin's client, the stores and
/// models, the control rules and the demo house. No SwiftUI views; builds for iOS and macOS.
let package = Package(
    name: "IndigoHomeCore",
    platforms: [.iOS(.v17), .macOS("26.0")],
    products: [
        .library(name: "IndigoHomeCore", targets: ["IndigoHomeCore"]),
    ],
    targets: [
        .target(name: "IndigoHomeCore"),
        // Run on the Mac with `swift test` in this folder (the Xcode project has no test target).
        .testTarget(name: "IndigoHomeCoreTests", dependencies: ["IndigoHomeCore", "RunApart"]),
        // Only for the tests: gives every run its own settings and files. Not in the library or the app.
        .target(name: "RunApart", path: "Tests/RunApart"),
    ],
    swiftLanguageModes: [.v5]
)
