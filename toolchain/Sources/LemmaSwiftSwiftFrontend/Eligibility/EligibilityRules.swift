// Decides whether an annotated declaration can be verified at all.
// Runs during extraction, before semantic resolution, so the frontend can fail closed with a
// precise reason instead of emitting Raw IR the resolver would only reject later.

import LemmaSwiftCompiler

enum EligibilityRules {
  /// Issues are gathered in a fixed order — declaration kind, then signature, then body syntax,
  /// then specification members — and only then deduplicated, so the first issue reported for a
  /// given code and offset is always the earliest rule in that order.
  static func issues(
    kind: RawDeclarationKind,
    signature: RawCallableSignature?,
    annotations: [RawAnnotation],
    body: RawBody?
  ) -> [RawEligibilityIssue] {
    guard !annotations.isEmpty else { return [] }
    guard !annotations.contains(where: { $0.kind == .extern }) else { return [] }

    let declarationSpan = annotations.first?.span

    var issues = declarationKindIssues(kind: kind, span: declarationSpan)
    if let signature {
      // Effects before types: this order reaches the output unchanged.
      issues += effectIssues(signature, span: declarationSpan)
      issues += typeIssues(signature, span: declarationSpan)
    }
    if let body {
      issues += bodySyntaxIssues(body)
    }
    issues += specificationIssues(in: annotations)
    return deduplicated(issues)
  }

  /// Every rule is evaluated: one declaration can be ineligible for several reasons at once.
  private static func declarationKindIssues(
    kind: RawDeclarationKind,
    span: SourceSpan?
  ) -> [RawEligibilityIssue] {
    var issues: [RawEligibilityIssue] = []
    if isInstanceMember(kind) { issues.append(instanceMemberIssue(span: span)) }
    if kind == .class { issues.append(referenceTypeIssue(span: span)) }
    if kind == .initializer { issues.append(initializerIssue(span: span)) }
    return issues
  }

  /// Instance members are verifiable: the receiver becomes an ordinary first parameter typed as
  /// the enclosing struct, for a method and for a computed property alike.
  private static func isInstanceMember(_ kind: RawDeclarationKind) -> Bool {
    false
  }

  private static func instanceMemberIssue(span: SourceSpan?) -> RawEligibilityIssue {
    RawEligibilityIssue(
      code: "eligibility.instance-member",
      message: "Computed properties are outside the verification subset.",
      span: span
    )
  }

  private static func referenceTypeIssue(span: SourceSpan?) -> RawEligibilityIssue {
    RawEligibilityIssue(
      code: "eligibility.class",
      message: "Classes and reference identity are outside the v0.1 verification subset.",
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

  private static func effectIssues(
    _ signature: RawCallableSignature,
    span: SourceSpan?
  ) -> [RawEligibilityIssue] {
    var issues: [RawEligibilityIssue] = []
    if signature.effects.isAsync { issues.append(asyncIssue(span: span)) }
    if signature.effects.throwsKind != .none { issues.append(throwsIssue(span: span)) }
    if signature.parameters.contains(where: \.isInOut) { issues.append(inOutIssue(span: span)) }
    return issues
  }

  private static func asyncIssue(span: SourceSpan?) -> RawEligibilityIssue {
    RawEligibilityIssue(
      code: "eligibility.async",
      message: "Async functions are outside the v0.1 verification subset.",
      span: span
    )
  }

  private static func throwsIssue(span: SourceSpan?) -> RawEligibilityIssue {
    RawEligibilityIssue(
      code: "eligibility.throws",
      message: "Throwing functions are outside the v0.1 verification subset.",
      span: span
    )
  }

  private static func inOutIssue(span: SourceSpan?) -> RawEligibilityIssue {
    RawEligibilityIssue(
      code: "eligibility.inout",
      message: "Inout parameters are outside the v0.1 verification subset.",
      span: span
    )
  }

  /// Judged on spelling rather than on resolved types, because resolution has not happened yet.
  /// The named types are reported first, then the dictionary-literal shape.
  private static func typeIssues(
    _ signature: RawCallableSignature,
    span: SourceSpan?
  ) -> [RawEligibilityIssue] {
    let typeSpellings = signature.parameters.map(\.type.spelling) + [signature.returnType.spelling]
    var issues = unsupportedTypeIssues(in: typeSpellings, span: span)
    if typeSpellings.contains(where: isDictionaryLiteralSpelling) {
      issues.append(dictionaryIssue(span: span))
    }
    return issues
  }

  /// Reported in this fixed order, at most once per type however many parameters mention it.
  private static func unsupportedTypeIssues(
    in typeSpellings: [String],
    span: SourceSpan?
  ) -> [RawEligibilityIssue] {
    // `String` is admitted over ASCII; the backend states that restriction as an
    // obligation. `Character` still is not: a grapheme cluster has no faithful Dafny value.
    let unsupportedTypes = ["Character", "UUID", "Dictionary"]
    var issues: [RawEligibilityIssue] = []
    for unsupportedType in unsupportedTypes
    where typeSpellings.contains(where: { $0.contains(unsupportedType) }) {
      issues.append(
        RawEligibilityIssue(
          code: "eligibility.type.\(unsupportedType.lowercased())",
          message: "Type '\(unsupportedType)' does not yet have verified Swift semantics.",
          span: span
        )
      )
    }
    return issues
  }

  /// Catches the `[Key: Value]` sugar, which the `Dictionary` spelling above would miss.
  private static func isDictionaryLiteralSpelling(_ spelling: String) -> Bool {
    spelling.contains(":") && spelling.contains("[")
  }

  private static func dictionaryIssue(span: SourceSpan?) -> RawEligibilityIssue {
    RawEligibilityIssue(
      code: "eligibility.dictionary",
      message: "Dictionary types are outside the v0.1 verification subset.",
      span: span
    )
  }

  /// These carry the span of the offending syntax, not of the annotation, because the author has
  /// to change the body rather than the contract.
  private static func bodySyntaxIssues(_ body: RawBody) -> [RawEligibilityIssue] {
    body.unsupportedSyntax.map {
      RawEligibilityIssue(
        code: "eligibility.syntax.\($0.kind)", message: $0.reason, span: $0.span)
    }
  }

  /// A contract can be unverifiable even when the implementation would be fine.
  private static func specificationIssues(
    in annotations: [RawAnnotation]
  ) -> [RawEligibilityIssue] {
    let unsupportedSpecMembers = Set(["trim", "toUpperCase", "charCodeAt"])
    var issues: [RawEligibilityIssue] = []
    for annotation in annotations {
      guard let expression = annotation.expression else { continue }
      for member in specificationMembers(in: expression)
      where unsupportedSpecMembers.contains(member) {
        issues.append(
          RawEligibilityIssue(
            code: "eligibility.spec-member.\(member)",
            message: "Specification member '\(member)' has no Swift semantic mapping yet.",
            span: annotation.span
          )
        )
      }
    }
    return issues
  }

  private static func specificationMembers(in expression: SpecificationExpression) -> [String] {
    let own = expression.kind == .memberAccess ? expression.value.map { [$0] } ?? [] : []
    return own + expression.children.flatMap(specificationMembers)
  }

  /// Keyed on code and offset, so one rule firing twice at the same place collapses to one issue
  /// while the same rule firing at two places does not.
  private static func deduplicated(_ issues: [RawEligibilityIssue]) -> [RawEligibilityIssue] {
    var seen: Set<String> = []
    return issues.filter { seen.insert("\($0.code):\($0.span?.start.utf8Offset ?? -1)").inserted }
  }
}
