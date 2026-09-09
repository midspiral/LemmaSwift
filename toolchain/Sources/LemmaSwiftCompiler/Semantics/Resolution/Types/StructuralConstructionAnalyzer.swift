/// Proves that a constructor is exactly the datatype's memberwise construction.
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
    let synthesized = !initializers.contains { $0.parentSymbolID == structure.symbolID }
    let competitors = initializers.filter {
      var matcher = ArgumentLabelMatcher(
        labels: fields.map(\.name), parameters: $0.callableSignature?.parameters ?? [])
      return matcher.matches()
    }
    return competitors.allSatisfy(isExactlyMemberwise)
      && (synthesized || !competitors.isEmpty)
  }

  private func isInitializer(_ declaration: RawDeclaration) -> Bool {
    declaration.kind == .initializer
      && (declaration.parentSymbolID == structure.symbolID
        || declaration.qualifiedName == structure.qualifiedName + ".init")
  }

  func isExactlyMemberwise(_ initializer: RawDeclaration) -> Bool {
    guard !initializer.isConditionallyCompiled,
      let signature = initializer.callableSignature,
      signatureIsMemberwise(signature, from: initializer.symbolID),
      let shape = initializer.initializerBodyShape, shape.isPlainAssignmentSequence,
      shape.selfAssignments.count == fields.count else { return false }
    var assigned: Set<String> = []
    for assignment in shape.selfAssignments {
      guard let parameter = signature.parameters.first(where: {
        $0.externalName == assignment.member
      }), parameter.localName == assignment.source,
        assigned.insert(assignment.member).inserted else { return false }
    }
    return assigned == Set(fields.map(\.name))
  }

  private func signatureIsMemberwise(
    _ signature: RawCallableSignature, from symbolID: String
  ) -> Bool {
    signature.parameters.count == fields.count && signature.genericParameters.isEmpty
      && !signature.effects.isAsync && signature.effects.throwsKind == .none
      && !signature.effects.isMutating
      && zip(signature.parameters, fields).allSatisfy { parameter, field in
        parameter.externalName == field.name
          && types.resolveTypeIfSupported(
            parameter.type, from: symbolID, span: parameter.span) == field.type
          && !parameter.isInOut && !parameter.isVariadic
      }
  }
}

private struct ArgumentLabelMatcher {
  let labels: [String]
  let parameters: [RawParameter]
  var memo: [Int: Bool] = [:]

  mutating func matches(_ parameter: Int = 0, _ argument: Int = 0) -> Bool {
    let key = parameter * (labels.count + 1) + argument
    if let result = memo[key] { return result }
    guard parameter < parameters.count else {
      let result = argument == labels.count
      memo[key] = result
      return result
    }
    let consumes = argument < labels.count
      && parameters[parameter].externalName == labels[argument]
      && matches(parameter + 1, argument + 1)
    let current = parameters[parameter]
    let omits = (current.hasDefaultValue || current.isVariadic)
      && matches(parameter + 1, argument)
    memo[key] = consumes || omits
    return consumes || omits
  }
}
