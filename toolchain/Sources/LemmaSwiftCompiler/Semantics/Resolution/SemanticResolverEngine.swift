// Drives the resolve stage end to end: check the bundle's schema, settle on a module name,
// predeclare every selected function, then resolve the survivors into Typed IR.
// It owns the diagnostic sink that all the collaborators below it append into.

struct SemanticResolverEngine {
  private let rawBundle: RawExtractionBundle
  private let defaultModuleName: String?
  private let sink: DiagnosticSink
  private let signatureResolver: FunctionSignatureResolver
  private let functionResolver: FunctionResolver
  private let callables: CallableTable
  private let nominals: NominalTable
  private let types: SemanticTypeResolver

  init(rawBundle: RawExtractionBundle, defaultModuleName: String?) {
    let sink = DiagnosticSink()
    let nominals = NominalTable()
    let types = SemanticTypeResolver(sink: sink, nominals: nominals)
    let callables = CallableTable()
    let expressions = ExpressionResolver(
      sink: sink, types: types, callables: callables, nominals: nominals)
    self.rawBundle = rawBundle
    self.defaultModuleName = defaultModuleName
    self.sink = sink
    self.callables = callables
    self.nominals = nominals
    self.types = types
    self.signatureResolver = FunctionSignatureResolver(sink: sink, nominals: nominals, types: types)
    self.functionResolver = FunctionResolver(
      sink: sink,
      statements: StatementResolver(sink: sink, types: types, expressions: expressions),
      contracts: ContractResolver(sink: sink, types: types, expressions: expressions)
    )
  }

  func resolve() -> SemanticResolutionResult {
    validateBundleSchema()
    appendRawDiagnostics()
    let moduleName = resolveModuleName()
    let verificationBundle = VerificationReachability(rawBundle: rawBundle).filteredBundle()
    // Names are predeclared before their fields resolve: `State` may contain `[Item]`, and a
    // recursive container such as `[Node]` is a valid Swift value type even though neither type
    // can be completed if name lookup waits for the other's fields.
    nominals.register(nominalStubs(in: verificationBundle))
    // Completed user-defined types are registered before signatures, because a signature may
    // name one and field access needs the finished shape.
    nominals.register(nominalTypes(in: verificationBundle))
    let signatures = signatureResolver.predeclareSelectedFunctions(in: verificationBundle)
    // Registered before any body is resolved, so a function may call one declared later in the
    // file — declaration order in Swift does not constrain call order.
    callables.register(
      signatures.map {
        Callable(
          symbolID: $0.declaration.symbolID,
          qualifiedName: $0.declaration.qualifiedName,
          parameters: $0.parameters,
          returnType: $0.returnType
        )
      }
    )
    let duplicateIDs = Set(
      signatures.map(\.declaration.symbolID).filter { id in
        signatures.filter { $0.declaration.symbolID == id }.count > 1
      }
    )
    for symbolID in duplicateIDs.sorted() {
      let duplicate = signatures.filter { $0.declaration.symbolID == symbolID }
      sink.diagnostic(
        code: "semantic.duplicate-symbol",
        message: "Selected declarations share the stable symbol ID '\(symbolID)'.",
        span: duplicate.dropFirst().first?.declaration.span
      )
    }

    var functions: [TypedFunction] = []
    for signature in signatures
    where !duplicateIDs.contains(signature.declaration.symbolID) {
      if let function = functionResolver.resolve(signature) {
        functions.append(function)
      }
    }

    let orderedDiagnostics = sink.sorted()
    guard !orderedDiagnostics.contains(where: { $0.severity == .error }) else {
      return SemanticResolutionResult(module: nil, diagnostics: orderedDiagnostics)
    }

    let sourceFiles = rawBundle.files.map {
      TypedSourceFile(sourcePath: $0.sourcePath, sourceHash: $0.sourceHash)
    }
    let datatypes = nominals.all.map {
      TypedDatatype(
        symbolID: $0.symbolID,
        qualifiedName: $0.qualifiedName,
        fields: $0.fields,
        enumCases: $0.enumCases,
        span: $0.span
      )
    }
    return SemanticResolutionResult(
      module: TypedModule(
        name: moduleName,
        sourceFiles: sourceFiles,
        declarations: sourceOrderedDeclarations(
          datatypes: datatypes,
          functions: functions,
          sourceFiles: sourceFiles
        )
      ),
      diagnostics: orderedDiagnostics
    )
  }

