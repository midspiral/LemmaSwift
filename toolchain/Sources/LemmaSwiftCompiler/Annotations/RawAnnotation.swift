// The shape of one `//@` annotation as it leaves the parse stage, before any semantic
// resolution. Pure data: which directive it was, the text it came from, the parsed
// specification expression (when the directive carries one), and where it sat in the file.

/// One parsed `//@` directive, still unresolved against the declaration it annotates.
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

/// The directive keyword that followed `//@`.
///
/// The case order is public surface through `CaseIterable`; keep it stable.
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

/// Where the annotation was written, which decides what it is allowed to talk about:
/// a leading annotation sees the declaration's signature, a body-prefix one sees locals.
extension AnnotationKind {
  /// Whether this directive is about the statement below it rather than about the declaration.
  /// Those are recorded on the statement by the body preserver, so the declaration's own
  /// annotation rules must not also claim them.
  public var governsAStatement: Bool {
    switch self {
    case .invariant, .decreases, .assert, .assume: true
    case .contract, .verify, .requires, .ensures, .pure, .extern: false
    }
  }
}

public enum AnnotationPlacement: String, Codable, Equatable, Sendable {
  case declarationLeading
  case bodyPrefix
  /// Directly above a statement inside a body — where a loop's `invariant` and `decreases` live.
  case statementLeading
}
