// Records where operator folding could not decide a grouping, so body lowering can name the
// reason when it refuses the leftover flat sequence. Folding runs over the whole file with a
// recovering handler: an error in code that is never selected for verification costs nothing,
// because only a selected body that still contains an unfolded sequence surfaces it.

import LemmaSwiftCompiler
import SwiftOperators
import SwiftSyntax

struct FoldErrorIndex {
  private var records: [(span: SourceSpan, message: String)] = []

  /// The recorded reason overlapping `span`, if folding failed there.
  func message(overlapping span: SourceSpan) -> String? {
    records.first {
      $0.span.start.utf8Offset <= span.end.utf8Offset
        && span.start.utf8Offset <= $0.span.end.utf8Offset
    }?.message
  }

  mutating func record(_ error: OperatorError, sourceMapper: SourceMapper) {
    switch error {
    case .missingOperator(let name, referencedFrom: let syntax):
      records.append(
        (
          span: sourceMapper.span(of: syntax),
          message: "operator '\(name)' is not a Swift operator this frontend knows"
        )
      )
    case .incomparableOperators(
      let leftOperator, let leftGroup, let rightOperator, let rightGroup):
      let span = SourceSpan(
        file: sourceMapper.file,
        start: sourceMapper.span(of: leftOperator).start,
        end: sourceMapper.span(of: rightOperator).end
      )
      let reason =
        leftGroup == rightGroup
        ? "adjacent operators are in non-associative precedence group '\(leftGroup)'"
        : "precedence groups '\(leftGroup)' and '\(rightGroup)' have no defined order"
      records.append((span: span, message: reason))
    case .missingGroup(let group, referencedFrom: let syntax):
      records.append(
        (
          span: sourceMapper.span(of: syntax),
          message: "precedence group '\(group)' is not defined"
        )
      )
    case .groupAlreadyExists, .operatorAlreadyExists:
      // Table-construction errors; they cannot arise from folding with the standard table.
      break
    }
  }
}
