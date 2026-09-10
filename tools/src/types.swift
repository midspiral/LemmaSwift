import SwiftParser
import SwiftSyntax

// SwiftSyntax owns identifier canonicalization, including escaped identifiers.
func swiftIdentifier(_ token: TokenSyntax) throws -> String {
  guard let name = token.identifier?.name else {
    throw TranslationError("Expected a Swift identifier: \(token.text)")
  }
  return name
}

func verificationType(_ spelling: String, generics: Set<String>) throws -> VerificationType {
  let tree = Parser.parse(source: "typealias __LemmaType = \(spelling)")
  guard !tree.hasError, tree.statements.count == 1,
    let declaration = tree.statements.first?.item.as(TypeAliasDeclSyntax.self) else {
    throw TranslationError("Unsupported compiler type: \(spelling)")
  }
  return try mapType(declaration.initializer.value, generics: generics)
}

func functionResultType(_ function: FunctionDeclSyntax, generics: Set<String>) throws -> VerificationType {
  // SourceKit's generic signature display (<T> (...) -> T) is not Swift type
  // grammar. Use the already parsed, compiler-checked declaration instead.
  // The file subset excludes aliases/nominal declarations and imports except
  // Swift; its unconstrained generic parameters are the only type-name shadows.
  guard let result = function.signature.returnClause?.type else {
    throw TranslationError("Verified functions require an explicit non-Void result type")
  }
  return try mapType(result, generics: generics)
}

private func mapType(_ syntax: TypeSyntax, generics: Set<String>) throws -> VerificationType {
  if let array = syntax.as(ArrayTypeSyntax.self) {
    return .sequence(try mapType(array.element, generics: generics))
  }
  let name: String
  let arguments: GenericArgumentClauseSyntax?
  let qualified: Bool
  if let identifier = syntax.as(IdentifierTypeSyntax.self) {
    name = try swiftIdentifier(identifier.name)
    arguments = identifier.genericArgumentClause
    qualified = false
  } else if let member = syntax.as(MemberTypeSyntax.self),
    let module = member.baseType.as(IdentifierTypeSyntax.self),
    module.genericArgumentClause == nil, module.name.identifier?.name == "Swift" {
    name = try swiftIdentifier(member.name)
    arguments = member.genericArgumentClause
    qualified = true
  } else {
    throw TranslationError("No verification model for type '\(syntax.trimmedDescription)'")
  }
  if !qualified, generics.contains(name) {
    guard arguments == nil else { throw TranslationError("Generic parameters cannot have type arguments") }
    return .parameter(name)
  }
  if name == "Array", let arguments, arguments.arguments.count == 1 {
    guard let element = arguments.arguments.first?.argument.as(TypeSyntax.self) else {
      throw TranslationError("Array requires an element type")
    }
    return .sequence(try mapType(element, generics: generics))
  }
  guard arguments == nil else { throw TranslationError("Generic nominal types are not supported") }
  switch name {
  case "Int": return .int
  case "Bool": return .bool
  default:
    throw TranslationError("No verification model for type '\(name)'")
  }
}

func supportsEquality(_ type: VerificationType) -> Bool {
  switch type {
  case .int, .bool: true
  case .sequence(let element): supportsEquality(element)
  case .parameter: false
  }
}
