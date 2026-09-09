// SourceKit owns references in Swift syntax. This collector handles only the `//@` annotation
// expressions SourceKit cannot see because they live in comments.

struct SpecificationReferences {
  var callableNames: Set<String> = []
  var typeNames: Set<String> = []
}

enum SpecificationReferenceCollector {
  static func references(in declaration: RawDeclaration) -> SpecificationReferences {
    var result = SpecificationReferences()
    var blockedRoots = Set(declaration.callableSignature?.parameters.map(\.localName) ?? [])
    blockedRoots.formUnion(declaration.callableSignature?.genericParameters ?? [])
    collectBindingNames(in: declaration.body.statements ?? [], into: &blockedRoots)

    for annotation in declaration.annotations {
      guard let expression = annotation.expression else { continue }
      collect(
        ParsedExpression.fromSpecification(expression, span: annotation.span),
        blockedRoots: blockedRoots,
        into: &result)
    }
    collectSpecifications(
      in: declaration.body.statements ?? [], blockedRoots: blockedRoots, into: &result)
    return result
  }

  private static func collectSpecifications(
    in statements: [ParsedStatement],
    blockedRoots: Set<String>,
    into result: inout SpecificationReferences
  ) {
    for statement in statements {
      switch statement {
      case .proofStep(_, let expression, _), .ghostAssignment(_, let expression, _):
        collect(expression, blockedRoots: blockedRoots, into: &result)
      case .whileLoop(_, let invariants, let decreases, let body, _),
        .repeatLoop(let body, _, let invariants, let decreases, _),
        .forLoop(_, _, let invariants, let decreases, let body, _):
        for expression in invariants + [decreases].compactMap({ $0 }) {
          collect(expression, blockedRoots: blockedRoots, into: &result)
        }
        collectSpecifications(in: body, blockedRoots: blockedRoots, into: &result)
      case .switchStatement(_, let cases, let defaultBody, _, _):
        collectSpecifications(
          in: cases.flatMap(\.body) + (defaultBody ?? []),
          blockedRoots: blockedRoots,
          into: &result)
      case .havoc(_, let annotation, _, _, _):
        if let annotation {
          collect(annotation, blockedRoots: blockedRoots, into: &result.typeNames)
        }
      case .ghostBinding(_, _, let annotation, let value, _):
        collect(annotation, blockedRoots: blockedRoots, into: &result.typeNames)
        collect(value, blockedRoots: blockedRoots, into: &result)
      case .reveal(let name, _):
        insert(name, excluding: blockedRoots, into: &result.callableNames)
      case .ifElse(_, let thenBody, let elseBody, _):
        collectSpecifications(
          in: thenBody + elseBody, blockedRoots: blockedRoots, into: &result)
      case .local, .assignment, .subscriptAssignment, .expression, .return, .throwStatement:
        break
      }
    }
  }

  private static func collect(
    _ expression: ParsedExpression,
    blockedRoots: Set<String>,
    into result: inout SpecificationReferences
  ) {
    switch expression {
    case .sequence(let values, _):
      collect(values, blockedRoots: blockedRoots, into: &result)
    case .unary(_, let value, _):
      collect(value, blockedRoots: blockedRoots, into: &result)
    case .binary(_, let left, let right, _), .subscriptAccess(let left, let right, _):
      collect([left, right], blockedRoots: blockedRoots, into: &result)
    case .member(let base, _, _):
      if let name = dottedName(base) {
        insert(name, excluding: blockedRoots, into: &result.typeNames)
      }
      collect(base, blockedRoots: blockedRoots, into: &result)
    case .call(let callee, let arguments, _):
      if let name = dottedName(callee) {
        insert(name, excluding: blockedRoots, into: &result.callableNames)
      } else {
        collect(callee, blockedRoots: blockedRoots, into: &result)
      }
      collect(arguments.map(\.value), blockedRoots: blockedRoots, into: &result)
    case .interpolation(let segments, _):
      collect(
        segments.compactMap {
          guard case .expression(let value) = $0 else { return nil }
          return value
        }, blockedRoots: blockedRoots, into: &result)
    case .closure(let parameters, let body, _):
      collect(body, blockedRoots: blockedRoots.union(parameters), into: &result)
    case .quantifier(_, let binder, let binderType, let body, _):
      if let binderType {
        insert(binderType, excluding: blockedRoots, into: &result.typeNames)
      }
      collect(body, blockedRoots: blockedRoots.union([binder]), into: &result)
    case .conditional(let condition, let thenValue, let elseValue, _):
      collect([condition, thenValue, elseValue], blockedRoots: blockedRoots, into: &result)
    case .dictionaryLiteral(let entries, _):
      collect(
        entries.flatMap { [$0.key, $0.value] }, blockedRoots: blockedRoots, into: &result)
    case .boolean, .integer, .nilLiteral, .identifier, .result, .unsupported, .string,
      .implicitMember:
      break
    }
  }

  private static func collect(
    _ expressions: [ParsedExpression],
    blockedRoots: Set<String>,
    into result: inout SpecificationReferences
  ) {
    for expression in expressions {
      collect(expression, blockedRoots: blockedRoots, into: &result)
    }
  }

  private static func collect(
    _ type: RawTypeReference,
    blockedRoots: Set<String>,
    into names: inout Set<String>
  ) {
    if type.kind == .named, let name = type.name {
      insert(name, excluding: blockedRoots, into: &names)
    }
    for child in type.children { collect(child, blockedRoots: blockedRoots, into: &names) }
  }

  private static func insert(
    _ name: String,
    excluding blockedRoots: Set<String>,
    into names: inout Set<String>
  ) {
    guard DottedName.root(of: name).map({ !blockedRoots.contains($0) }) ?? true else { return }
    names.insert(name)
  }

  private static func dottedName(_ expression: ParsedExpression) -> String? {
    switch expression {
    case .identifier(let name, _): name
    case .member(let base, let member, _): dottedName(base).map { "\($0).\(member)" }
    default: nil
    }
  }

  private static func collectBindingNames(
    in statements: [ParsedStatement], into names: inout Set<String>
  ) {
    for statement in statements {
      switch statement {
      case .local(let name, _, _, _, _), .havoc(let name, _, _, _, _),
        .ghostBinding(let name, _, _, _, _):
        names.insert(name)
      case .forLoop(let binder, _, _, _, let body, _):
        if let binder { names.insert(binder) }
        collectBindingNames(in: body, into: &names)
      case .whileLoop(_, _, _, let body, _), .repeatLoop(let body, _, _, _, _):
        collectBindingNames(in: body, into: &names)
      case .switchStatement(_, let cases, let defaultBody, _, _):
        names.formUnion(cases.flatMap(\.patterns).flatMap { $0.bindings ?? [] }.compactMap(\.name))
        collectBindingNames(in: cases.flatMap(\.body) + (defaultBody ?? []), into: &names)
      case .ifElse(_, let thenBody, let elseBody, _):
        collectBindingNames(in: thenBody + elseBody, into: &names)
      case .assignment, .subscriptAssignment, .proofStep, .expression, .ghostAssignment,
        .reveal, .return, .throwStatement:
        break
      }
    }
  }
}
