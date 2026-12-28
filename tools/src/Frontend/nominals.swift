import SwiftSyntax
import SwiftParser

enum NominalKind { case structure, enumeration }

struct NominalDeclaration {
  let id: String
  let mangledNominal: String?
  let name: String
  let canonicalName: String
  let kind: NominalKind
  let syntax: DeclSyntax
  let session: CompilerSession
  let parent: String?
  let generic: Bool
  let genericParameters: [String]
  let equatableGenerics: Set<String>
  let hashableGenerics: Set<String>
  let members: MemberBlockItemListSyntax
  let inheritance: InheritanceClauseSyntax?
}

struct NominalField {
  let id: String
  let name: String
  let type: TypeSyntax?
  let compilerType: String
  let initializer: ExprSyntax?
  let isMutable: Bool
}

struct NominalPayload {
  let label: String?
  let type: TypeSyntax
  let compilerType: String
}

struct NominalCase {
  let id: String
  let name: String
  let payloads: [NominalPayload]
  let rawValue: ExprSyntax?
}

struct NominalMember {
  let id: String
  let name: String
  let owner: String
  let syntax: DeclSyntax
  let session: CompilerSession
  let isStatic: Bool
}

struct NominalShape {
  let declaration: NominalDeclaration
  let fields: [NominalField]
  let cases: [NominalCase]
  let inheritedIdentities: Set<String>
  let rawType: TypeSyntax?
  let hasPrimaryInitializer: Bool
  let equalityReason: String?
  let hashabilityReason: String?
  let protocolWitnessReason: String?
}

/// The Swift compiler selects the initializer; this record only validates that
/// its effects are exactly construction of the stored value represented in IR.
/// IDs are Swift declaration USRs; argumentFieldIDs follows initializer parameter order.
struct NominalConstruction {
  let typeID: String
  let initializerID: String
  let argumentFieldIDs: [String]
}

/// Resolve a generic constraint protocol type via SourceKit and require `Swift.Equatable` (`s:SQ`)
/// or `Swift.Hashable` (`s:SH`), rejecting shadowed local protocols with the same name.
func resolvedSwiftEqualityConstraint(_ type: TypeSyntax, session: CompilerSession) -> (isEquatable: Bool, isHashable: Bool)? {
  let leaf: TokenSyntax?
  if let ident = type.as(IdentifierTypeSyntax.self) { leaf = ident.name }
  else if let member = type.as(MemberTypeSyntax.self) { leaf = member.name }
  else { leaf = nil }
  guard let leaf,
    let sym = try? session.symbol(at: leaf.positionAfterSkippingLeadingTrivia.utf8Offset),
    sym.moduleName == "Swift" else {
    return nil
  }
  if sym.usr == "s:SH" { return (true, true) }
  if sym.usr == "s:SQ" { return (true, false) }
  return nil
}

func resolvedGenericConstraints(
  _ clause: GenericParameterClauseSyntax?,
  whereClause: GenericWhereClauseSyntax?,
  session: CompilerSession,
  requireKnownSwiftProtocol: Bool = false
) throws -> (equatable: Set<String>, hashable: Set<String>) {
  var equatable = Set<String>()
  var hashable = Set<String>()
  let syntacticAllowed: Set<String> = ["Equatable", "Swift.Equatable", "Hashable", "Swift.Hashable"]
  for p in clause?.parameters ?? [] {
    guard let inherited = p.inheritedType, let name = try? swiftIdentifier(p.name) else { continue }
    if let resolved = resolvedSwiftEqualityConstraint(inherited, session: session) {
      if resolved.isEquatable { equatable.insert(name) }
      if resolved.isHashable { hashable.insert(name) }
    } else if requireKnownSwiftProtocol && syntacticAllowed.contains(inherited.trimmedDescription) {
      throw TranslationError("Generic constraint '\(inherited.trimmedDescription)' on '\(name)' must resolve to Swift.Equatable or Swift.Hashable")
    }
  }
  for req in whereClause?.requirements ?? [] {
    if let conformance = req.requirement.as(ConformanceRequirementSyntax.self),
      let left = conformance.leftType.as(IdentifierTypeSyntax.self),
      left.genericArgumentClause == nil,
      let name = try? swiftIdentifier(left.name) {
      if let resolved = resolvedSwiftEqualityConstraint(conformance.rightType, session: session) {
        if resolved.isEquatable { equatable.insert(name) }
        if resolved.isHashable { hashable.insert(name) }
      } else if requireKnownSwiftProtocol && syntacticAllowed.contains(conformance.rightType.trimmedDescription) {
        throw TranslationError("Generic constraint '\(conformance.rightType.trimmedDescription)' on '\(name)' must resolve to Swift.Equatable or Swift.Hashable")
      }
    }
  }
  return (equatable, hashable)
}

func equatableGenericParameters(
  _ clause: GenericParameterClauseSyntax?,
  whereClause: GenericWhereClauseSyntax?
) -> Set<String> {
  let allowed: Set<String> = ["Equatable", "Swift.Equatable", "Hashable", "Swift.Hashable"]
  var result = Set<String>()
  for p in clause?.parameters ?? [] {
    if let inherited = p.inheritedType?.trimmedDescription, allowed.contains(inherited),
      let name = try? swiftIdentifier(p.name) {
      result.insert(name)
    }
  }
  for req in whereClause?.requirements ?? [] {
    if let conformance = req.requirement.as(ConformanceRequirementSyntax.self),
      let left = conformance.leftType.as(IdentifierTypeSyntax.self),
      left.genericArgumentClause == nil,
      allowed.contains(conformance.rightType.trimmedDescription),
      let name = try? swiftIdentifier(left.name) {
      result.insert(name)
    }
  }
  return result
}

