// swift-tools-version: 5.9
//
//  LocalizedText — a sentence for a person, as its English text and what goes
//  into it: `L("Merge %1$@ into %2$@", a, b)`.
//
//  A package of its own because the modules the analysis server shares with the
//  app say things too, and the server speaks English alone. The translations,
//  and which language the app is in, are `Localization`'s: the app's side, which
//  hands its words here at launch (`Words.source`). With nobody's words a
//  sentence is its key, and the key is the English text.
//
//  It links nothing and holds no resources, so it costs the server nothing.
//
import PackageDescription

let package = Package(
    name: "LocalizedText",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "LocalizedText", targets: ["LocalizedText"])
    ],
    targets: [
        .target(name: "LocalizedText"),
        .testTarget(name: "LocalizedTextTests", dependencies: ["LocalizedText"])
    ]
)
