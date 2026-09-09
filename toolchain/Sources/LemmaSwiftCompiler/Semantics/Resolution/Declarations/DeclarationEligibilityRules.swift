extension FunctionSignatureResolver {
  /// Evaluate every rule so one declaration reports all of its eligibility failures.
  func validateDeclaration(
    _ declaration: RawDeclaration, signature: RawCallableSignature
  ) -> Bool {
    ![
      validateEligibilityIssues(declaration),
      validateBody(declaration),
      validateGenerics(declaration, signature),
      validateEffects(declaration, signature),
      validateParameters(signature),
    ].contains(false)
  }

  private func validateEligibilityIssues(_ declaration: RawDeclaration) -> Bool {
    for issue in declaration.eligibilityIssues {
      sink.diagnostic(
        code: "semantic.\(issue.code)", message: issue.message,
        span: issue.span ?? declaration.span)
    }
    return declaration.eligibilityIssues.isEmpty
  }

  private func validateBody(_ declaration: RawDeclaration) -> Bool {
    if declaration.selection == .external { return true }
    if declaration.body.status == .syntaxPreserved,
      declaration.body.statements != nil || declaration.body.loweringFailure != nil
    { return true }
    return sink.fail(
      code: "semantic.body.absent",
      message: "Selected declaration '\(declaration.qualifiedName)' requires a Swift "
        + "implementation body.", span: declaration.span)
  }

  private func validateGenerics(
    _ declaration: RawDeclaration, _ signature: RawCallableSignature
  ) -> Bool {
    guard !signature.genericParameters.isEmpty else { return true }
    var valid = true
    if declaration.kind != .freeFunction {
      valid = sink.fail(
        code: "semantic.generics.unsupported-declaration",
        message: "Generic verification currently supports free functions only.",
        span: declaration.span)
    }
    if declaration.selection == .external {
      sink.diagnostic(
        code: "semantic.generics.trusted-unsupported",
        message: "A generic callable must be verified from its body; generic extern contracts "
          + "cannot state concrete type-validity obligations.", span: declaration.span)
      valid = false
    }
    var seen: Set<String> = []
    for parameter in signature.genericParameters {
      if !seen.insert(parameter).inserted {
        sink.diagnostic(
          code: "semantic.generics.duplicate-parameter",
          message: "Generic parameter '\(parameter)' appears more than once.",
          span: declaration.span)
        valid = false
      }
      if ReservedNames.isReserved(parameter) {
        sink.diagnostic(
          code: "semantic.name.reserved", message: ReservedNames.message(for: parameter),
          span: declaration.span)
        valid = false
      }
      if !signature.parameters.contains(where: { $0.type.containsNamedType(parameter) }) {
        sink.diagnostic(
          code: "semantic.generics.not-inferred",
          message: "Generic parameter '\(parameter)' must occur in a value parameter so "
            + "generated Dafny companion references can infer it.", span: declaration.span)
        valid = false
      }
    }
    return valid
  }

  private func validateEffects(
    _ declaration: RawDeclaration, _ signature: RawCallableSignature
  ) -> Bool {
    let effects = signature.effects
    guard effects.isAsync || effects.throwsKind != .none || effects.isMutating else { return true }
    return sink.fail(
      code: "semantic.effects.unsupported",
      message: "Async, throwing, and mutating declarations are outside the pure verification subset.",
      span: declaration.span)
  }

  private func validateParameters(_ signature: RawCallableSignature) -> Bool {
    var valid = true
    for parameter in signature.parameters
    where parameter.isInOut || parameter.isVariadic || parameter.hasDefaultValue {
      sink.diagnostic(
        code: "semantic.parameter.unsupported-modifier",
        message: "Inout, variadic, and defaulted parameters are outside the pure verification subset.",
        span: parameter.span)
      valid = false
    }
    return valid
  }
}

extension RawTypeReference {
  fileprivate func containsNamedType(_ candidate: String) -> Bool {
    kind == .named && (name ?? spelling) == candidate
      || children.contains { $0.containsNamedType(candidate) }
  }
}
