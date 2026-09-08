import Foundation
import LemmaSwiftCompiler
import LemmaSwiftSourceKit
import Testing

func compilerBound(_ raw: RawSourceFile, source: String) throws -> RawSourceFile {
  let directory = FileManager.default.temporaryDirectory
    .appendingPathComponent("LemmaSwift-frontend-sourcekit-\(UUID().uuidString)")
  let file = directory.appendingPathComponent("Input.swift")
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: directory) }
  try source.write(to: file, atomically: true, encoding: .utf8)

  let bundle = try SourceKitCompilerBindingProvider().bind(
    RawExtractionBundle(files: [raw]),
    sources: [
      CompilerBindingSource(
        absolutePath: file.path,
        logicalPath: raw.sourcePath,
        moduleName: raw.moduleName
      )
    ])
  return try #require(bundle.files.first)
}
