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
  let subst = nominals.activeSameTypeSubst
  let mapped = try mapType(declaration.initializer.value, generics: generics.union(subst.keys), nominals: nominals)
  return subst.isEmpty ? mapped : mapped.substituting(subst)
}

private func mapType(_ syntax: TypeSyntax, generics: Set<String>, nominals: NominalModels,
  visitedAliases: Set<String> = [], aliasModule: String? = nil) throws -> VerificationType {
  if let attributed = syntax.as(AttributedTypeSyntax.self) {
    return try mapType(attributed.baseType, generics: generics, nominals: nominals, visitedAliases: visitedAliases, aliasModule: aliasModule)
  }
  if let someOrAny = syntax.as(SomeOrAnyTypeSyntax.self),
    someOrAny.someOrAnySpecifier.text == "any" {
    let constraint = someOrAny.constraint.trimmedDescription
    if constraint == "Error" || constraint == "Swift.Error" {
      return .anyError
    }
  }
  if let tuple = syntax.as(TupleTypeSyntax.self) {
    if tuple.elements.isEmpty { return .void }
    if tuple.elements.count == 1, let only = tuple.elements.first {
      return try mapType(only.type, generics: generics, nominals: nominals, visitedAliases: visitedAliases, aliasModule: aliasModule)
    }
    return .tuple(try tuple.elements.map { try mapType($0.type, generics: generics, nominals: nominals, visitedAliases: visitedAliases, aliasModule: aliasModule) })
  }
  let trimmed = syntax.trimmedDescription
  if nominals.catalog.ambiguousTypeAliases.contains(trimmed)
    || (aliasModule.map { nominals.catalog.ambiguousTypeAliases.contains("\($0).\(trimmed)") } ?? false) {
    throw TranslationError("Ambiguous typealias '\(trimmed)' is defined differently across files")
  }
  if !visitedAliases.contains(trimmed), let entry = nominals.catalog.typeAliases[trimmed] {
    let parsed = Parser.parse(source: "typealias __LemmaType = \(entry.target)")
    if !parsed.hasError, parsed.statements.count == 1,
       let decl = parsed.statements.first?.item.as(TypeAliasDeclSyntax.self) {
      return try mapType(decl.initializer.value, generics: generics, nominals: nominals,
        visitedAliases: visitedAliases.union([trimmed]), aliasModule: entry.module)
    }
  }
  if let opaque = nominals.opaqueType(forSpelling: trimmed, aliasModule: aliasModule) {
    return .opaque(opaque.id, opaque.capability)
  }
  if let id = try nominals.catalog.identity(forCompilerSpelling: trimmed) {
    return try nominals.reference(id)
  }
  if let aliasModule, !trimmed.hasPrefix(aliasModule + "."),
    let id = try nominals.catalog.identity(forCompilerSpelling: "\(aliasModule).\(trimmed)") {
    return try nominals.reference(id)
  }
  if let member = syntax.as(MemberTypeSyntax.self), let args = member.genericArgumentClause {
    let baseSpelling = member.with(\.genericArgumentClause, nil).trimmedDescription
    let resolvedID = try nominals.catalog.identity(forCompilerSpelling: baseSpelling)
      ?? aliasModule.flatMap { try nominals.catalog.identity(forCompilerSpelling: "\($0).\(baseSpelling)") }
    if let id = resolvedID {
      let mapped = try args.arguments.map { arg -> VerificationType in
        guard let t = arg.argument.as(TypeSyntax.self) else {
          throw TranslationError("Generic type argument must be a type")
        }
        return try mapType(t, generics: generics, nominals: nominals, aliasModule: aliasModule)
      }
      return try nominals.reference(id, arguments: mapped)
    }
  }
  if let ident = syntax.as(IdentifierTypeSyntax.self), let args = ident.genericArgumentClause {
    let baseSpelling = ident.with(\.genericArgumentClause, nil).trimmedDescription
    let resolvedID = try nominals.catalog.identity(forCompilerSpelling: baseSpelling)
      ?? aliasModule.flatMap { try nominals.catalog.identity(forCompilerSpelling: "\($0).\(baseSpelling)") }
    if let id = resolvedID {
      let mapped = try args.arguments.map { arg -> VerificationType in
        guard let t = arg.argument.as(TypeSyntax.self) else {
          throw TranslationError("Generic type argument must be a type")
        }
        return try mapType(t, generics: generics, nominals: nominals, aliasModule: aliasModule)
      }
      return try nominals.reference(id, arguments: mapped)
    }
  }
  if let member = syntax.as(MemberTypeSyntax.self), member.genericArgumentClause == nil,
    let memberName = member.name.identifier?.name,
    memberName == "SubSequence" || memberName == "Index" || memberName == "Element",
    let base = try? mapType(member.baseType, generics: generics, nominals: nominals) {
    if memberName == "Index", (base.isSequenceOrSlice || base == .data) { return .int }
    if memberName == "Element" {
      if base == .data { return .uint8 }
      if base == .text { return .character }
      if case .sequence(let elem) = base { return elem }
      if case .arraySlice(let elem) = base { return elem }
    }
    if memberName == "SubSequence" {
      if base == .data { return .data }
      if base == .text { return .text }
      if case .sequence(let elem) = base { return .arraySlice(elem) }
      if case .arraySlice(let elem) = base { return .arraySlice(elem) }
    }
  }
  if let array = syntax.as(ArrayTypeSyntax.self) {
    return .sequence(try mapType(array.element, generics: generics, nominals: nominals, visitedAliases: visitedAliases, aliasModule: aliasModule))
  }
  if let dict = syntax.as(DictionaryTypeSyntax.self) {
    let keyType = try mapType(dict.key, generics: generics, nominals: nominals, visitedAliases: visitedAliases, aliasModule: aliasModule)
    try validateHashableKeyType(keyType, context: "Dictionary key", generics: generics, nominals: nominals)
    return .dictionary(
      key: keyType,
      value: try mapType(dict.value, generics: generics, nominals: nominals, visitedAliases: visitedAliases, aliasModule: aliasModule))
  }
  if let optional = syntax.as(OptionalTypeSyntax.self) {
    return .optional(try mapType(optional.wrappedType, generics: generics, nominals: nominals, visitedAliases: visitedAliases, aliasModule: aliasModule))
  }
  if let member = syntax.as(MemberTypeSyntax.self),
    member.genericArgumentClause == nil,
    member.name.identifier?.name == "Index" {
    let baseDesc = member.baseType.trimmedDescription
    if ["String", "Swift.String", "Substring", "Swift.Substring"].contains(baseDesc) {
      return .textIndex
    }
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
    module.genericArgumentClause == nil,
    (module.name.identifier?.name == "Swift" || module.name.identifier?.name == "Foundation") {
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
  if ["Array", "ArraySlice", "Optional", "Set", "Range", "ClosedRange"].contains(name), let arguments, arguments.arguments.count == 1 {
    guard let element = arguments.arguments.first?.argument.as(TypeSyntax.self) else {
      throw TranslationError("\(name) requires a type argument")
    }
    let value = try mapType(element, generics: generics, nominals: nominals)
    if name == "Array" { return .sequence(value) }
    if name == "ArraySlice" { return .arraySlice(value) }
    if name == "Set" {
      try validateHashableKeyType(value, context: "Set element", generics: generics, nominals: nominals)
      return .set(value)
    }
    if name == "Range" { return .range(value) }
    if name == "ClosedRange" { return .closedRange(value) }
    return .optional(value)
  }
  if name == "Dictionary", let arguments, arguments.arguments.count == 2 {
    let args = Array(arguments.arguments)
    guard let k = args[0].argument.as(TypeSyntax.self), let v = args[1].argument.as(TypeSyntax.self) else {
      throw TranslationError("Dictionary requires key and value type arguments")
    }
    let keyType = try mapType(k, generics: generics, nominals: nominals)
    try validateHashableKeyType(keyType, context: "Dictionary key", generics: generics, nominals: nominals)
    return .dictionary(
      key: keyType,
      value: try mapType(v, generics: generics, nominals: nominals))
  }
  if name == "Result", let arguments, arguments.arguments.count == 2 {
    let args = Array(arguments.arguments)
    guard let s = args[0].argument.as(TypeSyntax.self), let f = args[1].argument.as(TypeSyntax.self) else {
      throw TranslationError("Result requires success and failure type arguments")
    }
    return .result(
      success: try mapType(s, generics: generics, nominals: nominals),
      failure: try mapType(f, generics: generics, nominals: nominals))
  }
  guard arguments == nil else { throw TranslationError("Generic nominal types are not supported") }
  switch name {
  case "Int": return .int
  case "UInt8": return .uint8
  case "UInt16": return .fixedInt(.uint16)
  case "UInt32": return .fixedInt(.uint32)
  case "UInt64": return .fixedInt(.uint64)
  case "Int32": return .fixedInt(.int32)
  case "Int64": return .fixedInt(.int64)
  case "UInt": return .fixedInt(.uint)
  case "Data": return .data
  case "UUID": return .uuid
  case "Bool": return .bool
  case "String", "Substring": return .text
  case "Character": return .character
  case "Void": return .void
  case "Error": return .anyError
  default:
    throw TranslationError("No verification model for type '\(name)'")
  }
}

// Only reachable, compiler-identified value types become verification datatypes.
// The catalog finds declarations; this cache checks the supported subset.
final class NominalModels {
  let catalog: NominalCatalog
  private var models: [String: VerificationDatatype] = [:]
  private var building = Set<String>()
  private(set) var declarations: [VerificationDatatype] = []
  private(set) var opaqueDeclarations: [VerificationOpaqueType] = []
  private(set) var opaqueTypesByID: [String: VerificationOpaqueType] = [:]
  private(set) var opaqueCanonicalSpellings: [String: String] = [:]
  private var opaqueTypesBySpelling: [String: VerificationOpaqueType] = [:]
  private var ambiguousOpaqueSpellings = Set<String>()
  private(set) var names: [String: String] = [:]
  var activeSameTypeSubst: [String: VerificationType] = [:]

  func registerOpaqueType(id: String, name: String, canonicalSpelling: String,
    shortSpelling: String?, capability: OpaqueCapability) throws {
    let builtinSpellings: Set<String> = [
      "Swift.Int", "Swift.UInt8", "Swift.UInt16", "Swift.UInt32", "Swift.UInt64",
      "Swift.Int32", "Swift.Int64", "Swift.UInt", "Swift.Bool", "Swift.String",
      "Swift.Substring", "Swift.Character", "Swift.Void", "Swift.Error",
      "Foundation.Data", "Foundation.UUID",
    ]
    guard !builtinSpellings.contains(canonicalSpelling) else {
      throw TranslationError("Built-in modeled type '\(canonicalSpelling)' cannot be redeclared //@ extern opaque")
    }
    if let existing = opaqueTypesByID[id] {
      guard existing.capability == capability else {
        throw TranslationError("Conflicting //@ extern opaque capability for type '\(name)'")
      }
      return
    }
    let entry = VerificationOpaqueType(id: id, name: name, capability: capability)
    opaqueTypesByID[id] = entry
    opaqueCanonicalSpellings[id] = canonicalSpelling
    opaqueDeclarations.append(entry)
    names[id] = name
    opaqueTypesBySpelling[canonicalSpelling] = entry
    if let shortSpelling, shortSpelling != canonicalSpelling {
      if let prev = opaqueTypesBySpelling[shortSpelling], prev.id != id {
        opaqueTypesBySpelling.removeValue(forKey: shortSpelling)
        ambiguousOpaqueSpellings.insert(shortSpelling)
      } else if !ambiguousOpaqueSpellings.contains(shortSpelling) {
        opaqueTypesBySpelling[shortSpelling] = entry
      }
    }
  }

  func opaqueType(forSpelling spelling: String, aliasModule: String? = nil) -> VerificationOpaqueType? {
    if let op = opaqueTypesBySpelling[spelling] { return op }
    if let aliasModule, !spelling.hasPrefix(aliasModule + "."),
       let op = opaqueTypesBySpelling["\(aliasModule).\(spelling)"] {
      return op
    }
    return nil
  }

  var equatableOpaqueCanonicalSpellings: Set<String> {
    Set(opaqueDeclarations.filter { $0.capability.supportsEquatable }.compactMap { opaqueCanonicalSpellings[$0.id] })
  }

  var allOpaqueCanonicalSpellings: Set<String> {
    Set(opaqueCanonicalSpellings.values)
  }

  func withSameTypeSubst<R>(_ subst: [String: VerificationType], body: () throws -> R) rethrows -> R {
    let previous = activeSameTypeSubst
    activeSameTypeSubst = subst
    defer { activeSameTypeSubst = previous }
    return try body()
  }

  init(sessions: [CompilerSession]) throws {
    catalog = try NominalCatalog(sessions: sessions)
  }

  // A field may refer back to a type whose fields we are still visiting. The
  // outer model call must finish (or throw) before translation can emit anything.
  // No placeholder datatype is returned or cached; Dafny checks inhabitation.
  func reference(_ typeID: String, arguments: [VerificationType] = []) throws -> VerificationType {
    if !building.contains(typeID) { _ = try model(typeID) }
    if let decl = catalog.types[typeID] {
      if decl.genericParameters.count != arguments.count {
        throw TranslationError("Generic argument count mismatch for \(decl.name)")
      }
      for (gp, arg) in zip(decl.genericParameters, arguments) where decl.equatableGenerics.contains(gp) {
        if !arg.containsTypeParameter && !supportsEquality(arg, nominals: self) {
          throw TranslationError("Generic argument for Equatable/Hashable parameter '\(gp)' of \(decl.name) does not support modeled structural equality")
        }
      }
    }
    return .nominal(typeID, arguments)
  }

  func substitutedConstructors(for typeID: String, arguments: [VerificationType]) throws -> [VerificationConstructor] {
    let datatype = try model(typeID)
    guard !arguments.isEmpty else { return datatype.constructors }
    guard datatype.generics.count == arguments.count else {
      throw TranslationError("Generic argument count mismatch for \(datatype.name)")
    }
    let map = Dictionary(uniqueKeysWithValues: zip(datatype.generics, arguments))
    return datatype.constructors.map { c in
      VerificationConstructor(id: c.id, name: c.name, fields: c.fields.map {
        VerificationParameter(id: $0.id, type: $0.type.substituting(map))
      })
    }
  }

  func model(_ id: String) throws -> VerificationDatatype {
    if let model = models[id] { return model }
    return try withSameTypeSubst([:]) {
      building.insert(id)
      defer { building.remove(id) }
      let shape = try catalog.shape(for: id)
      let typeParams = shape.declaration.genericParameters
      let typeParamSet = Set(typeParams)
      let constructors: [VerificationConstructor]
      switch shape.declaration.kind {
      case .structure:
        let fields = try shape.fields.map { field in
          VerificationParameter(id: field.id,
            type: try verificationType(field.compilerType, generics: typeParamSet, nominals: self))
        }
        // Synthetic record constructor key, distinct from compiler USRs.
        constructors = [VerificationConstructor(id: id + "#record", name: "Make" + shape.declaration.name, fields: fields)]
        for field in shape.fields { names[field.id] = field.name }
      case .enumeration:
        if let rawType = shape.rawType {
          let rawName = rawType.trimmedDescription
          let supportedRawTypes: Set<String> = [
            "Int", "Swift.Int", "String", "Swift.String",
            "UInt", "Swift.UInt", "UInt8", "Swift.UInt8", "UInt16", "Swift.UInt16",
            "UInt32", "Swift.UInt32", "UInt64", "Swift.UInt64",
            "Int32", "Swift.Int32", "Int64", "Swift.Int64",
          ]
          guard supportedRawTypes.contains(rawName) else {
            throw TranslationError("Unsupported raw-value enum type '\(rawName)'")
          }
        }
        guard !shape.cases.isEmpty else { throw TranslationError("Empty enums are unsupported") }
        constructors = try shape.cases.map { enumCase in
          let fields = try enumCase.payloads.enumerated().map { index, payload in
            // Payload slots have no uniform declaration USR (unlabeled slots in
            // particular). This is an IR key, scoped to the compiler-bound case.
            let fieldID = enumCase.id + "#payload\(index)"
            names[fieldID] = payload.label ?? "value\(index)"
            return VerificationParameter(id: fieldID,
              type: try verificationType(payload.compilerType, generics: typeParamSet, nominals: self))
          }
          return VerificationConstructor(id: enumCase.id, name: enumCase.name, fields: fields)
        }
      }
      let model = VerificationDatatype(id: id, name: shape.declaration.name, generics: typeParams,
        equatableGenerics: shape.declaration.equatableGenerics, constructors: constructors)
      models[id] = model
      declarations.append(model)
      names[id] = shape.declaration.name
      return model
    }
  }

  func enumCase(at member: MemberAccessExprSyntax, typeID: String, arguments: [VerificationType] = [], session: CompilerSession) throws -> VerificationConstructor? {
    let token = member.declName.baseName
    let binding = try session.symbol(at: token.positionAfterSkippingLeadingTrivia.utf8Offset)
    guard binding.kind.hasSuffix(".enumelement") else { return nil }
    if let base = member.base {
      // Never drop evaluation of a computed metatype receiver such as
      // getType().someCase. Only a compiler-bound type qualifier is inert.
      let baseNoGen = base.as(GenericSpecializationExprSyntax.self)?.expression ?? base
      let qualifier = baseNoGen.as(DeclReferenceExprSyntax.self)?.baseName
        ?? baseNoGen.as(MemberAccessExprSyntax.self)?.declName.baseName
      guard isTypeQualifier(baseNoGen), let qualifier,
        try session.symbol(at: qualifier.positionAfterSkippingLeadingTrivia.utf8Offset).usr == typeID else {
        throw TranslationError("Enum cases require a static type qualifier or contextual .case syntax")
      }
    }
    guard catalog.owners[binding.usr] == typeID,
      let constructor = try substitutedConstructors(for: typeID, arguments: arguments).first(where: { $0.id == binding.usr }) else {
      throw TranslationError("Enum case does not belong to the compiler-resolved subject type")
    }
    return constructor
  }

  func supportsStructuralEquality(_ typeID: String, arguments: [VerificationType] = [],
    equatableGenerics: Set<String> = [], visiting: Set<String> = []) -> Bool {
    let visitKey = arguments.isEmpty ? typeID : "\(typeID)<\(arguments)>"
    if visiting.contains(visitKey) { return true }
    if building.contains(typeID) { return (try? catalog.shape(for: typeID))?.equalityReason == nil }
    guard let shape = try? catalog.shape(for: typeID), shape.equalityReason == nil,
      let constructors = try? substitutedConstructors(for: typeID, arguments: arguments) else { return false }
    let nextVisiting = visiting.union([visitKey])
    return constructors.allSatisfy { constructor in
      constructor.fields.allSatisfy {
        supportsEquality($0.type, nominals: self, equatableGenerics: equatableGenerics, visiting: nextVisiting)
      }
    }
  }

  func supportsStructuralHashability(_ typeID: String, arguments: [VerificationType] = [],
    equatableGenerics: Set<String> = [], visiting: Set<String> = []) -> Bool {
    let visitKey = arguments.isEmpty ? typeID : "\(typeID)<\(arguments)>"
    if visiting.contains(visitKey) { return true }
    if building.contains(typeID) { return (try? catalog.shape(for: typeID))?.hashabilityReason == nil }
    guard let shape = try? catalog.shape(for: typeID), shape.hashabilityReason == nil,
      let constructors = try? substitutedConstructors(for: typeID, arguments: arguments) else { return false }
    let nextVisiting = visiting.union([visitKey])
    return constructors.allSatisfy { constructor in
      constructor.fields.allSatisfy {
        supportsHashability($0.type, nominals: self, equatableGenerics: equatableGenerics, visiting: nextVisiting)
      }
    }
  }

  private func isTypeQualifier(_ syntax: ExprSyntax) -> Bool {
    if syntax.is(DeclReferenceExprSyntax.self) { return true }
    if let member = syntax.as(MemberAccessExprSyntax.self), let base = member.base {
      return isTypeQualifier(base)
    }
    return false
  }
}

func supportsEquality(_ type: VerificationType, nominals: NominalModels? = nil,
  equatableGenerics: Set<String> = [], visiting: Set<String> = []) -> Bool {
  switch type {
  case .int, .natural, .bool, .uint8, .fixedInt, .uuid, .text, .textIndex, .character: true
  case .void, .anyError, .data: false
  case .opaque(_, let capability): capability.supportsEquatable
  case .sequence(let element), .arraySlice(let element), .optional(let element),
    .range(let element), .closedRange(let element):
    supportsEquality(element, nominals: nominals, equatableGenerics: equatableGenerics, visiting: visiting)
  case .set(let element):
    element == .data || supportsEquality(element, nominals: nominals, equatableGenerics: equatableGenerics, visiting: visiting)
  case .dictionary(let key, let value):
    (key == .data || supportsEquality(key, nominals: nominals, equatableGenerics: equatableGenerics, visiting: visiting))
      && supportsEquality(value, nominals: nominals, equatableGenerics: equatableGenerics, visiting: visiting)
  case .result(let success, let failure):
    supportsEquality(success, nominals: nominals, equatableGenerics: equatableGenerics, visiting: visiting)
      && supportsEquality(failure, nominals: nominals, equatableGenerics: equatableGenerics, visiting: visiting)
  case .tuple(let elements):
    elements.allSatisfy { supportsEquality($0, nominals: nominals, equatableGenerics: equatableGenerics, visiting: visiting) }
  case .nominal(let id, let args):
    nominals?.supportsStructuralEquality(id, arguments: args, equatableGenerics: equatableGenerics, visiting: visiting) == true
  case .parameter(let name):
    equatableGenerics.contains(name)
  }
}

func supportsHashability(_ type: VerificationType, nominals: NominalModels? = nil,
  equatableGenerics: Set<String> = [], visiting: Set<String> = []) -> Bool {
  switch type {
  case .int, .natural, .bool, .uint8, .fixedInt, .uuid, .text, .textIndex, .character: true
  case .void, .anyError, .data: false
  case .opaque(_, let capability): capability.supportsHashable
  case .parameter(let name): equatableGenerics.contains(name)
  case .sequence(let element), .arraySlice(let element), .optional(let element), .set(let element),
    .range(let element), .closedRange(let element):
    supportsHashability(element, nominals: nominals, equatableGenerics: equatableGenerics, visiting: visiting)
  case .dictionary(let key, let value):
    supportsHashability(key, nominals: nominals, equatableGenerics: equatableGenerics, visiting: visiting)
      && supportsHashability(value, nominals: nominals, equatableGenerics: equatableGenerics, visiting: visiting)
  case .result(let success, let failure):
    supportsHashability(success, nominals: nominals, equatableGenerics: equatableGenerics, visiting: visiting)
      && supportsHashability(failure, nominals: nominals, equatableGenerics: equatableGenerics, visiting: visiting)
  case .tuple(let elements):
    elements.allSatisfy { supportsHashability($0, nominals: nominals, equatableGenerics: equatableGenerics, visiting: visiting) }
  case .nominal(let id, let args):
    nominals?.supportsStructuralHashability(id, arguments: args, equatableGenerics: equatableGenerics, visiting: visiting) == true
  }
}

private func containsNonHashableOpaque(_ type: VerificationType, nominals: NominalModels, visiting: Set<String> = []) -> Bool {
  switch type {
  case .opaque(_, let capability): return !capability.supportsHashable
  case .sequence(let e), .arraySlice(let e), .optional(let e), .set(let e), .range(let e), .closedRange(let e):
    return containsNonHashableOpaque(e, nominals: nominals, visiting: visiting)
  case .dictionary(let k, let v):
    return containsNonHashableOpaque(k, nominals: nominals, visiting: visiting)
      || containsNonHashableOpaque(v, nominals: nominals, visiting: visiting)
  case .result(let s, let f):
    return containsNonHashableOpaque(s, nominals: nominals, visiting: visiting)
      || containsNonHashableOpaque(f, nominals: nominals, visiting: visiting)
  case .tuple(let es):
    return es.contains { containsNonHashableOpaque($0, nominals: nominals, visiting: visiting) }
  case .nominal(let id, let args):
    if args.contains(where: { containsNonHashableOpaque($0, nominals: nominals, visiting: visiting) }) { return true }
    if visiting.contains(id) { return false }
    guard let constructors = try? nominals.substitutedConstructors(for: id, arguments: args) else { return false }
    let next = visiting.union([id])
    return constructors.contains { c in
      c.fields.contains { containsNonHashableOpaque($0.type, nominals: nominals, visiting: next) }
    }
  default: return false
  }
}

private func validateHashableKeyType(_ type: VerificationType, context: String,
  generics: Set<String>, nominals: NominalModels) throws {
  if containsNonHashableOpaque(type, nominals: nominals) {
    let target = context == "Set element" ? "in Set" : "as Dictionary key"
    throw TranslationError("Opaque type used \(target) must be declared //@ extern opaque(hashable)")
  }
  if type != .data && !supportsHashability(type, nominals: nominals, equatableGenerics: generics) {
    throw TranslationError("\(context) type does not support modeled structural Hashable")
  }
}

extension VerificationType {
  var containsTypeParameter: Bool {
    switch self {
    case .parameter: return true
    case .sequence(let e), .arraySlice(let e), .optional(let e), .set(let e),
      .range(let e), .closedRange(let e):
      return e.containsTypeParameter
    case .dictionary(let k, let v):
      return k.containsTypeParameter || v.containsTypeParameter
    case .result(let s, let f):
      return s.containsTypeParameter || f.containsTypeParameter
    case .tuple(let es), .nominal(_, let es):
      return es.contains(where: \.containsTypeParameter)
    default: return false
    }
  }
}
