// swift-tools-version: 5.9

import Foundation
import PackageDescription

// Flutter 3.47 supplies this package through its generated application graph.
// Keep it optional here so Flutter 3.35 can still resolve the plugin manifest.
let flutterFrameworkPath = "../FlutterFramework"
let hasFlutterFramework = FileManager.default.fileExists(
    atPath: URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .appendingPathComponent(flutterFrameworkPath)
        .standardized.path
)
let flutterPackageDependencies: [Package.Dependency] = hasFlutterFramework
    ? [.package(name: "FlutterFramework", path: flutterFrameworkPath)]
    : []
let flutterTargetDependencies: [Target.Dependency] = hasFlutterFramework
    ? [.product(name: "FlutterFramework", package: "FlutterFramework")]
    : []

func supportsIos27SceneAccessorySDK() -> Bool {
    let process = Process()
    let output = Pipe()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
    process.arguments = ["--sdk", "iphoneos", "--show-sdk-version"]
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    do {
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0,
              let version = String(data: data, encoding: .utf8) else { return false }
        let parts = version.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: ".").compactMap { Int($0) }
        guard let major = parts.first else { return false }
        return major >= 27
    } catch {
        return false
    }
}

let bridgeSwiftSettings: [SwiftSetting] = supportsIos27SceneAccessorySDK()
    ? [.define("POCKET_HAS_IOS27_SDK", .when(platforms: [.iOS]))]
    : []

let package = Package(
    name: "pocket_native_bridge",
    platforms: [.iOS(.v15)],
    products: [
        .library(name: "pocket-native-bridge", targets: ["pocket_native_bridge"]),
    ],
    dependencies: flutterPackageDependencies,
    targets: [
        .target(
            name: "pocket_native_bridge",
            dependencies: flutterTargetDependencies,
            swiftSettings: bridgeSwiftSettings,
            linkerSettings: [
                .unsafeFlags([
                    "-Xlinker", "-u", "-Xlinker", "_pocket_native_bridge_direct_version",
                    "-Xlinker", "-u", "-Xlinker", "_pocket_native_bridge_direct_alloc",
                    "-Xlinker", "-u", "-Xlinker", "_pocket_native_bridge_direct_free",
                    "-Xlinker", "-u", "-Xlinker", "_pocket_native_bridge_direct_invoke",
                    "-Xlinker", "-u", "-Xlinker", "_pocket_native_bridge_direct_set_event_callback",
                    "-Xlinker", "-export_dynamic",
                ]),
            ]
        ),
    ]
)