func whereClauseSupportsOnlyEquatable(_ whereClause: GenericWhereClauseSyntax?, generics: Set<String>) -> Bool {
  guard let whereClause else { return true }
  let allowed: Set<String> = ["Equatable", "Swift.Equatable", "Hashable", "Swift.Hashable"]
  return whereClause.requirements.allSatisfy { req in
    guard let conformance = req.requirement.as(ConformanceRequirementSyntax.self),
      let left = conformance.leftType.as(IdentifierTypeSyntax.self),
      left.genericArgumentClause == nil,
      let name = try? swiftIdentifier(left.name) else { return false }
    return generics.contains(name) && allowed.contains(conformance.rightType.trimmedDescription)
  }
}

func isSupportedExtensionWhereClause(_ whereClause: GenericWhereClauseSyntax) -> Bool {
  let allowedConformances: Set<String> = ["Equatable", "Swift.Equatable", "Hashable", "Swift.Hashable"]
  return whereClause.requirements.allSatisfy { req in
    if let conformance = req.requirement.as(ConformanceRequirementSyntax.self),
       let left = conformance.leftType.as(IdentifierTypeSyntax.self),
       left.genericArgumentClause == nil,
       (try? swiftIdentifier(left.name)) != nil {
      return allowedConformances.contains(conformance.rightType.trimmedDescription)
    }
    if let sameType = req.requirement.as(SameTypeRequirementSyntax.self),
       case .type(let leftType) = sameType.leftType,
       case .type = sameType.rightType,
       let left = leftType.as(IdentifierTypeSyntax.self),
       left.genericArgumentClause == nil,
       (try? swiftIdentifier(left.name)) != nil {
      return true
    }
    return false
  }
}

func typeIdentity(_ syntax: TypeSyntax, session: CompilerSession) throws -> String {
  let token: TokenSyntax
  if let identifier = syntax.as(IdentifierTypeSyntax.self) { token = identifier.name }
  else if let member = syntax.as(MemberTypeSyntax.self) { token = member.name }
  else { throw TranslationError("Type identity requires a nominal reference: \(syntax.trimmedDescription)") }
  let symbol = try session.symbol(at: token.positionAfterSkippingLeadingTrivia.utf8Offset)
  guard [".struct", ".enum", ".protocol", ".class", ".actor"].contains(where: symbol.kind.hasSuffix) else {
    throw TranslationError("Type reference is not a compiler-bound nominal: \(syntax.trimmedDescription)")
  }
  return symbol.usr
}


final class NominalCatalog {
  private(set) var types: [String: NominalDeclaration] = [:]
  private(set) var members: [String: NominalMember] = [:]
  private(set) var owners: [String: String] = [:]
  private(set) var unsupportedOwners: [String: String] = [:]
  private var nonGenericUnsupportedOwners: Set<String> = []
  var extensions: [String: [(ExtensionDeclSyntax, CompilerSession)]] = [:]
  /// Explicit (non-synthesized) SourceKit `indexsource` witness declarations owned by each nominal USR
  /// (e.g. `==(_:_:)`, `hash(into:)`, `hashValue`, `getter:hashValue`, `__derived_struct_equals(_:_:)`, `__derived_enum_equals(_:_:)`).
  private(set) var explicitWitnessDeclarations: [String: Set<String>] = [:]
  private(set) var hasCustomPatternMatchOperator = false
  var equalityBoundaryReason: String?
  var shapeBoundaryReason: String?
  private var canonicalIdentities: [String: Set<String>] = [:]
  private var ownerCanonicalNames: [String: String] = [:]
  private(set) var typeAliases: [String: (target: String, module: String)] = [:]
  private(set) var ambiguousTypeAliases: Set<String> = []
  private var cachedShapes: [String: NominalShape] = [:]

  /// Resolve `ext.extendedType` to the canonical nominal USR, including active extensions
  /// written through `typealias` (direct, chained, nested, generic, or `#if`-wrapped).
  private func extensionTargetIdentity(
    _ ext: ExtensionDeclSyntax,
    session: CompilerSession,
    converter: SourceLocationConverter,
    knownIdentities: Set<String>
  ) -> String? {
    if let direct = try? typeIdentity(ext.extendedType, session: session) {
      return direct
    }
    let token: TokenSyntax?
    if let identifier = ext.extendedType.as(IdentifierTypeSyntax.self) { token = identifier.name }
    else if let member = ext.extendedType.as(MemberTypeSyntax.self) { token = member.name }
    else { token = nil }
    guard let token,
      let symbol = try? session.symbol(at: token.positionAfterSkippingLeadingTrivia.utf8Offset),
      symbol.kind.hasSuffix(".typealias") else {
      return nil
    }
    let extLine = converter.location(for: token.positionAfterSkippingLeadingTrivia).line
    // 1. Prefer SourceKit `indexsource` `decl.extension.*` USR on the extension's line.
    let sortedKnown = knownIdentities.sorted { $0.count > $1.count }
    for decl in session.report.declarations
      where decl.kind.hasPrefix("source.lang.swift.decl.extension.") && decl.line == extLine {
      guard decl.usr.hasPrefix("s:e:") else { continue }
      let body = decl.usr.dropFirst("s:e:".count)
      for candidate in sortedKnown where body.hasPrefix(candidate) {
        let after = body.dropFirst(candidate.count)
        // Reject nested nominal matches where a digit follows the outer nominal USR.
        if let first = after.first, first.isASCII && first.isNumber { continue }
        return candidate
      }
    }
    // 2. Fallback for empty extensions `{}` with no conformances or members: use `cursorinfo` `typeUSR`.
    if let typeUSR = symbol.typeUSR, typeUSR.hasPrefix("$s") {
      let normalized = "s:" + typeUSR.dropFirst(2)
      for candidate in sortedKnown where normalized.hasPrefix(candidate) {
        let after = normalized.dropFirst(candidate.count)
        if let first = after.first, first == "m" || first == "y" {
          return candidate
        }
      }
    }
    return nil
  }

