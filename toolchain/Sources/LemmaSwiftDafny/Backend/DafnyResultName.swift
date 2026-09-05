// Chooses a method's Dafny out-parameter. LemmaScript uses `res`; when that spelling already
// belongs to the source method's scope, a prime produces a name no Swift identifier can occupy.

import LemmaSwiftCompiler

extension VerificationFunction {
  func methodResultName(callableNames: [String: String]) -> String {
    let preferred = "res"
    guard usesDafnyName(preferred, callableNames: callableNames) else { return preferred }
    return "res'"
  }

  private func usesDafnyName(
    _ name: String,
    callableNames: [String: String]
  ) -> Bool {
    parameters.contains { $0.name == name }
      || contract.requires.usesDafnyName(name, callableNames: callableNames)
      || contract.ensures.usesDafnyName(name, callableNames: callableNames)
      || contract.decreases?.usesDafnyName(name, callableNames: callableNames) == true
      || body.usesDafnyName(name, callableNames: callableNames)
  }

  fileprivate func methodTemporaryName(
    index: Int,
    callableNames: [String: String]
  ) -> String {
    var candidate = "callResult\(index)"
    while usesDafnyName(candidate, callableNames: callableNames) { candidate += "'" }
    return candidate
  }
}

/// Deterministic names for ordered call temporaries. The numeric stem separates generated
/// temporaries from one another; primes freshen a stem away from every source and generated name
/// the function already uses.
struct DafnyTemporaryNameGenerator {
  let function: VerificationFunction
  let callableNames: [String: String]
  private var nextIndex = 0

  init(function: VerificationFunction, callableNames: [String: String]) {
    self.function = function
    self.callableNames = callableNames
  }

  mutating func next() -> String {
    defer { nextIndex += 1 }
    return function.methodTemporaryName(index: nextIndex, callableNames: callableNames)
  }
}

extension Array where Element == VerificationStatement {
  fileprivate func usesDafnyName(_ name: String, callableNames: [String: String]) -> Bool {
    contains { $0.usesDafnyName(name, callableNames: callableNames) }
  }
}

extension VerificationStatement {
  fileprivate func usesDafnyName(_ name: String, callableNames: [String: String]) -> Bool {
    switch self {
    case .local(let local, _, _, _, let initializer, _):
      return local == name
        || initializer.usesDafnyName(name, callableNames: callableNames)
    case .assignment(let target, let value, _),
      .sequenceAppend(let target, let value, _),
      .setInsert(let target, let value, _),
      .setRemove(let target, let value, _),
      .ghostAssignment(let target, let value, _):
      return target == name || value.usesDafnyName(name, callableNames: callableNames)
    case .sequenceAssignment(let target, let index, let value, _):
      return target == name
        || index.usesDafnyName(name, callableNames: callableNames)
        || value.usesDafnyName(name, callableNames: callableNames)
    case .dictionaryAssignment(let target, let key, let value, _):
      return target == name
        || key.usesDafnyName(name, callableNames: callableNames)
        || value?.usesDafnyName(name, callableNames: callableNames) == true
    case .proofStep(_, let claim, _):
      return claim.usesDafnyName(name, callableNames: callableNames)
    case .countedLoop(
      let index, _, let lower, let upper, _, let element, let invariants, let body, _
    ):
      return index == name
        || element?.name == name
        || lower.usesDafnyName(name, callableNames: callableNames)
        || upper.usesDafnyName(name, callableNames: callableNames)
        || element?.sequence.usesDafnyName(name, callableNames: callableNames) == true
        || invariants.usesDafnyName(name, callableNames: callableNames)
        || body.usesDafnyName(name, callableNames: callableNames)
    case .repeatLoop(let body, let condition, let invariants, let decreases, _):
      return body.usesDafnyName(name, callableNames: callableNames)
        || condition.usesDafnyName(name, callableNames: callableNames)
        || invariants.usesDafnyName(name, callableNames: callableNames)
        || decreases.usesDafnyName(name, callableNames: callableNames)
    case .match(let subject, let arms, _):
      return subject.usesDafnyName(name, callableNames: callableNames)
        || arms.contains { arm in
          arm.binders.contains { $0 == name }
            || arm.constructorNames.contains {
              DafnyIdentifier.mangled($0) == name
            }
            || arm.body.usesDafnyName(name, callableNames: callableNames)
        }
    case .unreachableThrow:
      return false
    case .havoc(let variable, _, _, _):
      return variable == name
    case .ghostBinding(let variable, _, _, let initializer, _):
      return variable == name
        || initializer.usesDafnyName(name, callableNames: callableNames)
    case .reveal(let symbolID, _):
      return callableNames[symbolID] == name
    case .lemmaCall(let symbolID, let arguments, _):
      return callableNames[symbolID] == name
        || arguments.usesDafnyName(name, callableNames: callableNames)
    case .whileLoop(let condition, let invariants, let decreases, let body, _):
      return condition.usesDafnyName(name, callableNames: callableNames)
        || invariants.usesDafnyName(name, callableNames: callableNames)
        || decreases?.usesDafnyName(name, callableNames: callableNames) == true
        || body.usesDafnyName(name, callableNames: callableNames)
    case .ifElse(let condition, let thenBody, let elseBody, _):
      return condition.usesDafnyName(name, callableNames: callableNames)
        || thenBody.usesDafnyName(name, callableNames: callableNames)
        || elseBody.usesDafnyName(name, callableNames: callableNames)
    case .return(let value, _):
      return value?.usesDafnyName(name, callableNames: callableNames) == true
    case .expression(let expression):
      return expression.usesDafnyName(name, callableNames: callableNames)
    }
  }
}

extension Array where Element == VerificationExpression {
  fileprivate func usesDafnyName(_ name: String, callableNames: [String: String]) -> Bool {
    contains { $0.usesDafnyName(name, callableNames: callableNames) }
  }
}

extension VerificationExpression {
  fileprivate func usesDafnyName(_ name: String, callableNames: [String: String]) -> Bool {
    let ownsName: Bool
    switch kind {
    case .booleanLiteral, .integerLiteral, .nilLiteral, .result, .stringLiteral, .characterLiteral,
      .optionalInjection, .sequenceLiteral, .unary, .binary, .sequenceCount, .subscriptAccess,
      .fieldAccess, .text, .dictionaryLiteral, .setLiteral, .dictionaryLookup, .dictionaryKeys,
      .collectionContains, .conditional:
      ownsName = false
    case .variable(let variable):
      ownsName = variable == name
    case .call(let symbolID, _, _):
      ownsName = callableNames[symbolID] == name
    case .quantifier(_, let binder, _, _), .sequenceQuantifier(_, _, let binder, _):
      ownsName = binder == name
    case .constructor(let constructor, _):
      ownsName = DafnyIdentifier.mangled(constructor) == name
    case .enumRawValue(_, let cases), .rawEnumInitialization(_, let cases):
      ownsName = cases.contains { DafnyIdentifier.mangled($0.constructorName) == name }
    }
    return ownsName || directChildren.usesDafnyName(name, callableNames: callableNames)
  }
}
