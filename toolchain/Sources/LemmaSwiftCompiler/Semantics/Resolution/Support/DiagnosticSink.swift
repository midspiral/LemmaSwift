// The single place every semantic diagnostic is recorded during the resolve stage.
// It is a reference type on purpose: signatures, statements, expressions and types are
// separate collaborators, and one shared sink is what makes their output order reproducible.

final class DiagnosticSink {
  private(set) var diagnostics: [CompilerDiagnostic] = []

  /// How many diagnostics have been recorded so far. `FunctionResolver` snapshots this
  /// before resolving a body and compares afterwards, so a body that already failed is
  /// never also reported as un-normalizable.
  var count: Int {
    diagnostics.count
  }

  func diagnostic(code: String, message: String, span: SourceSpan?) {
    diagnostics.append(
      CompilerDiagnostic(severity: .error, code: code, message: message, span: span)
    )
  }

  /// Takes over diagnostics the Swift frontend already produced, so downstream consumers
  /// see one merged, uniformly ordered list.
  func adopt(_ frontendDiagnostics: [CompilerDiagnostic]) {
    diagnostics += frontendDiagnostics
  }

  func sorted() -> [CompilerDiagnostic] {
    diagnostics.sortedForDeterminism()
  }
}