  private func collectExplicitWitnessDeclarations(sessions: [CompilerSession], knownIdentities: Set<String>) {
    let witnessNames: Set<String> = [
      "==(_:_:)",
      "__derived_struct_equals(_:_:)",
      "__derived_enum_equals(_:_:)",
      "hash(into:)",
      "hashValue",
      "getter:hashValue",
      "_rawHashValue(seed:)",
      "rawValue",
      "getter:rawValue",
    ]
    var prefixToID: [(prefix: String, id: String)] = knownIdentities.map { ($0, $0) }
    for (id, decl) in types {
      if let mangled = decl.mangledNominal {
        let swiftUSR = "s:" + mangled
        if swiftUSR != id { prefixToID.append((swiftUSR, id)) }
      }
    }
    prefixToID.sort { $0.prefix.count > $1.prefix.count }
    for session in sessions {
      for decl in session.report.declarations {
        if decl.name == "~=(_:_:)" {
          hasCustomPatternMatchOperator = true
        }
        guard witnessNames.contains(decl.name) else { continue }
        if let owner = owners[decl.usr] {
          explicitWitnessDeclarations[owner, default: []].insert(decl.name)
          continue
        }
        if let match = prefixToID.first(where: { decl.usr.hasPrefix($0.prefix) && decl.usr.count > $0.prefix.count }) {
          explicitWitnessDeclarations[match.id, default: []].insert(decl.name)
        }
      }
    }
  }

  private static func topLevelDeclarations(in statements: CodeBlockItemListSyntax, inIfConfig: Bool = false) -> [(DeclSyntax, Bool)] {
    var result: [(DeclSyntax, Bool)] = []
    for item in statements {
      guard let decl = item.item.as(DeclSyntax.self) else { continue }
      if let ifConfig = decl.as(IfConfigDeclSyntax.self) {
        for clause in ifConfig.clauses {
          if case .statements(let nested) = clause.elements {
            result.append(contentsOf: topLevelDeclarations(in: nested, inIfConfig: true))
          }
        }
      } else {
        result.append((decl, inIfConfig))
      }
    }
    return result
  }

  init(sessions: [CompilerSession]) throws {
    let parsedFiles = try sessions.map { session -> (CompilerSession, SourceFileSyntax, [(DeclSyntax, Bool)]) in
      let tree = try parseSwiftSyntax(session.sourceText)
      return (session, tree, Self.topLevelDeclarations(in: tree.statements))
    }
    for (session, _, decls) in parsedFiles {
      for (declaration, inIfConfig) in decls where !declaration.is(ExtensionDeclSyntax.self) {
        if inIfConfig {
          do {
            try collect(declaration, session: session, parent: nil, genericParent: false)
          } catch is SwiftCompilerError {
            // Inactive #if branch has no SourceKit symbol; skip cleanly.
            continue
          }
        } else {
          try collect(declaration, session: session, parent: nil, genericParent: false)
        }
      }
    }
    let knownIdentities = Set(types.keys).union(unsupportedOwners.keys)
    for (session, tree, decls) in parsedFiles {
      let converter = SourceLocationConverter(fileName: session.sourcePath, tree: tree)
      for (declaration, _) in decls {
        guard let ext = declaration.as(ExtensionDeclSyntax.self) else { continue }
        guard let target = extensionTargetIdentity(ext, session: session, converter: converter,
          knownIdentities: knownIdentities) else {
          continue
        }
        extensions[target, default: []].append((ext, session))
        // Empty conditional extensions (e.g. `extension Box: Codable where T: Codable {}`)
        // declare only synthesized/marker conformances and add no members; `nominalShape`
        // validates every inherited conformance and `supportsStructuralEquality`/`Hashability`
        // checks every substituted field type.
        if let whereClause = ext.genericWhereClause, !ext.memberBlock.members.isEmpty {
          if ext.inheritanceClause != nil || !isSupportedExtensionWhereClause(whereClause) {
            unsupportedOwners[target] = "conditional extensions with members are unsupported"
          }
        }
        let isExternalNonGeneric = types[target] == nil && unsupportedOwners[target] == nil
          && ["Data", "Foundation.Data"].contains(ext.extendedType.trimmedDescription)
        let extParentModule: String? = isExternalNonGeneric ? "Foundation" : nil
        for member in ext.memberBlock.members {
          try collect(member.decl, session: session, parent: target,
            genericParent: types[target]?.generic ?? (!nonGenericUnsupportedOwners.contains(target) && !isExternalNonGeneric),
            externalParentModule: extParentModule)
        }
      }
    }
    collectExplicitWitnessDeclarations(sessions: sessions, knownIdentities: Set(types.keys).union(unsupportedOwners.keys))
  }

  func identity(forCompilerSpelling spelling: String) throws -> String? {
    guard let identities = canonicalIdentities[spelling] else { return nil }
    guard identities.count == 1 else {
      throw TranslationError("Compiler type spelling '\(spelling)' has multiple local identities; a bound type reference is required")
    }
    return identities.first
  }

  func shape(for identity: String) throws -> NominalShape {
    if let cached = cachedShapes[identity] { return cached }
    guard let declaration = types[identity] else {
      throw TranslationError(unsupportedOwners[identity] ?? "Nominal type has no local structural declaration: \(identity)")
    }
    let shape = try nominalShape(declaration, catalog: self)
    cachedShapes[identity] = shape
    return shape
  }

