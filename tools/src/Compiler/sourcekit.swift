import CSourceKit
import Dispatch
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

/// Compiler-resolved protocol witness thunk targets extracted from `swiftc -emit-silgen`.
struct NominalWitnessTargets: Equatable, Sendable {
  var equalsCallee: String?
  var hashIntoCallee: String?
  var hashValueCallee: String?
  var rawHashValueCallee: String?
  var rawValueGetterCallee: String?
  var lessThanCallee: String?
  var lessOrEqualCallee: String?
  var greaterOrEqualCallee: String?
  var greaterThanCallee: String?
}

struct WitnessTableEvidence: Sendable {
  enum RequirementKind: Sendable {
    case equals
    case hashInto
    case hashValue
    case rawHashValue
    case rawValueGetter
    case lessThan
    case lessOrEqual
    case greaterOrEqual
    case greaterThan
  }

  /// Each entry maps a witness thunk symbol (starting with `$s`) to its requirement kind and callee (`$s...`).
  let thunkCallees: [(thunk: String, kind: RequirementKind, callee: String?)]
  /// Every `function_ref @$...` appearing inside each witness callee's SIL body (keyed by `$s...`).
  let calleeFunctionRefs: [String: [String]]

  static func parse(_ sil: String) -> WitnessTableEvidence {
    func mangledSymbol(in line: String, after marker: String) -> String? {
      guard let range = line.range(of: marker) else { return nil }
      let sym = line[range.upperBound...].prefix { !$0.isWhitespace }
      return sym.isEmpty ? nil : "$" + sym
    }
    let methodKinds: [(String, RequirementKind)] = [
      ("method #Equatable.\"==\":", .equals),
      ("method #Hashable.hash:", .hashInto),
      ("method #Hashable.hashValue!getter:", .hashValue),
      ("method #Hashable._rawHashValue:", .rawHashValue),
      ("method #RawRepresentable.rawValue!getter:", .rawValueGetter),
      ("method #Comparable.\"<\":", .lessThan),
      ("method #Comparable.\"<=\":", .lessOrEqual),
      ("method #Comparable.\">=\":", .greaterOrEqual),
      ("method #Comparable.\">\":", .greaterThan),
    ]
    var pendingThunks: [String: RequirementKind] = [:]
    var thunkOrder: [(thunk: String, kind: RequirementKind)] = []
    var inWitnessTable = false
    let lines = sil.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    for line in lines {
      if line.hasPrefix("sil_witness_table ") { inWitnessTable = true; continue }
      guard inWitnessTable else { continue }
      let trimmed = line.trimmingCharacters(in: .whitespaces)
      if trimmed == "}" { inWitnessTable = false; continue }
      if let kind = methodKinds.first(where: { trimmed.hasPrefix($0.0) })?.1,
        let thunk = mangledSymbol(in: trimmed, after: " : @$"),
        pendingThunks[thunk] == nil {
        pendingThunks[thunk] = kind
        thunkOrder.append((thunk, kind))
      }
    }

    var resolved: [String: String] = [:]
    var activeThunk: String? = nil
    for line in lines {
      if activeThunk == nil {
        if line.hasPrefix("sil "), let full = mangledSymbol(in: line, after: "@$"), pendingThunks[full] != nil {
          activeThunk = full
        }
      } else if let ref = mangledSymbol(in: line, after: "function_ref @$") {
        resolved[activeThunk!] = ref
        activeThunk = nil
      } else if line.hasPrefix("}") {
        activeThunk = nil
      }
    }

    // Collect every `function_ref @$...` inside the bodies of all resolved witness callees
    // so we can audit comparisons inside synthesized `__derived_*_equals`, `hash(into:)`,
    // and `rawValue.getter` bodies.
    let targetCallees = Set(resolved.values)
    var calleeFunctionRefs: [String: [String]] = [:]
    var activeCallee: String? = nil
    var activeRefs: [String] = []
    for line in lines {
      if activeCallee == nil {
        if line.hasPrefix("sil "), let full = mangledSymbol(in: line, after: "@$"),
          targetCallees.contains(full), !line.trimmingCharacters(in: .whitespaces).hasSuffix(")"), line.contains("{") {
          activeCallee = full
          activeRefs = []
        }
      } else {
        if let ref = mangledSymbol(in: line, after: "function_ref @$") { activeRefs.append(ref) }
        if line.hasPrefix("}") {
          calleeFunctionRefs[activeCallee!] = activeRefs
          activeCallee = nil
          activeRefs = []
        }
      }
    }

    return WitnessTableEvidence(
      thunkCallees: thunkOrder.map { ($0.thunk, $0.kind, resolved[$0.thunk]) },
      calleeFunctionRefs: calleeFunctionRefs)
  }

