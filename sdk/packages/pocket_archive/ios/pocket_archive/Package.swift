// swift-tools-version: 5.9

import Foundation
import PackageDescription

// Flutter's `flutter pub get` resolves plugin Swift packages before an iOS/macOS
// build creates the generated `FlutterFramework` local package. Keep that edge
// conditional here so Flutter 3.35 can still resolve the plugin manifest.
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

let sourceRootURL = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .appendingPathComponent("Sources/pocket_archive")
let nativeRootURL = sourceRootURL.appendingPathComponent("native")

func loadCmakeSources(from filename: String) -> [String] {
    let fileURL = nativeRootURL.appendingPathComponent(filename)
    guard let content = try? String(contentsOf: fileURL, encoding: .utf8) else {
        fatalError("Unable to read source list: \(fileURL.path)")
    }
    var result: [String] = []
    for rawLine in content.components(separatedBy: .newlines) {
        let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed.hasPrefix("#") {
            continue
        }
        if trimmed.contains("#") || trimmed.contains("(") || trimmed.contains(")") {
            continue
        }
        if trimmed.rangeOfCharacter(from: .whitespaces) != nil {
            continue
        }
        if trimmed.hasSuffix(".c") || trimmed.hasSuffix(".cpp") {
            result.append("native/\(trimmed)")
        }
    }
    if result.isEmpty {
        fatalError("No sources found in \(fileURL.path)")
    }
    return result
}

var seenSources = Set<String>()
var targetSources = ["PocketArchivePlugin.m"]
for source in loadCmakeSources(from: "pocket_archive_sources.cmake")
    + loadCmakeSources(from: "7zip_sources.cmake")
{
    if seenSources.insert(source).inserted {
        targetSources.append(source)
    }
}

let sharedCompilerDefines: [String: String] = ["Z7_EXTRACT_ONLY": "1"]
let sharedHeaderSearchPaths = ["native", "native/src", "native/7zip"]
let sharedUnsafeFlags = ["-O2", "-fvisibility=hidden"]

let package = Package(
    name: "pocket_archive",
    platforms: [.iOS(.v13), .macOS(.v10_15)],
    products: [
        .library(name: "pocket-archive", targets: ["pocket_archive"]),
    ],
    dependencies: flutterPackageDependencies,
    targets: [
        .target(
            name: "pocket_archive",
            dependencies: flutterTargetDependencies,
            exclude: [
                "native/CMakeLists.txt",
                "native/pocket_archive_sources.cmake",
                "native/7zip_sources.cmake",
                "native/UPSTREAM-7ZIP-26.05.txt",
                "native/7zip/C/COPYING-7ZIP.txt",
                "native/tests",
                "native/7zip/C/LzFind.c",
                "native/7zip/C/MtCoder.c",
                "native/7zip/CPP/7zip/Archive/Common/HandlerOut.cpp",
                "native/7zip/CPP/7zip/Archive/Common/OutStreamWithSha1.cpp",
                "native/7zip/CPP/Common/LzFindPrepare.cpp",
                "native/7zip/CPP/Common/MyXml.cpp",
            ],
            sources: targetSources,
            resources: [.copy("PrivacyInfo.xcprivacy")],
            publicHeadersPath: "include",
            cSettings: sharedCompilerDefines.map { .define($0.key, to: $0.value) }
                + sharedHeaderSearchPaths.map { .headerSearchPath($0) }
                + [.unsafeFlags(sharedUnsafeFlags)],
            cxxSettings: sharedCompilerDefines.map { .define($0.key, to: $0.value) }
                + sharedHeaderSearchPaths.map { .headerSearchPath($0) }
                + [.unsafeFlags(sharedUnsafeFlags)],
            linkerSettings: [.linkedLibrary("c++")]
        ),
    ],
    cLanguageStandard: .c11,
    cxxLanguageStandard: .cxx17
)
