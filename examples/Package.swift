// swift-tools-version: 6.1

import PackageDescription

let package = Package(
  name: "LemmaSwiftExamples",
  products: [
    .library(name: "LemmaSwiftExamples", targets: ["LemmaSwiftExamples"])
  ],
  targets: [
    .target(name: "LemmaSwiftExamples")
  ],
  swiftLanguageModes: [.v6]
)
