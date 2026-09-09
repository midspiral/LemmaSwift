/// Predeclares selected and trusted callables before any body is resolved.
struct FunctionSignatureResolver {
  let sink: DiagnosticSink
  let nominals: NominalTable
  let types: SemanticTypeResolver

  func predeclareSelectedFunctions(
    in bundle: RawExtractionBundle, ownerIssues: [String: CallableOwnerIssue]
  ) -> [ResolvedFunctionSignature] {
    orderedFiles(bundle).flatMap { file in
      orderedDeclarations(file).compactMap {
        predeclare($0, in: file, ownerIssues: ownerIssues)
      }
    }
  }

  private func orderedFiles(_ bundle: RawExtractionBundle) -> [RawSourceFile] {
    bundle.files.sorted {
      $0.sourcePath == $1.sourcePath ? $0.sourceHash < $1.sourceHash : $0.sourcePath < $1.sourcePath
    }
  }

  private func orderedDeclarations(_ file: RawSourceFile) -> [RawDeclaration] {
    file.declarations.filter { $0.selection == .selected || $0.selection == .external }.sorted {
      let left = ($0.span.start.utf8Offset, $0.span.end.utf8Offset, $0.symbolID)
      let right = ($1.span.start.utf8Offset, $1.span.end.utf8Offset, $1.symbolID)
      return left < right
    }
  }

  private func predeclare(
    _ declaration: RawDeclaration, in file: RawSourceFile,
    ownerIssues: [String: CallableOwnerIssue]
  ) -> ResolvedFunctionSignature? {
    guard let signature = verifiableSignature(of: declaration) else { return nil }
    let declarationValid = validateDeclaration(declaration, signature: signature)
    let ownerValid = CallableOwnerRules.validate(declaration, issues: ownerIssues, sink: sink)
    guard declarationValid, ownerValid else { return nil }
    let generics = Set(signature.genericParameters)
    let refinements = integerRefinements(in: declaration)
    let parameters = FunctionParameterResolver(sink: sink, types: types).resolve(
      signature.parameters, refinements: refinements, genericParameters: generics,
      declarationSymbolID: declaration.symbolID)
    guard let returnType = types.resolveType(
      signature.returnType, span: declaration.span, genericParameters: generics,
      from: declaration.symbolID),
      parameters.isComplete, let receiver = receiverParameter(for: declaration)
    else { return nil }
    return ResolvedFunctionSignature(
      file: file, declaration: declaration, genericParameters: signature.genericParameters,
      parameters: receiver + parameters.resolved, returnType: returnType,
      returnIntegerType: refinements["\\result"]?.type, integerRefinements: refinements)
  }

  private func receiverParameter(for declaration: RawDeclaration) -> [TypedParameter]? {
    if declaration.kind == .protocolRequirement { return [] }
    let hasReceiver = declaration.kind == .instanceMethod
      || declaration.kind == .computedProperty
        && declaration.callableSignature?.effects.isStatic == false
    guard hasReceiver else { return [] }
    guard let ownerID = declaration.parentSymbolID, let nominal = nominals.type(of: ownerID) else {
      let owner = declaration.qualifiedName.split(separator: ".").dropLast().joined(separator: ".")
      return sink.reject(
        code: "semantic.receiver.unsupported-type",
        message: "'\(owner)' is not a verified struct or enum, so 'self' cannot be typed.",
        span: declaration.span)
    }
    return [
      TypedParameter(
        externalName: nil, localName: "self", type: .nominal(symbolID: nominal.symbolID),
        span: declaration.span)
    ]
  }

  private func verifiableSignature(of declaration: RawDeclaration) -> RawCallableSignature? {
    guard [.freeFunction, .staticMethod, .instanceMethod, .computedProperty, .protocolRequirement]
      .contains(declaration.kind)
    else {
      return sink.reject(
        code: "semantic.declaration.unsupported-kind",
        message: "Selected declaration kind '\(declaration.kind.rawValue)' is outside the pure "
          + "scalar/sequence subset.", span: declaration.span)
    }
    guard let signature = declaration.callableSignature else {
      return sink.reject(
        code: "semantic.signature.missing",
        message: "Selected declaration '\(declaration.qualifiedName)' has no callable signature.",
        span: declaration.span)
    }
    return signature
  }

  private func integerRefinements(
    in declaration: RawDeclaration
  ) -> [String: RawTypeRefinement] {
    declaration.annotations.compactMap(\.typeRefinement).reduce(into: [:]) {
      if $0[$1.target] == nil { $0[$1.target] = $1 }
    }
  }
}
