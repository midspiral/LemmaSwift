import CSourceKit
import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif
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

/// Build settings supplied by the caller, shared by swiftc and SourceKit.
/// Relative search paths are resolved by the compiler against workingDirectory.
public struct SwiftCompilationContext: Equatable, Sendable {
  public let arguments: [String]
  public let workingDirectory: String?

  public init(arguments: [String] = [], workingDirectory: String? = nil) {
    self.arguments = arguments
    self.workingDirectory = workingDirectory
  }
}

enum SwiftCompiler {
  static func arguments(sourcePath: String, moduleName: String, sourcePaths: [String]? = nil,
    context: SwiftCompilationContext = .init()) throws -> [String] {
    let contextArguments = try resolvedContextArguments(context)
    try validateIntegerTarget(arguments: contextArguments)
    return ["-module-name", moduleName, "-parse-as-library"] + contextArguments + (sourcePaths ?? [sourcePath])
  }

  // Resolve discovered defaults once for a complete-module translation. Its
  // original-source check and all later SourceKit sessions use the same SDK.
  static func resolvedContext(_ context: SwiftCompilationContext) throws -> SwiftCompilationContext {
    var arguments = try resolvedContextArguments(context)
    var workingDirectory: String?
    if context.workingDirectory != nil, let index = arguments.lastIndex(of: "-working-directory") {
      workingDirectory = arguments[index + 1]
      arguments.removeSubrange(index...(index + 1))
    }
    return SwiftCompilationContext(arguments: arguments, workingDirectory: workingDirectory)
  }

  // Deliberately accept build context, not a second compiler command. An
  // allowlist prevents actions, outputs, response files, source inputs, and
  // arbitrary frontend forwarding from overriding the original-source check.
  static func resolvedContextArguments(_ context: SwiftCompilationContext) throws -> [String] {
    let valueFlags: Set<String> = [
      "-target", "-target-variant", "-sdk", "-I", "-F", "-Fsystem", "-D", "-L", "-l",
      "-swift-version", "-strict-concurrency", "-enable-upcoming-feature", "-disable-upcoming-feature",
      "-enable-experimental-feature", "-disable-experimental-feature", "-module-cache-path",
      "-import-objc-header", "-resource-dir", "-clang-target", "-Xcc",
    ]
    let switchFlags: Set<String> = [
      "-enable-library-evolution", "-enable-testing", "-enable-objc-interop", "-disable-objc-interop",
      "-warn-concurrency", "-warnings-as-errors", "-suppress-warnings",
      "-application-extension", "-import-underlying-module", "-Onone", "-O", "-Osize",
    ]
    var arguments: [String] = []
    var sdk: String?
    var target: String?
    var index = 0
    while index < context.arguments.count {
      let argument = context.arguments[index]
      guard !argument.isEmpty, !argument.hasPrefix("@"), argument.hasPrefix("-") else {
        throw SwiftCompilerError("compilerArguments must contain compiler-context flags, not source inputs or response files: \(argument)")
      }
      let pieces = argument.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
      let flag = String(pieces[0])
      var value: String?
      if valueFlags.contains(flag) {
        if pieces.count == 2 {
          value = String(pieces[1])
        } else {
          index += 1
          guard index < context.arguments.count else {
            throw SwiftCompilerError("compilerArguments flag needs a value: \(flag)")
          }
          value = context.arguments[index]
        }
        guard let value, !value.isEmpty, !value.hasPrefix("@"),
          flag == "-Xcc" || !value.hasPrefix("-") else {
          throw SwiftCompilerError("invalid compilerArguments value for \(flag)")
        }
        if flag == "-Xcc" { try validateClangArgument(value) }
        arguments += [flag, value]
        if flag == "-sdk" {
          guard sdk == nil else { throw SwiftCompilerError("compilerArguments repeats -sdk") }
          sdk = value
        }
        if flag == "-target" {
          guard target == nil else { throw SwiftCompilerError("compilerArguments repeats -target") }
          target = value
        }
      } else if switchFlags.contains(argument) {
        arguments.append(argument)
      } else if ["-I", "-F", "-D"].contains(where: { argument.hasPrefix($0) && argument.count > $0.count }) {
        // Swift supports the conventional -Ipath and -DNAME spellings.
        let prefix = String(argument.prefix(2))
        let suffix = String(argument.dropFirst(2))
        guard !suffix.hasPrefix("@"), !suffix.hasPrefix("-") else {
          throw SwiftCompilerError("invalid compilerArguments value for \(prefix)")
        }
        arguments += [prefix, suffix]
      } else {
        throw SwiftCompilerError("unsupported compilerArguments flag: \(argument); supply only compiler-context settings")
      }
      index += 1
    }
    if let workingDirectory = context.workingDirectory {
      let directory = URL(fileURLWithPath: workingDirectory).standardizedFileURL.path
      var isDirectory: ObjCBool = false
      guard FileManager.default.fileExists(atPath: directory, isDirectory: &isDirectory), isDirectory.boolValue else {
        throw SwiftCompilerError("compiler working directory does not exist: \(directory)")
      }
      arguments += ["-working-directory", directory]
    }
    #if os(macOS)
    // A caller's SDK wins. A non-macOS target must supply its own SDK; silently
    // injecting macOS here would check a different program than its build.
    if sdk == nil, target == nil || target?.contains("-apple-macos") == true {
      let defaultSDK = try output("/usr/bin/xcrun", ["--sdk", "macosx", "--show-sdk-path"])
      guard !defaultSDK.isEmpty, FileManager.default.fileExists(atPath: defaultSDK) else {
        throw SwiftCompilerError("could not locate the macOS SDK")
      }
      arguments += ["-sdk", defaultSDK]
    }
    #endif
    return arguments
  }

