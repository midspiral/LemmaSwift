// Conditional branches are all preserved because even an unselected declaration can affect
// overload lookup and nominal shape. Their provenance makes them negative evidence only: without
// the Swift build configuration, extraction cannot select one branch as proof semantics.

import LemmaSwiftCompiler

extension DeclarationScanner {
  func enterConditionalCompilation() {
    conditionalCompilationDepth += 1
  }

  func exitConditionalCompilation() {
    conditionalCompilationDepth -= 1
  }

  func conditionalCompilationIssues(span: SourceSpan) -> [RawEligibilityIssue] {
    guard conditionalCompilationDepth > 0 else { return [] }
    return [
      RawEligibilityIssue(
        code: "eligibility.conditional-compilation",
        message:
          "Declarations under '#if' cannot be admitted without the Swift build's active "
          + "compilation conditions.",
        span: span
      )
    ]
  }
}
