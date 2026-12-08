// These are compiler-bound catalog checks, independent of Dafny proof claims.
import Foundation
import SwiftSyntax
import SwiftParser
import SwiftOperators

struct TranslationError: Error, CustomStringConvertible {
  let description: String
  init(_ description: String) { self.description = description }
}
func swiftIdentifier(_ token: TokenSyntax) throws -> String {
  guard let name = token.identifier?.name else { throw TranslationError("Not an identifier") }
  return name
}
func parseSwiftSyntax(_ source: String) throws -> SourceFileSyntax {
  try OperatorTable.standardOperators.foldAll(Parser.parse(source: source)).cast(SourceFileSyntax.self)
}

@main struct NominalCatalogTests {
  static func main() throws {
    let root = URL(fileURLWithPath: CommandLine.arguments[1])
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    func session(_ name: String, _ text: String) throws -> CompilerSession {
      let path = root.appendingPathComponent(name + ".swift")
      try Data(text.utf8).write(to: path)
      try SwiftCompiler.typecheck(arguments: SwiftCompiler.arguments(sourcePath: path.path, moduleName: name))
      return try CompilerSession(sourcePath: path.path, moduleName: name)
    }
    func offset(_ text: String, in session: CompilerSession) throws -> Int {
      guard let index = session.sourceText.range(of: text)?.lowerBound else { throw TranslationError("Missing test anchor") }
      return session.sourceText[..<index].utf8.count
    }
    func fails(_ body: () throws -> Void) throws {
      do { try body() } catch { return }
      throw TranslationError("Expected catalog rejection")
    }
    let positive = try session("NominalPositive", """
      struct Sku: Hashable, Sendable { let vendor: Int; let item: Int }
      struct Pair {
        let first: Int
        let second: Int
        init(second: Int, first: Int) { self.first = first; self.second = second }
      }
      enum Namespace { struct Item { let sku: Sku } }
      enum Raw: Int { case one = 1, two }
      enum Payload { case number(Int), labeled(value: Sku) }
      extension Namespace { static func value(_ input: Int) -> Int { input } }
      class Unmodeled { var callback: (() -> Void)? }
      func use() -> Sku { Sku(vendor: 1, item: 2) }
      func pair() -> Pair { Pair(second: 1, first: 2) }
      """)
    let catalog = try NominalCatalog(sessions: [positive])
    let skuID = try catalog.identity(forCompilerSpelling: "NominalPositive.Sku")!
    let sku = try catalog.shape(for: skuID)
    precondition(sku.fields.map(\.compilerType) == ["Swift.Int", "Swift.Int"])
    precondition(sku.equalityReason == nil && sku.hashabilityReason == nil)
    let synthesized = try catalog.construction(at: offset("Sku(vendor:", in: positive), session: positive, argumentCount: 2)
    precondition(synthesized.typeID == skuID && synthesized.argumentFieldIDs == sku.fields.map(\.id))
    try fails { _ = try catalog.construction(at: offset("Sku(vendor:", in: positive), session: positive, argumentCount: 1) }
    let pairID = try catalog.identity(forCompilerSpelling: "NominalPositive.Pair")!
    let pair = try catalog.shape(for: pairID)
    let authored = try catalog.construction(at: offset("Pair(second: 1", in: positive), session: positive, argumentCount: 2)
    precondition(authored.argumentFieldIDs == [pair.fields[1].id, pair.fields[0].id])
    let nested = try catalog.identity(forCompilerSpelling: "NominalPositive.Namespace.Item")
    precondition(nested != nil)
    let namespaceID = try catalog.identity(forCompilerSpelling: "NominalPositive.Namespace")!
    let method = try positive.symbol(at: offset("value(_ input:", in: positive))
    precondition(catalog.owners[method.usr] == namespaceID && catalog.members[method.usr]?.isStatic == true)
    let payload = try catalog.shape(for: catalog.identity(forCompilerSpelling: "NominalPositive.Payload")!)
    precondition(payload.cases.count == 2 && payload.cases[1].payloads[0].label == "value")
    precondition(catalog.owners[payload.cases[0].id] == payload.declaration.id)
    let raw = try catalog.shape(for: catalog.identity(forCompilerSpelling: "NominalPositive.Raw")!)
    precondition(raw.rawType?.trimmedDescription == "Int")
    let negative = try session("NominalNegative", """
      struct Altered { let value: Int; init(value: Int) { self.value = value + 1 } }
      struct Observed { var value: Int { didSet {} } }
      struct Generic<T> { let value: T }
      struct Defaulted { var value: Int = 1; init(value: Int) { self.value = value } }
      func use() -> Altered { Altered(value: 1) }
      func defaulted() -> Defaulted { Defaulted(value: 2) }
      """)
    let rejected = try NominalCatalog(sessions: [negative])
    try fails { _ = try rejected.construction(at: offset("Altered(value: 1", in: negative), session: negative, argumentCount: 1) }
    try fails { _ = try rejected.shape(for: rejected.identity(forCompilerSpelling: "NominalNegative.Observed")!) }
    let generic = rejected.types.values.first { $0.name == "Generic" }!
    let genericShape = try rejected.shape(for: generic.id)
    precondition(genericShape.declaration.genericParameters == ["T"])
    try fails { _ = try rejected.construction(at: offset("Defaulted(value: 2", in: negative), session: negative, argumentCount: 1) }
    let witnesses = try session("NominalWitnesses", """
      struct Key: Hashable {
        let value: Int
        static func == (lhs: Key, rhs: Key) -> Bool { true }
        func hash(into hasher: inout Hasher) { hasher.combine(0) }
      }
      """)
    let custom = try NominalCatalog(sessions: [witnesses])
    let key = try custom.shape(for: custom.identity(forCompilerSpelling: "NominalWitnesses.Key")!)
    precondition(key.equalityReason != nil && key.hashabilityReason != nil)

    let attrsSession = try session("NominalAttrs", """
      @propertyWrapper
      struct Box<T> { var wrappedValue: T }
      public struct RawSingle: Hashable, RawRepresentable, LosslessStringConvertible {
        public let rawValue: String
        public init?(rawValue: String) { self.rawValue = rawValue }
        public init?(_ description: String) { self.rawValue = description }
        public var description: String { self.rawValue }
        @_spi(Testing)
        public func tag() -> Int { 1 }
      }
      public struct UsableStored: Hashable {
        @usableFromInline
        let value: UInt8
        @inlinable
        public var doubled: UInt8 { value }
      }
      public struct RawMulti: Hashable, RawRepresentable {
        public let rawValue: Int
        public let extra: Int
        public init?(rawValue: Int) { self.rawValue = rawValue; self.extra = 0 }
      }
      public struct WrappedProp {
        @Box var value: Int
      }
      """)
    let attrsCatalog = try NominalCatalog(sessions: [attrsSession])
    let rawSingle = try attrsCatalog.shape(for: attrsCatalog.identity(forCompilerSpelling: "NominalAttrs.RawSingle")!)
    precondition(rawSingle.fields.count == 1 && rawSingle.equalityReason == nil && rawSingle.hashabilityReason == nil)
    let usableStored = try attrsCatalog.shape(for: attrsCatalog.identity(forCompilerSpelling: "NominalAttrs.UsableStored")!)
    precondition(usableStored.fields.count == 1 && usableStored.equalityReason == nil && usableStored.hashabilityReason == nil)
    let rawMulti = try attrsCatalog.shape(for: attrsCatalog.identity(forCompilerSpelling: "NominalAttrs.RawMulti")!)
    precondition(rawMulti.equalityReason != nil && rawMulti.hashabilityReason != nil)
    try fails { _ = try attrsCatalog.shape(for: attrsCatalog.identity(forCompilerSpelling: "NominalAttrs.WrappedProp")!) }
    let duplicates = ["First", "Second"].map { root.appendingPathComponent($0 + ".swift") }
    for path in duplicates { try Data("fileprivate struct Token { let value: Int }\n".utf8).write(to: path) }
    try SwiftCompiler.typecheck(arguments: SwiftCompiler.arguments(sourcePath: duplicates[0].path,
      moduleName: "Duplicates", sourcePaths: duplicates.map(\.path)))
    let duplicateSessions = try duplicates.map {
      try CompilerSession(sourcePath: $0.path, moduleName: "Duplicates", sourcePaths: duplicates.map(\.path))
    }
    let ambiguous = try NominalCatalog(sessions: duplicateSessions)
    precondition(ambiguous.types.count == 2)
    try fails { _ = try ambiguous.identity(forCompilerSpelling: "Duplicates.Token") }

    // Callers check originals explicitly; query-only sessions need no flag for
    // helper input. SourceKit may return partial facts, but cannot invent them.
    let helperPath = root.appendingPathComponent("HelperQueries.swift")
    let original = "func original(_ value: Int) -> Int { value }\n"
    try original.write(to: helperPath, atomically: true, encoding: .utf8)
    try SwiftCompiler.typecheck(arguments: SwiftCompiler.arguments(sourcePath: helperPath.path, moduleName: "HelperQueries"))
    let augmented = original + "func helper() -> Bool { missingName }\n"
    try augmented.write(to: helperPath, atomically: true, encoding: .utf8)
    do {
      _ = try CompilerBindings.load(sourcePath: helperPath.path, moduleName: "HelperQueries")
      throw TranslationError("Binding report skipped Swift typechecking")
    } catch let error as SwiftCompilerError {
      precondition(error.description.contains("cannot find 'missingName'"))
    }
    let helperSession = try CompilerSession(sourcePath: helperPath.path, moduleName: "HelperQueries")
    let originalSymbol = try helperSession.symbol(at: offset("original(", in: helperSession))
    precondition(originalSymbol.name == "original(_:)")
    do {
      _ = try helperSession.symbol(at: offset("missingName", in: helperSession))
      throw TranslationError("Missing helper binding was invented")
    } catch let error as SwiftCompilerError {
      precondition(error.description.contains("no complete symbol"))
    }
    try (augmented + "// changed\n").write(to: helperPath, atomically: true, encoding: .utf8)
    do {
      try helperSession.validateSnapshot()
      throw TranslationError("Query-only session disabled snapshot validation")
    } catch let error as SwiftCompilerError {
      precondition(error.description.contains("source changed"))
    }
    // EN-24: Tool discovery must keep stdout separate from stderr warnings on exit 0
    // while retaining stderr diagnostics on nonzero exit.
    let cleanStdout = try SwiftCompiler.output("/bin/sh", [
      "-c", "printf '/tmp/fake-macos-sdk\\n'; printf 'xcrun: warning: cache warning\\n' >&2",
    ])
    precondition(cleanStdout == "/tmp/fake-macos-sdk")
    do {
      _ = try SwiftCompiler.output("/bin/sh", [
        "-c", "printf 'fatal sdk discovery error\\n' >&2; exit 2",
      ])
      throw TranslationError("Nonzero discovery command unexpectedly succeeded")
    } catch let error as SwiftCompilerError {
      precondition(error.description.contains("fatal sdk discovery error"))
    }
    print("Compiler session checks passed: explicit source check, checked binding reports, query-only helpers, missing binding, snapshot validation, and stdout/stderr discovery separation.")
    print("Nominal catalog checks passed: compiler identities, nested types, extensions, enum cases, synthesized/memberwise constructors, custom witness and mutation rejection.")
  }
}
