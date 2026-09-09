struct SpecificationReferences {
  var callableNames: Set<String> = []
  var typeNames: Set<String> = []
}

/// Finds dependencies in `//@` syntax, the only references SourceKit cannot report.
enum SpecificationReferenceCollector {
  static func references(in declaration: RawDeclaration) -> SpecificationReferences {
    var result = SpecificationReferences()
    var locals = Set(declaration.callableSignature?.parameters.map(\.localName) ?? [])
    locals.formUnion(declaration.callableSignature?.genericParameters ?? [])
    collectBindings(declaration.body.statements ?? [], into: &locals)
    for annotation in declaration.annotations {
      annotation.expression.map {
        collect(.fromSpecification($0, span: annotation.span), blocked: locals, into: &result)
      }
    }
    collectStatements(declaration.body.statements ?? [], blocked: locals, into: &result)
    return result
  }

  private static func collectStatements(
    _ statements: [ParsedStatement], blocked: Set<String>, into result: inout SpecificationReferences
  ) {
    for statement in statements {
      switch statement {
      case .proofStep(_, let value, _), .ghostAssignment(_, let value, _):
        collect(value, blocked: blocked, into: &result)
      case .whileLoop(_, let invariants, let decreases, let body, _),
        .repeatLoop(let body, _, let invariants, let decreases, _),
        .forLoop(_, _, let invariants, let decreases, let body, _):
        collect(invariants + [decreases].compactMap { $0 }, blocked: blocked, into: &result)
        collectStatements(body, blocked: blocked, into: &result)
      case .switchStatement(_, let cases, let fallback, _, _):
        collectStatements(cases.flatMap(\.body) + (fallback ?? []), blocked: blocked, into: &result)
      case .havoc(_, let type, _, _, _):
        type.map { collect($0, blocked: blocked, into: &result.typeNames) }
      case .ghostBinding(_, _, let type, let value, _):
        collect(type, blocked: blocked, into: &result.typeNames)
        collect(value, blocked: blocked, into: &result)
      case .reveal(let name, _): insert(name, blocked: blocked, into: &result.callableNames)
      case .ifElse(_, let thenBody, let elseBody, _):
        collectStatements(thenBody + elseBody, blocked: blocked, into: &result)
      case .local, .assignment, .subscriptAssignment, .expression, .return, .throwStatement:
        break
      }
    }
  }

  private static func collect(
    _ expression: ParsedExpression, blocked: Set<String>, into result: inout SpecificationReferences
  ) {
    switch expression {
    case .sequence(let values, _): collect(values, blocked: blocked, into: &result)
    case .unary(_, let value, _): collect(value, blocked: blocked, into: &result)
    case .binary(_, let a, let b, _), .subscriptAccess(let a, let b, _):
      collect([a, b], blocked: blocked, into: &result)
    case .member(let base, _, _):
      ExpressionResolver.dottedName(of: base).map {
        insert($0, blocked: blocked, into: &result.typeNames)
      }
      collect(base, blocked: blocked, into: &result)
    case .call(let callee, let arguments, _):
      if let name = ExpressionResolver.dottedName(of: callee) {
        insert(name, blocked: blocked, into: &result.callableNames)
      } else { collect(callee, blocked: blocked, into: &result) }
      collect(arguments.map(\.value), blocked: blocked, into: &result)
    case .interpolation(let segments, _):
      collect(segments.compactMap { if case .expression(let value) = $0 { value } else { nil } },
        blocked: blocked, into: &result)
    case .closure(let parameters, let body, _):
      collect(body, blocked: blocked.union(parameters), into: &result)
    case .quantifier(_, let binder, let type, let body, _):
      type.map { insert($0, blocked: blocked, into: &result.typeNames) }
      collect(body, blocked: blocked.union([binder]), into: &result)
    case .conditional(let condition, let thenValue, let elseValue, _):
      collect([condition, thenValue, elseValue], blocked: blocked, into: &result)
    case .dictionaryLiteral(let entries, _):
      collect(entries.flatMap { [$0.key, $0.value] }, blocked: blocked, into: &result)
    case .boolean, .integer, .nilLiteral, .identifier, .result, .unsupported, .string,
      .implicitMember: break
    }
  }

  private static func collect(
    _ expressions: [ParsedExpression], blocked: Set<String>, into result: inout SpecificationReferences
  ) {
    for expression in expressions { collect(expression, blocked: blocked, into: &result) }
  }

  private static func collect(
    _ type: RawTypeReference, blocked: Set<String>, into names: inout Set<String>
  ) {
    if type.kind == .named, let name = type.name { insert(name, blocked: blocked, into: &names) }
    for child in type.children { collect(child, blocked: blocked, into: &names) }
  }

  private static func insert(_ name: String, blocked: Set<String>, into names: inout Set<String>) {
    guard DottedName.root(of: name).map({ !blocked.contains($0) }) ?? true else { return }
    names.insert(name)
  }

  private static func collectBindings(_ statements: [ParsedStatement], into names: inout Set<String>) {
    for statement in statements {
      switch statement {
      case .local(let name, _, _, _, _), .havoc(let name, _, _, _, _),
        .ghostBinding(let name, _, _, _, _): names.insert(name)
      case .forLoop(let binder, _, _, _, let body, _):
        if let binder { names.insert(binder) }
        collectBindings(body, into: &names)
      case .whileLoop(_, _, _, let body, _), .repeatLoop(let body, _, _, _, _):
        collectBindings(body, into: &names)
      case .switchStatement(_, let cases, let fallback, _, _):
        names.formUnion(cases.flatMap(\.patterns).flatMap { $0.bindings ?? [] }.compactMap(\.name))
        collectBindings(cases.flatMap(\.body) + (fallback ?? []), into: &names)
      case .ifElse(_, let thenBody, let elseBody, _):
        collectBindings(thenBody + elseBody, into: &names)
      default: break
      }
    }
  }
}
