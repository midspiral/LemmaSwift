// Exact type facts from SourceKit. Offsets are used instead of spellings so overloads,
// shadowing, inferred locals, and generic substitutions remain compiler decisions.

extension CompilerBindingIndex {
  func expressionType(at span: SourceSpan) -> RawTypeReference? {
    return typeFactsByFile[span.file, default: []].first {
      $0.kind == .expression
        && $0.utf8Offset == span.start.utf8Offset
        && $0.utf8Offset + $0.utf8Length == span.end.utf8Offset
    }?.type
  }

  func variableType(in span: SourceSpan) -> RawTypeReference? {
    return typeFactsByFile[span.file, default: []].first {
      $0.kind == .variable
        && $0.utf8Offset >= span.start.utf8Offset
        && $0.utf8Offset + $0.utf8Length <= span.end.utf8Offset
    }?.type
  }
}
