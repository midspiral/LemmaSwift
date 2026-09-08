// Proves when a call using every stored-property label can only have structural semantics.
// This is intentionally a sufficient-condition analysis, not a second implementation of Swift
// overload ranking: any declared initializer whose parameter shape can accept those labels is a
// possible competitor until its complete signature and body prove it equivalent to memberwise
// construction.

struct StructuralConstructionAnalyzer {
  struct Field {
    let name: String
    let type: SemanticType
  }

  let structure: RawDeclaration
  let fields: [Field]
  let declarations: [RawDeclaration]
  let types: SemanticTypeResolver

  func permitsStructuralConstruction() -> Bool {
    let initializers = declarations.filter(isInitializer)
    let synthesizedMemberwiseInitializerExists = !initializers.contains {
      $0.parentSymbolID == structure.symbolID
    }
    let competing = competingInitializers(in: initializers)

    // A custom overload may beat the synthesized initializer based on argument types. Because
    // this frontend has no Swift constraint solver, it must not guess which viable overload wins.
    guard competing.allSatisfy(isExactlyMemberwise) else { return false }

    // A primary-body initializer suppresses Swift's synthesized memberwise initializer. In that
    // case, at least one declared candidate must provide the structural call itself.
    return synthesizedMemberwiseInitializerExists || !competing.isEmpty
  }

  private func competingInitializers(in initializers: [RawDeclaration]) -> [RawDeclaration] {
    let labels = fields.map(\.name)
    return initializers.filter { initializer in
      canAccept(
        labels: labels,
        parameters: initializer.callableSignature?.parameters ?? []
      )
    }
  }

  private func isInitializer(_ declaration: RawDeclaration) -> Bool {
    declaration.kind == .initializer
      && (declaration.parentSymbolID == structure.symbolID
        || declaration.qualifiedName == structure.qualifiedName + ".init")
  }

  /// Whether some order-preserving alignment can match the concrete labels after omitting
  /// defaulted or variadic parameters. This is a small dynamic program rather than a greedy scan:
  /// repeated external labels can make either consuming or omitting a defaulted parameter viable.
  private func canAccept(
    labels: [String],
    parameters: [RawParameter]
  ) -> Bool {
    var matcher = ArgumentLabelMatcher(labels: labels, parameters: parameters)
    return matcher.matchesCallShape()
  }

  /// A declared candidate is interchangeable with the datatype constructor only when the call
  /// supplies every parameter, labels and declared types exactly match the stored properties,
  /// and the body assigns each argument unchanged to its corresponding property. Parameter types
  /// are resolved silently: unsupported spellings are not evidence of equivalence and fail closed.
  func isExactlyMemberwise(_ initializer: RawDeclaration) -> Bool {
    guard !initializer.isConditionallyCompiled,
      let signature = initializer.callableSignature,
      signatureIsExactlyMemberwise(signature, from: initializer.symbolID),
      let shape = initializer.initializerBodyShape,
      shape.isPlainAssignmentSequence,
      shape.selfAssignments.count == fields.count
    else { return false }
    return assignmentsAreExactlyMemberwise(shape.selfAssignments, parameters: signature.parameters)
  }

  private func signatureIsExactlyMemberwise(
    _ signature: RawCallableSignature,
    from symbolID: String
  ) -> Bool {
    signature.parameters.count == fields.count
      && signature.genericParameters.isEmpty
      && !signature.effects.isAsync
      && signature.effects.throwsKind == .none
      && !signature.effects.isMutating
      && zip(signature.parameters, fields).allSatisfy { parameter, field in
        parameter.externalName == field.name
          && types.resolveTypeIfSupported(
            parameter.type, from: symbolID, span: parameter.span) == field.type
          && !parameter.isInOut
          && !parameter.isVariadic
      }
  }

  private func assignmentsAreExactlyMemberwise(
    _ assignments: [RawSelfAssignment],
    parameters: [RawParameter]
  ) -> Bool {
    var assigned: Set<String> = []
    for assignment in assignments {
      guard
        let parameter = parameters.first(where: {
          $0.externalName == assignment.member
        }),
        parameter.localName == assignment.source,
        assigned.insert(assignment.member).inserted
      else { return false }
    }
    return assigned == Set(fields.map(\.name))
  }
}

private struct ArgumentLabelMatcher {
  let labels: [String]
  let parameters: [RawParameter]
  var memo: [Int: Bool] = [:]

  mutating func matchesCallShape() -> Bool {
    matches(parameterIndex: 0, argumentIndex: 0)
  }

  private mutating func matches(parameterIndex: Int, argumentIndex: Int) -> Bool {
    let key = parameterIndex * (labels.count + 1) + argumentIndex
    if let cached = memo[key] { return cached }
    guard parameterIndex < parameters.count else {
      let result = argumentIndex == labels.count
      memo[key] = result
      return result
    }
    let result =
      consumesArgument(parameterIndex, argumentIndex)
      || omitsParameter(parameterIndex, argumentIndex)
    memo[key] = result
    return result
  }

  private mutating func consumesArgument(_ parameterIndex: Int, _ argumentIndex: Int) -> Bool {
    argumentIndex < labels.count
      && parameters[parameterIndex].externalName == labels[argumentIndex]
      && matches(parameterIndex: parameterIndex + 1, argumentIndex: argumentIndex + 1)
  }

  private mutating func omitsParameter(_ parameterIndex: Int, _ argumentIndex: Int) -> Bool {
    let parameter = parameters[parameterIndex]
    return (parameter.hasDefaultValue || parameter.isVariadic)
      && matches(parameterIndex: parameterIndex + 1, argumentIndex: argumentIndex)
  }
}
