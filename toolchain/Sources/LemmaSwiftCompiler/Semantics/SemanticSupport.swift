public enum SemanticSupport {
  public static let milestone = "M2"

  public static let initiallySupportedScalarTypes: Set<String> = [
    "Bool",
    "Int",
    "UInt8",
  ]

  public static let initiallySupportedSequenceTypes: Set<String> = ["Array"]
}

public struct SemanticResolutionResult: Sendable {
  public let module: TypedModule?
  public let diagnostics: [CompilerDiagnostic]

  public init(module: TypedModule?, diagnostics: [CompilerDiagnostic]) {
    self.module = module
    self.diagnostics = diagnostics
  }

  public var succeeded: Bool {
    module != nil && !diagnostics.contains { $0.severity == .error }
  }
}

public struct SemanticResolutionError: Error, Equatable, Sendable, CustomStringConvertible {
  public let diagnostics: [CompilerDiagnostic]

  public init(diagnostics: [CompilerDiagnostic]) {
    self.diagnostics = diagnostics
  }

  public var description: String {
    let errors = diagnostics.filter { $0.severity == .error }
    if errors.isEmpty { return "Semantic resolution did not produce a typed module." }
    return errors.map { "\($0.code): \($0.message)" }.joined(separator: "\n")
  }
}
