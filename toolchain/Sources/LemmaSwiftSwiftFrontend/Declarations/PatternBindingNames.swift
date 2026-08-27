// Stored-property patterns may introduce several names. All of them remain Raw namespace
// blockers even though tuple destructuring itself is outside the verified datatype subset.

import SwiftSyntax

func patternBindingNames(in pattern: PatternSyntax) -> [String] {
  let collector = PatternBindingNameCollector(viewMode: .sourceAccurate)
  collector.walk(pattern)
  return collector.names
}

private final class PatternBindingNameCollector: SyntaxVisitor {
  var names: [String] = []

  override func visit(_ node: IdentifierPatternSyntax) -> SyntaxVisitorContinueKind {
    names.append(node.identifier.text)
    return .skipChildren
  }
}
