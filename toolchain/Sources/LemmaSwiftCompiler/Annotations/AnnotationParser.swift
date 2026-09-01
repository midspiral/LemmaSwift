// Turns a single source line into a RawAnnotation — the entry point of the parse stage
// for comments that begin with `//@`. Lines that are not directives are not an error;
// they simply yield nil so the frontend can keep walking the file.

import Foundation

/// Recognises and validates `//@` directives, delegating the expression argument of
/// `requires`/`ensures`/`invariant`/`decreases`/`assert`/`assume` to `SpecificationParser`.
public struct AnnotationParser: Sendable {
  private let specificationParser = SpecificationParser()

  /// The directives whose argument is a specification expression rather than free text.
  private static let expressionKinds: Set<AnnotationKind> = [
    .requires, .ensures, .invariant, .decreases, .assert, .assume,
  ]

  /// The directives that are bare markers and reject any argument at all.
  private static let flagKinds: Set<AnnotationKind> = [.verify, .pure, .extern]

  public init() {}

  /// Returns nil for any line that is not a `//@` directive, and throws with a stable
  /// diagnostic code for a directive that is malformed.
  public func parse(
    line: String,
    placement: AnnotationPlacement,
    span: SourceSpan
  ) throws -> RawAnnotation? {
    let trimmed = line.trimmingCharacters(in: .whitespaces)
    guard trimmed.hasPrefix("//@") else { return nil }

    let directive = try scanDirective(in: trimmed)
    try validateArgumentPresence(of: directive)
    let expression = try parseSpecification(of: directive)
    let typeRefinement = try parseTypeRefinement(of: directive, span: span)
    try validateResultUsage(kind: directive.kind, expression: expression)

    return RawAnnotation(
      kind: directive.kind,
      originalText: trimmed,
      argument: directive.argument,
      expression: expression,
      typeRefinement: typeRefinement,
      placement: placement,
      span: span
    )
  }

  /// Splits `//@ keyword rest-of-line` into a known keyword and its untouched argument.
  /// A `nil` argument means the keyword stood alone; an empty one means it was followed
  /// by whitespace only, and the two are distinguished by later validation.
  private func scanDirective(in trimmed: String) throws -> ScannedDirective {
    let afterMarker = trimmed.dropFirst(3)
    let markerPadding = afterMarker.prefix(while: \.isWhitespace).utf8.count
    let directive = String(afterMarker.trimmingCharacters(in: .whitespaces))
    guard !directive.isEmpty else {
      throw AnnotationParseError(
        code: "annotation.missing-keyword", message: "Missing annotation keyword")
    }

    let parts = directive.split(maxSplits: 1, whereSeparator: \.isWhitespace)
    let keyword = String(parts[0])
    guard let kind = AnnotationKind(rawValue: keyword) else {
      throw AnnotationParseError(
        code: "annotation.unknown-keyword",
        message: "Unknown annotation keyword '\(keyword)'"
      )
    }

    guard parts.count == 2 else {
      return ScannedDirective(kind: kind, argument: nil, argumentUTF8Offset: nil)
    }
    let remainder = parts[1]
    let remainderPadding = remainder.prefix(while: \.isWhitespace).utf8.count
    let argument = String(remainder).trimmingCharacters(in: .whitespaces)
    // Offset of the argument's first byte within the trimmed line: past "//@", its padding,
    // the split-off remainder's position, and the remainder's own leading whitespace.
    let offset =
      3 + markerPadding
      + directive.utf8.distance(from: directive.utf8.startIndex, to: remainder.startIndex)
      + remainderPadding
    return ScannedDirective(kind: kind, argument: argument, argumentUTF8Offset: offset)
  }

