// swift-tools-version: 6.1

import Foundation
import PackageDescription

// SourceKit is part of the selected Swift toolchain, not a package dependency.
func command(_ executable: String, _ arguments: [String]) -> String {
  let process = Process()
  process.executableURL = URL(fileURLWithPath: executable)
  process.arguments = arguments
  let output = Pipe()
  process.standardOutput = output
  do { try process.run() } catch { fatalError("Cannot locate Swift toolchain: \(error)") }
  let result = output.fileHandleForReading.readDataToEndOfFile()
  process.waitUntilExit()
  guard process.terminationStatus == 0 else { fatalError("Cannot locate Swift toolchain") }
  return String(decoding: result, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
}

#if os(macOS)
let compiler = ProcessInfo.processInfo.environment["SWIFT_EXEC"]
  ?? command("/usr/bin/xcrun", ["--find", "swiftc"])
#else
let compiler = ProcessInfo.processInfo.environment["SWIFT_EXEC"]
  ?? command("/usr/bin/env", ["which", "swiftc"])
#endif
let library = URL(fileURLWithPath: compiler).resolvingSymlinksInPath()
  .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("lib").path
#if os(macOS)
let sourceKitLinkerFlags = ["-F", library, "-framework", "sourcekitdInProc", "-Xlinker", "-rpath", "-Xlinker", library]
#else
let sourceKitLinkerFlags = ["-L", library, "-lsourcekitdInProc", "-Xlinker", "-rpath", "-Xlinker", library]
#endif

let package = Package(
  name: "LemmaSwiftTools",
  platforms: [.macOS(.v14)],
  products: [
    .executable(name: "lemmaswift", targets: ["LemmaSwiftTools"])
  ],
  dependencies: [
    .package(
      url: "https://github.com/swiftlang/swift-syntax.git",
      exact: "603.0.2"
    )
  ],
  targets: [
    .systemLibrary(name: "CSourceKit", path: "sourcekit"),
    .executableTarget(
      name: "LemmaSwiftTools",
      dependencies: [
        "CSourceKit",
        .product(name: "SwiftSyntax", package: "swift-syntax"),
        .product(name: "SwiftParser", package: "swift-syntax"),
        .product(name: "SwiftOperators", package: "swift-syntax"),
        .product(name: "SwiftParserDiagnostics", package: "swift-syntax"),
      ],
      path: ".",
      exclude: ["fixtures", "sourcekit", "README.md", "check.sh", "run-swift-test.sh", "test-fixtures.sh", "test-verification.sh", "test-naming.sh", "test-pairs.sh", "test-annotations.sh", "test-workspace.sh", "test-workspace-proof.sh", "test-compiler-context.sh", "test-root-proof.sh", "test-nominals.sh", "test-structs.sh", "test-enums.sh", "test-optionals.sh", "test-contains.sh", "test-all-satisfy.sh", "test-text.sh", "test-ls-b18.sh", "test-radix-closures.sh", "test-opaque-types.sh", "test-untyped-throws.sh", "test-soundness.sh", "test-conformance.sh", "test-tutorial.sh"],
      sources: ["src"],
      linkerSettings: [.unsafeFlags(sourceKitLinkerFlags)]
    )
  ],
  swiftLanguageModes: [.v6]
)