  private func collect(_ syntax: DeclSyntax, session: CompilerSession, parent: String?, genericParent: Bool,
    externalParentModule: String? = nil) throws {
    if let structure = syntax.as(StructDeclSyntax.self) {
      let gp = try structure.genericParameterClause?.parameters.map { try swiftIdentifier($0.name) } ?? []
      let constraints = try resolvedGenericConstraints(structure.genericParameterClause,
        whereClause: structure.genericWhereClause, session: session)
      try add(syntax, name: structure.name, kind: .structure, members: structure.memberBlock.members,
        inherited: structure.inheritanceClause, generic: genericParent || !gp.isEmpty,
        genericParameters: gp, equatableGenerics: constraints.equatable,
        hashableGenerics: constraints.hashable, session: session, parent: parent,
        externalParentModule: externalParentModule)
    } else if let enumeration = syntax.as(EnumDeclSyntax.self) {
      let gp = try enumeration.genericParameterClause?.parameters.map { try swiftIdentifier($0.name) } ?? []
      let constraints = try resolvedGenericConstraints(enumeration.genericParameterClause,
        whereClause: enumeration.genericWhereClause, session: session)
      try add(syntax, name: enumeration.name, kind: .enumeration, members: enumeration.memberBlock.members,
        inherited: enumeration.inheritanceClause, generic: genericParent || !gp.isEmpty,
        genericParameters: gp, equatableGenerics: constraints.equatable,
        hashableGenerics: constraints.hashable, session: session, parent: parent,
        externalParentModule: externalParentModule)
    } else if let owner = syntax.as(ClassDeclSyntax.self) {
      try unsupported(syntax, name: owner.name, members: owner.memberBlock.members,
        generic: genericParent || owner.genericParameterClause != nil, session: session)
    } else if let owner = syntax.as(ActorDeclSyntax.self) {
      try unsupported(syntax, name: owner.name, members: owner.memberBlock.members,
        generic: genericParent || owner.genericParameterClause != nil, session: session)
    } else if let owner = syntax.as(ProtocolDeclSyntax.self) {
      try unsupported(syntax, name: owner.name, members: owner.memberBlock.members, generic: true, session: session)
    } else if let alias = syntax.as(TypeAliasDeclSyntax.self), alias.genericParameterClause == nil, !genericParent {
      registerTypeAlias(alias, parent: parent, session: session, externalParentModule: externalParentModule)
    } else if let parent {
      if let function = syntax.as(FunctionDeclSyntax.self) {
        try register(syntax, token: function.name, modifiers: function.modifiers, owner: parent, session: session)
      } else if let initializer = syntax.as(InitializerDeclSyntax.self) {
        try register(syntax, token: initializer.initKeyword, modifiers: initializer.modifiers, owner: parent, session: session)
      } else if let property = syntax.as(VariableDeclSyntax.self) {
        for binding in property.bindings {
          if let pattern = binding.pattern.as(IdentifierPatternSyntax.self) {
            try register(syntax, token: pattern.identifier, modifiers: property.modifiers, owner: parent, session: session)
          }
        }
      } else if let cases = syntax.as(EnumCaseDeclSyntax.self) {
        for element in cases.elements {
          try register(syntax, token: element.name, modifiers: cases.modifiers, owner: parent, session: session)
        }
      } else if let sub = syntax.as(SubscriptDeclSyntax.self),
        !genericParent, sub.genericParameterClause == nil,
        let ownerCanonical = ownerCanonicalNames[parent] {
        // Synthesize Collection.Element from a single-Int-index subscript when no explicit `typealias Element` exists.
        let params = sub.parameterClause.parameters
        if params.count == 1, let only = params.first {
          let label = only.firstName.text
          let paramType = only.type.trimmedDescription
          if (label == "_" || label == "position") && (paramType == "Int" || paramType == "Swift.Int") {
            let elemAlias = "\(ownerCanonical).Element"
            if typeAliases[elemAlias] == nil && !ambiguousTypeAliases.contains(elemAlias) {
              let ownerModule = externalParentModule ?? ownerCanonical.split(separator: ".").first.map(String.init) ?? ""
              if !ownerModule.isEmpty,
                let qualified = qualifyTypeSyntax(sub.returnClause.type, session: session, fallbackModule: ownerModule),
                qualified != elemAlias {
                recordTypeAlias(elemAlias, target: qualified, module: ownerModule)
              }
            }
          }
        }
      }
    }
  }

  private func add(_ syntax: DeclSyntax, name: TokenSyntax, kind: NominalKind, members: MemberBlockItemListSyntax,
    inherited: InheritanceClauseSyntax?, generic: Bool, genericParameters: [String] = [],
    equatableGenerics: Set<String> = [], hashableGenerics: Set<String> = [],
    session: CompilerSession, parent: String?,
    externalParentModule: String? = nil) throws {
    let symbol = try session.symbol(at: name.positionAfterSkippingLeadingTrivia.utf8Offset)
    let parsed = Parser.parse(source: "typealias __Nominal = \(symbol.type)")
    guard let alias = parsed.statements.first?.item.as(TypeAliasDeclSyntax.self),
      let metatype = alias.initializer.value.as(MetatypeTypeSyntax.self),
      let module = symbol.moduleName else {
      throw TranslationError("SourceKit did not provide a canonical nominal metatype: \(symbol.name)")
    }
    var baseSpelling = metatype.baseType.trimmedDescription
    if let angle = baseSpelling.firstIndex(of: "<") {
      baseSpelling = String(baseSpelling[..<angle])
    }
    let ownerModule = externalParentModule ?? module
    let canonical = (baseSpelling.hasPrefix("Foundation.") || baseSpelling.hasPrefix("Swift.") || baseSpelling.hasPrefix(ownerModule + "."))
      ? baseSpelling : (ownerModule + "." + baseSpelling)
    let mangledNominal: String?
    if symbol.usr.hasPrefix("s:") {
      mangledNominal = String(symbol.usr.dropFirst(2))
    } else if let typeUSR = symbol.typeUSR, typeUSR.hasPrefix("$s"), typeUSR.hasSuffix("mD") {
      // `@objc enum` has a `c:@E@...` USR but still has a Swift mangled `typeUSR` (`$s<mangled>mD`).
      var inner = String(typeUSR.dropFirst(2).dropLast(2))
      if let yIdx = inner.firstIndex(of: "y"), inner.hasSuffix("G") {
        inner = String(inner[..<yIdx])
      }
      mangledNominal = inner.isEmpty ? nil : inner
    } else {
      mangledNominal = nil
    }
    types[symbol.usr] = NominalDeclaration(id: symbol.usr, mangledNominal: mangledNominal, name: symbol.name, canonicalName: canonical, kind: kind,
      syntax: syntax, session: session, parent: parent, generic: generic, genericParameters: genericParameters,
      equatableGenerics: equatableGenerics, hashableGenerics: hashableGenerics, members: members, inheritance: inherited)
    canonicalIdentities[canonical, default: []].insert(symbol.usr)
    ownerCanonicalNames[symbol.usr] = canonical
    for member in members { try collect(member.decl, session: session, parent: symbol.usr, genericParent: generic, externalParentModule: externalParentModule) }
  }

