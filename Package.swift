// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "montra",
    platforms: [.macOS(.v26), .iOS(.v17)],
    products: [
        .executable(name: "montra", targets: ["montra"]),
        // For an app's UI tests: `capture("screen")`.
        .library(name: "MontraTesting", targets: ["MontraTesting"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-argument-parser", from: "1.5.0"),
    ],
    targets: [
        // Config, errors, the store, manifests, running tools. Every stage may use it.
        .target(name: "MontraCore", dependencies: ["MontraObjC"]),
        // What Swift can't do: catch an exception of Apple's.
        .target(name: "MontraObjC"),
        // simctl and the undocumented Duo hinge. `montra pose` is its command.
        .target(name: "MontraSimulator", dependencies: ["MontraCore"], resources: [.embedInCode("Resources/pose-helper.m.txt"), .embedInCode("Resources/clock.c.txt"), .embedInCode("Resources/attention.c.txt"), .embedInCode("Resources/recorder.m.txt"),
                            .embedInCode("Resources/widgets.m.txt"), .embedInCode("Resources/wallpaper.m.txt"), .embedInCode("Resources/wallpaper.plist.txt")]),
        // Stages: one target each, never importing one another.
        .target(name: "MontraCapture", dependencies: ["MontraCore", "MontraSimulator"],
                // montra's own UI test. `testing.swift.txt` is a link to MontraTesting's source.
                resources: ["runner.pbxproj.txt", "runner.swift.txt", "testing.swift.txt"].map { .embedInCode("Resources/\($0)") }),
        .target(name: "MontraCompose", dependencies: ["MontraCore"]),
        .target(name: "MontraReview", dependencies: ["MontraCore"], resources: [.embedInCode("Resources/crop.html")]),
        .target(name: "MontraUpload", dependencies: ["MontraCore"]),
        .target(name: "MontraPublish", dependencies: ["MontraCore"]),
        .target(name: "MontraTesting"),
        .executableTarget(name: "montra", dependencies: [
            "MontraCore", "MontraSimulator", "MontraCapture", "MontraCompose", "MontraReview", "MontraUpload", "MontraPublish",
            .product(name: "ArgumentParser", package: "swift-argument-parser"),
        ], resources: ["montra.schema.json", "set.schema.json", "motion.schema.json", "text.schema.json", "skill.md"].map { .embedInCode("Resources/\($0)") }),
        .testTarget(name: "MontraTests", dependencies: ["MontraCore", "MontraSimulator", "MontraCapture", "MontraCompose", "MontraReview", "MontraUpload", "MontraPublish"]),
    ]
)
