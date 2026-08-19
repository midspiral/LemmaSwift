// Shape questions the emitter asks about a statement list. Kept apart from the printer because
// they are about the program's control flow, not about Dafny's syntax.

import LemmaSwiftCompiler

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
    case .local, .assignment, .expression, .whileLoop, .proofStep, .countedLoop, .repeatLoop,
      .havoc, .ghostBinding, .ghostAssignment, .reveal, .lemmaCall:
      return false
    }
  }
}
