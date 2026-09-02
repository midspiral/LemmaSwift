// Finds unresolved call and type spellings in one declaration. Reachability runs before semantic
// type checking, so this walks the same parsed body/specification trees resolution will consume.

struct VerificationReferences {
  var callableNames: Set<String> = []
  var typeNames: Set<String> = []
  var potentialEnumConstructors: Set<PotentialEnumConstructorReference> = []
}

struct PotentialEnumConstructorReference: Hashable {
  let callableName: String
  let typeName: String
}

enum VerificationReferenceCollector {
  static func references(in declaration: RawDeclaration) -> VerificationReferences {
    var result = VerificationReferences()
    if let signature = declaration.callableSignature {
      for parameter in signature.parameters {
        collectTypeNames(parameter.type, into: &result.typeNames)
      }
      collectTypeNames(signature.returnType, into: &result.typeNames)
      if let thrownType = signature.effects.thrownType {
        collectTypeNames(thrownType, into: &result.typeNames)
      }
    }
    if let nominal = declaration.nominalSignature {
      for inherited in nominal.inheritedTypes {
        collectTypeNames(inherited, into: &result.typeNames)
      }
    }
    for annotation in declaration.annotations {
      if let expression = annotation.expression {
        collectExpression(
          ParsedExpression.fromSpecification(expression, span: annotation.span), into: &result)
      }
    }
    for statement in declaration.body.statements ?? [] {
      collectStatement(statement, into: &result)
    }
    // A function-scoped generic name is not a module type or callable root. Removing it here keeps
    // a same-named declaration from being pulled into the proof merely because the generic used
    // `T` or attempted the unsupported `T.member` metatype spelling.
    if let signature = declaration.callableSignature {
      let genericParameters = Set(signature.genericParameters)
      result.typeNames = Set(
        result.typeNames.filter {
          guard let root = DottedName.root(of: $0) else { return true }
          return !genericParameters.contains(root)
        }
      )
      result.callableNames = Set(
        result.callableNames.filter {
          guard let root = DottedName.root(of: $0) else { return true }
          return !genericParameters.contains(root)
        }
      )
      // `T.case(...)` is syntactically indistinguishable from an enum constructor before name
      // resolution, but a callable-local `T` shadows a module enum. Do not make that enum
      // reachable merely to reject the generic metatype use later in semantic resolution.
      result.potentialEnumConstructors = Set(
        result.potentialEnumConstructors.filter {
          guard let root = DottedName.root(of: $0.typeName) else { return true }
          return !genericParameters.contains(root)
        }
      )
    }
    ValueRootedReferenceFilter.apply(to: &result, in: declaration)
    return result
  }

  private static func collectTypeNames(_ type: RawTypeReference, into names: inout Set<String>) {
    if type.kind == .named, let name = type.name { names.insert(name) }
    for child in type.children { collectTypeNames(child, into: &names) }
  }

