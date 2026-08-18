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

  func comments(
    preceding token: TokenSyntax?,
    placement: AnnotationPlacement
  ) -> [AnnotationComment] {
    guard let token else { return [] }

    var position = token.position
    var pieces: [(piece: TriviaPiece, start: AbsolutePosition, end: AbsolutePosition)] = []
    for piece in token.leadingTrivia {
      let start = position
      position += piece.sourceLength
      pieces.append((piece, start, position))
    }

    var comments: [AnnotationComment] = []
    scan: for record in pieces.reversed() {
      switch record.piece {
      case .spaces, .tabs:
        continue
      case .newlines(let count), .carriageReturns(let count), .carriageReturnLineFeeds(let count):
        if count > 1 { break scan }
      case .lineComment(let text):
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("//@") else { break scan }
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
      } catch let error as AnnotationParseError {
        diagnostics.append(
          CompilerDiagnostic(
            severity: .error,
            code: error.code,
            message: error.message,
            span: comment.span
          )
        )
        return nil
      } catch {
        diagnostics.append(
          CompilerDiagnostic(
            severity: .error,
            code: "annotation.invalid",
            message: String(describing: error),
            span: comment.span
          )
        )
        return nil
      }
    }
  }
}
