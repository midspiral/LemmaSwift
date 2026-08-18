import LemmaSwiftCompiler

public struct DafnyBackend: Sendable {
  public static let supportedDafnyVersion = "4.11.0"
  public static let implementationMilestone = "M2"

  public init() {}

  public func emit(_ module: VerificationModule) throws -> String {
    throw DafnyBackendError.semanticLoweringRequired(module: module.name)
  }
}

public enum DafnyBackendError: Error, Equatable, CustomStringConvertible {
  case semanticLoweringRequired(module: String)

  public var description: String {
    switch self {
    case .semanticLoweringRequired(let module):
      "Dafny emission for '\(module)' requires the M2 semantic-lowering milestone."
    }
  }
}
