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
    try validateResultUsage(kind: directive.kind, expression: expression)

    return RawAnnotation(
      kind: directive.kind,
      originalText: trimmed,
      argument: directive.argument,
      expression: expression,
      placement: placement,
      span: span
    )
  }

  /// Splits `//@ keyword rest-of-line` into a known keyword and its untouched argument.
  /// A `nil` argument means the keyword stood alone; an empty one means it was followed
  /// by whitespace only, and the two are distinguished by later validation.
  private func scanDirective(in trimmed: String) throws -> ScannedDirective {
    let directive = trimmed.dropFirst(3).trimmingCharacters(in: .whitespaces)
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

    let argument = parts.count == 2 ? String(parts[1]).trimmingCharacters(in: .whitespaces) : nil
    return ScannedDirective(kind: kind, argument: argument)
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
        specificationOffset: error.utf8Offset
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

    var hasNonEmptyArgument: Bool { argument?.isEmpty == false }
  }
}

/// A malformed directive. `code` is the stable identifier the frontend reports; the
/// message is user-facing text and is compared byte-for-byte by the tests.
public struct AnnotationParseError: Error, Equatable, Sendable, CustomStringConvertible {
  public let code: String
  public let message: String
  public let specificationOffset: Int?

  public init(code: String, message: String, specificationOffset: Int? = nil) {
    self.code = code
    self.message = message
    self.specificationOffset = specificationOffset
  }

  public var description: String { message }
}
