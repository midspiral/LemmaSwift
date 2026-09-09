// swift-tools-version: 6.1

import PackageDescription

let package = Package(
  name: "LemmaSwiftToolchain",
  platforms: [.macOS(.v13)],
  products: [
    .library(name: "LemmaSwiftCompiler", targets: ["LemmaSwiftCompiler"]),
    .library(name: "LemmaSwiftHashing", targets: ["LemmaSwiftHashing"]),
    .library(name: "LemmaSwiftUnicode", targets: ["LemmaSwiftUnicode"]),
    .library(name: "LemmaSwiftSwiftFrontend", targets: ["LemmaSwiftSwiftFrontend"]),
    .library(name: "LemmaSwiftSourceKit", targets: ["LemmaSwiftSourceKit"]),
    .library(name: "LemmaSwiftDafny", targets: ["LemmaSwiftDafny"]),
    .library(name: "LemmaSwiftWorkspace", targets: ["LemmaSwiftWorkspace"]),
    .executable(name: "lemmaswift", targets: ["LemmaSwiftCLI"]),
  ],
  dependencies: [
    .package(
      url: "https://github.com/swiftlang/swift-syntax.git",
      exact: "601.0.1"
    ),
    .package(
      url: "https://github.com/apple/swift-crypto.git",
      exact: "3.15.1"
    ),
    .package(
      url: "https://github.com/jpsim/SourceKitten.git",
      exact: "0.38.0"
    ),
  ],
  targets: [
    .target(name: "LemmaSwiftUnicode"),
    .target(name: "LemmaSwiftCompiler", dependencies: ["LemmaSwiftUnicode"]),
    .target(
      name: "LemmaSwiftHashing",
      dependencies: [.product(name: "Crypto", package: "swift-crypto")]
    ),
    .target(
      name: "LemmaSwiftSwiftFrontend",
      dependencies: [
        "LemmaSwiftCompiler",
        "LemmaSwiftHashing",
        .product(name: "SwiftDiagnostics", package: "swift-syntax"),
        .product(name: "SwiftOperators", package: "swift-syntax"),
        .product(name: "SwiftParser", package: "swift-syntax"),
        .product(name: "SwiftParserDiagnostics", package: "swift-syntax"),
        .product(name: "SwiftSyntax", package: "swift-syntax"),
      ]
    ),
    .target(
      name: "LemmaSwiftSourceKit",
      dependencies: [
        "LemmaSwiftCompiler",
        "LemmaSwiftSwiftFrontend",
        .product(name: "SourceKittenFramework", package: "SourceKitten"),
      ]
    ),
    .target(
      name: "LemmaSwiftDafny",
      dependencies: ["LemmaSwiftCompiler", "LemmaSwiftUnicode"]
    ),
    .target(
      name: "LemmaSwiftWorkspace",
      dependencies: ["LemmaSwiftCompiler", "LemmaSwiftHashing"]
    ),
    .executableTarget(
      name: "LemmaSwiftCLI",
      dependencies: [
        "LemmaSwiftCompiler",
        "LemmaSwiftDafny",
        "LemmaSwiftSwiftFrontend",
        "LemmaSwiftSourceKit",
        "LemmaSwiftWorkspace",
      ]
    ),
    .testTarget(
      name: "LemmaSwiftCompilerTests",
      dependencies: ["LemmaSwiftCompiler", "LemmaSwiftHashing"]
    ),
    .testTarget(
      name: "LemmaSwiftHashingTests",
      dependencies: ["LemmaSwiftHashing"]
    ),
    .testTarget(
      name: "LemmaSwiftUnicodeTests",
      dependencies: ["LemmaSwiftUnicode"],
      resources: [.copy("Fixtures")]
    ),
    .testTarget(
      name: "LemmaSwiftSwiftFrontendTests",
      dependencies: ["LemmaSwiftCompiler", "LemmaSwiftSourceKit", "LemmaSwiftSwiftFrontend"]
    ),
    .testTarget(
      name: "LemmaSwiftSourceKitTests",
      dependencies: [
        "LemmaSwiftCompiler",
        "LemmaSwiftSourceKit",
        "LemmaSwiftSwiftFrontend",
      ]
    ),
    .testTarget(
      name: "LemmaSwiftDafnyTests",
      dependencies: ["LemmaSwiftCompiler", "LemmaSwiftDafny"]
    ),
    .testTarget(
      name: "LemmaSwiftWorkspaceTests",
      dependencies: ["LemmaSwiftWorkspace"]
    ),
    .testTarget(
      name: "LemmaSwiftEndToEndTests",
      dependencies: [
        "LemmaSwiftHashing",
        "LemmaSwiftCompiler",
        "LemmaSwiftDafny",
        "LemmaSwiftSwiftFrontend",
        "LemmaSwiftSourceKit",
        "LemmaSwiftUnicode",
        "LemmaSwiftWorkspace",
      ]
    ),
  ],
  swiftLanguageModes: [.v6]
)
