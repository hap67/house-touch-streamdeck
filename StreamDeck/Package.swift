// swift-tools-version: 6.0
import PackageDescription

/// House Touch for Elgato's Stream Deck: a Mac program the Stream Deck app starts, on the same Core as the apps.
/// `scripts/build-stream-deck.sh` makes the file people install; see README.md.
let package = Package(
    name: "HouseTouchStreamDeck",
    platforms: [.macOS("26.0")],
    dependencies: [.package(path: "../Packages/IndigoHomeCore")],
    targets: [
        // Everything that decides or draws something.
        .target(name: "HouseTouchDeck", dependencies: [.product(name: "IndigoHomeCore", package: "IndigoHomeCore")]),
        .executableTarget(name: "HouseTouchStreamDeck", dependencies: ["HouseTouchDeck"]),
        // Draws the plugin's own icons while the plugin is packed.
        .executableTarget(name: "MakeIcons", dependencies: ["HouseTouchDeck"]),
        .testTarget(name: "HouseTouchDeckTests", dependencies: ["HouseTouchDeck", "DeckRunApart"]),
        // Core's own (a link to it): settings and files of their own for every run of the tests.
        .target(name: "DeckRunApart", path: "Tests/DeckRunApart"),
    ],
    swiftLanguageModes: [.v5]
)
