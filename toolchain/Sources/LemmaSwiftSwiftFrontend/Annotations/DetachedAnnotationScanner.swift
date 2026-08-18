// Reports `//@` comments that no declaration claimed.
// It re-reads the raw bytes rather than the syntax tree because an unattached annotation may sit
// somewhere the tree has no node for at all; the attachment pass tells it which offsets to skip.

import LemmaSwiftCompiler
import SwiftSyntax

/// Reports the `//@` comments the attachment pass did not claim. It works on raw UTF-8 rather
/// than on the syntax tree precisely because those comments are attached to nothing.
enum DetachedAnnotationScanner {
  static func diagnostics(
    source: String,
    sourceMapper: SourceMapper,
    attachedOffsets: Set<Int>
  ) -> [CompilerDiagnostic] {
    let bytes = Array(source.utf8)
    var diagnostics: [CompilerDiagnostic] = []
    var lineStart = 0

    while lineStart <= bytes.count {
      let lineEnd = bytes[lineStart...].firstIndex(of: newline) ?? bytes.count
      if let diagnostic = detachedAnnotationDiagnostic(
        bytes: bytes,
        lineStart: lineStart,
        lineEnd: lineEnd,
        sourceMapper: sourceMapper,
        attachedOffsets: attachedOffsets
      ) {
        diagnostics.append(diagnostic)
      }
      if lineEnd == bytes.count { break }
      lineStart = lineEnd + 1
    }

    return diagnostics
  }

  /// A line earns a diagnostic only if it opens with `//@` and the attachment pass did not
  /// already claim that offset for some declaration.
  private static func detachedAnnotationDiagnostic(
    bytes: [UInt8],
    lineStart: Int,
    lineEnd: Int,
    sourceMapper: SourceMapper,
    attachedOffsets: Set<Int>
  ) -> CompilerDiagnostic? {
    let commentStart = firstNonBlankByte(in: bytes, from: lineStart, to: lineEnd)
    guard isAnnotationComment(bytes: bytes, at: commentStart, lineEnd: lineEnd),
      !attachedOffsets.contains(commentStart)
    else { return nil }

    return diagnostic(
      bytes: bytes, commentStart: commentStart, lineEnd: lineEnd, sourceMapper: sourceMapper)
  }

  private static func firstNonBlankByte(
    in bytes: [UInt8],
    from lineStart: Int,
    to lineEnd: Int
  ) -> Int {
    var index = lineStart
    while index < lineEnd, bytes[index] == space || bytes[index] == tab {
      index += 1
    }
    return index
  }

  private static func isAnnotationComment(
    bytes: [UInt8],
    at commentStart: Int,
    lineEnd: Int
  ) -> Bool {
    guard commentStart + 3 <= lineEnd else { return false }
    return bytes[commentStart] == slash && bytes[commentStart + 1] == slash
      && bytes[commentStart + 2] == atSign
  }

  /// The span deliberately covers the whole comment line, from the `//` to the newline, because
  /// that is the text the author has to move or delete.
  private static func diagnostic(
    bytes: [UInt8],
    commentStart: Int,
    lineEnd: Int,
    sourceMapper: SourceMapper
  ) -> CompilerDiagnostic {
    let text = String(decoding: bytes[commentStart..<lineEnd], as: UTF8.self)
    let span = sourceMapper.span(
      from: AbsolutePosition(utf8Offset: commentStart),
      to: AbsolutePosition(utf8Offset: lineEnd)
    )
    guard isLoopDirective(directiveKeyword(in: text)) else { return detached(span: span) }
    return loopDirectiveUnavailable(span: span)
  }

  private static func directiveKeyword(in text: String) -> String {
    text.dropFirst(3).split(whereSeparator: \.isWhitespace).first.map(String.init) ?? ""
  }

  /// Loop directives get their own message: they are not misplaced, they are not implemented yet.
  private static func isLoopDirective(_ keyword: String) -> Bool {
    keyword == "invariant" || keyword == "done_with"
  }

  private static func loopDirectiveUnavailable(span: SourceSpan) -> CompilerDiagnostic {
    CompilerDiagnostic(
      severity: .error,
      code: "annotation.loop-directive-unavailable",
      message: "Loop directives are planned for a later Raw IR schema.",
      span: span
    )
  }

  private static func detached(span: SourceSpan) -> CompilerDiagnostic {
    CompilerDiagnostic(
      severity: .error,
      code: "annotation.detached",
      message: "Annotation is not directly attached to a supported declaration or body prefix.",
      span: span
    )
  }
}

private let newline: UInt8 = 10
private let tab: UInt8 = 9
private let space: UInt8 = 32
private let slash: UInt8 = 47
private let atSign: UInt8 = 64
