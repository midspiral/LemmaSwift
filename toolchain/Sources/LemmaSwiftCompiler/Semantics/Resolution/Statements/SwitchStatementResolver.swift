// Resolves an enum switch and checks source-level exhaustivity before lowering.

extension StatementResolver {
  func resolveSwitch(
    subject: ParsedExpression,
    cases: [ParsedCase],
    defaultBody: [ParsedStatement]?,
    defaultSpan: SourceSpan?,
    span: SourceSpan,
    context: inout ExpressionContext
  ) -> TypedStatement? {
    guard
      let typedSubject = expressions.resolveExpression(subject, expected: nil, context: &context),
      case .nominal(let symbolID) = typedSubject.type,
      let nominal = types.nominals.type(of: symbolID),
      nominal.isEnumeration
    else {
      sink.diagnostic(
        code: "semantic.switch.non-enum",
        message: "A verified switch subject must be a supported enum value.",
        span: subject.span
      )
      return nil
    }

    let declaredNames = Set(
      nominal.enumCases.compactMap {
        $0.qualifiedName.split(separator: ".").last.map(String.init)
      }
    )
    var covered: Set<String> = []
    var arms: [TypedMatchArm] = []
    for item in cases {
      if let arm = resolveSwitchArm(
        item,
        subjectSymbolID: symbolID,
        nominal: nominal,
        declaredNames: declaredNames,
        covered: &covered,
        context: context
      ) {
        arms.append(arm)
      }
    }

    if let defaultBody {
      var armContext = context
      arms.append(
        TypedMatchArm(
          constructorQualifiedNames: [],
          bindings: [],
          body: resolveStatements(defaultBody, context: &armContext),
          span: defaultSpan ?? span
        )
      )
    } else {
      let missing = declaredNames.subtracting(covered).sorted()
      if !missing.isEmpty {
        sink.diagnostic(
          code: "semantic.switch.non-exhaustive",
          message: "Switch over '\(nominal.qualifiedName)' is missing: "
            + missing.map { ".\($0)" }.joined(separator: ", ") + ".",
          span: span
        )
      }
    }
    return .match(subject: typedSubject, arms: arms, span: span)
  }
}
