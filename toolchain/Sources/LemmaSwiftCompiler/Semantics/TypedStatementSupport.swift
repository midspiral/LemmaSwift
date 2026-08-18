extension TypedStatement {
  var span: SourceSpan {
    switch self {
    case .local(let local): local.span
    case .assignment(_, _, let span), .ifElse(_, _, _, let span), .return(_, let span): span
    case .expression(let expression): expression.span
    }
  }
}
