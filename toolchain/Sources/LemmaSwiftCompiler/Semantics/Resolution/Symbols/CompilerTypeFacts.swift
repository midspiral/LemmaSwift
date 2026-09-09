extension CompilerBindingIndex {
  func expressionType(at span: SourceSpan) -> RawTypeReference? {
    typeFactsByFile[span.file, default: []].first {
      $0.kind == .expression
        && $0.utf8Offset == span.start.utf8Offset
        && $0.utf8Offset + $0.utf8Length == span.end.utf8Offset
    }?.type
  }

  func variableType(in span: SourceSpan) -> RawTypeReference? {
    typeFactsByFile[span.file, default: []].first {
      $0.kind == .variable
        && $0.utf8Offset >= span.start.utf8Offset
        && $0.utf8Offset + $0.utf8Length <= span.end.utf8Offset
    }?.type
  }
}
