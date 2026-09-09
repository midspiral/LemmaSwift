// SourceKit supplies every Swift reference used by reachability. This collector handles only
// specification expressions, which live in comments and therefore have no compiler identity.

struct VerificationReferences {
  var specificationCallableNames: Set<String> = []
  var specificationTypeNames: Set<String> = []
}

enum VerificationReferenceCollector {
  static func references(in declaration: RawDeclaration) -> VerificationReferences {
    var result = VerificationReferences()
    let valueRoots = valueNames(in: declaration)
    let genericRoots = Set(declaration.callableSignature?.genericParameters ?? [])
    let blockedRoots = valueRoots.union(genericRoots)

    for annotation in declaration.annotations {
      if let expression = annotation.expression {
        collect(
          ParsedExpression.fromSpecification(expression, span: annotation.span),
          blockedRoots: blockedRoots,
          into: &result)
      }
    }
    for statement in declaration.body.statements ?? [] {
      collectSpecifications(in: statement, blockedRoots: blockedRoots, into: &result)
    }
    result.specificationTypeNames = Set(
      result.specificationTypeNames.filter { !hasRoot($0, in: genericRoots) })
    return result
  }

  private static func collectSpecifications(
    in statement: ParsedStatement,
    blockedRoots: Set<String>,
    into references: inout VerificationReferences
  ) {
    switch statement {
    case .proofStep(_, let expression, _), .ghostAssignment(_, let expression, _):
      collect(expression, blockedRoots: blockedRoots, into: &references)
    case .whileLoop(_, let invariants, let decreases, let body, _),
      .repeatLoop(let body, _, let invariants, let decreases, _),
      .forLoop(_, _, let invariants, let decreases, let body, _):
      for expression in invariants + [decreases].compactMap({ $0 }) {
        collect(expression, blockedRoots: blockedRoots, into: &references)
      }
      collectSpecifications(in: body, blockedRoots: blockedRoots, into: &references)
    case .switchStatement(_, let cases, let defaultBody, _, _):
      collectSpecifications(
        in: cases.flatMap(\.body) + (defaultBody ?? []),
        blockedRoots: blockedRoots,
        into: &references)
    case .havoc(_, let annotation, _, _, _):
      if let annotation { collectTypeNames(annotation, into: &references.specificationTypeNames) }
    case .ghostBinding(_, _, let annotation, let value, _):
      collectTypeNames(annotation, into: &references.specificationTypeNames)
      collect(value, blockedRoots: blockedRoots, into: &references)
    case .reveal(let name, _):
      if !hasRoot(name, in: blockedRoots) {
        references.specificationCallableNames.insert(name)
      }
    case .ifElse(_, let thenBody, let elseBody, _):
      collectSpecifications(
        in: thenBody + elseBody, blockedRoots: blockedRoots, into: &references)
    case .local, .assignment, .subscriptAssignment, .throwStatement, .return, .expression:
      break
    }
  }

  private static func collectSpecifications(
    in statements: [ParsedStatement],
    blockedRoots: Set<String>,
    into references: inout VerificationReferences
  ) {
    for statement in statements {
      collectSpecifications(in: statement, blockedRoots: blockedRoots, into: &references)
    }
  }

  private static func collect(
    _ expression: ParsedExpression,
    blockedRoots: Set<String>,
    into references: inout VerificationReferences
  ) {
    switch expression {
    case .sequence(let values, _):
      collect(values, blockedRoots: blockedRoots, into: &references)
    case .unary(_, let value, _), .member(let value, _, _):
      if case .member(let base, _, _) = expression, let name = dottedName(of: base),
        !hasRoot(name, in: blockedRoots)
      {
        references.specificationTypeNames.insert(name)
      }
      collect(value, blockedRoots: blockedRoots, into: &references)
    case .binary(_, let left, let right, _), .subscriptAccess(let left, let right, _):
      collect([left, right], blockedRoots: blockedRoots, into: &references)
    case .call(let callee, let arguments, _):
      if let name = dottedName(of: callee), !hasRoot(name, in: blockedRoots) {
        references.specificationCallableNames.insert(name)
      } else {
        collect(callee, blockedRoots: blockedRoots, into: &references)
      }
      collect(arguments.map(\.value), blockedRoots: blockedRoots, into: &references)
    case .interpolation(let segments, _):
      collect(
        segments.compactMap { if case .expression(let value) = $0 { value } else { nil } },
        blockedRoots: blockedRoots,
        into: &references)
    case .closure(let parameters, let body, _):
      collect(body, blockedRoots: blockedRoots.union(parameters), into: &references)
    case .quantifier(_, let binder, _, let body, _):
      collect(body, blockedRoots: blockedRoots.union([binder]), into: &references)
    case .conditional(let condition, let thenValue, let elseValue, _):
      collect(
        [condition, thenValue, elseValue], blockedRoots: blockedRoots, into: &references)
    case .dictionaryLiteral(let entries, _):
      collect(
        entries.flatMap { [$0.key, $0.value] }, blockedRoots: blockedRoots, into: &references)
    case .boolean, .integer, .nilLiteral, .identifier, .result, .unsupported, .string,
      .implicitMember:
      break
    }
  }

  private static func collect(
    _ expressions: [ParsedExpression],
    blockedRoots: Set<String>,
    into references: inout VerificationReferences
  ) {
    for expression in expressions {
      collect(expression, blockedRoots: blockedRoots, into: &references)
    }
  }

  private static func collectTypeNames(_ type: RawTypeReference, into names: inout Set<String>) {
    if type.kind == .named, let name = type.name { names.insert(name) }
    for child in type.children { collectTypeNames(child, into: &names) }
  }

  private static func valueNames(in declaration: RawDeclaration) -> Set<String> {
    var names = Set(declaration.callableSignature?.parameters.map(\.localName) ?? [])
    for statement in declaration.body.statements ?? [] {
      collectValueNames(in: statement, into: &names)
    }
    return names
  }

  private static func collectValueNames(
    in statement: ParsedStatement,
    into names: inout Set<String>
  ) {
    switch statement {
    case .local(let name, _, _, _, _), .havoc(let name, _, _, _, _),
      .ghostBinding(let name, _, _, _, _):
      names.insert(name)
    case .forLoop(let binder, _, _, _, let body, _):
      if let binder { names.insert(binder) }
      for nested in body { collectValueNames(in: nested, into: &names) }
    case .whileLoop(_, _, _, let body, _), .repeatLoop(let body, _, _, _, _):
      for nested in body { collectValueNames(in: nested, into: &names) }
    case .switchStatement(_, let cases, let defaultBody, _, _):
      names.formUnion(cases.flatMap(\.patterns).flatMap { $0.bindings ?? [] }.compactMap(\.name))
      for nested in cases.flatMap(\.body) + (defaultBody ?? []) {
        collectValueNames(in: nested, into: &names)
      }
    case .ifElse(_, let thenBody, let elseBody, _):
      for nested in thenBody + elseBody { collectValueNames(in: nested, into: &names) }
    case .assignment, .subscriptAssignment, .proofStep, .ghostAssignment, .reveal,
      .throwStatement, .return, .expression:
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

  private static func hasRoot(_ name: String, in blockedRoots: Set<String>) -> Bool {
    DottedName.root(of: name).map(blockedRoots.contains) ?? false
  }
}
