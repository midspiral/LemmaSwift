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

  /// Records a rejection and supplies the nil expected by a failable resolver.
  func reject<T>(_ code: String, _ message: String, at span: SourceSpan?) -> T? {
    diagnostic(code: code, message: message, span: span)
    return nil
  }

  func reject<T>(code: String, message: String, span: SourceSpan?) -> T? {
    reject(code, message, at: span)
  }

  func fail(_ code: String, _ message: String, at span: SourceSpan?) -> Bool {
    diagnostic(code: code, message: message, span: span)
    return false
  }

  func fail(code: String, message: String, span: SourceSpan?) -> Bool {
    fail(code, message, at: span)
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
