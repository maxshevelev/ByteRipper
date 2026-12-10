// swift-tools-version: 6.1
//
//  Analytics — the anonymous usage statistics the app sends unless the user
//  switches them off, and the one place that knows what they may contain.
//
//  A package of its own because it is the app's one remote dependency, the
//  PostHog SDK (an exception `CLAUDE.md` records), and so that what may be
//  sent is a closed list in pure Swift, tested without the network: an event
//  is a case of `AnalyticsEvent`, every value it carries is a number bucket or
//  an identifier of the app's own — never a file name, a byte, an address or
//  text the user typed. `Design/ANALYTICS.md` is the contract, and the web
//  edition ports it word for word.
//
//  Tools version 6.1, not the 5.9 the other packages use: the SDK is taken
//  with only the traits it needs, and package traits need 6.1. Session replay
//  and surveys are iOS-only and are left out; crash reporting is kept.
//

import PackageDescription

let package = Package(
    name: "Analytics",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "Analytics", targets: ["Analytics"])
    ],
    dependencies: [
        .package(url: "https://github.com/PostHog/posthog-ios.git", exact: "4.5.1",
                 traits: ["CrashReporting"])
    ],
    targets: [
        .target(name: "Analytics",
                dependencies: [.product(name: "PostHog", package: "posthog-ios")]),
        .testTarget(name: "AnalyticsTests", dependencies: ["Analytics"])
    ],
    swiftLanguageModes: [.v5]
)
