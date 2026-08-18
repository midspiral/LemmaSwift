// The render stage for Dafny: turns backend-neutral verification IR into Dafny source.
// Emission itself is not implemented yet, so this file is deliberately the seam and
// nothing more — a future emitter grows beside it in Backend/, not inside DafnyRunner.

import LemmaSwiftCompiler

/// Entry point for Dafny emission, and the version the CLI prints as its Dafny target.
///
/// `DafnyRunnerConfiguration.supportedVersion` holds the same literal for the run stage;
/// neither constant is checked against the Dafny actually on the machine, so a mismatch
/// shows up as prover output, not as a toolchain error.
public struct DafnyBackend: Sendable {
  public static let supportedDafnyVersion = "4.11.0"
  public static let implementationMilestone = "M2"

  public init() {}

  /// Fails closed until semantic lowering is complete: emitting half-understood IR would
  /// produce Dafny that verifies something other than the Swift it came from.
  public func emit(_ module: VerificationModule) throws -> String {
    throw DafnyBackendError.semanticLoweringRequired(module: module.name)
  }
}

/// Why emission refused. Kept separate from `DafnyRunnerError`: this is a compile-time
/// refusal, not a failure of the external Dafny process.
public enum DafnyBackendError: Error, Equatable, CustomStringConvertible {
  case semanticLoweringRequired(module: String)

  public var description: String {
    switch self {
    case .semanticLoweringRequired(let module):
      "Dafny emission for '\(module)' requires the M2 semantic-lowering milestone."
    }
  }
}
