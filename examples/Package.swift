// swift-tools-version: 6.1
import PackageDescription

let package = Package(
  name: "LemmaSwiftExamples",
  products: [
    .library(name: "LemmaSwiftExamples", targets: ["LemmaSwiftExamples"]),
    .library(name: "LemmaSwiftTextExamples", targets: ["LemmaSwiftTextExamples"]),
    .library(name: "LemmaSwiftNFCExamples", targets: ["LemmaSwiftNFCExamples"]),
    .library(name: "LemmaSwiftGraphemeExamples", targets: ["LemmaSwiftGraphemeExamples"]),
    .library(name: "LemmaSwiftKeyExamples", targets: ["LemmaSwiftKeyExamples"]),
  ],
  targets: [
    .target(name: "LemmaSwiftExamples"),
    .target(name: "LemmaSwiftTextExamples"),
    .target(name: "LemmaSwiftNFCExamples"),
    .target(name: "LemmaSwiftGraphemeExamples"),
    .target(name: "LemmaSwiftKeyExamples"),
  ],
  swiftLanguageModes: [.v6]
)
