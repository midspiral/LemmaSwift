import SwiftSyntax

indirect enum VerificationType: Equatable {
  case int, bool, sequence(VerificationType), parameter(String)
}

struct RawFunction {
  let syntax: FunctionDeclSyntax
  let contracts: [(kind: String, text: String)]
}

struct RawModule {
  let source: String
  let functions: [RawFunction]
}

struct VerificationParameter {
  let id: String
  let type: VerificationType
}

struct VerificationFunction {
  let id: String
  let sourceName: String
  let generics: [String]
  let parameters: [VerificationParameter]
  let resultType: VerificationType
  let requires: [VerificationExpression]
  let ensures: [VerificationExpression]
  let body: [VerificationStatement]
}

indirect enum VerificationExpression {
  case variable(String, VerificationType)
  case integer(String)
  case boolean(Bool)
  case unary(String, VerificationExpression, VerificationType)
  case binary(String, VerificationExpression, VerificationExpression, VerificationType)
  case call(String, [VerificationExpression], VerificationType)
  case count(VerificationExpression)
  case index(VerificationExpression, VerificationExpression, VerificationType)
  case array([VerificationExpression], VerificationType)

  var type: VerificationType {
    switch self {
    case .variable(_, let type), .unary(_, _, let type), .binary(_, _, _, let type),
      .call(_, _, let type), .index(_, _, let type), .array(_, let type): type
    case .integer, .count: .int
    case .boolean: .bool
    }
  }
}

indirect enum VerificationStatement {
  case bind(String, VerificationType, VerificationExpression)
  case assign(String, VerificationExpression)
  case update(String, VerificationExpression, VerificationExpression)
  case remove(String, VerificationExpression)
  case branch(VerificationExpression, [VerificationStatement], [VerificationStatement])
  case returned(VerificationExpression)
}

struct TranslationError: Error, CustomStringConvertible {
  let description: String
  init(_ description: String) { self.description = description }
}
