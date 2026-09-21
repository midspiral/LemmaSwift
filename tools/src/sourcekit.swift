import CSourceKit
import Foundation
#if os(macOS)
import Darwin
#else
import Glibc
#endif

public struct BindingReport: Codable, Equatable, Sendable {
  public let source: String
  public let module: String
  public let declarations: [CompilerDeclaration]
  public let references: [CompilerReference]
  public let types: [CompilerTypeFact]

  public init(
    source: String,
    module: String,
    declarations: [CompilerDeclaration],
    references: [CompilerReference],
    types: [CompilerTypeFact]
  ) {
    self.source = source
    self.module = module
    self.declarations = declarations
    self.references = references
    self.types = types
  }
}

// MARK: - Compiler evidence

public struct CompilerDeclaration: Codable, Equatable, Hashable, Sendable {
  public let usr: String
  public let name: String
  public let kind: String
  public let line: Int
  public let column: Int
}

public struct CompilerReference: Codable, Equatable, Hashable, Sendable {
  public let targetUSR: String
  public let name: String
  public let kind: String
  public let line: Int
  public let column: Int
}

public struct CompilerTypeFact: Codable, Equatable, Hashable, Sendable {
  public let kind: CompilerTypeFactKind
  public let offset: Int
  public let length: Int
  public let type: String
}

public enum CompilerTypeFactKind: String, Codable, Sendable {
  case expression
  case variable
}

public struct CompilerSymbol: Codable, Equatable, Sendable {
  public let usr: String
  public let name: String
  public let type: String
  public let kind: String
  public let declarationOffset: Int?
  public var moduleName: String? = nil
  public var typeUSR: String? = nil
  public var isSynthesized: Bool = false
  public var secondarySymbols: [CompilerSymbol] = []
}

// MARK: - Toolchain invocation

enum SwiftCompiler {
  static func arguments(sourcePath: String, moduleName: String, sourcePaths: [String]? = nil) throws -> [String] {
    guard MemoryLayout<Int>.size == 8 else {
      throw SwiftCompilerError("The verification model requires a 64-bit Swift Int target")
    }
    var arguments = ["-module-name", moduleName, "-parse-as-library"] + (sourcePaths ?? [sourcePath])
    #if os(macOS)
    let sdk = try output("/usr/bin/xcrun", ["--sdk", "macosx", "--show-sdk-path"])
    guard !sdk.isEmpty, FileManager.default.fileExists(atPath: sdk) else {
      throw SwiftCompilerError("could not locate the macOS SDK")
    }
    arguments += ["-sdk", sdk]
    #endif
    return arguments
  }

  // SourceKit may return partial facts for invalid Swift. Translation checks the
  // original program here, before adding its specification-query helpers.
  static func typecheck(arguments: [String]) throws {
    let process = Process()
    process.executableURL = try executable()
    process.arguments = ["-typecheck"] + arguments
    let diagnostics = Pipe()
    process.standardOutput = FileHandle.nullDevice
    process.standardError = diagnostics
    try process.run()
    let data = diagnostics.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationReason == .exit, process.terminationStatus == 0 else {
      let message = String(decoding: data, as: UTF8.self)
        .trimmingCharacters(in: .whitespacesAndNewlines)
      throw SwiftCompilerError(message.isEmpty ? "swiftc typecheck failed" : message)
    }
  }

  // Select swiftc beside the loaded SourceKit library, so a PATH change after
  // building cannot pair one compiler's typecheck with another's binding facts.
  private static func executable() throws -> URL {
    var info = Dl_info()
    let address = unsafeBitCast(sourcekitd_initialize as @convention(c) () -> Void,
      to: UnsafeRawPointer.self)
    guard dladdr(address, &info) != 0, let filename = info.dli_fname else {
      throw SwiftCompilerError("could not locate the loaded SourceKit toolchain")
    }
    var library = URL(fileURLWithPath: String(cString: filename)).deletingLastPathComponent()
    #if os(macOS)
    while library.lastPathComponent != "lib", library.path != "/" {
      library.deleteLastPathComponent()
    }
    #endif
    let compiler = library.deletingLastPathComponent().appendingPathComponent("bin/swiftc")
    guard FileManager.default.isExecutableFile(atPath: compiler.path) else {
      throw SwiftCompilerError("Swift compiler missing beside SourceKit: \(compiler.path)")
    }
    return compiler
  }

