// Structural Verification IR analyses shared by dependency discovery and statement-shape
// classification. Node-specific Dafny rendering stays in the printers; expression recursion
// itself comes from Verification IR's canonical `directChildren` order.

import LemmaSwiftCompiler

extension VerificationExpression {
  var calledSymbolIDs: Set<String> {
    var result = directChildren.reduce(into: Set<String>()) {
      $0.formUnion($1.calledSymbolIDs)
    }
    if case .call(let symbolID, _, _) = kind { result.insert(symbolID) }
    return result
  }

  var allTypes: [VerificationType] {
    [type] + directChildren.flatMap(\.allTypes)
  }
}

extension Array where Element == VerificationExpression {
  var calledSymbolIDs: Set<String> {
    reduce(into: Set<String>()) { $0.formUnion($1.calledSymbolIDs) }
  }
}

extension Array where Element == VerificationStatement {
  var calledSymbolIDs: Set<String> {
    reduce(into: Set<String>()) { $0.formUnion($1.calledSymbolIDs) }
  }
}

extension VerificationStatement {
  var calledSymbolIDs: Set<String> {
    switch self {
    case .local(_, _, _, _, let initializer, _):
      initializer.calledSymbolIDs
    case .assignment(_, let value, _), .sequenceAppend(_, let value, _),
      .setInsert(_, let value, _), .setRemove(_, let value, _):
      value.calledSymbolIDs
    case .sequenceAssignment(_, let index, let value, _):
      index.calledSymbolIDs.union(value.calledSymbolIDs)
    case .dictionaryAssignment(_, let key, let value, _):
      key.calledSymbolIDs.union(value?.calledSymbolIDs ?? [])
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

  var allTypes: [VerificationType] {
    switch self {
    case .local(_, let type, _, _, let initializer, _): [type] + initializer.allTypes
    case .assignment(_, let value, _), .sequenceAppend(_, let value, _),
      .setInsert(_, let value, _), .setRemove(_, let value, _):
      value.allTypes
    case .sequenceAssignment(_, let index, let value, _):
      index.allTypes + value.allTypes
    case .dictionaryAssignment(_, let key, let value, _):
      key.allTypes + (value?.allTypes ?? [])
    case .proofStep(_, let claim, _): claim.allTypes
    case .countedLoop(
      _, let indexType, let lower, let upper, _, let element, let invariants, let body, _
    ):
      [indexType] + lower.allTypes + upper.allTypes + (element?.sequence.allTypes ?? [])
        + invariants.flatMap(\.allTypes) + body.flatMap(\.allTypes)
    case .repeatLoop(let body, let condition, let invariants, let decreases, _):
      body.flatMap(\.allTypes) + condition.allTypes + invariants.flatMap(\.allTypes)
        + decreases.allTypes
    case .match(let subject, let arms, _):
      subject.allTypes + arms.flatMap { $0.body.flatMap(\.allTypes) }
    case .unreachableThrow, .reveal:
      []
    case .havoc(_, let type, _, _):
      [type]
    case .ghostBinding(_, let type, _, let initializer, _):
      [type] + initializer.allTypes
    case .ghostAssignment(_, let value, _):
      value.allTypes
    case .lemmaCall(_, let arguments, _):
      arguments.flatMap(\.allTypes)
    case .whileLoop(let condition, let invariants, let decreases, let body, _):
      condition.allTypes + invariants.flatMap(\.allTypes) + (decreases?.allTypes ?? [])
        + body.flatMap(\.allTypes)
    case .ifElse(let condition, let thenBody, let elseBody, _):
      condition.allTypes + thenBody.flatMap(\.allTypes) + elseBody.flatMap(\.allTypes)
    case .return(let value, _):
      value?.allTypes ?? []
    case .expression(let expression):
      expression.allTypes
    }
  }
}