  private static func collectStatement(
    _ statement: ParsedStatement,
    into references: inout VerificationReferences
  ) {
    switch statement {
    case .local(_, _, let annotation, let initializer, _):
      if let annotation { collectTypeNames(annotation, into: &references.typeNames) }
      collectExpression(initializer, into: &references)
    case .assignment(_, let value, _), .ghostAssignment(_, let value, _):
      collectExpression(value, into: &references)
    case .subscriptAssignment(_, let index, let value, _):
      collectExpression(index, into: &references)
      collectExpression(value, into: &references)
    case .proofStep(_, let expression, _), .expression(let expression):
      collectExpression(expression, into: &references)
    case .whileLoop(let condition, let invariants, let decreases, let body, _):
      collectExpression(condition, into: &references)
      for invariant in invariants { collectExpression(invariant, into: &references) }
      if let decreases { collectExpression(decreases, into: &references) }
      for nested in body { collectStatement(nested, into: &references) }
    case .forLoop(_, let head, let invariants, let decreases, let body, _):
      switch head {
      case .range(let lower, let upper, _):
        collectExpression(lower, into: &references)
        collectExpression(upper, into: &references)
      case .elements(let expression):
        collectExpression(expression, into: &references)
      }
      for invariant in invariants { collectExpression(invariant, into: &references) }
      if let decreases { collectExpression(decreases, into: &references) }
      for nested in body { collectStatement(nested, into: &references) }
    case .repeatLoop(let body, let condition, let invariants, let decreases, _):
      for nested in body { collectStatement(nested, into: &references) }
      collectExpression(condition, into: &references)
      for invariant in invariants { collectExpression(invariant, into: &references) }
      if let decreases { collectExpression(decreases, into: &references) }
    case .switchStatement(let subject, let cases, let defaultBody, _, _):
      collectExpression(subject, into: &references)
      for item in cases {
        for pattern in item.patterns {
          if let typeName = pattern.typeName { references.typeNames.insert(typeName) }
        }
        for nested in item.body { collectStatement(nested, into: &references) }
      }
      for nested in defaultBody ?? [] { collectStatement(nested, into: &references) }
    case .havoc(_, let annotation, _, _, _):
      if let annotation { collectTypeNames(annotation, into: &references.typeNames) }
    case .ghostBinding(_, _, let annotation, let value, _):
      collectTypeNames(annotation, into: &references.typeNames)
      collectExpression(value, into: &references)
    case .reveal(let name, _):
      references.callableNames.insert(name)
    case .ifElse(let condition, let thenBody, let elseBody, _):
      collectExpression(condition, into: &references)
      for nested in thenBody { collectStatement(nested, into: &references) }
      for nested in elseBody { collectStatement(nested, into: &references) }
    case .return(let expression, _):
      if let expression { collectExpression(expression, into: &references) }
    case .throwStatement:
      break
    }
  }

  private static func collectExpression(
    _ expression: ParsedExpression,
    into references: inout VerificationReferences
  ) {
    switch expression {
    case .sequence(let elements, _):
      for element in elements { collectExpression(element, into: &references) }
    case .unary(_, let operand, _):
      collectExpression(operand, into: &references)
    case .binary(_, let left, let right, _), .subscriptAccess(let left, let right, _):
      collectExpression(left, into: &references)
      collectExpression(right, into: &references)
    case .member(let base, _, _):
      if let name = dottedName(of: base) { references.typeNames.insert(name) }
      collectExpression(base, into: &references)
    case .call(let callee, let arguments, _):
      if let name = dottedName(of: callee) {
        references.callableNames.insert(name)
        if case .member(let base, _, _) = callee, let typeName = dottedName(of: base) {
          references.potentialEnumConstructors.insert(
            PotentialEnumConstructorReference(callableName: name, typeName: typeName)
          )
        }
      } else {
        collectExpression(callee, into: &references)
      }
      for argument in arguments { collectExpression(argument.value, into: &references) }
    case .interpolation(let segments, _):
      for case .expression(let expression) in segments {
        collectExpression(expression, into: &references)
      }
    case .closure(_, let body, _), .quantifier(_, _, _, let body, _):
      collectExpression(body, into: &references)
    case .conditional(let condition, let thenValue, let elseValue, _):
      collectExpression(condition, into: &references)
      collectExpression(thenValue, into: &references)
      collectExpression(elseValue, into: &references)
    case .dictionaryLiteral(let entries, _):
      for entry in entries {
        collectExpression(entry.key, into: &references)
        collectExpression(entry.value, into: &references)
      }
    case .boolean, .integer, .nilLiteral, .identifier, .result, .unsupported, .string,
      .implicitMember:
      break
    }
  }

  private static func dottedName(of expression: ParsedExpression) -> String? {
    switch expression {
    case .identifier(let name, _): name
    case .member(let base, let member, _): dottedName(of: base).map { "\($0).\(member)" }
    default: nil
    }
  }
}