  private func unsupported(_ syntax: DeclSyntax, name: TokenSyntax, members: MemberBlockItemListSyntax,
    generic: Bool, session: CompilerSession) throws {
    let symbol = try session.symbol(at: name.positionAfterSkippingLeadingTrivia.utf8Offset)
    unsupportedOwners[symbol.usr] = "class-, actor-, and protocol-owned verification requires a separate model"
    if !generic { nonGenericUnsupportedOwners.insert(symbol.usr) }
    if let module = symbol.moduleName, let base = Self.metatypeBaseSpelling(symbol.type) {
      let canonical = (base.hasPrefix("Foundation.") || base.hasPrefix("Swift.") || base.hasPrefix(module + "."))
        ? base : (module + "." + base)
      ownerCanonicalNames[symbol.usr] = canonical
    }
    for member in members { try collect(member.decl, session: session, parent: symbol.usr, genericParent: generic) }
  }

  private static func metatypeBaseSpelling(_ compilerType: String, stripGenerics: Bool = true) -> String? {
    let parsed = Parser.parse(source: "typealias __Meta = \(compilerType)")
    guard let alias = parsed.statements.first?.item.as(TypeAliasDeclSyntax.self),
          let metatype = alias.initializer.value.as(MetatypeTypeSyntax.self) else { return nil }
    var base = metatype.baseType.trimmedDescription
    if stripGenerics, let angle = base.firstIndex(of: "<") { base = String(base[..<angle]) }
    return base
  }

  private func recordTypeAlias(_ canonical: String, target: String, module: String) {
    if ambiguousTypeAliases.contains(canonical) { return }
    if let existing = typeAliases[canonical] {
      if existing.target != target || existing.module != module {
        typeAliases.removeValue(forKey: canonical)
        ambiguousTypeAliases.insert(canonical)
      }
      return
    }
    typeAliases[canonical] = (target, module)
  }

  private func registerTypeAlias(_ alias: TypeAliasDeclSyntax, parent: String?, session: CompilerSession,
    externalParentModule: String?) {
    guard let symbol = try? session.symbol(at: alias.name.positionAfterSkippingLeadingTrivia.utf8Offset),
          let module = symbol.moduleName else { return }
    let ownerModule = externalParentModule ?? module
    let aliasCanonical: String
    if let parent, let parentCanonical = ownerCanonicalNames[parent] {
      aliasCanonical = "\(parentCanonical).\(alias.name.text)"
    } else if parent == nil {
      aliasCanonical = "\(ownerModule).\(alias.name.text)"
    } else {
      return
    }
    if let targetQualified = qualifyTypeSyntax(alias.initializer.value, session: session, fallbackModule: ownerModule),
       targetQualified != aliasCanonical {
      recordTypeAlias(aliasCanonical, target: targetQualified, module: ownerModule)
      return
    }
    if let resolvedBase = Self.metatypeBaseSpelling(symbol.type, stripGenerics: false) {
      let needsModule = !resolvedBase.hasPrefix("Swift.") && !resolvedBase.hasPrefix("Foundation.")
        && !resolvedBase.hasPrefix(ownerModule + ".") && !resolvedBase.hasPrefix("(")
        && !resolvedBase.hasPrefix("[")
      let qualified = needsModule ? (ownerModule + "." + resolvedBase) : resolvedBase
      if qualified != aliasCanonical && resolvedBase != alias.name.text {
        recordTypeAlias(aliasCanonical, target: qualified, module: ownerModule)
        return
      }
    }
  }

  private func qualifyTypeSyntax(_ syntax: TypeSyntax, session: CompilerSession, fallbackModule: String) -> String? {
    if let dict = syntax.as(DictionaryTypeSyntax.self) {
      guard let k = qualifyTypeSyntax(dict.key, session: session, fallbackModule: fallbackModule),
            let v = qualifyTypeSyntax(dict.value, session: session, fallbackModule: fallbackModule) else { return nil }
      return "[\(k): \(v)]"
    }
    if let arr = syntax.as(ArrayTypeSyntax.self) {
      guard let e = qualifyTypeSyntax(arr.element, session: session, fallbackModule: fallbackModule) else { return nil }
      return "[\(e)]"
    }
    if let opt = syntax.as(OptionalTypeSyntax.self) {
      guard let w = qualifyTypeSyntax(opt.wrappedType, session: session, fallbackModule: fallbackModule) else { return nil }
      return "(\(w))?"
    }
    if let tuple = syntax.as(TupleTypeSyntax.self) {
      var parts: [String] = []
      for el in tuple.elements {
        guard let q = qualifyTypeSyntax(el.type, session: session, fallbackModule: fallbackModule) else { return nil }
        parts.append(q)
      }
      return "(\(parts.joined(separator: ", ")))"
    }
    let leafToken: TokenSyntax?
    let genericClause: GenericArgumentClauseSyntax?
    if let member = syntax.as(MemberTypeSyntax.self) {
      leafToken = member.name
      genericClause = member.genericArgumentClause
    } else if let ident = syntax.as(IdentifierTypeSyntax.self) {
      leafToken = ident.name
      genericClause = ident.genericArgumentClause
    } else {
      leafToken = nil
      genericClause = nil
    }
    guard let leafToken,
          let targetSym = try? session.symbol(at: leafToken.positionAfterSkippingLeadingTrivia.utf8Offset),
          let targetModule = targetSym.moduleName,
          let targetBase = Self.metatypeBaseSpelling(targetSym.type, stripGenerics: genericClause != nil) else {
      return nil
    }
    let builtinPrimitives: Set<String> = [
      "Int", "UInt8", "UInt16", "UInt32", "UInt64", "Int32", "Int64", "UInt",
      "Bool", "String", "Substring", "Character", "Void", "Data", "UUID",
      "Array", "ArraySlice", "Set", "Dictionary", "Optional", "Result", "Range", "ClosedRange",
    ]
    let baseQualified: String
    if targetBase.hasPrefix("Swift.") || targetBase.hasPrefix("Foundation.")
      || targetBase.hasPrefix(targetModule + ".") || targetBase.hasPrefix("(")
      || targetBase.hasPrefix("[") || builtinPrimitives.contains(targetBase) {
      baseQualified = targetBase
    } else {
      baseQualified = targetModule + "." + targetBase
    }
    guard let genericClause else { return baseQualified }
    var args: [String] = []
    for arg in genericClause.arguments {
      guard let t = arg.argument.as(TypeSyntax.self),
            let q = qualifyTypeSyntax(t, session: session, fallbackModule: fallbackModule) else { return nil }
      args.append(q)
    }
    return "\(baseQualified)<\(args.joined(separator: ", "))>"
  }

