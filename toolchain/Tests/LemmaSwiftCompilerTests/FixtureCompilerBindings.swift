import LemmaSwiftCompiler

func fixtureCompilerBindings(_ declarations: [RawDeclaration]) -> RawCompilerBindings {
  let targets = Dictionary(
    uniqueKeysWithValues: declarations.map {
      (fixtureUSR($0.symbolID), $0.symbolID)
    })
  var references: [RawCompilerReference] = []
  for declaration in declarations {
    if let signature = declaration.callableSignature {
      for parameter in signature.parameters {
        collectType(parameter.type, at: parameter.span, into: &references)
      }
      collectType(signature.returnType, at: declaration.span, into: &references)
    }
    for statement in declaration.body.statements ?? [] {
      collectStatement(statement, declarations: declarations, into: &references)
    }
  }
  return RawCompilerBindings(targetSymbolIDsByUSR: targets, references: references)
}

private func collectType(
  _ type: RawTypeReference,
  at span: SourceSpan,
  into references: inout [RawCompilerReference]
) {
  if type.kind == .named, let name = type.name,
    let usr = standardLibraryUSR(name)
  {
    references.append(reference(usr: usr, name: name, kind: "ref.struct", at: span))
  }
  for child in type.children { collectType(child, at: span, into: &references) }
}

private func collectStatement(
  _ statement: ParsedStatement,
  declarations: [RawDeclaration],
  into references: inout [RawCompilerReference]
) {
  switch statement {
  case .local(_, _, let annotation, let value, let span):
    if let annotation { collectType(annotation, at: span, into: &references) }
    collectExpression(value, declarations: declarations, into: &references)
  case .assignment(_, let value, _), .ghostAssignment(_, let value, _),
    .proofStep(_, let value, _), .expression(let value):
    collectExpression(value, declarations: declarations, into: &references)
  case .subscriptAssignment(_, let index, let value, _):
    collectExpressions([index, value], declarations: declarations, into: &references)
  case .whileLoop(let condition, let invariants, let decreases, let body, _):
    collectExpressions(
      [condition] + invariants + [decreases].compactMap { $0 },
      declarations: declarations, into: &references)
    collectStatements(body, declarations: declarations, into: &references)
  case .forLoop(_, let head, let invariants, let decreases, let body, _):
    switch head {
    case .range(let lower, let upper, _):
      collectExpressions([lower, upper], declarations: declarations, into: &references)
    case .elements(let value):
      collectExpression(value, declarations: declarations, into: &references)
    }
    collectExpressions(
      invariants + [decreases].compactMap { $0 },
      declarations: declarations, into: &references)
    collectStatements(body, declarations: declarations, into: &references)
  case .repeatLoop(let body, let condition, let invariants, let decreases, _):
    collectStatements(body, declarations: declarations, into: &references)
    collectExpressions(
      [condition] + invariants + [decreases].compactMap { $0 },
      declarations: declarations, into: &references)
  case .switchStatement(let subject, let cases, let defaultBody, _, _):
    collectExpression(subject, declarations: declarations, into: &references)
    collectStatements(
      cases.flatMap(\.body) + (defaultBody ?? []),
      declarations: declarations, into: &references)
  case .ghostBinding(_, _, let type, let value, let span):
    collectType(type, at: span, into: &references)
    collectExpression(value, declarations: declarations, into: &references)
  case .ifElse(let condition, let thenBody, let elseBody, _):
    collectExpression(condition, declarations: declarations, into: &references)
    collectStatements(thenBody + elseBody, declarations: declarations, into: &references)
  case .return(let value, _):
    if let value { collectExpression(value, declarations: declarations, into: &references) }
  case .havoc, .reveal, .throwStatement:
    break
  }
}

private func collectExpression(
  _ expression: ParsedExpression,
  declarations: [RawDeclaration],
  into references: inout [RawCompilerReference]
) {
  switch expression {
  case .identifier(let name, let span):
    if let usr = standardLibraryUSR(name) {
      references.append(reference(usr: usr, name: name, kind: "ref.struct", at: span))
    }
  case .call(let callee, let arguments, _):
    if let name = dottedName(callee),
      let target = declarations.first(where: { $0.qualifiedName == name })
    {
      references.append(
        reference(
          usr: fixtureUSR(target.symbolID), name: target.name, kind: "ref.function.free",
          at: callee.span))
    }
    collectExpression(callee, declarations: declarations, into: &references)
    collectExpressions(arguments.map(\.value), declarations: declarations, into: &references)
  case .sequence(let values, _):
    collectExpressions(values, declarations: declarations, into: &references)
  case .unary(_, let value, _), .member(let value, _, _), .closure(_, let value, _),
    .quantifier(_, _, _, let value, _):
    collectExpression(value, declarations: declarations, into: &references)
  case .binary(_, let left, let right, _), .subscriptAccess(let left, let right, _):
    collectExpressions([left, right], declarations: declarations, into: &references)
  case .conditional(let condition, let thenValue, let elseValue, _):
    collectExpressions(
      [condition, thenValue, elseValue],
      declarations: declarations, into: &references)
  case .interpolation(let segments, _):
    collectExpressions(
      segments.compactMap {
        guard case .expression(let value) = $0 else { return nil }
        return value
      }, declarations: declarations, into: &references)
  case .dictionaryLiteral(let entries, _):
    collectExpressions(
      entries.flatMap { [$0.key, $0.value] },
      declarations: declarations, into: &references)
  case .boolean, .integer, .nilLiteral, .result, .unsupported, .string, .implicitMember:
    break
  }
}

private func collectStatements(
  _ statements: [ParsedStatement], declarations: [RawDeclaration],
  into references: inout [RawCompilerReference]
) {
  for statement in statements {
    collectStatement(statement, declarations: declarations, into: &references)
  }
}

private func collectExpressions(
  _ expressions: [ParsedExpression], declarations: [RawDeclaration],
  into references: inout [RawCompilerReference]
) {
  for expression in expressions {
    collectExpression(expression, declarations: declarations, into: &references)
  }
}

private func dottedName(_ expression: ParsedExpression) -> String? {
  switch expression {
  case .identifier(let name, _): name
  case .member(let base, let member, _): dottedName(base).map { "\($0).\(member)" }
  default: nil
  }
}

private func fixtureUSR(_ symbolID: String) -> String { "test:\(symbolID)" }

private func standardLibraryUSR(_ name: String) -> String? {
  switch name {
  case "Bool", "Swift.Bool": "s:Sb"
  case "Int", "Swift.Int": "s:Si"
  case "UInt8", "Swift.UInt8": "s:s5UInt8V"
  case "String", "Swift.String": "s:SS"
  case "Character", "Swift.Character": "s:SJ"
  case "Void", "Swift.Void": "s:s4Voida"
  default: nil
  }
}

private func reference(
  usr: String, name: String, kind: String, at span: SourceSpan
) -> RawCompilerReference {
  RawCompilerReference(
    usr: usr, name: name, kind: "source.lang.swift.\(kind)",
    line: span.start.line, column: span.start.column)
}