  private static func output(_ executable: String, _ arguments: [String]) throws -> String {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    let output = Pipe()
    process.standardOutput = output
    try process.run()
    let data = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
      throw SwiftCompilerError("toolchain discovery failed: \(executable)")
    }
    return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
  }
}

struct SwiftCompilerError: Error, CustomStringConvertible {
  let description: String

  init(_ description: String) {
    self.description = description
  }
}

/// Compiler facts are tied to one immutable UTF-8 source snapshot.
/// Cursor requests supply local/parameter USRs that the index deliberately omits.
public // MARK: - Source snapshots and typed queries

final class CompilerSession {
  public let sourcePath: String
  public let sourceText: String
  public let report: BindingReport
  private let snapshot: Data
  private let arguments: [String]
  private let snapshots: [String: Data]
  private var symbols: [Int: CompilerSymbol] = [:]

  // Query-only: callers own the standalone swiftc check of original sources.
  // SourceKit still performs semantic analysis; missing types and bindings are
  // not synthesized here, including for generated specification helpers.
  public init(sourcePath: String, moduleName: String, sourcePaths: [String]? = nil) throws {
    let source = URL(fileURLWithPath: sourcePath).standardizedFileURL.path
    var isDirectory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: source, isDirectory: &isDirectory),
      !isDirectory.boolValue else { throw CompilerBindingError.sourceNotFound(source) }
    let data = try Data(contentsOf: URL(fileURLWithPath: source))
    guard let text = String(data: data, encoding: .utf8) else {
      throw SwiftCompilerError("Swift source must be valid UTF-8: \(source)")
    }
    let snapshots = try Dictionary(uniqueKeysWithValues: (sourcePaths ?? [source]).map {
      ($0, try Data(contentsOf: URL(fileURLWithPath: $0)))
    })
    let compilerArguments = try SwiftCompiler.arguments(sourcePath: source, moduleName: moduleName, sourcePaths: sourcePaths)
    guard try Data(contentsOf: URL(fileURLWithPath: source)) == data else {
      throw SwiftCompilerError("Swift source changed while preparing compiler queries: \(source)")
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
    self.snapshots = snapshots
    try validateSnapshot()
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
    var symbol = CompilerSymbol(usr: usr, name: name, type: canonicalTypes.first ?? displayType,
      kind: kind, declarationOffset: declarationOffset)
    symbol.moduleName = response["key.modulename"] as? String
    symbol.typeUSR = response["key.typeusr"] as? String
    symbol.isSynthesized = (response["key.is_synthesized"] as? Int) == 1
    symbol.secondarySymbols = (response["key.secondary_symbols"] as? [[String: Any]] ?? []).compactMap { item in
      guard let usr = item["key.usr"] as? String, let name = item["key.name"] as? String,
        let type = item["key.typename"] as? String, let kind = item["key.kind"] as? String else { return nil }
      var secondary = CompilerSymbol(usr: usr, name: name, type: type, kind: kind,
        declarationOffset: item["key.offset"] as? Int)
      secondary.moduleName = item["key.modulename"] as? String
      secondary.typeUSR = item["key.typeusr"] as? String
      secondary.isSynthesized = (item["key.is_synthesized"] as? Int) == 1
      return secondary
    }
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
    for (path, data) in snapshots {
      guard try Data(contentsOf: URL(fileURLWithPath: path)) == data else {
        throw SwiftCompilerError("Swift source changed after opening compiler session: \(path)")
      }
    }
  }
}

// MARK: - SourceKit requests

enum SourceKitRequest {
  // Swift initializes static stored properties exactly once, including with
  // concurrent callers. SourceKit owns the service for the process lifetime.
  private static let initialized: Void = sourcekitd_initialize()

