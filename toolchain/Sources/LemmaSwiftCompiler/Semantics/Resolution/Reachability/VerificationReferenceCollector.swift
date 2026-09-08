// Finds unresolved call and type spellings in one declaration. Reachability runs before semantic
// type checking, so this walks the same parsed body/specification trees resolution will consume.

struct VerificationReferences {
  var callableNames: Set<String> = []
  var typeNames: Set<String> = []
  var potentialEnumConstructors: Set<PotentialEnumConstructorReference> = []
  var specificationCallableNames: Set<String> = []
  var specificationTypeNames: Set<String> = []
  var specificationEnumConstructors: Set<PotentialEnumConstructorReference> = []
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
        collectSpecificationExpression(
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
      result.specificationTypeNames = Set(
        result.specificationTypeNames.filter {
          DottedName.root(of: $0).map { !genericParameters.contains($0) } ?? true
        }
      )
      result.specificationCallableNames = Set(
        result.specificationCallableNames.filter {
          DottedName.root(of: $0).map { !genericParameters.contains($0) } ?? true
        }
      )
      result.specificationEnumConstructors = Set(
        result.specificationEnumConstructors.filter {
          DottedName.root(of: $0.typeName).map { !genericParameters.contains($0) } ?? true
        }
      )
    }
    ValueRootedReferenceFilter.apply(to: &result, in: declaration)
    return result
  }

  static func collectSpecificationExpression(
    _ expression: ParsedExpression,
    into references: inout VerificationReferences
  ) {
    var collected = VerificationReferences()
    collectExpression(expression, into: &collected)
    references.callableNames.formUnion(collected.callableNames)
    references.typeNames.formUnion(collected.typeNames)
    references.potentialEnumConstructors.formUnion(collected.potentialEnumConstructors)
    references.specificationCallableNames.formUnion(collected.callableNames)
    references.specificationTypeNames.formUnion(collected.typeNames)
    references.specificationEnumConstructors.formUnion(collected.potentialEnumConstructors)
  }

  static func collectTypeNames(_ type: RawTypeReference, into names: inout Set<String>) {
    if type.kind == .named, let name = type.name { names.insert(name) }
    for child in type.children { collectTypeNames(child, into: &names) }
  }

  static func collectStatement(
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
    case .proofStep(_, let expression, _):
      collectSpecificationExpression(expression, into: &references)
    case .expression(let expression):
      collectExpression(expression, into: &references)
    case .whileLoop(let condition, let invariants, let decreases, let body, _):
      collectExpression(condition, into: &references)
      for invariant in invariants { collectSpecificationExpression(invariant, into: &references) }
      if let decreases { collectSpecificationExpression(decreases, into: &references) }
      for nested in body { collectStatement(nested, into: &references) }
    case .forLoop(_, let head, let invariants, let decreases, let body, _):
      switch head {
      case .range(let lower, let upper, _):
        collectExpression(lower, into: &references)
        collectExpression(upper, into: &references)
      case .elements(let expression):
        collectExpression(expression, into: &references)
      }
      for invariant in invariants { collectSpecificationExpression(invariant, into: &references) }
      if let decreases { collectSpecificationExpression(decreases, into: &references) }
      for nested in body { collectStatement(nested, into: &references) }
    case .repeatLoop(let body, let condition, let invariants, let decreases, _):
      for nested in body { collectStatement(nested, into: &references) }
      collectExpression(condition, into: &references)
      for invariant in invariants { collectSpecificationExpression(invariant, into: &references) }
      if let decreases { collectSpecificationExpression(decreases, into: &references) }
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
      if let annotation {
        var names: Set<String> = []
        collectTypeNames(annotation, into: &names)
        references.typeNames.formUnion(names)
        references.specificationTypeNames.formUnion(names)
      }
    case .ghostBinding(_, _, let annotation, let value, _):
      var names: Set<String> = []
      collectTypeNames(annotation, into: &names)
      references.typeNames.formUnion(names)
      references.specificationTypeNames.formUnion(names)
      collectSpecificationExpression(value, into: &references)
    case .reveal(let name, _):
      references.callableNames.insert(name)
      references.specificationCallableNames.insert(name)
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

}
