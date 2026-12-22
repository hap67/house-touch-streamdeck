// swift-tools-version: 6.0
import PackageDescription

/// House Touch's model layer: the connection to Indigo, the companion plugin's client, the stores and
/// models, the control rules and the demo house. No SwiftUI views; builds for iOS and macOS.
let package = Package(
    name: "HomeCore",
    platforms: [.iOS(.v17), .macOS("26.0")],
    products: [
        .library(name: "HomeCore", targets: ["HomeCore"]),
    ],
    targets: [
        .target(name: "HomeCore"),
        // Run on the Mac with `swift test` in this folder (the Xcode project has no test target).
        .testTarget(name: "HomeCoreTests", dependencies: ["HomeCore", "RunApart"]),
        // Only for the tests: gives every run its own settings and files. Not in the library or the app.
        .target(name: "RunApart", path: "Tests/RunApart"),
    ],
    swiftLanguageModes: [.v5]
)