  static func send(
    _ request: String,
    strings: [String: String] = [:],
    integers: [String: Int] = [:],
    arrays: [String: [String]] = [:]
  ) throws -> [String: Any] {
    _ = initialized
    guard let object = sourcekitd_request_dictionary_create(nil, nil, 0) else {
      throw SwiftCompilerError("SourceKit could not allocate a request")
    }
    defer { sourcekitd_request_release(object) }
    sourcekitd_request_dictionary_set_uid(object, uid("key.request"), uid(request))
    for (key, value) in strings {
      sourcekitd_request_dictionary_set_string(object, uid(key), value)
    }
    for (key, value) in integers {
      sourcekitd_request_dictionary_set_int64(object, uid(key), Int64(value))
    }
    for (key, values) in arrays {
      guard let array = sourcekitd_request_array_create(nil, 0) else {
        throw SwiftCompilerError("SourceKit could not allocate request arguments")
      }
      for value in values {
        // SOURCEKITD_ARRAY_APPEND is size_t(-1); setting index zero on an empty
        // XPC-backed SourceKit array is API misuse rather than an append.
        sourcekitd_request_array_set_string(array, -1, value)
      }
      sourcekitd_request_dictionary_set_value(object, uid(key), array)
      sourcekitd_request_release(array)
    }
    guard let response = sourcekitd_send_request_sync(object) else {
      throw SwiftCompilerError("SourceKit returned no response")
    }
    defer { sourcekitd_response_dispose(response) }
    if sourcekitd_response_is_error(response) {
      let reason = sourcekitd_response_error_get_description(response).map(String.init(cString:))
      throw SwiftCompilerError(reason ?? "SourceKit request failed")
    }
    guard let json = sourcekitd_variant_json_description_copy(sourcekitd_response_get_value(response)) else {
      throw SwiftCompilerError("SourceKit returned no response value")
    }
    defer { free(json) }
    let data = Data(bytes: json, count: strlen(json))
    guard let result = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
      throw SwiftCompilerError("SourceKit returned a non-dictionary response")
    }
    return result
  }

  private static func uid(_ string: String) -> sourcekitd_uid_t? {
    sourcekitd_uid_get_from_cstr(string)
  }
}

// MARK: - Binding reports

public enum CompilerBindings {
  public static func load(sourcePath: String, moduleName: String) throws -> BindingReport {
    let session = try CompilerSession(sourcePath: sourcePath, moduleName: moduleName)
    // Publish only facts from the same source snapshot accepted by swiftc.
    try SwiftCompiler.typecheck(arguments: SwiftCompiler.arguments(sourcePath: session.sourcePath, moduleName: moduleName))
    try session.validateSnapshot()
    return session.report
  }

  static func collect(source: String, moduleName: String, arguments: [String]) throws -> BindingReport {
    do {
      let entities = try SourceKitBridge.entities(sourcePath: source, arguments: arguments)
      let types = try SourceKitBridge.types(sourcePath: source, arguments: arguments)
      return BindingReport(
        source: source,
        module: moduleName,
        declarations: declarations(in: entities),
        references: references(in: entities),
        types: stableTypes(types)
      )
    } catch {
      throw CompilerBindingError.sourceKit(source: source, reason: String(describing: error))
    }
  }

  private static func declarations(in entities: [IndexedEntity]) -> [CompilerDeclaration] {
    let values = entities.compactMap { entity -> CompilerDeclaration? in
      guard entity.role == .declaration else { return nil }
      return CompilerDeclaration(
        usr: entity.usr,
        name: entity.name,
        kind: entity.kind,
        line: entity.line,
        column: entity.column
      )
    }
    return Array(Set(values)).sorted(by: declarationOrder)
  }

  private static func references(in entities: [IndexedEntity]) -> [CompilerReference] {
    let values = entities.compactMap { entity -> CompilerReference? in
      guard entity.role == .reference else { return nil }
      return CompilerReference(
        targetUSR: entity.usr,
        name: entity.name,
        kind: entity.kind,
        line: entity.line,
        column: entity.column
      )
    }
    return Array(Set(values)).sorted(by: referenceOrder)
  }

  private static func stableTypes(_ values: [CompilerTypeFact]) -> [CompilerTypeFact] {
    Array(Set(values)).sorted {
      ($0.offset, $0.length, $0.kind.rawValue, $0.type)
        < ($1.offset, $1.length, $1.kind.rawValue, $1.type)
    }
  }

