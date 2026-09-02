// The public entry point to the resolve stage: Raw IR from the Swift frontend in,
// Typed IR for the lowering stage out, together with the two outcome types callers see.
// The machinery this facade drives lives under Semantics/Resolution/.

public struct SemanticResolver: Sendable {
  public let defaultModuleName: String?
  /// The module's text profile. Resolution admits literals and text operations by it, so the
  /// same source can be accepted under one profile and refused under another.
  public let textProfile: VerificationTextProfile

  public init(
    defaultModuleName: String? = nil,
    textProfile: VerificationTextProfile = .asciiNoCR
  ) {
    self.defaultModuleName = defaultModuleName
    self.textProfile = textProfile
  }

  /// Resolves a bundle and always hands back its diagnostics; a nil module means at least
  /// one error was recorded, so callers can report everything rather than the first failure.
  public func resolve(_ rawBundle: RawExtractionBundle) -> SemanticResolutionResult {
    SemanticResolverEngine(
      rawBundle: rawBundle,
      defaultModuleName: defaultModuleName,
      textProfile: textProfile
    ).resolve()
  }

  /// The throwing form, for callers that want the module or nothing. The thrown error
  /// still carries every diagnostic, so no detail is lost by choosing this form.
  public func resolveOrThrow(_ rawBundle: RawExtractionBundle) throws -> TypedModule {
    let result = resolve(rawBundle)
    guard let module = result.module, result.succeeded else {
      throw SemanticResolutionError(diagnostics: result.diagnostics)
    }
    return module
  }
}

/// The outcome of resolving one bundle. Diagnostics are always present and always in the
/// compiler's deterministic order, whether or not a module came out.
public struct SemanticResolutionResult: Sendable {
  public let module: TypedModule?
  public let diagnostics: [CompilerDiagnostic]

  public init(module: TypedModule?, diagnostics: [CompilerDiagnostic]) {
    self.module = module
    self.diagnostics = diagnostics
  }

  /// A module alone is not success: warnings are tolerated, a single error is not.
  public var succeeded: Bool {
    module != nil && !diagnostics.contains { $0.severity == .error }
  }
}

/// Thrown by `resolveOrThrow`. Its description renders every error so a CLI can print the
/// failure without unpacking the diagnostic list itself.
public struct SemanticResolutionError: Error, Equatable, Sendable, CustomStringConvertible {
  public let diagnostics: [CompilerDiagnostic]

  public init(diagnostics: [CompilerDiagnostic]) {
    self.diagnostics = diagnostics
  }

  public var description: String {
    let errors = diagnostics.filter { $0.severity == .error }
    if errors.isEmpty { return "Semantic resolution did not produce a typed module." }
    return errors.map(\.consoleDescription).joined(separator: "\n")
  }
}
