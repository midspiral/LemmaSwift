import SwiftParser
import SwiftSyntax

// SwiftSyntax owns identifier canonicalization, including escaped identifiers.
func swiftIdentifier(_ token: TokenSyntax) throws -> String {
  guard let name = token.identifier?.name else {
    throw TranslationError("Expected a Swift identifier: \(token.text)")
  }
  return name
}

func verificationType(_ spelling: String, generics: Set<String>, nominals: NominalModels) throws -> VerificationType {
  let tree = Parser.parse(source: "typealias __LemmaType = \(spelling)")
  guard !tree.hasError, tree.statements.count == 1,
    let declaration = tree.statements.first?.item.as(TypeAliasDeclSyntax.self) else {
    throw TranslationError("Unsupported compiler type: \(spelling)")
  }
  return try mapType(declaration.initializer.value, generics: generics, nominals: nominals)
}

private func mapType(_ syntax: TypeSyntax, generics: Set<String>, nominals: NominalModels) throws -> VerificationType {
  if let id = try nominals.catalog.identity(forCompilerSpelling: syntax.trimmedDescription) {
    return try nominals.reference(id)
  }
  if let array = syntax.as(ArrayTypeSyntax.self) {
    return .sequence(try mapType(array.element, generics: generics, nominals: nominals))
  }
  if let optional = syntax.as(OptionalTypeSyntax.self) {
    return .optional(try mapType(optional.wrappedType, generics: generics, nominals: nominals))
  }
  if let index = syntax.as(MemberTypeSyntax.self), index.name.identifier?.name == "Index",
    index.genericArgumentClause == nil,
    let array = index.baseType.as(MemberTypeSyntax.self), array.name.identifier?.name == "Array",
    let module = array.baseType.as(IdentifierTypeSyntax.self), module.name.identifier?.name == "Swift",
    module.genericArgumentClause == nil,
    let arguments = array.genericArgumentClause, arguments.arguments.count == 1,
    let element = arguments.arguments.first?.argument.as(TypeSyntax.self) {
    // A compiler-confirmed Array alias only; Collection and lookalike Index
    // names have no model. Check its element against the supported fragment too.
    _ = try mapType(element, generics: generics, nominals: nominals)
    try nominals.validateStandardArrayIndex()
    return .int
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
  if ["Array", "Optional"].contains(name), let arguments, arguments.arguments.count == 1 {
    guard let element = arguments.arguments.first?.argument.as(TypeSyntax.self) else {
      throw TranslationError("\(name) requires a type argument")
    }
    let value = try mapType(element, generics: generics, nominals: nominals)
    return name == "Array" ? .sequence(value) : .optional(value)
  }
  guard arguments == nil else { throw TranslationError("Generic nominal types are not supported") }
  switch name {
  case "Int": return .int
  case "Bool": return .bool
  case "String": return .text
  default:
    throw TranslationError("No verification model for type '\(name)'")
  }
}

// Only reachable, compiler-identified value types become verification datatypes.
// The catalog finds declarations; this cache checks the supported subset.
final class NominalModels {
  let catalog: NominalCatalog
  private let compilerSessions: [CompilerSession]
  private var models: [String: VerificationDatatype] = [:]
  private var building = Set<String>()
  private(set) var declarations: [VerificationDatatype] = []
  private(set) var names: [String: String] = [:]

  init(sessions: [CompilerSession]) throws {
    compilerSessions = sessions
    catalog = try NominalCatalog(sessions: sessions)
  }

  func validateStandardArrayIndex() throws {
    // A global standard-alias query cannot justify a locally shadowed spelling.
    // Even a conditional extension's custom Index makes this model fail closed.
    for (extensionSyntax, _) in catalog.extensions["s:Sa"] ?? [] {
      for member in extensionSyntax.memberBlock.members {
        if let alias = member.decl.as(TypeAliasDeclSyntax.self), try swiftIdentifier(alias.name) == "Index" {
          throw TranslationError("Custom Swift.Array.Index aliases are unsupported")
        }
      }
    }
    guard !compilerSessions.isEmpty else {
      throw TranslationError("Swift.Array.Index requires compiler alias evidence")
    }
    for session in compilerSessions { try session.validateStandardArrayIndex() }
  }

  // A field may refer back to a type whose fields we are still visiting. The
  // outer model call must finish (or throw) before translation can emit anything.
  // No placeholder datatype is returned or cached; Dafny checks inhabitation.
  func reference(_ typeID: String) throws -> VerificationType {
    if !building.contains(typeID) { _ = try model(typeID) }
    return .nominal(typeID)
  }

  func model(_ id: String) throws -> VerificationDatatype {
    if let model = models[id] { return model }
    building.insert(id)
    defer { building.remove(id) }
    let shape = try catalog.shape(for: id)
    let constructors: [VerificationConstructor]
    switch shape.declaration.kind {
    case .structure:
      let fields = try shape.fields.map { field in
        VerificationParameter(id: field.id,
          type: try verificationType(field.compilerType, generics: [], nominals: self))
      }
      // Synthetic record constructor key, distinct from compiler USRs.
      constructors = [VerificationConstructor(id: id + "#record", name: "Make" + shape.declaration.name, fields: fields)]
      for field in shape.fields { names[field.id] = field.name }
    case .enumeration:
      guard shape.rawType == nil, shape.cases.allSatisfy({ $0.rawValue == nil }) else {
        throw TranslationError("Raw-value enums are unsupported")
      }
      guard !shape.cases.isEmpty else { throw TranslationError("Empty enums are unsupported") }
      constructors = try shape.cases.map { enumCase in
        let fields = try enumCase.payloads.enumerated().map { index, payload in
          // Payload slots have no uniform declaration USR (unlabeled slots in
          // particular). This is an IR key, scoped to the compiler-bound case.
          let fieldID = enumCase.id + "#payload\(index)"
          names[fieldID] = payload.label ?? "value\(index)"
          return VerificationParameter(id: fieldID,
            type: try verificationType(payload.compilerType, generics: [], nominals: self))
        }
        return VerificationConstructor(id: enumCase.id, name: enumCase.name, fields: fields)
      }
    }
    let model = VerificationDatatype(id: id, name: shape.declaration.name, constructors: constructors)
    models[id] = model
    declarations.append(model)
    names[id] = shape.declaration.name
    return model
  }

  func enumCase(at member: MemberAccessExprSyntax, typeID: String, session: CompilerSession) throws -> VerificationConstructor? {
    let token = member.declName.baseName
    let binding = try session.symbol(at: token.positionAfterSkippingLeadingTrivia.utf8Offset)
    guard binding.kind.hasSuffix(".enumelement") else { return nil }
    if let base = member.base {
      // Never drop evaluation of a computed metatype receiver such as
      // getType().someCase. Only a compiler-bound type qualifier is inert.
      let qualifier = base.as(DeclReferenceExprSyntax.self)?.baseName
        ?? base.as(MemberAccessExprSyntax.self)?.declName.baseName
      guard isTypeQualifier(base), let qualifier,
        try session.symbol(at: qualifier.positionAfterSkippingLeadingTrivia.utf8Offset).usr == typeID else {
        throw TranslationError("Enum cases require a static type qualifier or contextual .case syntax")
      }
    }
    guard catalog.owners[binding.usr] == typeID,
      let constructor = try model(typeID).constructors.first(where: { $0.id == binding.usr }) else {
      throw TranslationError("Enum case does not belong to the compiler-resolved subject type")
    }
    return constructor
  }

  private func isTypeQualifier(_ syntax: ExprSyntax) -> Bool {
    if syntax.is(DeclReferenceExprSyntax.self) { return true }
    if let member = syntax.as(MemberAccessExprSyntax.self), let base = member.base {
      return isTypeQualifier(base)
    }
    return false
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
