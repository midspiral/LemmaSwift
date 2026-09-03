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

  /// Emits a flattened view of one whole module. The workspace uses `emissionPlan(_:)` to keep
  /// source ownership separate; this form is useful to tests and callers that want one string.
  public func emit(_ module: VerificationModule) throws -> String {
    let rendered = try renderModule(module)
    let contents =
      DafnyPrelude.render(rendered.requirements)
      + rendered.declarations.map(\.text).joined(separator: "\n")
    return header(for: module, sourceFiles: module.sourceFiles, trusted: module.functions)
      + "module \(standaloneModuleName(for: module)) {\n"
      + indented(contents)
      + "}\n"
  }

  /// Plans the project from the complete Verification IR before emitting any source artifact.
  /// Every declaration is rendered once under its Swift source owner; shared requirements are
  /// emitted once at module scope, and dependency closures are computed through recursive SCCs.
  public func emissionPlan(_ module: VerificationModule) throws -> DafnyModuleEmissionPlan {
    let rendered = try renderModule(module)
    let sourceFiles = Dictionary(
      module.sourceFiles.map { ($0.sourcePath, $0) }, uniquingKeysWith: { first, _ in first }
    )
    let dependencyGraph = DafnyDependencyGraph(module: module)
    let grouped = Dictionary(grouping: rendered.declarations, by: \.sourcePath)
    var sourceEmissions: [DafnySourceEmission] = []

    for sourcePath in grouped.keys.sorted() {
      guard let sourceFile = sourceFiles[sourcePath], let declarations = grouped[sourcePath]
      else {
        throw DafnyBackendError.declarationOutsideSourceSet(sourcePath: sourcePath)
      }
      let symbols = declarations.map(\.symbolID)
      let trusted = module.functions.filter {
        $0.sourcePath == sourcePath && $0.isTrusted
      }
      sourceEmissions.append(
        DafnySourceEmission(
          sourcePath: sourcePath,
          sourceHash: sourceFile.sourceHash,
          declarationSymbolIDs: symbols,
          dependencies: dependencyGraph.dependencies(forOwnedSymbols: symbols),
          text: header(for: module, sourceFiles: [sourceFile], trusted: trusted)
            + declarations.map(\.text).joined(separator: "\n")
        )
      )
    }

    return DafnyModuleEmissionPlan(
      moduleName: module.name,
      integerModel: module.integerModel,
      supportText: supportHeader(for: module) + DafnyPrelude.render(rendered.requirements),
      sources: sourceEmissions
    )
  }

  private func renderModule(_ module: VerificationModule) throws -> RenderedDafnyModule {
    let callableNames = try callableNameTable(for: module.functions)
    let statementFormCallees = statementFormSymbols(in: module.functions)
    let knownDatatypes = Set(module.datatypes.map(\.qualifiedName))
    try validateUserDeclarationNames(
      functions: module.functions,
      datatypes: module.datatypes,
      callableNames: callableNames
    )

    let provisionalValidityPredicates = try DafnyDatatypeValidity.predicateNames(
      datatypes: module.datatypes,
      integerModel: module.integerModel,
      additionalTaken: Set(callableNames.values)
    )
    let provisionalSlots = pureSlotNames(
      functions: module.functions,
      callableNames: callableNames,
      datatypes: module.datatypes,
      statementFormCallees: statementFormCallees,
      additionalTaken: Set(provisionalValidityPredicates.values)
    )
    let provisionalCompanions = companionLemmaNames(
      functions: module.functions,
      callableNames: callableNames,
      datatypes: module.datatypes,
      statementFormCallees: statementFormCallees,
      additionalTaken: Set(provisionalValidityPredicates.values).union(provisionalSlots.values)
    )
    let provisional = try renderDeclarations(
      module,
      callableNames: callableNames,
      companionNames: provisionalCompanions,
      pureSlotNames: provisionalSlots,
      datatypeValidityPredicates: provisionalValidityPredicates,
      statementFormCallees: statementFormCallees,
      knownDatatypes: knownDatatypes
    )
    let supportNames = provisional.requirements.declaredNames
    try validateSupportNames(
      supportNames,
      functions: module.functions,
      datatypes: module.datatypes,
      callableNames: callableNames
    )
    let finalValidityPredicates = try DafnyDatatypeValidity.predicateNames(
      datatypes: module.datatypes,
      integerModel: module.integerModel,
      additionalTaken: supportNames.union(callableNames.values)
    )
    let finalSlots = pureSlotNames(
      functions: module.functions,
      callableNames: callableNames,
      datatypes: module.datatypes,
      statementFormCallees: statementFormCallees,
      additionalTaken: supportNames.union(finalValidityPredicates.values)
    )
    let finalCompanions = companionLemmaNames(
      functions: module.functions,
      callableNames: callableNames,
      datatypes: module.datatypes,
      statementFormCallees: statementFormCallees,
      additionalTaken: supportNames.union(finalValidityPredicates.values)
        .union(finalSlots.values)
    )
    guard
      finalCompanions != provisionalCompanions
        || finalSlots != provisionalSlots
        || finalValidityPredicates != provisionalValidityPredicates
    else { return provisional }
    return try renderDeclarations(
      module,
      callableNames: callableNames,
      companionNames: finalCompanions,
      pureSlotNames: finalSlots,
      datatypeValidityPredicates: finalValidityPredicates,
      statementFormCallees: statementFormCallees,
      knownDatatypes: knownDatatypes
    )
  }

  private func renderDeclarations(
    _ module: VerificationModule,
    callableNames: [String: String],
    companionNames: [String: String],
    pureSlotNames: [String: String],
    datatypeValidityPredicates: [String: String],
    statementFormCallees: Set<String>,
    knownDatatypes: Set<String>
  ) throws -> RenderedDafnyModule {
    // Struct fields and enum payloads are both semantic components of a named Swift value. The
    // type traversal uses this table to discover every nested bound and model restriction.
    let datatypeFields = Dictionary(
      module.datatypes.map {
        ($0.qualifiedName, $0.fields + $0.enumCases.flatMap(\.parameters))
      },
      uniquingKeysWith: { first, _ in first }
    )
    var printer = DafnyFunctionPrinter(
      callableNames: callableNames,
      companionNames: companionNames,
      pureSlotNames: pureSlotNames,
      knownDatatypes: knownDatatypes,
      datatypeFields: datatypeFields,
      datatypeValidityPredicates: datatypeValidityPredicates,
      statementFormCallees: statementFormCallees,
      integerModel: module.integerModel,
      textProfile: module.textProfile
    )
    registerDatatypeRequirements(
      module.datatypes,
      datatypeFields: datatypeFields,
      integerModel: module.integerModel,
      textProfile: module.textProfile,
      requirements: &printer.requirements
    )
    var renderedDeclarations: [RenderedDafnyDeclaration] = []

    for declaration in module.declarations {
      switch declaration {
      case .datatype(let datatype):
        renderedDeclarations.append(
          RenderedDafnyDeclaration(
            symbolID: datatype.symbolID,
            sourcePath: datatype.span.file,
            text: try datatypeDeclaration(
              datatype,
              knownDatatypes: knownDatatypes,
              datatypeFields: datatypeFields,
              validityPredicateNames: datatypeValidityPredicates,
              integerModel: module.integerModel,
              textProfile: module.textProfile
            )
          )
        )
      case .function(let function):
        renderedDeclarations.append(
          RenderedDafnyDeclaration(
            symbolID: function.symbolID,
            sourcePath: function.sourcePath,
            text: try printer.render(function)
          )
        )
      }
    }
    return RenderedDafnyModule(
      declarations: renderedDeclarations,
      requirements: printer.requirements
    )
  }

  private func callableNameTable(
    for functions: [VerificationFunction]
  ) throws -> [String: String] {
    var result: [String: String] = [:]
    for function in functions {
      guard let name = DafnyIdentifier.mangled(function.qualifiedName) else {
        throw DafnyBackendError.unrepresentableName(
          qualifiedName: function.qualifiedName,
          span: function.span
        )
      }
      result[function.symbolID] = name
    }
    return result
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
      where !function.forcePure && !symbols.contains(function.symbolID) {
        guard !function.body.calledSymbolIDs.isDisjoint(with: symbols) else { continue }
        symbols.insert(function.symbolID)
        changed = true
      }
    }
    return symbols
  }

  /// A statement-shaped pure implementation delegates its logical body to a named slot
  /// function, `<name>_pure`. The slot is generated bodyless — the definition is the author's
  /// to supply as additions — so the file parses while the definition is pending and every
  /// open obligation is a located verification error instead of a parse failure. Names are
  /// freshened exactly like companion lemmas.
  private func pureSlotNames(
    functions: [VerificationFunction],
    callableNames: [String: String],
    datatypes: [VerificationDatatype],
    statementFormCallees: Set<String>,
    additionalTaken: Set<String>
  ) -> [String: String] {
    var taken = Set(callableNames.values)
    taken.formUnion(
      datatypes.flatMap {
        [$0.qualifiedName] + $0.enumCases.map(\.qualifiedName)
      }.compactMap(DafnyIdentifier.mangled)
    )
    taken.formUnion(additionalTaken)
    var result: [String: String] = [:]
    for function in functions {
      let shape = function.dafnyDeclarationShape(statementFormCallees: statementFormCallees)
      guard shape == .functionByMethod,
        let callableName = callableNames[function.symbolID]
      else { continue }
      var candidate = "\(callableName)_pure"
      while taken.contains(candidate) { candidate += "'" }
      taken.insert(candidate)
      result[function.symbolID] = candidate
    }
    return result
  }

  /// Companion lemmas are generated names, so they are freshened away from every user callable
  /// and datatype name. A prime cannot occur in a Swift identifier, making this deterministic
  /// without perturbing any user-facing mapping.
  private func companionLemmaNames(
    functions: [VerificationFunction],
    callableNames: [String: String],
    datatypes: [VerificationDatatype],
    statementFormCallees: Set<String>,
    additionalTaken: Set<String>
  ) -> [String: String] {
    var taken = Set(callableNames.values)
    taken.formUnion(
      datatypes.flatMap {
        [$0.qualifiedName] + $0.enumCases.map(\.qualifiedName)
      }.compactMap(DafnyIdentifier.mangled)
    )
    taken.formUnion(additionalTaken)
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

  private func validateUserDeclarationNames(
    functions: [VerificationFunction],
    datatypes: [VerificationDatatype],
    callableNames: [String: String]
  ) throws {
    var owners: [String: String] = [:]
    for datatype in datatypes {
      guard let name = DafnyIdentifier.mangled(datatype.qualifiedName) else {
        throw DafnyBackendError.unrepresentableName(
          qualifiedName: datatype.qualifiedName,
          span: datatype.span
        )
      }
      try claim(name: name, owner: datatype.qualifiedName, in: &owners)
      for enumCase in datatype.enumCases {
        guard let constructor = DafnyIdentifier.mangled(enumCase.qualifiedName) else {
          throw DafnyBackendError.unrepresentableName(
            qualifiedName: enumCase.qualifiedName,
            span: enumCase.span
          )
        }
        try claim(name: constructor, owner: enumCase.qualifiedName, in: &owners)
      }
    }
    for function in functions {
      guard let name = callableNames[function.symbolID] else {
        throw DafnyBackendError.unrepresentableName(
          qualifiedName: function.qualifiedName,
          span: function.span
        )
      }
      try claim(name: name, owner: function.qualifiedName, in: &owners)
    }
  }

  private func validateSupportNames(
    _ supportNames: Set<String>,
    functions: [VerificationFunction],
    datatypes: [VerificationDatatype],
    callableNames: [String: String]
  ) throws {
    var users: [String: String] = [:]
    for datatype in datatypes {
      if let name = DafnyIdentifier.mangled(datatype.qualifiedName) {
        users[name] = datatype.qualifiedName
      }
      for enumCase in datatype.enumCases {
        if let name = DafnyIdentifier.mangled(enumCase.qualifiedName) {
          users[name] = enumCase.qualifiedName
        }
      }
    }
    for function in functions {
      if let name = callableNames[function.symbolID] {
        users[name] = function.qualifiedName
      }
    }
    for name in supportNames.sorted() {
      if let user = users[name] {
        throw DafnyBackendError.supportNameCollision(name: name, user: user)
      }
    }
  }

  private func claim(
    name: String,
    owner: String,
    in owners: inout [String: String]
  ) throws {
    if let existing = owners[name] {
      throw DafnyBackendError.duplicateFunctionName(qualifiedName: owner, other: existing)
    }
    owners[name] = owner
  }

  private func registerDatatypeRequirements(
    _ datatypes: [VerificationDatatype],
    datatypeFields: [String: [VerificationParameter]],
    integerModel: VerificationIntegerModel,
    textProfile: VerificationTextProfile,
    requirements: inout DafnyPreludeRequirements
  ) {
    for component in datatypes.flatMap({
      $0.fields + $0.enumCases.flatMap(\.parameters)
    }) {
      requirements.register(
        component.type, datatypes: datatypeFields, integerModel: integerModel,
        textProfile: textProfile)
    }
  }

  /// Names the sources the module was built from, so a proof file can be traced back without
  /// consulting the manifest. Hashes rather than timestamps, so the text stays reproducible.
  /// One Dafny datatype per user-defined type. A Swift struct has one structural constructor;
  /// a Swift enum has one constructor per case, with positional fields for associated values.
  private func datatypeDeclaration(
    _ datatype: VerificationDatatype,
    knownDatatypes: Set<String>,
    datatypeFields: [String: [VerificationParameter]],
    validityPredicateNames: [String: String],
    integerModel: VerificationIntegerModel,
    textProfile: VerificationTextProfile
  ) throws -> String {
    guard let name = DafnyIdentifier.mangled(datatype.qualifiedName) else {
      throw DafnyBackendError.unrepresentableName(
        qualifiedName: datatype.qualifiedName, span: datatype.span
      )
    }
    if !datatype.enumCases.isEmpty {
      let constructors = try datatype.enumCases.map { enumCase -> String in
        guard let constructor = DafnyIdentifier.mangled(enumCase.qualifiedName) else {
          throw DafnyBackendError.unrepresentableName(
            qualifiedName: enumCase.qualifiedName,
            span: enumCase.span
          )
        }
        let parameters = try enumCase.parameters.map { parameter -> String in
          guard let spelling = DafnyType.spelling(of: parameter.type, known: knownDatatypes) else {
            throw DafnyBackendError.unsupportedType(
              description: DafnyType.description(of: parameter.type), span: parameter.span
            )
          }
          return "\(parameter.name): \(spelling)"
        }
        guard !parameters.isEmpty else { return constructor }
        return "\(constructor)(\(parameters.joined(separator: ", ")))"
      }
      var output = "datatype \(name) = \(constructors.joined(separator: " | "))\n"
      guard let predicateName = validityPredicateNames[datatype.qualifiedName] else {
        return output
      }

      output += "\nleast predicate \(predicateName)(subject: \(name))\n{\n"
      output += "  match subject {\n"
      for enumCase in datatype.enumCases {
        guard let constructor = DafnyIdentifier.mangled(enumCase.qualifiedName) else {
          throw DafnyBackendError.unrepresentableName(
            qualifiedName: enumCase.qualifiedName, span: enumCase.span
          )
        }
        let binders = enumCase.parameters.map(\.name)
        let pattern = binders.isEmpty
          ? constructor
          : "\(constructor)(\(binders.joined(separator: ", ")))"
        let constraints = enumCase.parameters.flatMap { parameter in
          DafnyType.integerPositions(
            of: parameter.type,
            about: parameter.name,
            datatypes: datatypeFields,
            datatypeValidityPredicates: validityPredicateNames,
            integerModel: integerModel,
            textProfile: textProfile
          )
        }
        output += "    case \(pattern) =>\n"
        if constraints.isEmpty {
          output += "      true\n"
        } else {
          output += constraints.map { "      (\($0))" }
            .joined(separator: "\n      && ") + "\n"
        }
      }
      output += "  }\n}\n"
      return output
    }

    let fields = try datatype.fields.map { field -> String in
      guard let spelling = DafnyType.spelling(of: field.type, known: knownDatatypes) else {
        throw DafnyBackendError.unsupportedType(
          description: DafnyType.description(of: field.type), span: field.span
        )
      }
      return "\(field.name): \(spelling)"
    }
    var output = "datatype \(name) = \(name)(\(fields.joined(separator: ", ")))\n"
    guard let predicateName = validityPredicateNames[datatype.qualifiedName] else {
      return output
    }

    let subject = "subject"
    let constraints = datatype.fields.flatMap { field in
      DafnyType.integerPositions(
        of: field.type,
        about: "\(subject).\(field.name)",
        datatypes: datatypeFields,
        datatypeValidityPredicates: validityPredicateNames,
        integerModel: integerModel,
        textProfile: textProfile
      )
    }
    output += "\nleast predicate \(predicateName)(\(subject): \(name))\n{\n"
    if constraints.isEmpty {
      output += "  true\n"
    } else {
      output += constraints.map { "  (\($0))" }.joined(separator: "\n  && ") + "\n"
    }
    output += "}\n"
    return output
  }

  private func header(
    for module: VerificationModule,
    sourceFiles: [VerificationSourceFile],
    trusted: [VerificationFunction]
  ) -> String {
    var output = "// Generated by LemmaSwift \(LemmaSwiftVersion.current). Do not edit.\n"
    output += "// Module: \(module.name)\n"
    switch module.integerModel {
    case .mathematical:
      output += "// Integer model: mathematical; Swift overflow safety not verified.\n"
    case .swiftChecked:
      output += "// Integer model: swiftChecked; Swift overflow safety is a proof obligation.\n"
    }
    output +=
      "// Text profile: \(module.textProfile.profileIdentity); \(module.textProfile.headerDescription).\n"
    for file in sourceFiles {
      output += "// Source: \(file.sourcePath) (\(file.sourceHash))\n"
    }

    // A proof is only as good as what it assumed. Trusted callables are listed in the artifact
    // itself so a reader sees the holes without consulting anything else.
    let trustedNames = trusted.filter(\.isTrusted).map(\.qualifiedName).sorted()
    if !trustedNames.isEmpty {
      output += "//\n// TRUSTED, NOT PROVED — contracts taken as axioms:\n"
      for name in trustedNames { output += "//   \(name)\n" }
    }
    output += "\n"
    return output
  }

  private func supportHeader(for module: VerificationModule) -> String {
    var output = "// Generated by LemmaSwift \(LemmaSwiftVersion.current). Do not edit.\n"
    output += "// Module: \(module.name)\n"
    output += "// Artifact: shared support; included exactly once by dfyconfig.toml.\n"
    switch module.integerModel {
    case .mathematical:
      output += "// Integer model: mathematical; Swift overflow safety not verified.\n"
    case .swiftChecked:
      output += "// Integer model: swiftChecked; Swift overflow safety is a proof obligation.\n"
    }
    output +=
      "// Text profile: \(module.textProfile.profileIdentity); \(module.textProfile.headerDescription).\n"
    for file in module.sourceFiles {
      output += "// Source: \(file.sourcePath) (\(file.sourceHash))\n"
    }
    return output + "\n"
  }

  /// The monolithic `emit` convenience remains self-contained. Workspace artifacts deliberately
  /// do not use this wrapper: their declarations share one project-level default module.
  private func standaloneModuleName(for module: VerificationModule) -> String {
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
}

private struct RenderedDafnyDeclaration {
  let symbolID: String
  let sourcePath: String
  let text: String
}

private struct RenderedDafnyModule {
  let declarations: [RenderedDafnyDeclaration]
  let requirements: DafnyPreludeRequirements
}