  private static func validateClangArgument(_ argument: String) throws {
    // Clang importer flags are useful for real bridging headers. They may not
    // introduce a second action, response file, output, or plugin invocation.
    let flag = argument.split(separator: "=", maxSplits: 1).first.map(String.init) ?? argument
    let forbidden: Set<String> = ["-o", "-c", "-S", "-E", "-cc1", "-cc1as", "-emit-ast", "-Xclang",
      "-load", "-plugin", "-add-plugin", "-fpass-plugin", "-working-directory", "--"]
    guard !forbidden.contains(flag), !argument.hasPrefix("-fplugin"),
      !argument.hasPrefix("-o") || argument.hasPrefix("-objc") else {
      throw SwiftCompilerError("unsupported Clang compiler-context flag: \(argument)")
    }
  }

  private static func validateIntegerTarget(arguments: [String]) throws {
    // Ask the selected toolchain about the effective target, rather than using
    // the host process's Int width when the caller is cross-compiling.
    let targetFlags: Set<String> = ["-target", "-target-variant", "-sdk", "-working-directory", "-resource-dir"]
    let switchFlags: Set<String> = [
      "-enable-library-evolution", "-enable-testing", "-enable-objc-interop", "-disable-objc-interop",
      "-warn-concurrency", "-warnings-as-errors", "-suppress-warnings",
      "-application-extension", "-import-underlying-module", "-Onone", "-O", "-Osize",
    ]
    var targetArguments: [String] = []
    var index = 0
    while index < arguments.count {
      if targetFlags.contains(arguments[index]), index + 1 < arguments.count {
        targetArguments += [arguments[index], arguments[index + 1]]
        index += 2
      } else { index += switchFlags.contains(arguments[index]) ? 1 : 2 }
    }
    let info = try output(try executable().path, ["-print-target-info"] + targetArguments)
    guard let data = info.data(using: .utf8),
      let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
      let target = json["target"] as? [String: Any],
      let triple = target["triple"] as? String else {
      throw SwiftCompilerError("Swift compiler did not report its effective target")
    }
    if let width = target["pointerWidthInBits"] as? Int {
      guard width == 64 else {
        throw SwiftCompilerError("The verification model requires a 64-bit Swift Int target: \(triple)")
      }
    } else {
      // Older toolchains do not report pointerWidthInBits. Reject unknown or
      // 32-bit architectures, including arm64_32, instead of guessing.
      let architectures: Set<String> = ["arm64", "arm64e", "aarch64", "aarch64_be", "x86_64",
        "powerpc64", "powerpc64le", "s390x", "sparcv9", "riscv64", "wasm64", "mips64", "mips64el", "loongarch64"]
      guard let architecture = triple.split(separator: "-").first, architectures.contains(String(architecture)) else {
        throw SwiftCompilerError("The verification model requires a known 64-bit Swift Int target: \(triple)")
      }
    }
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
  static func executable() throws -> URL {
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

  static func version() throws -> String {
    try output(try executable().path, ["--version"])
  }

  private static func output(_ executable: String, _ arguments: [String]) throws -> String {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    let output = Pipe()
    process.standardOutput = output
    process.standardError = output
    try process.run()
    let data = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
      let diagnostics = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
      throw SwiftCompilerError(diagnostics.isEmpty ? "toolchain discovery failed: \(executable)" : diagnostics)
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
  private var standardArrayIndexConfirmed = false

  // Query-only: callers own the standalone swiftc check of original sources.
  // SourceKit still performs semantic analysis; missing types and bindings are
  // not synthesized here, including for generated specification helpers.
  public init(sourcePath: String, moduleName: String, sourcePaths: [String]? = nil,
    context: SwiftCompilationContext = .init()) throws {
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
    let compilerArguments = try SwiftCompiler.arguments(sourcePath: source, moduleName: moduleName,
      sourcePaths: sourcePaths, context: context)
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

  // Callback parameter references may lack a declaration-level variable fact
  // (notably $0). The caller opts in only while binding a checked callback;
  // SourceKit must still supply its identity and an exact use-site type fact.
  // Contextual results never enter the ordinary symbol cache.
  public func symbol(at offset: Int, contextualParameterLength: Int? = nil) throws -> CompilerSymbol {
    try validateSnapshot()
    guard offset >= 0, offset < snapshot.count else {
      throw SwiftCompilerError("compiler cursor offset outside source: \(offset)")
    }
    if contextualParameterLength == nil, let cached = symbols[offset] { return cached }
    let response = try SourceKitRequest.send("source.request.cursorinfo",
      strings: ["key.sourcefile": sourcePath],
      integers: ["key.offset": offset, "key.cancel_on_subsequent_request": 0],
      arrays: ["key.compilerargs": arguments])
    try validateSnapshot()
    guard let usr = response["key.usr"] as? String, !usr.isEmpty,
      let name = response["key.name"] as? String,
      let kind = response["key.kind"] as? String else {
      throw SwiftCompilerError("SourceKit has no complete symbol at UTF-8 offset \(offset)")
    }
    let displayType = response["key.typename"] as? String
    let declarationOffset = response["key.offset"] as? Int
    let contextualType: String?
    if let length = contextualParameterLength {
      guard length > 0, length <= snapshot.count - offset,
        kind == "source.lang.swift.ref.var.local", declarationOffset != nil else {
        throw SwiftCompilerError("SourceKit has no contextual parameter reference at \(offset)")
      }
      let types = Set(report.types.filter {
        $0.kind == .expression && $0.offset == offset && $0.length == length
      }.map(\.type))
      guard types.count == 1 else {
        throw SwiftCompilerError("SourceKit has no unique contextual parameter type at \(offset)")
      }
      contextualType = types.first
    } else { contextualType = nil }
    guard displayType != nil || contextualType != nil else {
      throw SwiftCompilerError("SourceKit has no complete symbol at UTF-8 offset \(offset)")
    }
    // Cursor display types erase qualification: both generic <Int> and Swift.Int
    // appear as "Int". Exact variable facts preserve the compiler's distinction.
    let isLocal = kind.hasSuffix(".var.local") || kind.hasSuffix(".var.parameter")
    let variableTypes = isLocal ? report.types.filter {
      $0.kind == .variable && $0.offset == declarationOffset
        && $0.length == response["key.length"] as? Int
    }.map(\.type) : []
    let canonicalTypes = Set(variableTypes)
    guard !isLocal || canonicalTypes.count == 1 || (canonicalTypes.isEmpty && contextualType != nil) else {
      throw SwiftCompilerError("SourceKit has no unique canonical variable type at \(offset)")
    }
    if let contextualType, let canonical = canonicalTypes.first, canonical != contextualType {
      throw SwiftCompilerError("SourceKit contextual parameter type disagrees with its declaration at \(offset)")
    }
    guard let type = canonicalTypes.first ?? contextualType ?? displayType else {
      throw SwiftCompilerError("SourceKit has no complete symbol at UTF-8 offset \(offset)")
    }
    var symbol = CompilerSymbol(usr: usr, name: name, type: type,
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
    if contextualParameterLength == nil { symbols[offset] = symbol }
    return symbol
  }

  // Query the actual standard-library alias by identity, not an Index suffix.
  // The compiler's declaration reference must identify Swift.Int itself.
  public func validateStandardArrayIndex() throws {
    try validateSnapshot()
    if standardArrayIndexConfirmed { return }
    let response = try SourceKitRequest.send("source.request.cursorinfo",
      strings: ["key.sourcefile": sourcePath, "key.usr": "s:Sa5Indexa"],
      integers: ["key.cancel_on_subsequent_request": 0],
      arrays: ["key.compilerargs": arguments])
    try validateSnapshot()
    guard response["key.usr"] as? String == "s:Sa5Indexa",
      response["key.modulename"] as? String == "Swift",
      response["key.kind"] as? String == "source.lang.swift.decl.typealias",
      response["key.typename"] as? String == "Int.Type",
      let declaration = response["key.fully_annotated_decl"] as? String else {
      throw SwiftCompilerError("SourceKit did not confirm the standard Swift.Array.Index alias")
    }
    let references = CompilerAliasReferences()
    let parser = XMLParser(data: Data(declaration.utf8))
    parser.delegate = references
    guard parser.parse(), references.root == "decl.typealias", references.usrs == ["s:Si"] else {
      throw SwiftCompilerError("SourceKit did not identify Swift.Int as Swift.Array.Index")
    }
    standardArrayIndexConfirmed = true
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

private final class CompilerAliasReferences: NSObject, XMLParserDelegate {
  var root: String?
  var usrs: [String] = []

  func parser(_ parser: XMLParser, didStartElement elementName: String,
    namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
    if root == nil { root = elementName }
    if elementName.hasPrefix("ref.") { usrs.append(attributes["usr"] ?? "") }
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
