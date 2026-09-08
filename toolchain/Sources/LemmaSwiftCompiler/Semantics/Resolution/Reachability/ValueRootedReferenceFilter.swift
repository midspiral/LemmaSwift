// Reachability runs before typing, so it conservatively treats every parameter or local binder in
// a declaration as a possible value root. Omitting an extern here can only make resolution fail
// closed; retaining an unrelated extern would add an axiom the typed call never selected.

enum ValueRootedReferenceFilter {
  static func apply(to references: inout VerificationReferences, in declaration: RawDeclaration) {
    var names = Set(declaration.callableSignature?.parameters.map(\.localName) ?? [])
    for annotation in declaration.annotations {
      if let expression = annotation.expression {
        collectBindings(
          in: ParsedExpression.fromSpecification(expression, span: annotation.span), into: &names)
      }
    }
    for statement in declaration.body.statements ?? [] {
      collectBindings(in: statement, into: &names)
    }
    references.callableNames = Set(
      references.callableNames.filter { reference in
        DottedName.root(of: reference).map { !names.contains($0) } ?? true
      }
    )
    references.potentialEnumConstructors = Set(
      references.potentialEnumConstructors.filter { reference in
        DottedName.root(of: reference.callableName).map { !names.contains($0) } ?? true
      }
    )
    references.specificationCallableNames = Set(
      references.specificationCallableNames.filter { reference in
        DottedName.root(of: reference).map { !names.contains($0) } ?? true
      }
    )
    references.specificationEnumConstructors = Set(
      references.specificationEnumConstructors.filter { reference in
        DottedName.root(of: reference.callableName).map { !names.contains($0) } ?? true
      }
    )
  }

  private static func collectBindings(
    in statement: ParsedStatement,
    into names: inout Set<String>
  ) {
    switch statement {
    case .local(let name, _, _, let value, _):
      names.insert(name)
      collectBindings(in: value, into: &names)
    case .assignment(_, let value, _), .ghostAssignment(_, let value, _),
      .proofStep(_, let value, _):
      collectBindings(in: value, into: &names)
    case .subscriptAssignment(_, let index, let value, _):
      collectBindings(in: [index, value], into: &names)
    case .whileLoop(let condition, let invariants, let decreases, let body, _):
      collectBindings(in: [condition] + invariants + [decreases].compactMap { $0 }, into: &names)
      collectBindings(in: body, into: &names)
    case .forLoop(let binder, let head, let invariants, let decreases, let body, _):
      if let binder { names.insert(binder) }
      switch head {
      case .range(let lower, let upper, _):
        collectBindings(in: [lower, upper], into: &names)
      case .elements(let value): collectBindings(in: value, into: &names)
      }
      collectBindings(in: invariants + [decreases].compactMap { $0 }, into: &names)
      collectBindings(in: body, into: &names)
    case .repeatLoop(let body, let condition, let invariants, let decreases, _):
      collectBindings(in: body, into: &names)
      collectBindings(in: [condition] + invariants + [decreases].compactMap { $0 }, into: &names)
    case .switchStatement(let subject, let cases, let defaultBody, _, _):
      collectBindings(in: subject, into: &names)
      for item in cases {
        for name in item.patterns.flatMap({ $0.bindings ?? [] }).compactMap(\.name) {
          names.insert(name)
        }
        collectBindings(in: item.body, into: &names)
      }
      collectBindings(in: defaultBody ?? [], into: &names)
    case .havoc(let name, _, _, _, _): names.insert(name)
    case .ghostBinding(let name, _, _, let value, _):
      names.insert(name)
      collectBindings(in: value, into: &names)
    case .ifElse(let condition, let thenBody, let elseBody, _):
      collectBindings(in: condition, into: &names)
      collectBindings(in: thenBody + elseBody, into: &names)
    case .return(let value, _):
      if let value { collectBindings(in: value, into: &names) }
    case .expression(let value): collectBindings(in: value, into: &names)
    case .reveal, .throwStatement: break
    }
  }

  private static func collectBindings(
    in statements: [ParsedStatement],
    into names: inout Set<String>
  ) {
    for statement in statements { collectBindings(in: statement, into: &names) }
  }

  private static func collectBindings(
    in expressions: [ParsedExpression],
    into names: inout Set<String>
  ) {
    for expression in expressions { collectBindings(in: expression, into: &names) }
  }

  private static func collectBindings(
    in expression: ParsedExpression,
    into names: inout Set<String>
  ) {
    switch expression {
    case .sequence(let values, _): collectBindings(in: values, into: &names)
    case .unary(_, let value, _), .member(let value, _, _):
      collectBindings(in: value, into: &names)
    case .binary(_, let left, let right, _), .subscriptAccess(let left, let right, _):
      collectBindings(in: [left, right], into: &names)
    case .conditional(let condition, let thenValue, let elseValue, _):
      collectBindings(in: [condition, thenValue, elseValue], into: &names)
    case .call(let callee, let arguments, _):
      collectBindings(in: callee, into: &names)
      collectBindings(in: arguments.map(\.value), into: &names)
    case .closure(let parameters, let body, _):
      names.formUnion(parameters)
      collectBindings(in: body, into: &names)
    case .dictionaryLiteral(let entries, _):
      collectBindings(in: entries.flatMap { [$0.key, $0.value] }, into: &names)
    case .quantifier(_, let binder, _, let body, _):
      names.insert(binder)
      collectBindings(in: body, into: &names)
    case .interpolation(let segments, _):
      for case .expression(let expression) in segments {
        collectBindings(in: expression, into: &names)
      }
    case .boolean, .integer, .nilLiteral, .identifier, .result, .unsupported, .string,
      .implicitMember:
      break
    }
  }
}
