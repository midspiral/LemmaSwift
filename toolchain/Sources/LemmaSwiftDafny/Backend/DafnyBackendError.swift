// Why emission refused. Kept separate from `DafnyRunnerError`: this is the render stage
// declining to produce text, not the external prover failing to verify text it was given.
//
// Every case names the construct and where it was written, because the useful answer to
// "why can't this be verified yet" is a source location, not a category.

import LemmaSwiftCompiler

public enum DafnyBackendError: Error, Equatable, CustomStringConvertible {
  case unsupportedType(description: String, span: SourceSpan)
  case unsupportedStatement(description: String, span: SourceSpan)
  case unsupportedExpression(description: String, span: SourceSpan)
  case calleeOutsideModule(symbolID: String, span: SourceSpan)
  case calleeIsStatementForm(symbolID: String, span: SourceSpan)
  case unrepresentableName(qualifiedName: String, span: SourceSpan)
  case duplicateFunctionName(qualifiedName: String, other: String)
  case supportNameCollision(name: String, user: String)
  case declarationOutsideSourceSet(sourcePath: String)

  public var description: String {
    switch self {
    case .unsupportedType(let type, let span):
      "\(location(span)): the type '\(type)' has no verified Dafny representation yet."
    case .unsupportedStatement(let statement, let span):
      "\(location(span)): \(statement) cannot be expressed as a Dafny function body."
    case .unsupportedExpression(let expression, let span):
      "\(location(span)): \(expression) has no verified Dafny representation yet."
    case .calleeOutsideModule(let symbolID, let span):
      "\(location(span)): '\(symbolID)' is outside the configured Swift module. Phase 3 does "
        + "not invent cross-module Dafny imports or assumptions."
    case .calleeIsStatementForm(let symbolID, let span):
      "\(location(span)): '\(symbolID)' requires Dafny method form and cannot appear in this "
        + "specification or binder-scoped expression."
    case .unrepresentableName(let qualifiedName, let span):
      "\(location(span)): '\(qualifiedName)' cannot be spelled as a Dafny identifier."
    case .duplicateFunctionName(let qualifiedName, let other):
      "'\(qualifiedName)' and '\(other)' both become the same Dafny name; one of them must "
        + "be renamed before either can be verified."
    case .supportNameCollision(let name, let user):
      "'\(user)' becomes the Dafny name '\(name)', which is required by generated module "
        + "support; rename the Swift declaration."
    case .declarationOutsideSourceSet(let sourcePath):
      "A generated declaration is owned by '\(sourcePath)', which is absent from the "
        + "module's source-file table."
    }
  }

  private func location(_ span: SourceSpan) -> String {
    "\(span.file):\(span.start.line):\(span.start.column)"
  }
}
