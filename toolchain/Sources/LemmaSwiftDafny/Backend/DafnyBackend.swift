// The render stage for Dafny: backend-neutral verification IR becomes Dafny source.
//
// Swift integers are emitted according to the module's verification profile. Mathematical mode
// uses Dafny `int` directly; swiftChecked adds range predicates and checked executable operators.
// Operations whose semantics differ even without overflow, such as truncating division, keep an
// exact encoding in both profiles.

import LemmaSwiftCompiler

public struct DafnyBackend: Sendable {
  /// The Dafny this emitter's output is written for. `DafnyRunnerConfiguration
  /// .supportedVersion` holds the same literal for the run stage.
  public static let supportedDafnyVersion = "4.11.0"

  public init() {}

  /// Emits one `.dfy` for a whole module, or throws naming the first construct it cannot
  /// represent. Failing closed matters more here than elsewhere: emitting an approximation
  /// would produce a proof about something other than the Swift it came from.
  public func emit(_ module: VerificationModule) throws -> String {
    var callableNames: [String: String] = [:]
    for function in module.functions {
      if let name = DafnyIdentifier.mangled(function.qualifiedName) {
        callableNames[function.symbolID] = name
      }
    }
    let statementFormCallees = statementFormSymbols(in: module.functions)
    let knownDatatypes = Set(module.datatypes.map(\.qualifiedName))
    let companionNames = companionLemmaNames(
      functions: module.functions,
      callableNames: callableNames,
      datatypes: module.datatypes,
      statementFormCallees: statementFormCallees
    )
    var printer = DafnyFunctionPrinter(
      callableNames: callableNames,
      companionNames: companionNames,
      knownDatatypes: knownDatatypes,
      datatypeFields: Dictionary(
        module.datatypes.map { ($0.qualifiedName, $0.fields) },
        uniquingKeysWith: { first, _ in first }
      ),
      statementFormCallees: statementFormCallees,
      integerModel: module.integerModel
    )
    var renderedDeclarations: [String] = []
    var namesSeen: [String: String] = [:]

    for declaration in module.declarations {
      switch declaration {
      case .datatype(let datatype):
        renderedDeclarations.append(
          try datatypeDeclaration(datatype, knownDatatypes: knownDatatypes)
        )
      case .function(let function):
        if let name = DafnyIdentifier.mangled(function.qualifiedName) {
          if let existing = namesSeen[name], existing != function.qualifiedName {
            throw DafnyBackendError.duplicateFunctionName(
              qualifiedName: function.qualifiedName,
              other: existing
            )
          }
          namesSeen[name] = function.qualifiedName
        }
        renderedDeclarations.append(try printer.render(function))
      }
    }

    // Every proof file carries its own prelude, and dfyconfig globs the whole tree into one
    // Dafny program, so the preludes would collide on `AddInt64` and friends the moment a
    // second file is verified. Wrapping each file in its own Dafny module keeps the names
    // file-local, which also means a proof file stands alone when read.
    let contents =
      DafnyPrelude.render(printer.requirements)
      + renderedDeclarations.joined(separator: "\n")
    return header(for: module)
      + "module \(moduleName(for: module)) {\n"
      + indented(contents)
      + "}\n"
  }

  /// A declaration needs method form when its own body mutates state, or when it calls another
  /// method-form declaration from its body. The latter is a fixed point: one method can turn its
  /// caller into a method, which can in turn affect that caller's callers.
  private func statementFormSymbols(
    in functions: [VerificationFunction]
  ) -> Set<String> {
    // `//@ pure` is the explicit escape hatch from method propagation: if its implementation
    // needs statements it is emitted as `function by method`, which remains callable in specs.
    var symbols = Set(
      functions.filter { !$0.forcePure && $0.body.requiresStatementForm }.map(\.symbolID)
    )
    var changed = true
    while changed {
      changed = false
      for function in functions
      where !function.forcePure && !symbols.contains(function.symbolID)
      {
        guard !function.body.calledSymbolIDs.isDisjoint(with: symbols) else { continue }
        symbols.insert(function.symbolID)
        changed = true
      }
    }
    return symbols
  }

