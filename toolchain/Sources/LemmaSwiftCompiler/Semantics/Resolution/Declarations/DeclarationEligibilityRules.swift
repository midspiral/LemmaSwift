// The rules that decide whether a selected declaration can be verified at all: extractor
// eligibility issues, a preserved body, only the admitted generic shape, no effects, and no
// exotic parameters.
// They run during predeclaration so the frontend fails closed with every precise reason at
// once, instead of emitting a signature the later passes would reject one problem at a time.

extension FunctionSignatureResolver {
  /// Deliberately evaluates every rule rather than stopping at the first failure: a
  /// declaration that is ineligible for several reasons should say so all at once. The array
  /// literal is what forces that — `&&` would short-circuit and hide the later diagnostics.
  func validateDeclaration(
    _ declaration: RawDeclaration,
    signature: RawCallableSignature
  ) -> Bool {
    let ruleResults = [
      validateEligibilityIssues(declaration),
      validateBodyIsPreserved(declaration),
      validateGenericParameters(declaration, signature: signature),
      validateEffects(declaration, signature: signature),
      validateParameterModifiers(signature),
    ]
    return !ruleResults.contains(false)
  }

  /// The extractor already knows why a declaration is ineligible; this republishes each of
  /// its issues under a semantic code, keeping the extractor's own span when it has one.
  private func validateEligibilityIssues(_ declaration: RawDeclaration) -> Bool {
    for issue in declaration.eligibilityIssues {
      sink.diagnostic(
        code: "semantic.\(issue.code)",
        message: issue.message,
        span: issue.span ?? declaration.span
      )
    }
    return declaration.eligibilityIssues.isEmpty
  }

  /// A verified declaration needs an implementation to check. A trusted one must not have any:
  /// `//@ extern` says the contract is taken on faith precisely because nothing here implements it.
  private func validateBodyIsPreserved(_ declaration: RawDeclaration) -> Bool {
    guard declaration.selection != .external else { return true }
    guard !hasPreservedBody(declaration) else { return true }
    sink.diagnostic(
      code: "semantic.body.absent",
      message:
        "Selected declaration '\(declaration.qualifiedName)' requires a Swift implementation body.",
      span: declaration.span
    )
    return false
  }

  private func validateGenericParameters(
    _ declaration: RawDeclaration,
    signature: RawCallableSignature
  ) -> Bool {
    guard !signature.genericParameters.isEmpty else { return true }
    var valid = true

    if declaration.kind != .freeFunction {
      sink.diagnostic(
        code: "semantic.generics.unsupported-declaration",
        message: "Generic verification currently supports free functions only.",
        span: declaration.span
      )
      valid = false
    }
    if declaration.selection == .external {
      sink.diagnostic(
        code: "semantic.generics.trusted-unsupported",
        message:
          "A generic callable must be verified from its body; generic extern contracts cannot "
          + "state concrete type-validity obligations.",
        span: declaration.span
      )
      valid = false
    }

    var seen: Set<String> = []
    for parameter in signature.genericParameters {
      if !seen.insert(parameter).inserted {
        sink.diagnostic(
          code: "semantic.generics.duplicate-parameter",
          message: "Generic parameter '\(parameter)' appears more than once.",
          span: declaration.span
        )
        valid = false
      }
      if ReservedNames.isReserved(parameter) {
        sink.diagnostic(
          code: "semantic.name.reserved",
          message: ReservedNames.message(for: parameter),
          span: declaration.span
        )
        valid = false
      }
      if !signature.parameters.contains(where: { $0.type.containsNamedType(parameter) }) {
        sink.diagnostic(
          code: "semantic.generics.not-inferred",
          message:
            "Generic parameter '\(parameter)' must occur in a value parameter so generated "
            + "Dafny companion references can infer it.",
          span: declaration.span
        )
        valid = false
      }
    }
    return valid
  }

  private func validateEffects(
    _ declaration: RawDeclaration,
    signature: RawCallableSignature
  ) -> Bool {
    guard hasUnsupportedEffects(signature.effects) else { return true }
    sink.diagnostic(
      code: "semantic.effects.unsupported",
      message:
        "Async, throwing, and mutating declarations are outside the pure verification subset.",
      span: declaration.span
    )
    return false
  }

  /// Reports every offending parameter, at that parameter's own span, before returning.
  private func validateParameterModifiers(_ signature: RawCallableSignature) -> Bool {
    var valid = true
    for parameter in signature.parameters where hasUnsupportedModifier(parameter) {
      sink.diagnostic(
        code: "semantic.parameter.unsupported-modifier",
        message:
          "Inout, variadic, and defaulted parameters are outside the pure verification subset.",
        span: parameter.span
      )
      valid = false
    }
    return valid
  }

  /// A body is present when the frontend lowered it, or recorded why it could not — either way
  /// there was an implementation to read. Whether the lowered body is usable is judged later,
  /// where the recorded failure carries its own precise diagnostic.
  private func hasPreservedBody(_ declaration: RawDeclaration) -> Bool {
    declaration.body.status == .syntaxPreserved
      && (declaration.body.statements != nil || declaration.body.loweringFailure != nil)
  }

  private func hasUnsupportedEffects(_ effects: RawCallableEffects) -> Bool {
    effects.isAsync || effects.throwsKind != .none || effects.isMutating
  }

  private func hasUnsupportedModifier(_ parameter: RawParameter) -> Bool {
    parameter.isInOut || parameter.isVariadic || parameter.hasDefaultValue
  }
}

extension RawTypeReference {
  fileprivate func containsNamedType(_ candidate: String) -> Bool {
    (kind == .named && (name ?? spelling) == candidate)
      || children.contains { $0.containsNamedType(candidate) }
  }
}
