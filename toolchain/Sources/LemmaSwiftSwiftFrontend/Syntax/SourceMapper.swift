// Translates swift-syntax positions into the compiler's file-relative SourceSpans.
// Every Raw IR node, diagnostic and annotation this target emits takes its location from here,
// so all of them agree on one offset/line/column convention.

import LemmaSwiftCompiler
import SwiftSyntax

struct SourceMapper {
  let file: String
  let converter: SourceLocationConverter

  func span(of node: some SyntaxProtocol) -> SourceSpan {
    span(of: Syntax(node))
  }

  func span(of syntax: Syntax) -> SourceSpan {
    span(
      from: syntax.positionAfterSkippingLeadingTrivia, to: syntax.endPositionBeforeTrailingTrivia)
  }

  func span(from start: AbsolutePosition, to end: AbsolutePosition) -> SourceSpan {
    let startLocation = converter.location(for: start)
    let endLocation = converter.location(for: end)
    return SourceSpan(
      file: file,
      start: SourcePosition(
        utf8Offset: start.utf8Offset,
        line: startLocation.line,
        column: startLocation.column
      ),
      end: SourcePosition(
        utf8Offset: end.utf8Offset,
        line: endLocation.line,
        column: endLocation.column
      )
    )
  }

  func point(at position: AbsolutePosition) -> SourceSpan {
    span(from: position, to: position)
  }
}