  private static func declarationOrder(_ lhs: CompilerDeclaration, _ rhs: CompilerDeclaration) -> Bool {
    (lhs.line, lhs.column, lhs.kind, lhs.usr, lhs.name)
      < (rhs.line, rhs.column, rhs.kind, rhs.usr, rhs.name)
  }

  private static func referenceOrder(_ lhs: CompilerReference, _ rhs: CompilerReference) -> Bool {
    (lhs.line, lhs.column, lhs.kind, lhs.targetUSR, lhs.name)
      < (rhs.line, rhs.column, rhs.kind, rhs.targetUSR, rhs.name)
  }
}

public enum CompilerBindingError: Error, CustomStringConvertible, Sendable {
  case sourceNotFound(String)
  case sourceKit(source: String, reason: String)

  public var description: String {
    switch self {
    case .sourceNotFound(let path):
      "source file not found: '\(path)'"
    case .sourceKit(let source, let reason):
      "SourceKit failed for '\(source)': \(reason)"
    }
  }
}

struct IndexedEntity: Sendable {
  enum Role: Sendable {
    case declaration
    case reference
  }

  let role: Role
  let usr: String
  let name: String
  let kind: String
  let line: Int
  let column: Int
}

enum SourceKitBridge {
  static func entities(sourcePath: String, arguments: [String]) throws -> [IndexedEntity] {
    let response = try SourceKitRequest.send(
      "source.request.indexsource", strings: ["key.sourcefile": sourcePath],
      arrays: ["key.compilerargs": arguments])
    guard let roots = response["key.entities"] as? [[String: Any]] else {
      return []
    }
    return roots.flatMap(flatten)
  }

  static func types(sourcePath: String, arguments: [String]) throws -> [CompilerTypeFact] {
    try typeResults(
      request: "source.request.expression.type",
      resultKey: "key.expression_type_list",
      sourcePath: sourcePath,
      arguments: arguments
    ).compactMap { typeFact($0, kind: .expression) }
      + typeResults(
        request: "source.request.variable.type",
        resultKey: "key.variable_type_list",
        sourcePath: sourcePath,
        arguments: arguments
      ).compactMap { typeFact($0, kind: .variable) }
  }

  private static func typeResults(
    request: String,
    resultKey: String,
    sourcePath: String,
    arguments: [String]
  ) throws -> [[String: Any]] {
    let response = try SourceKitRequest.send(request,
      strings: ["key.sourcefile": sourcePath],
      integers: ["key.fully_qualified": 1],
      arrays: ["key.compilerargs": arguments, "key.expectedtypes": []])
    return response[resultKey] as? [[String: Any]] ?? []
  }

  private static func flatten(_ item: [String: Any]) -> [IndexedEntity] {
    let current = entity(item).map { [$0] } ?? []
    let children = (item["key.entities"] as? [[String: Any]] ?? [])
      .flatMap(flatten)
    return current + children
  }

  private static func entity(_ item: [String: Any]) -> IndexedEntity? {
    guard
      let usr = item["key.usr"] as? String,
      let kind = item["key.kind"] as? String,
      let line = item["key.line"] as? Int,
      let column = item["key.column"] as? Int,
      let role = role(kind)
    else { return nil }

    return IndexedEntity(
      role: role,
      usr: usr,
      name: item["key.name"] as? String ?? "",
      kind: kind,
      line: Int(line),
      column: Int(column)
    )
  }

  private static func role(_ kind: String) -> IndexedEntity.Role? {
    if kind.contains(".decl.") { return .declaration }
    if kind.contains(".ref.") { return .reference }
    return nil
  }

  private static func typeFact(
    _ item: [String: Any],
    kind: CompilerTypeFactKind
  ) -> CompilerTypeFact? {
    let prefix = kind == .expression ? "key.expression" : "key.variable"
    guard
      let offset = item["\(prefix)_offset"] as? Int,
      let length = item["\(prefix)_length"] as? Int,
      let type = item["\(prefix)_type"] as? String
    else { return nil }
    return CompilerTypeFact(
      kind: kind,
      offset: Int(offset),
      length: Int(length),
      type: type
    )
  }

}
