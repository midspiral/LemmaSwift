import Foundation
import LemmaSwiftCompiler
import LemmaSwiftSourceKit
import LemmaSwiftSwiftFrontend

struct BoundSwiftSource {
  let text: String
  let path: String
  let moduleName: String
}

func parseBoundSource(
  source: String,
  sourcePath: String,
  moduleName: String?
) -> RawSourceFile {
  let module = moduleName ?? "LemmaSwiftTest"
  return compilerBoundBundle([
    BoundSwiftSource(text: source, path: sourcePath, moduleName: module)
  ]).files[0]
}

func compilerBoundBundle(_ sources: [BoundSwiftSource]) -> RawExtractionBundle {
  let root = FileManager.default.temporaryDirectory
    .appendingPathComponent("LemmaSwift-sourcekit-\(UUID().uuidString)")
  do {
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let frontend = SwiftSourceFrontend()
    var rawFiles: [RawSourceFile] = []
    var bindingSources: [CompilerBindingSource] = []
    for source in sources {
      let fileURL = root.appendingPathComponent(source.path)
      try FileManager.default.createDirectory(
        at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
      try source.text.write(to: fileURL, atomically: true, encoding: .utf8)
      rawFiles.append(
        frontend.parse(
          source: source.text, sourcePath: source.path, moduleName: source.moduleName)
      )
      bindingSources.append(
        CompilerBindingSource(
          absolutePath: fileURL.path,
          logicalPath: source.path,
          moduleName: source.moduleName
        )
      )
    }
    return try SourceKitCompilerBindingProvider().bind(
      RawExtractionBundle(files: rawFiles), sources: bindingSources)
  } catch {
    fatalError("Could not build SourceKit test fixture: \(error)")
  }
}