  private func register(_ syntax: DeclSyntax, token: TokenSyntax, modifiers: DeclModifierListSyntax,
    owner: String, session: CompilerSession) throws {
    // Unrelated declarations are catalogued lazily: a selected unsupported member
    // will fail when its compiler binding is requested, not hide behind a fallback.
    guard let symbol = try? session.symbol(at: token.positionAfterSkippingLeadingTrivia.utf8Offset) else { return }
    members[symbol.usr] = NominalMember(id: symbol.usr, name: symbol.name, owner: owner, syntax: syntax,
      session: session, isStatic: modifiers.contains(where: { $0.name.text == "static" || $0.name.text == "class" }))
    owners[symbol.usr] = owner
  }
}


// Declaration-boundary evidence, checked per modeled nominal rather than
// poisoning the whole module over unrelated UI/app attributes.
private let benignNominalAttributes: Set<String> = [
  "frozen", "usableFromInline", "inlinable", "discardableResult", "Sendable", "available", "MainActor", "objc", "_spi",
]

private let benignStoredPropertyAttributes: Set<String> = [
  "usableFromInline", "available", "objc", "_spi",
]

final class NominalBoundaryVisitor: SyntaxVisitor {
  var reason: String?
  var shapeReason: String?
  init() { super.init(viewMode: .sourceAccurate) }
  override func visit(_ node: CodeBlockSyntax) -> SyntaxVisitorContinueKind {
    // Executable statement blocks inside methods/initializers/accessors cannot
    // alter stored nominal shape or synthesize protocol witnesses.
    return .skipChildren
  }
  override func visit(_ node: FunctionParameterClauseSyntax) -> SyntaxVisitorContinueKind {
    // Parameter attributes (e.g. @resultBuilder) on unverified methods/initializers
    // cannot alter stored nominal shape or synthesize protocol witnesses.
    return .skipChildren
  }
  override func visit(_ node: AttributeSyntax) -> SyntaxVisitorContinueKind {
    let name = node.attributeName.trimmedDescription
    if !benignNominalAttributes.contains(name) {
      reason = "attribute syntax '@\(name)' may alter stored shape or provide a custom witness"
      shapeReason = reason
    }
    return .skipChildren
  }
  override func visit(_ node: MacroExpansionDeclSyntax) -> SyntaxVisitorContinueKind {
    reason = "declaration macro expansion is not part of the stored-shape model"
    shapeReason = reason
    return .skipChildren
  }
  override func visit(_ node: IfConfigDeclSyntax) -> SyntaxVisitorContinueKind {
    // Allow #if/#elseif/#else blocks when every branch contains only computed
    // or static properties (excluding hashValue) and non-witness methods,
    // since none of those can alter stored shape or Equatable/Hashable synthesis.
    let allSafe = node.clauses.allSatisfy { clause in
      guard case .decls(let members) = clause.elements else { return false }
      return members.allSatisfy { member in
        if let varDecl = member.decl.as(VariableDeclSyntax.self) {
          let isStatic = varDecl.modifiers.contains { $0.name.text == "static" || $0.name.text == "class" }
          let isComputed = varDecl.bindings.allSatisfy { binding in
            guard let block = binding.accessorBlock else { return false }
            switch block.accessors {
            case .getter: return true
            case .accessors(let list):
              return list.allSatisfy { $0.accessorSpecifier.text == "get" || $0.accessorSpecifier.text == "set" }
            @unknown default: return false
            }
          }
          let isHashValue = varDecl.bindings.contains {
            $0.pattern.as(IdentifierPatternSyntax.self)?.identifier.text == "hashValue"
          }
          return (isStatic || isComputed) && !isHashValue
        }
        if let fn = member.decl.as(FunctionDeclSyntax.self) {
          let name = fn.name.text
          return name != "==" && name != "!=" && name != "hash"
        }
        return false
      }
    }
    if !allSafe {
      reason = "conditional declarations prevent a complete stored-shape witness check"
      shapeReason = reason
    }
    return .skipChildren
  }
}


