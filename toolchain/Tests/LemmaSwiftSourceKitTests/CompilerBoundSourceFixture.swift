import Foundation
import LemmaSwiftCompiler
import LemmaSwiftSourceKit
import LemmaSwiftSwiftFrontend
import Testing

func bind(_ source: String) throws -> RawSourceFile {
  let directory = FileManager.default.temporaryDirectory
    .appendingPathComponent("LemmaSwift-SourceKit-tests-\(UUID().uuidString)")
  let file = directory.appendingPathComponent("Input.swift")
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: directory) }
  try source.write(to: file, atomically: true, encoding: .utf8)

  let raw = SwiftSourceFrontend().parse(
    source: source,
    sourcePath: "Input.swift",
    moduleName: "BindingTests"
  )
  let result = try SourceKitCompilerBindingProvider().bind(
    RawExtractionBundle(files: [raw]),
    sources: [
      CompilerBindingSource(
        absolutePath: file.path,
        logicalPath: "Input.swift",
        moduleName: "BindingTests"
      )
    ]
  )
  return try #require(result.files.first)
}
