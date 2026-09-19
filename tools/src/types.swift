import SwiftParser
import SwiftSyntax

// SwiftSyntax owns identifier canonicalization, including escaped identifiers.
func swiftIdentifier(_ token: TokenSyntax) throws -> String {
  guard let name = token.identifier?.name else {
    throw TranslationError("Expected a Swift identifier: \(token.text)")
  }
  return name
}

func verificationType(_ spelling: String, generics: Set<String>, structs: StructModels) throws -> VerificationType {
  let tree = Parser.parse(source: "typealias __LemmaType = \(spelling)")
  guard !tree.hasError, tree.statements.count == 1,
    let declaration = tree.statements.first?.item.as(TypeAliasDeclSyntax.self) else {
    throw TranslationError("Unsupported compiler type: \(spelling)")
  }
  return try mapType(declaration.initializer.value, generics: generics, structs: structs)
}

private func mapType(_ syntax: TypeSyntax, generics: Set<String>, structs: StructModels) throws -> VerificationType {
  if let id = try structs.catalog.identity(forCompilerSpelling: syntax.trimmedDescription) {
    _ = try structs.model(id)
    return .nominal(id)
  }
  if let array = syntax.as(ArrayTypeSyntax.self) {
    return .sequence(try mapType(array.element, generics: generics, structs: structs))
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
    return .sequence(try mapType(element, generics: generics, structs: structs))
  }
  guard arguments == nil else { throw TranslationError("Generic nominal types are not supported") }
  switch name {
  case "Int": return .int
  case "Bool": return .bool
  default:
    throw TranslationError("No verification model for type '\(name)'")
  }
}

// Only reachable, compiler-identified records become verification datatypes.
// Keep this separate from the broader syntax catalog: catalog presence alone
// does not establish a model for enums, generic records, or reference storage.
final class StructModels {
  let catalog: NominalCatalog
  private var models: [String: VerificationDatatype] = [:]
  private var building = Set<String>()
  private(set) var declarations: [VerificationDatatype] = []
  private(set) var names: [String: String] = [:]

  init(sessions: [CompilerSession]) throws {
    catalog = try NominalCatalog(sessions: sessions)
  }

  func model(_ id: String) throws -> VerificationDatatype {
    if let model = models[id] { return model }
    guard building.insert(id).inserted else {
      throw TranslationError("Recursive stored record types are unsupported")
    }
    defer { building.remove(id) }
    let shape = try catalog.shape(for: id)
    guard shape.declaration.kind == .structure else {
      throw TranslationError("Only non-generic stored structs are connected to the nominal frontend")
    }
    let fields = try shape.fields.map { field in
      VerificationParameter(id: field.id,
        type: try verificationType(field.compilerType, generics: [], structs: self))
    }
    // One value constructor per record, independent of which supported Swift
    // initializer builds it. Its key cannot alias a compiler declaration USR.
    let constructor = VerificationConstructor(id: id + "#record", name: "Make" + shape.declaration.name, fields: fields)
    let model = VerificationDatatype(id: id, name: shape.declaration.name, constructors: [constructor])
    models[id] = model
    declarations.append(model)
    names[id] = shape.declaration.name
    for field in shape.fields { names[field.id] = field.name }
    return model
  }
}

func supportsEquality(_ type: VerificationType) -> Bool {
  switch type {
  case .int, .natural, .bool, .uint8: true
  case .sequence(let element), .optional(let element), .set(let element): supportsEquality(element)
  case .dictionary(let key, let value): supportsEquality(key) && supportsEquality(value)
  // These need profile/conformance evidence before using structural equality.
  case .text, .character, .nominal, .parameter: false
  }
}
