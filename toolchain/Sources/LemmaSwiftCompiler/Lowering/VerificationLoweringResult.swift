// What the lower stage hands back to its caller: a result that carries the IR alongside
// its diagnostics, and the error the throwing entry point raises instead.
// Stage: parse -> extract -> resolve -> [lower] -> render -> run.

/// Outcome of lowering one `TypedModule`.
///
/// `module` is nil exactly when lowering could not produce IR. `diagnostics` is already in
/// deterministic order, so callers may render it without sorting again.
public struct VerificationLoweringResult: Sendable {
  public let module: VerificationModule?
  public let diagnostics: [CompilerDiagnostic]

  public init(module: VerificationModule?, diagnostics: [CompilerDiagnostic]) {
    self.module = module
    self.diagnostics = diagnostics
  }

  /// Both halves are checked because the initializer is public: a caller can hand back a
  /// module alongside errors, and IR that came with an error must not be verified.
  public var succeeded: Bool {
    module != nil && !diagnostics.contains { $0.severity == .error }
  }
}

/// Thrown by `VerificationLowerer.lowerOrThrow` so callers that only want the IR do not
/// have to unwrap a result. Carries the diagnostics that explain the refusal.
public struct VerificationLoweringError: Error, Equatable, Sendable, CustomStringConvertible {
  public let diagnostics: [CompilerDiagnostic]

  public init(diagnostics: [CompilerDiagnostic]) {
    self.diagnostics = diagnostics
  }

  public var description: String {
    diagnostics.map { "\($0.code): \($0.message)" }.joined(separator: "\n")
  }
}