func nominalShape(_ declaration: NominalDeclaration, catalog: NominalCatalog) throws -> NominalShape {
  let localBoundary = NominalBoundaryVisitor()
  localBoundary.walk(declaration.syntax)
  for (ext, _) in catalog.extensions[declaration.id] ?? [] { localBoundary.walk(ext) }
  if let reason = localBoundary.shapeReason { throw TranslationError("Cannot model \(declaration.name): \(reason)") }
  if declaration.generic && declaration.genericParameters.isEmpty {
    throw TranslationError("Nested types inside generic nominal declarations are unsupported: \(declaration.name)")
  }
  if let reason = catalog.unsupportedOwners[declaration.id] { throw TranslationError(reason) }
  let session = declaration.session
  var fields: [NominalField] = []
  var cases: [NominalCase] = []
  var primaryInitializer = false
  var witnessReason = localBoundary.reason
  var protocolWitnessReason: String? = nil
  var inherited = Set<String>()
  var markers = Set<String>()
  var hasRawRepresentable = false
  var rawType: TypeSyntax?
  let inheritance = [(declaration.inheritance, session)]
    + (catalog.extensions[declaration.id] ?? []).map { ($0.0.inheritanceClause, $0.1) }
  for (clause, ownerSession) in inheritance {
    for item in clause?.inheritedTypes ?? [] {
      let token = nominalReferenceToken(item.type)
      guard let token else { throw TranslationError("Unsupported nominal conformance composition") }
      let symbol = try ownerSession.symbol(at: token.positionAfterSkippingLeadingTrivia.utf8Offset)
      inherited.insert(symbol.usr)
      if symbol.moduleName == "Swift", [
        "Equatable", "Hashable", "Comparable", "Sendable", "Codable", "Encodable", "Decodable",
        "CaseIterable", "Error", "Identifiable", "CustomStringConvertible",
        "CustomDebugStringConvertible", "LosslessStringConvertible", "ExpressibleByIntegerLiteral",
        "CustomPlaygroundDisplayConvertible",
      ].contains(symbol.name) {
        markers.insert(symbol.name)
      } else if symbol.moduleName == "Swift", symbol.name == "RawRepresentable" {
        hasRawRepresentable = true
      } else if declaration.kind == .enumeration, !symbol.kind.hasSuffix(".protocol") {
        guard rawType == nil else { throw TranslationError("Multiple enum raw types") }
        rawType = item.type
      } else {
        protocolWitnessReason = "conformance '\(symbol.name)' can supply a nonstructural equality or hash witness"
      }
    }
  }
  for item in declaration.members {
    if let property = item.decl.as(VariableDeclSyntax.self) {
      if property.modifiers.contains(where: { $0.name.text == "static" || $0.name.text == "class" }) { continue }
      let isStoredProperty = property.bindings.contains { binding in
        guard let accessors = binding.accessorBlock else { return true }
        if case .accessors(let list) = accessors.accessors {
          return list.contains(where: { ["willSet", "didSet"].contains($0.accessorSpecifier.text) })
        }
        return false
      }
      let allowedAttrs = isStoredProperty ? benignStoredPropertyAttributes : benignNominalAttributes
      let hasUnsupportedAttr = property.attributes.contains { element in
        guard case .attribute(let attr) = element else { return true }
        return !allowedAttrs.contains(attr.attributeName.trimmedDescription)
      }
      guard !hasUnsupportedAttr, !property.modifiers.contains(where: { $0.name.text == "lazy" }) else {
        throw TranslationError("Stored-property wrappers and lazy storage are unsupported")
      }
      for binding in property.bindings {
        if let accessors = binding.accessorBlock {
          if case .accessors(let list) = accessors.accessors,
            list.contains(where: { ["willSet", "didSet"].contains($0.accessorSpecifier.text) }) {
            throw TranslationError("Stored-property observers are unsupported")
          }
          continue
        }
        guard let pattern = binding.pattern.as(IdentifierPatternSyntax.self) else {
          throw TranslationError("Stored properties require simple identifier patterns")
        }
        let token = pattern.identifier
        let offset = token.positionAfterSkippingLeadingTrivia.utf8Offset
        let symbol = try session.symbol(at: offset)
        guard let type = session.type(at: offset, length: token.trimmedLength.utf8Length) else {
          throw TranslationError("Stored property has no exact compiler type: \(token.text)")
        }
        fields.append(NominalField(id: symbol.usr, name: symbol.name, type: binding.typeAnnotation?.type,
          compilerType: type, initializer: binding.initializer?.value, isMutable: property.bindingSpecifier.text == "var"))
      }
    } else if let values = item.decl.as(EnumCaseDeclSyntax.self) {
      guard values.attributes.isEmpty else {
        throw TranslationError("Attributed enum cases are unsupported")
      }
      for element in values.elements {
        let symbol = try session.symbol(at: element.name.positionAfterSkippingLeadingTrivia.utf8Offset)
        let payloads = try (element.parameterClause?.parameters ?? []).map { parameter -> NominalPayload in
          guard parameter.defaultValue == nil, parameter.modifiers.isEmpty else {
            throw TranslationError("Defaulted and ownership-qualified enum payloads are unsupported")
          }
          let label = parameter.firstName?.identifier?.name
          // SourceKit reports an unnamed payload as a zero-length variable at
          // its type's start. Named payloads have the label's exact source span.
          let name = parameter.secondName ?? parameter.firstName
          let offset = name?.positionAfterSkippingLeadingTrivia.utf8Offset
            ?? parameter.type.positionAfterSkippingLeadingTrivia.utf8Offset
          guard let type = session.type(at: offset, length: name?.trimmedLength.utf8Length ?? 0) else {
            throw TranslationError("Enum payload has no exact compiler type")
          }
          return NominalPayload(label: label == "_" ? nil : label, type: parameter.type, compilerType: type)
        }
        cases.append(NominalCase(id: symbol.usr, name: try swiftIdentifier(element.name), payloads: payloads,
          rawValue: element.rawValue?.value))
      }
    } else if item.decl.is(InitializerDeclSyntax.self) { primaryInitializer = true }
  }
  let allMembers = declaration.members.map(\.decl)
    + (catalog.extensions[declaration.id] ?? []).flatMap { $0.0.memberBlock.members.map(\.decl) }
  for member in allMembers {
    if let function = member.as(FunctionDeclSyntax.self),
      function.name.text == "==" || function.name.identifier?.name == "hash" {
      witnessReason = "a declared equality or hash witness prevents structural synthesis evidence"
    }
    if let property = member.as(VariableDeclSyntax.self), property.bindings.contains(where: {
      $0.pattern.as(IdentifierPatternSyntax.self)?.identifier.identifier?.name == "hashValue"
    }) { witnessReason = "a declared hashValue may replace synthesized hashing" }
  }
  if hasRawRepresentable {
    let singleRawValueStruct = declaration.kind == .structure && fields.count == 1 && fields[0].name == "rawValue"
    if !singleRawValueStruct && declaration.kind != .enumeration {
      witnessReason = "conformance 'RawRepresentable' can supply a nonstructural equality or hash witness"
    }
  }
  let simpleEnum = declaration.kind == .enumeration && cases.allSatisfy { $0.payloads.isEmpty }
  let equality = witnessReason ?? (markers.contains("Equatable") || markers.contains("Hashable") || markers.contains("Comparable") || simpleEnum || protocolWitnessReason != nil
    ? nil : "the nominal has no synthesized Equatable conformance")
  let hashing = witnessReason ?? (markers.contains("Hashable") || simpleEnum || protocolWitnessReason != nil
    ? nil : "the nominal has no synthesized Hashable conformance")
  return NominalShape(declaration: declaration, fields: fields, cases: cases, inheritedIdentities: inherited,
    rawType: rawType, hasPrimaryInitializer: primaryInitializer, equalityReason: equality, hashabilityReason: hashing,
    protocolWitnessReason: protocolWitnessReason)
}

