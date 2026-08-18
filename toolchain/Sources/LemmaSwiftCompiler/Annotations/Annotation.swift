import Foundation

public enum AnnotationKind: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
  case contract
  case verify
  case requires
  case ensures
  case invariant
  case decreases
  case assert
  case assume
  case pure
  case extern
}

public enum AnnotationPlacement: String, Codable, Equatable, Sendable {
  case declarationLeading
  case bodyPrefix
}

public struct RawAnnotation: Codable, Equatable, Sendable {
  public let kind: AnnotationKind
  public let originalText: String
  public let argument: String?
  public let expression: SpecificationExpression?
  public let placement: AnnotationPlacement
  public let span: SourceSpan

  public init(
    kind: AnnotationKind,
    originalText: String,
    argument: String?,
    expression: SpecificationExpression?,
    placement: AnnotationPlacement,
    span: SourceSpan
  ) {
    self.kind = kind
    self.originalText = originalText
    self.argument = argument
    self.expression = expression
    self.placement = placement
    self.span = span
  }
}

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

public struct AnnotationParser: Sendable {
  private let specificationParser = SpecificationParser()

  public init() {}

  public func parse(
    line: String,
    placement: AnnotationPlacement,
    span: SourceSpan
  ) throws -> RawAnnotation? {
    let trimmed = line.trimmingCharacters(in: .whitespaces)
    guard trimmed.hasPrefix("//@") else { return nil }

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
    let expressionKinds: Set<AnnotationKind> = [
      .requires, .ensures, .invariant, .decreases, .assert, .assume,
    ]
    let flagKinds: Set<AnnotationKind> = [.verify, .pure, .extern]

    if flagKinds.contains(kind), argument != nil {
      throw AnnotationParseError(
        code: "annotation.unexpected-argument",
        message: "Annotation '\(keyword)' does not accept an argument"
      )
    }

    if kind == .contract, argument?.isEmpty != false {
      throw AnnotationParseError(
        code: "annotation.missing-contract",
        message: "Annotation 'contract' requires a description"
      )
    }

    var expression: SpecificationExpression?
    if expressionKinds.contains(kind) {
      guard let argument, !argument.isEmpty else {
        throw AnnotationParseError(
          code: "annotation.missing-expression",
          message: "Annotation '\(keyword)' requires an expression"
        )
      }
      do {
        expression = try specificationParser.parse(argument)
      } catch let error as SpecificationParseError {
        throw AnnotationParseError(
          code: "annotation.invalid-expression",
          message: error.message,
          specificationOffset: error.utf8Offset
        )
      }
    }

    if kind != .ensures, expression?.containsResult == true {
      throw AnnotationParseError(
        code: "annotation.result-outside-ensures",
        message: "\\result is only valid in an ensures annotation"
      )
    }

    return RawAnnotation(
      kind: kind,
      originalText: trimmed,
      argument: argument,
      expression: expression,
      placement: placement,
      span: span
    )
  }
}
