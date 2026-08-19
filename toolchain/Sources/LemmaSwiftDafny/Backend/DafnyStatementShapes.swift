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
    case .local, .assignment, .expression, .whileLoop, .proofStep:
      return false
    }
  }
}