  func functionRefs(in callee: String) -> [String]? {
    calleeFunctionRefs[callee]
  }

  /// Return the protocol witness targets for a local nominal with USR `typeID` (e.g. `s:3App4GoodV`).
  func targets(forNominalUSR typeID: String) -> NominalWitnessTargets {
    guard typeID.hasPrefix("s:") else { return NominalWitnessTargets() }
    let mangled = String(typeID.dropFirst(2))
    let prefix = "$s" + mangled
    var result = NominalWitnessTargets()
    for entry in thunkCallees where entry.thunk.hasPrefix(prefix) {
      let remainder = entry.thunk.dropFirst(prefix.count)
      // Non-generic nominal witness thunk starts with `SQ` / `SH` / `SY`;
      // generic nominal witness thunk starts with `y` (`y...G` generic args) followed by `SQ` / `SH` / `SY`.
      // Reject digits so an outer nominal never matches a nested nominal's witness table.
      let protoTag: String
      switch entry.kind {
      case .equals: protoTag = "SQ"
      case .hashInto, .hashValue, .rawHashValue: protoTag = "SH"
      case .rawValueGetter: protoTag = "SY"
      case .lessThan, .lessOrEqual, .greaterOrEqual, .greaterThan: protoTag = "SL"
      }
      let matchesProto = remainder.hasPrefix(protoTag)
        || (remainder.hasPrefix("y") && remainder.contains("G" + protoTag))
      guard matchesProto else { continue }
      switch entry.kind {
      case .equals:
        if result.equalsCallee == nil { result.equalsCallee = entry.callee }
      case .hashInto:
        if result.hashIntoCallee == nil { result.hashIntoCallee = entry.callee }
      case .hashValue:
        if result.hashValueCallee == nil { result.hashValueCallee = entry.callee }
      case .rawHashValue:
        if result.rawHashValueCallee == nil { result.rawHashValueCallee = entry.callee }
      case .rawValueGetter:
        if result.rawValueGetterCallee == nil { result.rawValueGetterCallee = entry.callee }
      case .lessThan:
        if result.lessThanCallee == nil { result.lessThanCallee = entry.callee }
      case .lessOrEqual:
        if result.lessOrEqualCallee == nil { result.lessOrEqualCallee = entry.callee }
      case .greaterOrEqual:
        if result.greaterOrEqualCallee == nil { result.greaterOrEqualCallee = entry.callee }
      case .greaterThan:
        if result.greaterThanCallee == nil { result.greaterThanCallee = entry.callee }
      }
    }
    return result
  }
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

private final class CompilerDiscoveryCache: @unchecked Sendable {
  private let lock = NSLock()
  private var executable: URL?
  private var version: String?
  private var defaultMacOSSDK: String?
  private var validatedTargets: Set<[String]> = []

  func getExecutable() -> URL? { lock.lock(); defer { lock.unlock() }; return executable }
  func setExecutable(_ value: URL) { lock.lock(); executable = value; lock.unlock() }
  func getVersion() -> String? { lock.lock(); defer { lock.unlock() }; return version }
  func setVersion(_ value: String) { lock.lock(); version = value; lock.unlock() }
  func getDefaultMacOSSDK() -> String? { lock.lock(); defer { lock.unlock() }; return defaultMacOSSDK }
  func setDefaultMacOSSDK(_ value: String) { lock.lock(); defaultMacOSSDK = value; lock.unlock() }
  func hasValidatedTarget(_ args: [String]) -> Bool { lock.lock(); defer { lock.unlock() }; return validatedTargets.contains(args) }
  func markValidatedTarget(_ args: [String]) { lock.lock(); validatedTargets.insert(args); lock.unlock() }
}

enum SwiftCompiler {
  private static let cache = CompilerDiscoveryCache()

