// Declaration-shape eligibility, separated from signature/body rules so every frontend rule file
// stays small enough to scan. These checks describe the declaration itself, before its types or
// preserved body are considered.

import LemmaSwiftCompiler

extension EligibilityRules {
  /// Every rule is evaluated: one declaration can be ineligible for several reasons at once.
  static func declarationKindIssues(
    kind: RawDeclarationKind,
    span: SourceSpan?
  ) -> [RawEligibilityIssue] {
    var issues: [RawEligibilityIssue] = []
    if kind == .class { issues.append(classIssue(span: span)) }
    if kind == .actor { issues.append(actorIssue(span: span)) }
    if kind == .initializer { issues.append(initializerIssue(span: span)) }
    return issues
  }

  private static func classIssue(span: SourceSpan?) -> RawEligibilityIssue {
    RawEligibilityIssue(
      code: "eligibility.class",
      message: "Classes and reference identity are outside the v0.1 verification subset.",
      span: span
    )
  }

  private static func actorIssue(span: SourceSpan?) -> RawEligibilityIssue {
    RawEligibilityIssue(
      code: "eligibility.actor",
      message: "Actors, isolation, and reference identity are outside the verification subset.",
      span: span
    )
  }

  private static func initializerIssue(span: SourceSpan?) -> RawEligibilityIssue {
    RawEligibilityIssue(
      code: "eligibility.initializer",
      message: "Initializer semantics are outside the first verification slice.",
      span: span
    )
  }
}