  private func validateBundleSchema() {
    guard rawBundle.schemaVersion == RawSourceFile.schemaVersion else {
      sink.diagnostic(
        code: "semantic.unsupported-raw-schema",
        message:
          "Raw IR schema v\(rawBundle.schemaVersion) is unsupported; expected v\(RawSourceFile.schemaVersion).",
        span: nil
      )
      return
    }
    for file in rawBundle.files where file.schemaVersion != RawSourceFile.schemaVersion {
      sink.diagnostic(
        code: "semantic.unsupported-raw-file-schema",
        message:
          "Raw source '\(file.sourcePath)' uses schema v\(file.schemaVersion); expected v\(RawSourceFile.schemaVersion).",
        span: nil
      )
    }
  }

  private func appendRawDiagnostics() {
    sink.adopt(rawBundle.files.flatMap(\.diagnostics))
  }

  /// An explicit default module name always wins; otherwise the alphabetically first name
  /// found is used, which keeps the choice stable across file orderings.
  private func resolveModuleName() -> String {
    let names = Set(rawBundle.files.compactMap(\.moduleName))
    if names.count > 1 {
      sink.diagnostic(
        code: "semantic.mixed-modules",
        message:
          "A semantic compilation accepts one module at a time; found \(names.sorted().joined(separator: ", ")).",
        span: nil
      )
    }
    if let defaultModuleName { return defaultModuleName }
    return names.sorted().first ?? "Main"
  }
}

// MARK: - User-defined types

extension SemanticResolverEngine {
  /// Names only. Field types are resolved in the second pass below.
  fileprivate func nominalStubs(in bundle: RawExtractionBundle) -> [NominalType] {
    let declarations = bundle.files.flatMap(\.declarations)
    return declarations.filter { $0.kind == .structure || $0.kind == .enumeration }.map { nominal in
      NominalType(
        symbolID: nominal.symbolID,
        qualifiedName: nominal.qualifiedName,
        fields: [],
        enumCases: [],
        span: nominal.span,
        isComplete: false,
        hasUserDefinedInitializer: nominal.kind == .structure
          && hasUserDefinedInitializer(for: nominal, declarations: declarations),
        declaresCustomEquality: declarations.contains {
          $0.qualifiedName == nominal.qualifiedName + ".=="
        }
      )
    }
  }

  /// Structs, paired with the stored properties declared inside them. The frontend collects a
  /// stored property as its own declaration named `Type.field`, so a struct's fields are the
  /// properties whose qualified name is the struct's plus one component.
  ///
  /// A field whose type the subset does not admit — or which was written without an annotation,
  /// since there is no type checker here to infer one — drops the whole type rather than
  /// producing a datatype missing a field a body could still mention.
  fileprivate func nominalTypes(in bundle: RawExtractionBundle) -> [NominalType] {
    let declarations = bundle.files.flatMap(\.declarations)
    let structures = declarations.filter { $0.kind == .structure }
    let properties = declarations.filter { $0.kind == .storedProperty }

    let resolvedStructures: [NominalType] = structures.compactMap { structure in
      let owned = properties.filter { $0.qualifiedName.hasPrefix(structure.qualifiedName + ".") }
      var fields: [TypedParameter] = []
      for property in owned.sorted(by: { $0.span.start.utf8Offset < $1.span.start.utf8Offset }) {
        guard let rawType = property.callableSignature?.returnType,
          let type = types.resolveType(rawType, span: property.span)
        else { return nil }
        let name = String(property.qualifiedName.dropFirst(structure.qualifiedName.count + 1))
        fields.append(
          TypedParameter(externalName: name, localName: name, type: type, span: property.span)
        )
      }
      guard !fields.isEmpty else { return nil }
      return NominalType(
        symbolID: structure.symbolID,
        qualifiedName: structure.qualifiedName,
        fields: fields,
        enumCases: [],
        span: structure.span,
        isComplete: true,
        hasUserDefinedInitializer: hasUserDefinedInitializer(
          for: structure, declarations: declarations),
        declaresCustomEquality: declarations.contains {
          $0.qualifiedName == structure.qualifiedName + ".=="
        }
      )
    }
    return resolvedStructures + nominalEnums(in: declarations)
  }

