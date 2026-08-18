public enum DiagnosticSeverity: String, Codable, Equatable, Sendable {
  case error
  case warning
  case note
}

public struct CompilerDiagnostic: Codable, Equatable, Sendable {
  public let severity: DiagnosticSeverity
  public let code: String
  public let message: String
  public let span: SourceSpan?

  public init(
    severity: DiagnosticSeverity,
    code: String,
    message: String,
    span: SourceSpan? = nil
  ) {
    self.severity = severity
    self.code = code
    self.message = message
    self.span = span
  }
}
