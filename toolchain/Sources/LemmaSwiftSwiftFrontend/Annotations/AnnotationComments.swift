// Decides which `//@` comments belong to a declaration and turns them into Raw IR annotations.
// Attachment happens here, before any validation, because "is this comment attached at all?" is a
// lexical question about trivia, while everything downstream is a question about meaning.

import Foundation
import LemmaSwiftCompiler
import SwiftSyntax

struct AnnotationComment {
  let text: String
  let span: SourceSpan
}

struct AnnotationAttachment {
  let sourceMapper: SourceMapper
  let parser = AnnotationParser()

  /// The unbroken run of `//@` comments immediately above `token`. Scanning runs backwards from
  /// the token and stops at the first blank line or non-annotation trivia, so a comment separated
  /// from the declaration by an empty line is deliberately not attached to it.
  func comments(preceding token: TokenSyntax?) -> [AnnotationComment] {
    guard let token else { return [] }
    return annotationComments(inTriviaAbove: leadingTrivia(of: token))
  }

  /// Every comment passed in is marked attached even when it fails to parse: a malformed
  /// annotation has already been reported here and must not be reported again as detached.
  func parse(
    comments: [AnnotationComment],
    placement: AnnotationPlacement,
    diagnostics: inout [CompilerDiagnostic],
    attachedOffsets: inout Set<Int>
  ) -> [RawAnnotation] {
    comments.compactMap { comment in
      attachedOffsets.insert(comment.span.start.utf8Offset)
      do {
        return try parser.parse(line: comment.text, placement: placement, span: comment.span)
      } catch {
        diagnostics.append(Self.parseFailure(error, in: comment))
        return nil
      }
    }
  }

  /// Trivia pieces carry no absolute positions of their own, so they are accumulated forwards
  /// once and the attachment scan then walks the result backwards.
  private func leadingTrivia(of token: TokenSyntax) -> [TriviaRecord] {
    var position = token.position
    var records: [TriviaRecord] = []
    for piece in token.leadingTrivia {
      let start = position
      position += piece.sourceLength
      records.append(TriviaRecord(piece: piece, start: start, end: position))
    }
    return records
  }

  /// Walks back from the declaration and stops at the first piece that breaks the attachment: a
  /// blank line, an ordinary comment, or any other trivia. Only spaces, tabs and single newlines
  /// may sit between an annotation and what it annotates.
  private func annotationComments(inTriviaAbove records: [TriviaRecord]) -> [AnnotationComment] {
    var comments: [AnnotationComment] = []
    scan: for record in records.reversed() {
      switch record.piece {
      case .spaces, .tabs:
        continue
      case .newlines(let count), .carriageReturns(let count), .carriageReturnLineFeeds(let count):
        if count > 1 { break scan }
      case .lineComment(let text):
        guard text.trimmingCharacters(in: .whitespaces).hasPrefix("//@") else { break scan }
        comments.append(
          AnnotationComment(
            text: text,
            span: sourceMapper.span(from: record.start, to: record.end)
          )
        )
      default:
        break scan
      }
    }
    return Array(comments.reversed())
  }

  /// An `AnnotationParseError` already carries the code and message the author should see.
  /// Anything else is a defect in the parser, and is reported under a generic code so it is
  /// still surfaced rather than swallowed.
  private static func parseFailure(_ error: Error, in comment: AnnotationComment) -> CompilerDiagnostic {
    guard let parseError = error as? AnnotationParseError else {
      return CompilerDiagnostic(
        severity: .error,
        code: "annotation.invalid",
        message: String(describing: error),
        span: comment.span
      )
    }
    return CompilerDiagnostic(
      severity: .error,
      code: parseError.code,
      message: parseError.message,
      span: refinedSpan(of: comment, byOffsetInLine: parseError.utf8OffsetInLine)
    )
  }

  /// Advances the comment's span to the exact error byte when the parser pinpointed one.
  /// The parser's offset is within the *trimmed* line, so the comment text's own leading
  /// whitespace is added back; a line comment cannot contain a newline, so the line is
  /// unchanged and the column advances by the same UTF-8 distance swift-syntax columns use.
  private static func refinedSpan(
    of comment: AnnotationComment,
    byOffsetInLine offset: Int?
  ) -> SourceSpan {
    guard let offset else { return comment.span }
    let leading = comment.text.prefix(while: \.isWhitespace).utf8.count
    let delta = leading + offset
    let start = comment.span.start
    return SourceSpan(
      file: comment.span.file,
      start: SourcePosition(
        utf8Offset: start.utf8Offset + delta,
        line: start.line,
        column: start.column + delta
      ),
      end: comment.span.end
    )
  }
}

/// One leading-trivia piece together with the absolute range it occupies.
private struct TriviaRecord {
  let piece: TriviaPiece
  let start: AbsolutePosition
  let end: AbsolutePosition
}