  /// Rejects an argument on a flag directive and a missing one on `contract`, before the
  /// argument is looked at as an expression.
  private func validateArgumentPresence(of directive: ScannedDirective) throws {
    if Self.flagKinds.contains(directive.kind), directive.argument != nil {
      throw AnnotationParseError(
        code: "annotation.unexpected-argument",
        message: "Annotation '\(directive.kind.rawValue)' does not accept an argument"
      )
    }

    if directive.kind == .contract, !directive.hasNonEmptyArgument {
      throw AnnotationParseError(
        code: "annotation.missing-contract",
        message: "Annotation 'contract' requires a description"
      )
    }

    if directive.kind == .type, !directive.hasNonEmptyArgument {
      throw AnnotationParseError(
        code: "annotation.missing-type-refinement",
        message: "Annotation 'type' requires a target and either 'int' or 'nat'"
      )
    }
  }

  /// Parses `//@ type <name> int|nat` without treating it as a specification expression. The
  /// target is checked lexically here and resolved against parameters, results, and locals later.
  private func parseTypeRefinement(
    of directive: ScannedDirective,
    span: SourceSpan
  ) throws -> RawTypeRefinement? {
    guard directive.kind == .type else { return nil }
    let parts = (directive.argument ?? "").split(whereSeparator: \.isWhitespace).map(String.init)
    guard parts.count == 2 else {
      throw AnnotationParseError(
        code: "annotation.invalid-type-refinement",
        message: "Annotation 'type' must be written as '//@ type <name> int|nat'"
      )
    }
    let target = parts[0]
    guard target == "\\result" || ASCII.isIdentifier(target) else {
      throw AnnotationParseError(
        code: "annotation.invalid-type-target",
        message: "Type refinement target '\(target)' is not an identifier or \\result"
      )
    }
    guard let type = IntegerVerificationType(rawValue: parts[1]) else {
      throw AnnotationParseError(
        code: "annotation.unsupported-type-refinement",
        message: "Type refinement '\(parts[1])' is unsupported; use 'int' or 'nat'"
      )
    }
    return RawTypeRefinement(target: target, type: type, span: span)
  }

  /// Nil for a directive that carries no specification. A specification failure is
  /// re-thrown as an annotation error that keeps the inner byte offset, so the frontend
  /// can re-anchor the caret onto the source line.
  private func parseSpecification(of directive: ScannedDirective) throws
    -> SpecificationExpression?
  {
    guard Self.expressionKinds.contains(directive.kind) else { return nil }
    guard let argument = directive.argument, !argument.isEmpty else {
      throw AnnotationParseError(
        code: "annotation.missing-expression",
        message: "Annotation '\(directive.kind.rawValue)' requires an expression"
      )
    }

    do {
      return try specificationParser.parse(argument)
    } catch let error as SpecificationParseError {
      throw AnnotationParseError(
        code: "annotation.invalid-expression",
        message: error.message,
        utf8OffsetInLine: directive.argumentUTF8Offset.map { $0 + error.utf8Offset }
      )
    }
  }

  /// `\result` names the return value, which only exists in a postcondition.
  private func validateResultUsage(
    kind: AnnotationKind,
    expression: SpecificationExpression?
  ) throws {
    guard kind != .ensures, expression?.containsResult == true else { return }
    throw AnnotationParseError(
      code: "annotation.result-outside-ensures",
      message: "\\result is only valid in an ensures annotation"
    )
  }

  /// A `//@` line after its keyword has been recognised but before any argument rules
  /// have been applied.
  private struct ScannedDirective {
    let kind: AnnotationKind
    let argument: String?
    /// UTF-8 offset of `argument` within the trimmed annotation line, when one exists.
    let argumentUTF8Offset: Int?

    var hasNonEmptyArgument: Bool { argument?.isEmpty == false }
  }
}

/// A malformed directive. `code` is the stable identifier the frontend reports; the
/// message is user-facing text and is compared byte-for-byte by the tests.
/// `utf8OffsetInLine`, when present, pinpoints the error within the trimmed annotation
/// line — the argument's own offset plus the specification parser's — so the frontend can
/// report the exact column instead of the start of the comment.
public struct AnnotationParseError: Error, Equatable, Sendable, CustomStringConvertible {
  public let code: String
  public let message: String
  public let utf8OffsetInLine: Int?

  public init(code: String, message: String, utf8OffsetInLine: Int? = nil) {
    self.code = code
    self.message = message
    self.utf8OffsetInLine = utf8OffsetInLine
  }

  public var description: String { message }
}
