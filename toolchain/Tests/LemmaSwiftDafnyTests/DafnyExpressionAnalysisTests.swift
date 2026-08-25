// The backend's cross-cutting analyses recurse through Verification IR's canonical children and
// add only the node-local facts they own.

import LemmaSwiftCompiler
import Testing

@testable import LemmaSwiftDafny

@Test
func expressionAnalysisCollectsNestedCallsAndTypesOnce() {
  let leaf = analysisExpression(
    .call(symbolID: "leaf", kind: .verifiedFunction, arguments: []),
    type: .named("Leaf")
  )
  let box = analysisExpression(
    .constructor(name: "Box", arguments: [leaf]),
    type: .named("Box")
  )
  let root = analysisExpression(
    .call(symbolID: "root", kind: .verifiedFunction, arguments: [box]),
    type: .named("Result")
  )

  #expect(root.calledSymbolIDs == ["leaf", "root"])
  #expect(root.allTypes == [.named("Result"), .named("Box"), .named("Leaf")])
}

private func analysisExpression(
  _ kind: VerificationExpressionKind,
  type: VerificationType
) -> VerificationExpression {
  VerificationExpression(
    kind: kind,
    type: type,
    span: SourceSpan(
      file: "Analysis.swift",
      start: SourcePosition(utf8Offset: 0, line: 1, column: 1),
      end: SourcePosition(utf8Offset: 1, line: 1, column: 2)
    )
  )
}