  /// Companion lemmas are generated names, so they are freshened away from every user callable
  /// and datatype name. A prime cannot occur in a Swift identifier, making this deterministic
  /// without perturbing any user-facing mapping.
  private func companionLemmaNames(
    functions: [VerificationFunction],
    callableNames: [String: String],
    datatypes: [VerificationDatatype],
    statementFormCallees: Set<String>
  ) -> [String: String] {
    var taken = Set(callableNames.values)
    taken.formUnion(datatypes.compactMap { DafnyIdentifier.mangled($0.qualifiedName) })
    var result: [String: String] = [:]
    for function in functions {
      let shape = function.dafnyDeclarationShape(statementFormCallees: statementFormCallees)
      guard shape == .function || shape == .functionByMethod,
        !function.contract.ensures.isEmpty,
        let callableName = callableNames[function.symbolID]
      else { continue }
      var candidate = "\(callableName)_ensures"
      while taken.contains(candidate) { candidate += "'" }
      taken.insert(candidate)
      result[function.symbolID] = candidate
    }
    return result
  }

  /// Names the sources the module was built from, so a proof file can be traced back without
  /// consulting the manifest. Hashes rather than timestamps, so the text stays reproducible.
  /// One Dafny datatype per user-defined type, with a single constructor named after the type —
  /// which is how a Swift struct's memberwise shape reads once storage and mutability are gone.
  private func datatypeDeclaration(
    _ datatype: VerificationDatatype,
    knownDatatypes: Set<String>
  ) throws -> String {
    guard let name = DafnyIdentifier.mangled(datatype.qualifiedName) else {
      throw DafnyBackendError.unrepresentableName(
        qualifiedName: datatype.qualifiedName, span: datatype.span
      )
    }
    let fields = try datatype.fields.map { field -> String in
      guard let spelling = DafnyType.spelling(of: field.type, known: knownDatatypes) else {
        throw DafnyBackendError.unsupportedType(
          description: DafnyType.description(of: field.type), span: field.span
        )
      }
      return "\(field.name): \(spelling)"
    }
    return "datatype \(name) = \(name)(\(fields.joined(separator: ", ")))\n"
  }

  /// Named after the Swift module and the source file, so a reader can map a Dafny module
  /// back to the file it came from, and two files never claim the same name.
  private func moduleName(for module: VerificationModule) -> String {
    let base = DafnyIdentifier.mangled(module.name) ?? "LemmaSwift"
    guard let sourcePath = module.sourceFiles.first?.sourcePath, module.sourceFiles.count == 1
    else { return base }
    let fileStem = sourcePath.split(separator: "/").last.map(String.init) ?? sourcePath
    let stem = fileStem.split(separator: ".").first.map(String.init) ?? fileStem
    guard let mangledStem = DafnyIdentifier.mangled(stem) else { return base }
    return "\(base)_\(mangledStem)"
  }

  private func indented(_ text: String) -> String {
    text.split(separator: "\n", omittingEmptySubsequences: false)
      .map { $0.isEmpty ? "" : "  \($0)" }
      .joined(separator: "\n")
  }

  private func header(for module: VerificationModule) -> String {
    var output = "// Generated by LemmaSwift \(LemmaSwiftVersion.current). Do not edit.\n"
    output += "// Module: \(module.name)\n"
    switch module.integerModel {
    case .mathematical:
      output += "// Integer model: mathematical; Swift overflow safety not verified.\n"
    case .swiftChecked:
      output += "// Integer model: swiftChecked; Swift overflow safety is a proof obligation.\n"
    }
    for file in module.sourceFiles {
      output += "// Source: \(file.sourcePath) (\(file.sourceHash))\n"
    }

    // A proof is only as good as what it assumed. Trusted callables are listed in the artifact
    // itself so a reader sees the holes without consulting anything else.
    let trusted = module.functions.filter(\.isTrusted).map(\.qualifiedName).sorted()
    if !trusted.isEmpty {
      output += "//\n// TRUSTED, NOT PROVED — contracts taken as axioms:\n"
      for name in trusted { output += "//   \(name)\n" }
    }
    output += "\n"
    return output
  }
}