func nominalReferenceToken(_ syntax: TypeSyntax) -> TokenSyntax? {
  syntax.as(IdentifierTypeSyntax.self)?.name ?? syntax.as(MemberTypeSyntax.self)?.name
}

extension NominalCatalog {
  func construction(at offset: Int, session: CompilerSession, argumentCount: Int,
    resultTypeID: String? = nil) throws -> NominalConstruction {
    let reference = try session.symbol(at: offset)
    let candidates = ([reference] + reference.secondarySymbols).filter { $0.kind.hasSuffix(".function.constructor") }
    guard candidates.count == 1, let initializer = candidates.first else {
      throw TranslationError("Construction requires the compiler-selected initializer identity")
    }
    let boundTypeID = owners[initializer.usr] ?? (types[reference.usr] == nil ? nil : reference.usr)
    if let boundTypeID, let resultTypeID, boundTypeID != resultTypeID {
      throw TranslationError("Constructor owner differs from compiler result type")
    }
    // For `.init(...)`, SourceKit returns the constructor, not a type reference.
    // Its owner is the call's compiler-resolved result type, never a name guess.
    guard let typeID = boundTypeID ?? resultTypeID else {
      throw TranslationError("Selected initializer has no local nominal owner")
    }
    let shape = try shape(for: typeID)
    guard shape.declaration.kind == .structure else {
      throw TranslationError("Enum construction requires a bound case or raw-value operation")
    }
    guard shape.fields.count == argumentCount else {
      throw TranslationError("A structural initializer must explicitly supply every stored field")
    }
    guard shape.fields.allSatisfy({ $0.initializer == nil }) else {
      throw TranslationError("Stored default initializers need explicit evaluation semantics before structural construction")
    }
    if initializer.isSynthesized {
      return NominalConstruction(typeID: typeID, initializerID: initializer.usr, argumentFieldIDs: shape.fields.map(\.id))
    }
    guard let member = members[initializer.usr], let syntax = member.syntax.as(InitializerDeclSyntax.self) else {
      throw TranslationError("Selected initializer is neither compiler-synthesized nor a local source declaration")
    }
    let argumentFieldIDs = try memberwiseFields(syntax, session: member.session, fields: shape.fields)
    return NominalConstruction(typeID: typeID, initializerID: initializer.usr, argumentFieldIDs: argumentFieldIDs)
  }
}

private func memberwiseFields(_ syntax: InitializerDeclSyntax, session: CompilerSession,
  fields: [NominalField]) throws -> [String] {
  guard syntax.attributes.isEmpty, syntax.optionalMark == nil, syntax.genericParameterClause == nil,
    syntax.genericWhereClause == nil, syntax.signature.effectSpecifiers == nil,
    let body = syntax.body, body.statements.count == fields.count,
    syntax.signature.parameterClause.parameters.count == fields.count else {
    throw TranslationError("An authored initializer must be an unconditional, total memberwise assignment")
  }
  var parameters: [CompilerSymbol] = []
  for parameter in syntax.signature.parameterClause.parameters {
    guard parameter.attributes.isEmpty, parameter.modifiers.isEmpty, parameter.defaultValue == nil,
      parameter.ellipsis == nil else {
      throw TranslationError("Structural initializer parameters cannot have defaults or ownership modifiers")
    }
    let name = parameter.secondName ?? parameter.firstName
    parameters.append(try session.symbol(at: name.positionAfterSkippingLeadingTrivia.utf8Offset))
  }
  let fieldByID = Dictionary(uniqueKeysWithValues: fields.map { ($0.id, $0) })
  let parameterByID = Dictionary(uniqueKeysWithValues: parameters.map { ($0.usr, $0) })
  var assigned = Set<String>()
  var parameterFields: [String: String] = [:]
  for statement in body.statements {
    guard let expression = statement.item.as(ExprSyntax.self) ?? statement.item.as(ExpressionStmtSyntax.self)?.expression,
      let assignment = expression.as(InfixOperatorExprSyntax.self), assignment.operator.is(AssignmentExprSyntax.self),
      let member = assignment.leftOperand.as(MemberAccessExprSyntax.self),
      let base = member.base?.as(DeclReferenceExprSyntax.self), base.baseName.text == "self",
      let value = assignment.rightOperand.as(DeclReferenceExprSyntax.self) else {
      throw TranslationError("Authored structural initializers may only assign self.field = parameter")
    }
    let fieldSymbol = try session.symbol(at: member.declName.baseName.positionAfterSkippingLeadingTrivia.utf8Offset)
    let parameterSymbol = try session.symbol(at: value.baseName.positionAfterSkippingLeadingTrivia.utf8Offset)
    guard let field = fieldByID[fieldSymbol.usr], let parameter = parameterByID[parameterSymbol.usr],
      field.compilerType == parameter.type, assigned.insert(field.id).inserted,
      parameterFields.updateValue(field.id, forKey: parameter.usr) == nil else {
      throw TranslationError("Initializer assignments must preserve each compiler-bound field and parameter exactly once")
    }
  }
  return try parameters.map {
    guard let field = parameterFields[$0.usr] else { throw TranslationError("Initializer omitted a stored field") }
    return field
  }
}
