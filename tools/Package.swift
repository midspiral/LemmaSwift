// swift-tools-version: 6.1

import PackageDescription

let package = Package(
  name: "LemmaSwiftTools",
  platforms: [.macOS(.v13)],
  products: [
    .executable(name: "lemmaswift", targets: ["LemmaSwiftTools"])
  ],
  dependencies: [
    .package(
      url: "https://github.com/jpsim/SourceKitten.git",
      exact: "0.38.0"
    )
  ],
  targets: [
    .executableTarget(
      name: "LemmaSwiftTools",
      dependencies: [
        .product(name: "SourceKittenFramework", package: "SourceKitten")
      ],
      path: "src"
    )
  ],
  swiftLanguageModes: [.v6]
)
