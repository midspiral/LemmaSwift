// Shape questions the emitter asks about a statement list. Kept apart from the printer because
// they are about the program's control flow, not about Dafny's syntax.

import LemmaSwiftCompiler

enum DafnyDeclarationShape: Equatable {
  case axiomFunction
  case function
  case functionByMethod
  case method
}

extension VerificationFunction {
  /// Mirrors LemmaScript's split: expression-convertible bodies are functions, an explicit
  /// `pure` keeps a statement implementation callable via `function by method`, and the rest are
  /// methods. Trusted declarations remain axiom functions regardless of an absent body.
  func dafnyDeclarationShape(statementFormCallees: Set<String>) -> DafnyDeclarationShape {
    if isTrusted { return .axiomFunction }
    let callsMethod = !body.calledSymbolIDs.isDisjoint(with: statementFormCallees)
    if forcePure && (body.requiresStatementForm || callsMethod) { return .functionByMethod }
    if statementFormCallees.contains(symbolID) { return .method }
    return .function
  }
}

extension Array where Element == VerificationStatement {
  /// Whether every path through these statements ends in a `return`. This is what makes an early
  /// return safe to rewrite as an if/else expression: the branch that returns leaves nothing to
  /// fall through to, so the statements after it are exactly the other branch.
  var returnsOnEveryPath: Bool {
    guard let last else { return false }
    switch last {
    case .return:
      return true
    case .ifElse(_, let thenBody, let elseBody, _):
      return thenBody.returnsOnEveryPath && elseBody.returnsOnEveryPath

    case .match(_, let arms, _):
      // A match returns on every path exactly when every arm does. An empty arm list would mean
      // there is no path at all, which is not something the resolver produces.
      return !arms.isEmpty && arms.allSatisfy { $0.body.returnsOnEveryPath }

    case .unreachableThrow:
      // Control cannot continue past a throw. Answering false would make the statements after an
      // early `throw` look reachable and lose the early-return rewrite.
      return true

    // A loop may run zero times, so neither bounds what follows it. The rest do not transfer
    // control at all. Each answered deliberately: a wrong answer here is silent.
    case .local, .assignment, .sequenceAppend, .expression, .whileLoop, .proofStep,
      .countedLoop, .repeatLoop, .havoc, .ghostBinding, .ghostAssignment, .reveal, .lemmaCall:
      return false
    }
  }

  /// Every verified callable mentioned from executable statements, used to propagate Dafny
  /// method form through the call graph.
  var calledSymbolIDs: Set<String> {
    reduce(into: Set<String>()) { $0.formUnion($1.calledSymbolIDs) }
  }
}

private extension VerificationStatement {
  var calledSymbolIDs: Set<String> {
    switch self {
    case .local(_, _, _, _, let initializer, _):
      initializer.calledSymbolIDs
    case .assignment(_, let value, _), .sequenceAppend(_, let value, _):
      value.calledSymbolIDs
    case .proofStep(_, let claim, _):
      claim.calledSymbolIDs
    case .countedLoop(_, _, let lower, let upper, _, let element, let invariants, let body, _):
      lower.calledSymbolIDs
        .union(upper.calledSymbolIDs)
        .union(element?.sequence.calledSymbolIDs ?? [])
        .union(invariants.calledSymbolIDs)
        .union(body.calledSymbolIDs)
    case .repeatLoop(let body, let condition, let invariants, let decreases, _):
      body.calledSymbolIDs
        .union(condition.calledSymbolIDs)
        .union(invariants.calledSymbolIDs)
        .union(decreases.calledSymbolIDs)
    case .match(let subject, let arms, _):
      arms.reduce(into: subject.calledSymbolIDs) { $0.formUnion($1.body.calledSymbolIDs) }
    case .unreachableThrow, .havoc, .reveal:
      []
    case .ghostBinding(_, _, _, let initializer, _):
      initializer.calledSymbolIDs
    case .ghostAssignment(_, let value, _):
      value.calledSymbolIDs
    case .lemmaCall(let symbolID, let arguments, _):
      arguments.calledSymbolIDs.union([symbolID])
    case .whileLoop(let condition, let invariants, let decreases, let body, _):
      condition.calledSymbolIDs
        .union(invariants.calledSymbolIDs)
        .union(decreases?.calledSymbolIDs ?? [])
        .union(body.calledSymbolIDs)
    case .ifElse(let condition, let thenBody, let elseBody, _):
      condition.calledSymbolIDs
        .union(thenBody.calledSymbolIDs)
        .union(elseBody.calledSymbolIDs)
    case .return(let value, _):
      value?.calledSymbolIDs ?? []
    case .expression(let expression):
      expression.calledSymbolIDs
    }
  }
}

private extension Array where Element == VerificationExpression {
  var calledSymbolIDs: Set<String> {
    reduce(into: Set<String>()) { $0.formUnion($1.calledSymbolIDs) }
  }
}

private extension VerificationExpression {
  var calledSymbolIDs: Set<String> {
    switch kind {
    case .booleanLiteral, .integerLiteral, .nilLiteral, .variable, .result, .stringLiteral,
      .characterLiteral:
      []
    case .sequenceLiteral(let elements), .setLiteral(let elements),
      .constructor(_, let elements), .text(_, let elements):
      elements.calledSymbolIDs
    case .unary(_, let operand), .sequenceCount(let operand), .dictionaryKeys(let operand),
      .fieldAccess(let operand, _), .enumRawValue(let operand, _),
      .rawEnumInitialization(let operand, _):
      operand.calledSymbolIDs
    case .binary(_, let left, let right, _, _),
      .subscriptAccess(let left, let right),
      .collectionContains(let left, let right):
      left.calledSymbolIDs.union(right.calledSymbolIDs)
    case .conditional(let condition, let thenValue, let elseValue):
      condition.calledSymbolIDs.union(thenValue.calledSymbolIDs).union(elseValue.calledSymbolIDs)
    case .call(let symbolID, _, let arguments):
      arguments.calledSymbolIDs.union([symbolID])
    case .quantifier(_, _, _, let body):
      body.calledSymbolIDs
    case .sequenceQuantifier(_, let sequence, _, let body):
      sequence.calledSymbolIDs.union(body.calledSymbolIDs)
    case .dictionaryLiteral(let entries):
      entries.reduce(into: Set<String>()) {
        $0.formUnion($1.key.calledSymbolIDs)
        $0.formUnion($1.value.calledSymbolIDs)
      }
    case .dictionaryLookup(let dictionary, let key, let fallback):
      dictionary.calledSymbolIDs
        .union(key.calledSymbolIDs)
        .union(fallback?.calledSymbolIDs ?? [])
    }
  }
}