  /// Enums become Dafny datatypes with one constructor per case. Raw-value, generic, indirect,
  /// and non-marker inheritance forms remain fail-closed until their Swift semantics have a
  /// representation in every IR layer.
  private func nominalEnums(in declarations: [RawDeclaration]) -> [NominalType] {
    let enumerations = declarations.filter { $0.kind == .enumeration }
    let allowedConformances = Set(["Equatable", "Sendable", "Hashable", "CaseIterable", "Codable"])
    var result: [NominalType] = []

    for enumeration in enumerations {
      let signature = enumeration.nominalSignature
      if enumeration.modifiers.contains("indirect") {
        sink.diagnostic(
          code: "semantic.enum.indirect",
          message: "Indirect enums are outside the current verification subset.",
          span: enumeration.span
        )
        continue
      }
      if !(signature?.genericParameters.isEmpty ?? true) {
        sink.diagnostic(
          code: "semantic.enum.generic",
          message: "Generic enums are outside the current verification subset.",
          span: enumeration.span
        )
        continue
      }
      let unsupportedInheritance = signature?.inheritedTypes.filter {
        guard $0.kind == .named, let name = $0.name else { return true }
        return !allowedConformances.contains(name)
      } ?? []
      if let inherited = unsupportedInheritance.first {
        sink.diagnostic(
          code: "semantic.enum.inheritance",
          message:
            "Enum inheritance '\(inherited.spelling)' is not a supported marker conformance; "
            + "raw-value enums are not yet verified.",
          span: enumeration.span
        )
        continue
      }

      let cases = declarations.filter {
        $0.kind == .enumCase && $0.parentSymbolID == enumeration.symbolID
      }.sorted { $0.span.start.utf8Offset < $1.span.start.utf8Offset }
      if cases.isEmpty {
        sink.diagnostic(
          code: "semantic.enum.empty",
          message: "An enum in the verification subset must declare at least one case.",
          span: enumeration.span
        )
        continue
      }
      let issues = cases.flatMap(\.eligibilityIssues)
      if !issues.isEmpty {
        for issue in issues {
          sink.diagnostic(
            code: issue.code.replacingOccurrences(of: "eligibility.", with: "semantic."),
            message: issue.message,
            span: issue.span ?? enumeration.span
          )
        }
        continue
      }

      var typedCases: [TypedEnumCase] = []
      var casesAreComplete = true
      for enumCase in cases {
        var parameters: [TypedParameter] = []
        let rawParameters = enumCase.callableSignature?.parameters ?? []
        for parameter in rawParameters {
          if parameter.isInOut || parameter.isVariadic || parameter.hasDefaultValue {
            sink.diagnostic(
              code: "semantic.enum.associated-parameter",
              message:
                "Inout, variadic, and defaulted enum associated values are outside the "
                + "current verification subset.",
              span: parameter.span
            )
            casesAreComplete = false
            continue
          }
          guard let type = types.resolveType(parameter.type, span: parameter.span) else {
            casesAreComplete = false
            continue
          }
          guard type != .void else {
            sink.diagnostic(
              code: "semantic.enum.void-associated-value",
              message: "Void enum associated values are outside the current verification subset.",
              span: parameter.span
            )
            casesAreComplete = false
            continue
          }
          guard !containsNominal(enumeration.symbolID, in: type) else {
            sink.diagnostic(
              code: "semantic.enum.recursive-associated-value",
              message: "Recursive enum associated values require 'indirect', which is not supported.",
              span: parameter.span
            )
            casesAreComplete = false
            continue
          }
          parameters.append(
            TypedParameter(
              externalName: parameter.externalName,
              localName: parameter.localName,
              type: type,
              span: parameter.span
            )
          )
        }
        if parameters.count == rawParameters.count {
          typedCases.append(
            TypedEnumCase(
              qualifiedName: enumCase.qualifiedName,
              parameters: parameters,
              span: enumCase.span
            )
          )
        }
      }
      guard casesAreComplete, typedCases.count == cases.count else { continue }

      result.append(
        NominalType(
          symbolID: enumeration.symbolID,
          qualifiedName: enumeration.qualifiedName,
          fields: [],
          enumCases: typedCases,
          span: enumeration.span,
          isComplete: true,
          hasUserDefinedInitializer: false,
          declaresCustomEquality: declarations.contains {
            $0.qualifiedName == enumeration.qualifiedName + ".=="
          }
        )
      )
    }
    return result
  }

  private func containsNominal(_ symbolID: String, in type: SemanticType) -> Bool {
    switch type {
    case .nominal(let candidate): candidate == symbolID
    case .optional(let wrapped), .sequence(let wrapped), .set(let wrapped):
      containsNominal(symbolID, in: wrapped)
    case .dictionary(let key, let value):
      containsNominal(symbolID, in: key) || containsNominal(symbolID, in: value)
    case .void, .boolean, .boundedInteger, .string, .character:
      false
    }
  }

  /// Initializers declared in the primary struct name that struct as their parent. Initializers
  /// declared in an extension name the extension as parent but retain the same qualified
  /// `Type.init` spelling, so both forms must suppress structural construction.
  private func hasUserDefinedInitializer(
    for structure: RawDeclaration,
    declarations: [RawDeclaration]
  ) -> Bool {
    declarations.contains {
      $0.kind == .initializer
        && ($0.parentSymbolID == structure.symbolID
          || $0.qualifiedName == structure.qualifiedName + ".init")
    }
  }
}