  private static let switchFlags: Set<String> = [
    "-enable-library-evolution", "-enable-testing", "-enable-objc-interop", "-disable-objc-interop",
    "-warn-concurrency", "-warnings-as-errors", "-suppress-warnings",
    "-application-extension", "-import-underlying-module", "-Onone", "-O", "-Osize",
  ]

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
      let defaultSDK: String
      if let cached = cache.getDefaultMacOSSDK() {
        defaultSDK = cached
      } else {
        let discovered = try output("/usr/bin/xcrun", ["--sdk", "macosx", "--show-sdk-path"])
        guard !discovered.isEmpty, FileManager.default.fileExists(atPath: discovered) else {
          throw SwiftCompilerError("could not locate the macOS SDK")
        }
        cache.setDefaultMacOSSDK(discovered)
        defaultSDK = discovered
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
      "-load", "-plugin", "-add-plugin", "-fpass-plugin", "-working-directory", "--",
      "-M", "-MM", "-MD", "-MMD", "-MF", "-MG", "-MP", "-MT", "-MQ"]
    guard !forbidden.contains(flag), !argument.hasPrefix("-fplugin"),
      !argument.hasPrefix("-o") || argument.hasPrefix("-objc") else {
      throw SwiftCompilerError("unsupported Clang compiler-context flag: \(argument)")
    }
  }

  private static func validateIntegerTarget(arguments: [String]) throws {
    // Ask the selected toolchain about the effective target, rather than using
    // the host process's Int width when the caller is cross-compiling.
    let targetFlags: Set<String> = ["-target", "-target-variant", "-sdk", "-working-directory", "-resource-dir"]
    var targetArguments: [String] = []
    var index = 0
    while index < arguments.count {
      if targetFlags.contains(arguments[index]), index + 1 < arguments.count {
        targetArguments += [arguments[index], arguments[index + 1]]
        index += 2
      } else { index += switchFlags.contains(arguments[index]) ? 1 : 2 }
    }
    if cache.hasValidatedTarget(targetArguments) { return }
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
    cache.markValidatedTarget(targetArguments)
  }

  private static func runSwiftc(arguments: [String], defaultError: String, failurePrefix: String? = nil) throws {
    let process = Process()
    process.executableURL = try executable()
    process.arguments = arguments
    let diagnostics = Pipe()
    process.standardOutput = FileHandle.nullDevice
    process.standardError = diagnostics
    try process.run()
    let data = diagnostics.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationReason == .exit, process.terminationStatus == 0 else {
      let message = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
      let detail = message.isEmpty ? defaultError : message
      throw SwiftCompilerError(failurePrefix.map { "\($0)\(detail)" } ?? detail)
    }
  }

  // SourceKit may return partial facts for invalid Swift. Translation checks the
  // original program here, before adding its specification-query helpers.
  static func typecheck(arguments: [String]) throws {
    try runSwiftc(arguments: ["-typecheck"] + arguments, defaultError: "swiftc typecheck failed")
  }

