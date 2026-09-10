import Foundation

/// Compiler facts are tied to one successfully typechecked UTF-8 source snapshot.
/// Cursor requests supply local/parameter USRs that the index deliberately omits.
public final class CompilerSession {
  public let sourcePath: String
  public let sourceText: String
  public let report: BindingReport
  private let snapshot: Data
  private let arguments: [String]
  private var symbols: [Int: CompilerSymbol] = [:]

  public init(sourcePath: String, moduleName: String) throws {
    let source = URL(fileURLWithPath: sourcePath).standardizedFileURL.path
    var isDirectory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: source, isDirectory: &isDirectory),
      !isDirectory.boolValue else { throw CompilerBindingError.sourceNotFound(source) }
    let data = try Data(contentsOf: URL(fileURLWithPath: source))
    guard let text = String(data: data, encoding: .utf8) else {
      throw SwiftCompilerError("Swift source must be valid UTF-8: \(source)")
    }
    let compilerArguments = try SwiftCompiler.arguments(sourcePath: source, moduleName: moduleName)
    try SwiftCompiler.typecheck(arguments: compilerArguments)
    guard try Data(contentsOf: URL(fileURLWithPath: source)) == data else {
      throw SwiftCompilerError("Swift source changed during typechecking: \(source)")
    }
    _ = try SourceKitRequest.send("source.request.editor.open",
      strings: ["key.name": source, "key.sourcefile": source, "key.sourcetext": text],
      integers: ["key.enablesyntaxmap": 0, "key.enablesubstructure": 0],
      arrays: ["key.compilerargs": compilerArguments])
    do {
      report = try CompilerBindings.collect(source: source, moduleName: moduleName, arguments: compilerArguments)
      guard try Data(contentsOf: URL(fileURLWithPath: source)) == data else {
        throw SwiftCompilerError("Swift source changed during compiler queries: \(source)")
      }
    } catch {
      _ = try? SourceKitRequest.send("source.request.editor.close", strings: ["key.name": source])
      throw error
    }
    self.sourcePath = source
    sourceText = text
    snapshot = data
    arguments = compilerArguments
  }

  deinit {
    _ = try? SourceKitRequest.send("source.request.editor.close", strings: ["key.name": sourcePath])
  }

  public func symbol(at offset: Int) throws -> CompilerSymbol {
    try validateSnapshot()
    guard offset >= 0, offset < snapshot.count else {
      throw SwiftCompilerError("compiler cursor offset outside source: \(offset)")
    }
    if let cached = symbols[offset] { return cached }
    let response = try SourceKitRequest.send("source.request.cursorinfo",
      strings: ["key.sourcefile": sourcePath],
      integers: ["key.offset": offset, "key.cancel_on_subsequent_request": 0],
      arrays: ["key.compilerargs": arguments])
    try validateSnapshot()
    guard let usr = response["key.usr"] as? String, !usr.isEmpty,
      let name = response["key.name"] as? String,
      let displayType = response["key.typename"] as? String,
      let kind = response["key.kind"] as? String else {
      throw SwiftCompilerError("SourceKit has no complete symbol at UTF-8 offset \(offset)")
    }
    let declarationOffset = response["key.offset"] as? Int
    // Cursor display types erase qualification: both generic <Int> and Swift.Int
    // appear as "Int". Exact variable facts preserve the compiler's distinction.
    let isLocal = kind.hasSuffix(".var.local") || kind.hasSuffix(".var.parameter")
    let variableTypes = isLocal ? report.types.filter {
      $0.kind == .variable && $0.offset == declarationOffset
        && $0.length == response["key.length"] as? Int
    }.map(\.type) : []
    let canonicalTypes = Set(variableTypes)
    guard !isLocal || canonicalTypes.count == 1 else {
      throw SwiftCompilerError("SourceKit has no unique canonical variable type at \(offset)")
    }
    let symbol = CompilerSymbol(usr: usr, name: name, type: canonicalTypes.first ?? displayType,
      kind: kind, declarationOffset: declarationOffset)
    symbols[offset] = symbol
    return symbol
  }

  public func type(at offset: Int, length: Int) -> String? {
    guard (try? validateSnapshot()) != nil else { return nil }
    let candidates = report.types.filter { $0.offset == offset && $0.length == length }
    let types = Set(candidates.map(\.type))
    return types.count == 1 ? types.first : nil
  }

  public func validateSnapshot() throws {
    guard try Data(contentsOf: URL(fileURLWithPath: sourcePath)) == snapshot else {
      throw SwiftCompilerError("Swift source changed after typechecking: \(sourcePath)")
    }
  }
}
