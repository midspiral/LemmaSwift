import Foundation
import SwiftSyntax

struct SpecificationSource {
  struct Helper {
    let owner: Int
    let kind: String
    let name: String
  }
  let source: String
  let helpers: [Helper]

  init(raw: RawModule) throws {
    var source = raw.source
    var helpers: [Helper] = []
    let prefix = "__lemma_spec_" + UUID().uuidString.replacingOccurrences(of: "-", with: "")
    for (index, function) in raw.functions.enumerated() {
      for contract in function.contracts where contract.kind == "requires" || contract.kind == "ensures" {
        let name = "\(prefix)_\(helpers.count)"
        let expression = try parseSpecification(contract.text)
        let parameters = function.syntax.signature.parameterClause.parameters.trimmedDescription
        let generics = function.syntax.genericParameterClause?.trimmedDescription ?? ""
        var inputs = parameters
        if contract.kind == "ensures" {
          guard let type = function.syntax.signature.returnClause?.type else { throw TranslationError("Missing result type") }
          inputs += (inputs.isEmpty ? "" : ", ") + "result: \(type.trimmedDescription)"
        }
        source += "\nfunc \(name)\(generics)(\(inputs)) -> Swift.Bool { return \(expression.trimmedDescription) }\n"
        helpers.append(Helper(owner: index, kind: contract.kind, name: name))
      }
    }
    self.source = source
    self.helpers = helpers
  }

  func translate(owner: Int, function: FunctionSignature, helpers declarations: [FunctionDeclSyntax],
    translator original: ExpressionTranslator) throws -> (requires: [VerificationExpression], ensures: [VerificationExpression]) {
    var requires: [VerificationExpression] = []
    var ensures: [VerificationExpression] = []
    for helper in helpers where helper.owner == owner {
      guard let declaration = declarations.first(where: { $0.name.text == helper.name }),
        let returned = declaration.body?.statements.first?.item.as(ReturnStmtSyntax.self),
        let expression = returned.expression else { throw TranslationError("Missing compiler-checked specification helper") }
      var translator = original
      translator.variables = [:]
      translator.inSpecification = true
      for (index, parameter) in declaration.signature.parameterClause.parameters.enumerated() {
        let name = parameter.secondName ?? parameter.firstName
        let symbol = try original.session.symbol(at: name.positionAfterSkippingLeadingTrivia.utf8Offset)
        let type = try verificationType(symbol.type, generics: original.generics)
        translator.variables[symbol.usr] = type
        if index < function.parameters.count {
          translator.aliases[symbol.usr] = function.parameters[index].id
        } else {
          translator.aliases[symbol.usr] = "result"
        }
      }
      let value = try translator.expression(expression)
      guard value.type == .bool else { throw TranslationError("A contract must be Bool") }
      if helper.kind == "requires" { requires.append(value) } else { ensures.append(value) }
    }
    return (requires, ensures)
  }
}