  /// Run `swiftc -emit-silgen -whole-module-optimization` on the original module
  /// sources and parse protocol witness thunk targets for `Equatable` and `Hashable`.
  static func emitWitnessTableEvidence(arguments: [String]) throws -> WitnessTableEvidence {
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("LemmaSwift-silgen-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }
    let silURL = tempDir.appendingPathComponent("module.sil")
    try runSwiftc(
      arguments: ["-emit-silgen", "-whole-module-optimization", "-o", silURL.path] + arguments,
      defaultError: "swiftc -emit-silgen failed")
    return WitnessTableEvidence.parse(String(decoding: try Data(contentsOf: silURL), as: UTF8.self))
  }

  static func stubCompilerArguments(from contextArguments: [String], outputDirectory: String) -> [String] {
    let forwardValueFlags: Set<String> = [
      "-target", "-target-variant", "-sdk", "-F", "-Fsystem", "-I", "-D",
      "-swift-version", "-module-cache-path", "-resource-dir", "-clang-target", "-working-directory",
    ]
    let forwardSwitchFlags: Set<String> = [
      "-enable-library-evolution", "-enable-objc-interop", "-disable-objc-interop", "-application-extension",
    ]
    var stubArgs: [String] = []
    var index = 0
    while index < contextArguments.count {
      let arg = contextArguments[index]
      if forwardValueFlags.contains(arg), index + 1 < contextArguments.count {
        stubArgs += [arg, contextArguments[index + 1]]
        index += 2
      } else if forwardSwitchFlags.contains(arg) {
        stubArgs.append(arg)
        index += 1
      } else if switchFlags.contains(arg) {
        index += 1
      } else {
        index += 2
      }
    }
    return stubArgs + ["-I", outputDirectory]
  }

  static func emitStubModule(name: String, sourcePath: String, outputDirectory: String,
    contextArguments: [String]) throws {
    let stubArgs = stubCompilerArguments(from: contextArguments, outputDirectory: outputDirectory)
    let outputPath = URL(fileURLWithPath: outputDirectory).appendingPathComponent("\(name).swiftmodule").path
    try runSwiftc(
      arguments: ["-emit-module", "-module-name", name, "-parse-as-library"]
        + stubArgs + ["-emit-module-path", outputPath, sourcePath],
      defaultError: sourcePath,
      failurePrefix: "Failed to compile stub module '\(name)':\n")
  }

  // Select swiftc beside the loaded SourceKit library, so a PATH change after
  // building cannot pair one compiler's typecheck with another's binding facts.
  static func executable() throws -> URL {
    if let cached = cache.getExecutable() { return cached }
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
    cache.setExecutable(compiler)
    return compiler
  }

  static func version() throws -> String {
    if let cached = cache.getVersion() { return cached }
    let discovered = try output(try executable().path, ["--version"])
    cache.setVersion(discovered)
    return discovered
  }

  static func output(_ executable: String, _ arguments: [String]) throws -> String {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    let stdoutPipe = Pipe()
    let stderrPipe = Pipe()
    process.standardOutput = stdoutPipe
    process.standardError = stderrPipe
    try process.run()
    let stderrBox = LockedDataBox()
    let stderrGroup = DispatchGroup()
    stderrGroup.enter()
    DispatchQueue.global(qos: .userInitiated).async {
      stderrBox.data = stderrPipe.fileHandleForReading.readDataToEndOfFile()
      stderrGroup.leave()
    }
    let stdoutData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
    stderrGroup.wait()
    process.waitUntilExit()
    let stdoutText = String(decoding: stdoutData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    let stderrText = String(decoding: stderrBox.data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    guard process.terminationReason == .exit, process.terminationStatus == 0 else {
      let diagnostics = [stderrText, stdoutText].filter { !$0.isEmpty }.joined(separator: "\n")
      throw SwiftCompilerError(diagnostics.isEmpty ? "toolchain discovery failed: \(executable)" : diagnostics)
    }
    return stdoutText
  }
}

private final class LockedDataBox: @unchecked Sendable {
  var data = Data()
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
  private struct SpanKey: Hashable {
    let offset: Int
    let length: Int
  }

  private struct LineColKey: Hashable {
    let line: Int
    let column: Int
  }

  public let sourcePath: String
  public let sourceText: String
  public let report: BindingReport
  private let snapshot: Data
  private let arguments: [String]
  private let snapshots: [String: Data]
  private var symbols: [Int: CompilerSymbol] = [:]
  private let uniqueTypesBySpan: [SpanKey: String]
  private let uniqueVariableTypesBySpan: [SpanKey: String]
  private let constructorRefUSRsByLineCol: [LineColKey: [String]]
  private let moduleRefLineCols: Set<LineColKey>
  private let lineStartOffsets: [Int]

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

    // Pre-index type facts, constructor references, and line starts once for O(1) / O(log L) queries.
    var allSpans: [SpanKey: String?] = [:]
    var varSpans: [SpanKey: String?] = [:]
    allSpans.reserveCapacity(report.types.count)
    for fact in report.types {
      let key = SpanKey(offset: fact.offset, length: fact.length)
      if let existing = allSpans[key] {
        if existing != fact.type { allSpans[key] = .some(nil) }
      } else {
        allSpans[key] = .some(fact.type)
      }
      if fact.kind == .variable {
        if let existing = varSpans[key] {
          if existing != fact.type { varSpans[key] = .some(nil) }
        } else {
          varSpans[key] = .some(fact.type)
        }
      }
    }
    var uniqueAll: [SpanKey: String] = [:]
    uniqueAll.reserveCapacity(allSpans.count)
    for (k, v) in allSpans { if let v { uniqueAll[k] = v } }
    var uniqueVar: [SpanKey: String] = [:]
    uniqueVar.reserveCapacity(varSpans.count)
    for (k, v) in varSpans { if let v { uniqueVar[k] = v } }
    self.uniqueTypesBySpan = uniqueAll
    self.uniqueVariableTypesBySpan = uniqueVar

    var ctorRefs: [LineColKey: [String]] = [:]
    var modRefs = Set<LineColKey>()
    for ref in report.references {
      if ref.kind.hasSuffix(".function.constructor") {
        ctorRefs[LineColKey(line: ref.line, column: ref.column), default: []].append(ref.targetUSR)
      } else if ref.kind.hasSuffix(".module") {
        modRefs.insert(LineColKey(line: ref.line, column: ref.column))
      }
    }
    self.constructorRefUSRsByLineCol = ctorRefs
    self.moduleRefLineCols = modRefs

    var starts: [Int] = [0]
    for i in 0..<data.count where data[i] == 0x0A {
      starts.append(i + 1)
    }
    self.lineStartOffsets = starts

    try validateSnapshot()
  }

  deinit {
    _ = try? SourceKitRequest.send("source.request.editor.close", strings: ["key.name": sourcePath])
  }

  private func lineCol(at offset: Int) -> LineColKey? {
    guard offset >= 0, offset < snapshot.count else { return nil }
    var lo = 0
    var hi = lineStartOffsets.count - 1
    while lo < hi {
      let mid = (lo + hi + 1) / 2
      if lineStartOffsets[mid] <= offset { lo = mid } else { hi = mid - 1 }
    }
    return LineColKey(line: lo + 1, column: offset - lineStartOffsets[lo] + 1)
  }

  public func constructorRefUSRs(at offset: Int) -> [String] {
    guard let key = lineCol(at: offset) else { return [] }
    return constructorRefUSRsByLineCol[key] ?? []
  }

  public func hasModuleRef(at offset: Int) -> Bool {
    guard let key = lineCol(at: offset) else { return false }
    return moduleRefLineCols.contains(key)
  }

  public func symbol(at offset: Int) throws -> CompilerSymbol {
    guard offset >= 0, offset < snapshot.count else {
      throw SwiftCompilerError("compiler cursor offset outside source: \(offset)")
    }
    if let cached = symbols[offset] { return cached }
    let response = try SourceKitRequest.send("source.request.cursorinfo",
      strings: ["key.sourcefile": sourcePath],
      integers: ["key.offset": offset, "key.cancel_on_subsequent_request": 0],
      arrays: ["key.compilerargs": arguments])
    func decodeSymbol(_ item: [String: Any], typeOverride: String? = nil) -> CompilerSymbol? {
      guard let usr = item["key.usr"] as? String, !usr.isEmpty,
        let name = item["key.name"] as? String,
        let displayType = item["key.typename"] as? String,
        let kind = item["key.kind"] as? String else { return nil }
      var sym = CompilerSymbol(usr: usr, name: name, type: typeOverride ?? displayType,
        kind: kind, declarationOffset: item["key.offset"] as? Int)
      sym.moduleName = item["key.modulename"] as? String
      sym.typeUSR = item["key.typeusr"] as? String
      sym.isSynthesized = (item["key.is_synthesized"] as? Int) == 1
      return sym
    }
    guard let baseSymbol = decodeSymbol(response) else {
      let end = min(snapshot.count, offset + 24)
      let snippet = String(decoding: snapshot[offset..<end], as: UTF8.self).replacingOccurrences(of: "\n", with: "\\n")
      throw SwiftCompilerError("SourceKit has no complete symbol at UTF-8 offset \(offset) near '\(snippet)'")
    }
    // Cursor display types erase qualification: both generic <Int> and Swift.Int
    // appear as "Int". Exact variable facts preserve the compiler's distinction.
    let isLocal = baseSymbol.kind.hasSuffix(".var.local") || baseSymbol.kind.hasSuffix(".var.parameter")
    let canonicalVarType: String?
    if isLocal, let declOffset = baseSymbol.declarationOffset, let declLength = response["key.length"] as? Int {
      canonicalVarType = uniqueVariableTypesBySpan[SpanKey(offset: declOffset, length: declLength)]
    } else {
      canonicalVarType = nil
    }
    guard !isLocal || canonicalVarType != nil else {
      throw SwiftCompilerError("SourceKit has no unique canonical variable type at \(offset)")
    }
    var symbol = decodeSymbol(response, typeOverride: canonicalVarType)!
    symbol.secondarySymbols = (response["key.secondary_symbols"] as? [[String: Any]] ?? [])
      .compactMap { decodeSymbol($0) }
    symbols[offset] = symbol
    return symbol
  }

  public func type(at offset: Int, length: Int) -> String? {
    uniqueTypesBySpan[SpanKey(offset: offset, length: length)]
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
