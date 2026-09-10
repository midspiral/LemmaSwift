import Foundation
import SwiftSyntax

struct FunctionSignature {
  let raw: RawFunction
  let id: String
  let generics: [String]
  let parameters: [VerificationParameter]
  let resultType: VerificationType
}

func translateSource(_ source: String, moduleName: String) throws -> [VerificationFunction] {
  let raw = try extractModule(source: source)
  let specifications = try SpecificationSource(raw: raw)
  let directory = FileManager.default.temporaryDirectory.appendingPathComponent("LemmaSwift-\(UUID().uuidString)")
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: directory) }
  let input = directory.appendingPathComponent("Input.swift")
  try specifications.source.write(to: input, atomically: true, encoding: .utf8)
  let session = try CompilerSession(sourcePath: input.path, moduleName: moduleName)
  let signatures = try raw.functions.map { try signature($0, session: session) }
  let ids = Set(signatures.map(\.id))
  let tree = try parseSwiftSyntax(specifications.source)
  let helperFunctions = tree.statements.compactMap { $0.item.as(FunctionDeclSyntax.self) }
  let result = try signatures.enumerated().map { index, function in
    let generics = Set(function.generics)
    let variables = Dictionary(uniqueKeysWithValues: function.parameters.map { ($0.id, $0.type) })
    var translator = ExpressionTranslator(session: session, generics: generics, functions: ids, variables: variables)
    let contracts = try specifications.translate(
      owner: index, function: function, helpers: helperFunctions, translator: translator)
    guard let body = function.raw.syntax.body else { throw TranslationError("A verified function needs a body") }
    return VerificationFunction(
      id: function.id, sourceName: function.raw.syntax.name.text, generics: function.generics,
      parameters: function.parameters, resultType: function.resultType,
      requires: contracts.requires, ensures: contracts.ensures,
      body: try translator.statements(body.statements, resultType: function.resultType, implicitReturn: true))
  }
  try session.validateSnapshot()
  return result
}

private func signature(_ raw: RawFunction, session: CompilerSession) throws -> FunctionSignature {
  let syntax = raw.syntax
  let generics = try syntax.genericParameterClause?.parameters.map { try swiftIdentifier($0.name) } ?? []
  let scope = Set(generics)
  let function = try session.symbol(at: syntax.name.positionAfterSkippingLeadingTrivia.utf8Offset)
  let parameters = try syntax.signature.parameterClause.parameters.map { parameter in
    let name = parameter.secondName ?? parameter.firstName
    guard let canonical = name.identifier?.name, canonical != "result" else {
      throw TranslationError("Parameters must be named; result is reserved")
    }
    let binding = try session.symbol(at: name.positionAfterSkippingLeadingTrivia.utf8Offset)
    return VerificationParameter(id: binding.usr, type: try verificationType(binding.type, generics: scope))
  }
  return FunctionSignature(raw: raw, id: function.usr, generics: generics, parameters: parameters,
    resultType: try functionResultType(syntax, generics: scope))
}
