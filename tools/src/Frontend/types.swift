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
  if generics.isEmpty && nominals.activeSameTypeSubst.isEmpty,
    let cached = nominals.cachedVerificationType(for: spelling) {
    return cached
  }
  let tree = Parser.parse(source: "typealias __LemmaType = \(spelling)")
  guard !tree.hasError, tree.statements.count == 1,
    let declaration = tree.statements.first?.item.as(TypeAliasDeclSyntax.self) else {
    throw TranslationError("Unsupported compiler type: \(spelling)")
  }
  let subst = nominals.activeSameTypeSubst
  let mapped = try mapType(declaration.initializer.value, generics: generics.union(subst.keys), nominals: nominals)
  let result = subst.isEmpty ? mapped : mapped.substituting(subst)
  if generics.isEmpty && subst.isEmpty {
    nominals.cacheVerificationType(result, for: spelling)
  }
  return result
}

private func mapType(_ syntax: TypeSyntax, generics: Set<String>, nominals: NominalModels,
  visitedAliases: Set<String> = [], aliasModule: String? = nil) throws -> VerificationType {
  if let attributed = syntax.as(AttributedTypeSyntax.self) {
    return try mapType(attributed.baseType, generics: generics, nominals: nominals, visitedAliases: visitedAliases, aliasModule: aliasModule)
  }
  if let someOrAny = syntax.as(SomeOrAnyTypeSyntax.self),
    someOrAny.someOrAnySpecifier.text == "any",
    ["Error", "Swift.Error"].contains(someOrAny.constraint.trimmedDescription) {
    return .anyError
  }
  if let tuple = syntax.as(TupleTypeSyntax.self) {
    if tuple.elements.isEmpty { return .void }
    if tuple.elements.count == 1, let only = tuple.elements.first {
      return try mapType(only.type, generics: generics, nominals: nominals, visitedAliases: visitedAliases, aliasModule: aliasModule)
    }
    return .tuple(try tuple.elements.map { try mapType($0.type, generics: generics, nominals: nominals, visitedAliases: visitedAliases, aliasModule: aliasModule) })
  }
  if let resolved = try resolveNominalOrAliasType(syntax, generics: generics, nominals: nominals,
    visitedAliases: visitedAliases, aliasModule: aliasModule) {
    return resolved
  }
  if let associated = mapAssociatedMemberType(syntax, generics: generics, nominals: nominals) {
    return associated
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
    member.name.identifier?.name == "Index",
    ["String", "Swift.String", "Substring", "Swift.Substring"].contains(member.baseType.trimmedDescription) {
    return .textIndex
  }
  let (name, arguments, qualified) = try extractStdlibTypeName(syntax)
  if !qualified, generics.contains(name) {
    guard arguments == nil else { throw TranslationError("Generic parameters cannot have type arguments") }
    return .parameter(name)
  }
  if let arguments, let stdlibGeneric = try mapStdlibGenericType(name: name, arguments: arguments,
    generics: generics, nominals: nominals) {
    return stdlibGeneric
  }
  guard arguments == nil else { throw TranslationError("Generic nominal types are not supported") }
  return try mapPrimitiveType(name: name)
}

private func resolveNominalOrAliasType(_ syntax: TypeSyntax, generics: Set<String>, nominals: NominalModels,
  visitedAliases: Set<String>, aliasModule: String?) throws -> VerificationType? {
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
  let genericPair: (baseSpelling: String, args: GenericArgumentClauseSyntax)?
  if let member = syntax.as(MemberTypeSyntax.self), let args = member.genericArgumentClause {
    genericPair = (member.with(\.genericArgumentClause, nil).trimmedDescription, args)
  } else if let ident = syntax.as(IdentifierTypeSyntax.self), let args = ident.genericArgumentClause {
    genericPair = (ident.with(\.genericArgumentClause, nil).trimmedDescription, args)
  } else {
    genericPair = nil
  }
  if let (baseSpelling, args) = genericPair {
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
  return nil
}

private func mapAssociatedMemberType(_ syntax: TypeSyntax, generics: Set<String>,
  nominals: NominalModels) -> VerificationType? {
  guard let member = syntax.as(MemberTypeSyntax.self), member.genericArgumentClause == nil,
    let memberName = member.name.identifier?.name,
    ["SubSequence", "Index", "Element", "Bound"].contains(memberName),
    let base = try? mapType(member.baseType, generics: generics, nominals: nominals) else {
    return nil
  }
  switch memberName {
  case "Index":
    if base.isSequenceOrSlice || base == .data { return .int }
    if case .range(let elem) = base { return elem }
  case "Bound":
    if case .range(let elem) = base { return elem }
    if case .closedRange(let elem) = base { return elem }
  case "Element":
    if base == .data { return .uint8 }
    if base == .text { return .character }
    if case .sequence(let elem) = base { return elem }
    if case .arraySlice(let elem) = base { return elem }
    if case .set(let elem) = base { return elem }
    if case .range(let elem) = base { return elem }
    if case .closedRange(let elem) = base { return elem }
  case "SubSequence":
    if base == .data { return .data }
    if base == .text { return .text }
    if case .sequence(let elem) = base { return .arraySlice(elem) }
    if case .arraySlice(let elem) = base { return .arraySlice(elem) }
  default: break
  }
  return nil
}

private func extractStdlibTypeName(_ syntax: TypeSyntax) throws -> (name: String, arguments: GenericArgumentClauseSyntax?, qualified: Bool) {
  if let identifier = syntax.as(IdentifierTypeSyntax.self) {
    return (try swiftIdentifier(identifier.name), identifier.genericArgumentClause, false)
  }
  if let member = syntax.as(MemberTypeSyntax.self),
    let module = member.baseType.as(IdentifierTypeSyntax.self),
    module.genericArgumentClause == nil,
    ["Swift", "Foundation"].contains(module.name.identifier?.name ?? "") {
    return (try swiftIdentifier(member.name), member.genericArgumentClause, true)
  }
  throw TranslationError("No verification model for type '\(syntax.trimmedDescription)'")
}

private func mapStdlibGenericType(name: String, arguments: GenericArgumentClauseSyntax,
  generics: Set<String>, nominals: NominalModels) throws -> VerificationType? {
  if ["Array", "ArraySlice", "Optional", "Set", "Range", "ClosedRange"].contains(name), arguments.arguments.count == 1 {
    guard let element = arguments.arguments.first?.argument.as(TypeSyntax.self) else {
      throw TranslationError("\(name) requires a type argument")
    }
    let value = try mapType(element, generics: generics, nominals: nominals)
    switch name {
    case "Array": return .sequence(value)
    case "ArraySlice": return .arraySlice(value)
    case "Set":
      try validateHashableKeyType(value, context: "Set element", generics: generics, nominals: nominals)
      return .set(value)
    case "Range": return .range(value)
    case "ClosedRange": return .closedRange(value)
    default: return .optional(value)
    }
  }
  if name == "Dictionary", arguments.arguments.count == 2 {
    let args = Array(arguments.arguments)
    guard let k = args[0].argument.as(TypeSyntax.self), let v = args[1].argument.as(TypeSyntax.self) else {
      throw TranslationError("Dictionary requires key and value type arguments")
    }
    let keyType = try mapType(k, generics: generics, nominals: nominals)
    try validateHashableKeyType(keyType, context: "Dictionary key", generics: generics, nominals: nominals)
    return .dictionary(key: keyType, value: try mapType(v, generics: generics, nominals: nominals))
  }
  if name == "Result", arguments.arguments.count == 2 {
    let args = Array(arguments.arguments)
    guard let s = args[0].argument.as(TypeSyntax.self), let f = args[1].argument.as(TypeSyntax.self) else {
      throw TranslationError("Result requires success and failure type arguments")
    }
    return .result(
      success: try mapType(s, generics: generics, nominals: nominals),
      failure: try mapType(f, generics: generics, nominals: nominals))
  }
  return nil
}

private func mapPrimitiveType(name: String) throws -> VerificationType {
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
  private var pendingKeyValidation: [VerificationDatatype] = []
  private(set) var declarations: [VerificationDatatype] = []
  private(set) var opaqueDeclarations: [VerificationOpaqueType] = []
  private(set) var opaqueTypesByID: [String: VerificationOpaqueType] = [:]
  private(set) var opaqueCanonicalSpellings: [String: String] = [:]
  private var opaqueTypesBySpelling: [String: VerificationOpaqueType] = [:]
  private var ambiguousOpaqueSpellings = Set<String>()
  private(set) var names: [String: String] = [:]
  private var verificationTypeCache: [String: VerificationType] = [:]
  var activeSameTypeSubst: [String: VerificationType] = [:]

  func cachedVerificationType(for spelling: String) -> VerificationType? {
    verificationTypeCache[spelling]
  }

  func cacheVerificationType(_ type: VerificationType, for spelling: String) {
    verificationTypeCache[spelling] = type
  }
  private let witnessLoader: (() throws -> WitnessTableEvidence)?
  private var cachedWitnessEvidence: Result<WitnessTableEvidence, Error>?

  private func witnessEvidence() -> WitnessTableEvidence? {
    if let cached = cachedWitnessEvidence { return try? cached.get() }
    guard let witnessLoader else { return nil }
    do {
      let evidence = try witnessLoader()
      cachedWitnessEvidence = .success(evidence)
      return evidence
    } catch {
      cachedWitnessEvidence = .failure(error)
      return nil
    }
  }

  /// Exact Swift ABI-mangled stdlib / Foundation symbols permitted inside compiler-synthesized
  /// `__derived_struct_equals` and `__derived_enum_equals` bodies.
  /// Never use prefix/substring matching here: an extension on a stdlib type in a user module
  /// named e.g. `hashValue` mangles as `$sSa9hashValue...`, colliding with member prefixes.
  private static let vettedStdlibEqualsRefs: Set<String> = [
    // Integer, Bool, Text, Character, Unicode.Scalar, UUID equality
    "$sSi2eeoiySbSi_SitFZ",                               // Swift.Int.==
    "$ss4Int8V2eeoiySbAB_ABtFZ",                          // Swift.Int8.==
    "$ss5Int16V2eeoiySbAB_ABtFZ",                         // Swift.Int16.==
    "$ss5Int32V2eeoiySbAB_ABtFZ",                         // Swift.Int32.==
    "$ss5Int64V2eeoiySbAB_ABtFZ",                         // Swift.Int64.==
    "$sSu2eeoiySbSu_SutFZ",                               // Swift.UInt.==
    "$ss5UInt8V2eeoiySbAB_ABtFZ",                         // Swift.UInt8.==
    "$ss6UInt16V2eeoiySbAB_ABtFZ",                        // Swift.UInt16.==
    "$ss6UInt32V2eeoiySbAB_ABtFZ",                        // Swift.UInt32.==
    "$ss6UInt64V2eeoiySbAB_ABtFZ",                        // Swift.UInt64.==
    "$sSb2eeoiyS2b_SbtFZ",                                // Swift.Bool.==
    "$sSS2eeoiySbSS_SStFZ",                               // Swift.String.==
    "$sSJ2eeoiySbSJ_SJtFZ",                               // Swift.Character.==
    "$ss7UnicodeO6ScalarV2eeoiySbAD_ADtFZ",               // Swift.Unicode.Scalar.==
    "$s10Foundation4UUIDV2eeoiySbAC_ACtFZ",               // Foundation.UUID.==
    // Modeled generic stdlib container / range / optional / result / RawRepresentable equality
    "$sSasSQRzlE2eeoiySbSayxG_ABtFZ",                     // Swift.Array.==
    "$ss10ArraySliceVsSQRzlE2eeoiySbAByxG_ADtFZ",         // Swift.ArraySlice.==
    "$ss15ContiguousArrayVsSQRzlE2eeoiySbAByxG_ADtFZ",    // Swift.ContiguousArray.==
    "$sSh2eeoiySbShyxG_ABtFZ",                            // Swift.Set.==
    "$sSDsSQR_rlE2eeoiySbSDyxq_G_ABtFZ",                  // Swift.Dictionary.==
    "$sSqsSQRzlE2eeoiySbxSg_ABtFZ",                       // Swift.Optional.==
    "$sSn2eeoiySbSnyxG_ABtFZ",                            // Swift.Range.==
    "$sSN2eeoiySbSNyxG_ABtFZ",                            // Swift.ClosedRange.==
    "$ss6ResultOsSQRzSQR_rlE2eeoiySbAByxq_G_ADtFZ",       // Swift.Result.==
    "$ss2eeoiySbx_xtSYRzSQ8RawValueRpzlF",                // Swift.== (RawRepresentable)
    // Compiler literal helpers emitted in synthesized equality bodies
    "$sSb22_builtinBooleanLiteralSbBi1__tcfC",            // Swift.Bool.init(_builtinBooleanLiteral:)
    "$sSi22_builtinIntegerLiteralSiBI_tcfC",              // Swift.Int.init(_builtinIntegerLiteral:)
  ]

  /// Exact Swift ABI-mangled stdlib symbols permitted inside compiler-synthesized `hash(into:)` bodies.
  private static let vettedStdlibHashRefs: Set<String> = [
    "$ss6HasherV7combineyyxSHRzlF",                       // Swift.Hasher.combine<H: Hashable>(_:)
    "$ss6HasherV7combine5bytesySW_tF",                    // Swift.Hasher.combine(bytes:)
    "$sSi22_builtinIntegerLiteralSiBI_tcfC",              // Swift.Int.init(_builtinIntegerLiteral:)
    "$sSb22_builtinBooleanLiteralSbBi1__tcfC",            // Swift.Bool.init(_builtinBooleanLiteral:)
  ]

  /// Match an exact member symbol owned directly by `mangledNominal` (`$s<M><memberPrefix>...`)
  /// or by a same-module conditional extension on `mangledNominal` (`$s<M>AA<genericSig>lE<memberPrefix>...`),
  /// without ever scanning into the function's parameter/argument type list.
  private func hasNominalMember(_ sym: String, mangledNominal: String, memberPrefix: String) -> Bool {
    let directPrefix = "$s\(mangledNominal)\(memberPrefix)"
    if sym.hasPrefix(directPrefix) { return true }
    let extPrefix = "$s\(mangledNominal)AA"
    guard sym.hasPrefix(extPrefix) else { return false }
    let rest = sym.dropFirst(extPrefix.count)
    guard let endOfExt = rest.range(of: "lE") else { return false }
    // Generic signature before `lE` cannot contain a function type operator `2eeoiy` or return marker `ySb`.
    let genericSig = rest[..<endOfExt.lowerBound]
    guard !genericSig.contains("2eeoiy"), !genericSig.contains("ySb") else { return false }
    return rest[endOfExt.upperBound...].hasPrefix(memberPrefix)
  }

  /// Match an exact member symbol owned by `mangledNominal` whose un-substituted or word-substituted
  /// member name starts with `memberPrefix` (or `0` for Swift word-substitution) and ends with `suffix`.
  private func hasNominalMemberWithWordSub(_ sym: String, mangledNominal: String,
    memberPrefix: String, suffix: String) -> Bool {
    guard sym.hasSuffix(suffix) else { return false }
    if hasNominalMember(sym, mangledNominal: mangledNominal, memberPrefix: memberPrefix) { return true }
    if hasNominalMember(sym, mangledNominal: mangledNominal, memberPrefix: "0") { return true }
    return false
  }

  private func isAllowedSynthesizedEqualsRef(_ ref: String, evidence: WitnessTableEvidence) -> Bool {
    if Self.vettedStdlibEqualsRefs.contains(ref) { return true }
    // Allow exact synthesized `__derived_*_equals` witnesses belonging to known local nominals
    // (never substring matching, which could match an argument type named `__derived_struct_equals`).
    for (_, decl) in catalog.types {
      guard let otherMangled = decl.mangledNominal else { continue }
      let derivedPrefix = decl.kind == .structure ? "23__derived_struct_equalsySb" : "21__derived_enum_equalsySb"
      if hasNominalMember(ref, mangledNominal: otherMangled, memberPrefix: derivedPrefix),
        evidence.targets(forNominalUSR: "s:" + otherMangled).equalsCallee == ref {
        return true
      }
    }
    // Allow calls to registered `//@ extern opaque(equatable)` equality witnesses.
    for (opaqueID, opaque) in opaqueTypesByID where opaque.capability.supportsEquatable && opaqueID.hasPrefix("s:") {
      let mangled = String(opaqueID.dropFirst(2))
      if ref.hasSuffix("tFZ"), hasNominalMember(ref, mangledNominal: mangled, memberPrefix: "2eeoiy") {
        return true
      }
    }
    return false
  }

  /// Verify via `swiftc -emit-silgen` witness tables + callee body audit + SourceKit `indexsource`
  /// that `shape`'s compiled `Equatable` (and `Hashable` / `RawRepresentable`) witnesses are genuinely
  /// compiler-synthesized or exact Swift stdlib `RawRepresentable` (never a `typealias` extension,
  /// `#if` override, local/imported protocol extension, field-level free `==` hijack, custom
  /// `_rawHashValue(seed:)`, or custom `rawValue` getter).
  private func verifyStructuralWitness(_ shape: NominalShape, forHashable: Bool) -> Bool {
    guard witnessLoader != nil else { return shape.protocolWitnessReason == nil }
    guard let evidence = witnessEvidence() else { return false }
    let typeID = shape.declaration.id
    guard let mangled = shape.declaration.mangledNominal else { return false }
    let explicit = catalog.explicitWitnessDeclarations[typeID] ?? []
    let targets = evidence.targets(forNominalUSR: "s:" + mangled)

    // 1. Verify Equatable.== witness
    if explicit.contains("==(_:_:)")
      || explicit.contains("__derived_struct_equals(_:_:)")
      || explicit.contains("__derived_enum_equals(_:_:)") {
      return false
    }
    guard let eqCallee = targets.equalsCallee else { return false }
    let isRawRepStructural = (shape.declaration.kind == .enumeration && shape.rawType != nil)
      || (shape.declaration.kind == .structure && shape.fields.count == 1 && shape.fields[0].name == "rawValue")
    let derivedPrefix = shape.declaration.kind == .structure ? "23__derived_struct_equalsySb" : "21__derived_enum_equalsySb"
    let eqSynthesized = hasNominalMember(eqCallee, mangledNominal: mangled, memberPrefix: derivedPrefix)
    let eqRawRep = isRawRepStructural && eqCallee == "$ss2eeoiySbx_xtSYRzSQ8RawValueRpzlF"
    guard eqSynthesized || eqRawRep else { return false }

    // 1b. P1 #1: Audit `function_ref` calls inside synthesized `__derived_*_equals` body
    //     so field-level custom free `==(Field, Field)` overloads cannot hijack synthesized equality.
    if eqSynthesized {
      guard let refs = evidence.functionRefs(in: eqCallee) else { return false }
      guard refs.allSatisfy({ isAllowedSynthesizedEqualsRef($0, evidence: evidence) }) else { return false }
    }

    // 1c. P1 #3: When using RawRepresentable equality/hashing, validate the `rawValue` getter witness.
    func verifyRawValueGetter() -> Bool {
      guard let rawValCallee = targets.rawValueGetterCallee else { return false }
      let ownedByNominal = hasNominalMemberWithWordSub(rawValCallee, mangledNominal: mangled,
        memberPrefix: "8rawValue", suffix: "vg")
      guard ownedByNominal else { return false }
      switch shape.declaration.kind {
      case .enumeration:
        // Synthesized enum `rawValue` has no explicit `rawValue` or `getter:rawValue` in source.
        return !explicit.contains("rawValue") && !explicit.contains("getter:rawValue")
      case .structure:
        // Stored `rawValue` property has no explicit getter and zero `function_ref` calls in SILGen.
        guard !explicit.contains("getter:rawValue"),
          let refs = evidence.functionRefs(in: rawValCallee), refs.isEmpty else {
          return false
        }
        return true
      }
    }
    if eqRawRep && !verifyRawValueGetter() { return false }
    guard forHashable else { return true }

    // 2. Verify Hashable.hash(into:), Hashable.hashValue, and Hashable._rawHashValue(seed:) witnesses
    if explicit.contains("hash(into:)")
      || explicit.contains("hashValue")
      || explicit.contains("getter:hashValue")
      || explicit.contains("_rawHashValue(seed:)") {
      return false
    }
    guard let hashCallee = targets.hashIntoCallee,
      let hashValCallee = targets.hashValueCallee,
      let rawHashCallee = targets.rawHashValueCallee else {
      return false
    }
    let hashSynthesized = hasNominalMember(hashCallee, mangledNominal: mangled, memberPrefix: "4hash4intoys6HasherVz_tF")
      && hashCallee.hasSuffix("4hash4intoys6HasherVz_tF")
    let hashRawRep = isRawRepStructural && hashCallee == "$sSYsSHRzSH8RawValueSYRpzrlE4hash4intoys6HasherVz_tF"
    guard hashSynthesized || hashRawRep else { return false }
    if hashRawRep && !verifyRawValueGetter() { return false }

    if hashSynthesized {
      guard let refs = evidence.functionRefs(in: hashCallee),
        refs.allSatisfy({ Self.vettedStdlibHashRefs.contains($0) }) else {
        return false
      }
    }

    let hashValSynthesized = hasNominalMemberWithWordSub(hashValCallee, mangledNominal: mangled,
        memberPrefix: "9hashValue", suffix: "Sivg")
      || hashValCallee == "$sSHsE9hashValueSivg"
    let hashValRawRep = isRawRepStructural && hashValCallee == "$sSYsSHRzSH8RawValueSYRpzrlE04hashB0Sivg"
    guard hashValSynthesized || hashValRawRep else { return false }

    // 2b. P1 #2: Validate `_rawHashValue(seed:)` witness is exact Swift stdlib default.
    let rawHashStdlib = rawHashCallee == "$sSHsE13_rawHashValue4seedS2i_tF"
    let rawHashRawRep = isRawRepStructural && (
      rawHashCallee == "$sSYsSHRzSH8RawValueSYRpzrlE08_rawHashB04seedS2i_tF"
      || rawHashCallee == "$sSYsSHRzSH8RawValueSYRpzrlE13_rawHashValue4seedS2i_tF"
    )
    return rawHashStdlib || rawHashRawRep
  }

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
    verificationTypeCache.removeAll()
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
    var result = Set(opaqueCanonicalSpellings.values)
    for decl in catalog.types.values {
      if let parentID = decl.parent, let parentSpelling = opaqueCanonicalSpellings[parentID] {
        result.insert("\(parentSpelling).\(decl.name)")
      }
    }
    return result
  }

  func withSameTypeSubst<R>(_ subst: [String: VerificationType], body: () throws -> R) rethrows -> R {
    let previous = activeSameTypeSubst
    activeSameTypeSubst = subst
    defer { activeSameTypeSubst = previous }
    return try body()
  }

  init(sessions: [CompilerSession], trees: [SourceFileSyntax?] = [], witnessLoader: (() throws -> WitnessTableEvidence)? = nil) throws {
    catalog = try NominalCatalog(sessions: sessions, trees: trees)
    self.witnessLoader = witnessLoader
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
      for (gp, arg) in zip(decl.genericParameters, arguments) {
        if decl.hashableGenerics.contains(gp) {
          if !arg.containsTypeParameter && !supportsHashability(arg, nominals: self) {
            throw TranslationError("Generic argument for Hashable parameter '\(gp)' of \(decl.name) does not support modeled structural Hashable")
          }
        } else if decl.equatableGenerics.contains(gp) {
          if !arg.containsTypeParameter && !supportsEquality(arg, nominals: self) {
            throw TranslationError("Generic argument for Equatable parameter '\(gp)' of \(decl.name) does not support modeled structural equality")
          }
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

  func isBuilding(_ id: String) -> Bool {
    building.contains(id)
  }

  /// Verify via `swiftc -emit-silgen` witness tables that a `Comparable` nominal's
  /// `<` witness matches `ltUSR` and that its `<=`, `>=`, and `>` witnesses use the
  /// Swift stdlib defaults (without rejecting unrelated overloads such as `>=(Self, Int)`).
  func verifyComparableDefaultWitnesses(for typeID: String, ltUSR: String) -> Bool {
    guard let shape = try? catalog.shape(for: typeID) else { return false }
    guard witnessLoader != nil else {
      let explicit = catalog.explicitWitnessDeclarations[typeID] ?? []
      if explicit.contains("<=(_:_:)") || explicit.contains(">=(_:_:)") || explicit.contains(">(_:_:)") {
        return false
      }
      return shape.protocolWitnessReason == nil
    }
    guard let evidence = witnessEvidence(),
      let mangled = shape.declaration.mangledNominal else { return false }
    let targets = evidence.targets(forNominalUSR: "s:" + mangled)
    guard ltUSR.hasPrefix("s:"),
      targets.lessThanCallee == "$s" + ltUSR.dropFirst(2),
      targets.lessOrEqualCallee == "$sSLsE2leoiySbx_xtFZ",
      targets.greaterOrEqualCallee == "$sSLsE2geoiySbx_xtFZ",
      targets.greaterThanCallee == "$sSLsE1goiySbx_xtFZ" else {
      return false
    }
    return true
  }

  func model(_ id: String) throws -> VerificationDatatype {
    if let model = models[id] { return model }
    let built: VerificationDatatype = try withSameTypeSubst([:]) {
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
      pendingKeyValidation.append(model)
      names[id] = shape.declaration.name
      return model
    }
    // Re-validate Set/Dictionary key hashability across every nominal completed in this
    // cycle once `building` is empty, so recursive nominals reached through outer wrappers
    // cannot skip validation. Roll back cached models on failure.
    if building.isEmpty && !pendingKeyValidation.isEmpty {
      try validatePendingNominalKeys()
    }
    return built
  }

  private func validatePendingNominalKeys() throws {
    while !pendingKeyValidation.isEmpty {
      let batch = pendingKeyValidation
      pendingKeyValidation.removeAll()
      do {
        for dt in batch {
          let hashableParams = catalog.types[dt.id]?.hashableGenerics ?? []
          func revalidateKeys(_ type: VerificationType) throws {
            switch type {
            case .set(let elem):
              try validateHashableKeyType(elem, context: "Set element", generics: hashableParams, nominals: self)
            case .dictionary(let key, _):
              try validateHashableKeyType(key, context: "Dictionary key", generics: hashableParams, nominals: self)
            default: break
            }
            for child in type.children { try revalidateKeys(child) }
          }
          for ctor in dt.constructors {
            for field in ctor.fields { try revalidateKeys(field.type) }
          }
        }
      } catch {
        let failedIDs = Set(batch.map(\.id))
        for failedID in failedIDs { models.removeValue(forKey: failedID) }
        declarations.removeAll { failedIDs.contains($0.id) }
        verificationTypeCache.removeAll()
        throw error
      }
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
      guard isTypeQualifier(baseNoGen), let qualifier else {
        throw TranslationError("Enum cases require a static type qualifier or contextual .case syntax")
      }
      let qualifierSym = try session.symbol(at: qualifier.positionAfterSkippingLeadingTrivia.utf8Offset)
      guard qualifierSym.usr == typeID || qualifierSym.kind.hasSuffix(".typealias") else {
        throw TranslationError("Enum cases require a static type qualifier or contextual .case syntax")
      }
    }
    guard catalog.owners[binding.usr] == typeID,
      let constructor = try substitutedConstructors(for: typeID, arguments: arguments).first(where: { $0.id == binding.usr }) else {
      throw TranslationError("Enum case does not belong to the compiler-resolved subject type")
    }
    return constructor
  }

  func enumCase(usr: String, typeID: String, arguments: [VerificationType] = []) throws -> VerificationConstructor? {
    guard catalog.owners[usr] == typeID,
      let constructor = try substitutedConstructors(for: typeID, arguments: arguments).first(where: { $0.id == usr }) else {
      return nil
    }
    return constructor
  }

  func supportsStructuralEquality(_ typeID: String, arguments: [VerificationType] = [],
    equatableGenerics: Set<String> = [], visiting: Set<String> = []) -> Bool {
    supportsStructuralTrait(typeID, arguments: arguments, traitGenerics: equatableGenerics,
      forHashable: false, visiting: visiting)
  }

  func supportsStructuralHashability(_ typeID: String, arguments: [VerificationType] = [],
    hashableGenerics: Set<String> = [], visiting: Set<String> = []) -> Bool {
    supportsStructuralTrait(typeID, arguments: arguments, traitGenerics: hashableGenerics,
      forHashable: true, visiting: visiting)
  }

  private func supportsStructuralTrait(_ typeID: String, arguments: [VerificationType],
    traitGenerics: Set<String>, forHashable: Bool, visiting: Set<String>) -> Bool {
    let visitKey = arguments.isEmpty ? typeID : "\(typeID)<\(arguments)>"
    if visiting.contains(visitKey) { return true }
    guard let shape = try? catalog.shape(for: typeID),
      (forHashable ? shape.hashabilityReason : shape.equalityReason) == nil,
      verifyStructuralWitness(shape, forHashable: forHashable) else { return false }
    if building.contains(typeID) { return true }
    guard let constructors = try? substitutedConstructors(for: typeID, arguments: arguments) else { return false }
    let nextVisiting = visiting.union([visitKey])
    return constructors.allSatisfy { constructor in
      constructor.fields.allSatisfy {
        forHashable
          ? supportsHashability($0.type, nominals: self, hashableGenerics: traitGenerics, visiting: nextVisiting)
          : supportsEquality($0.type, nominals: self, equatableGenerics: traitGenerics, visiting: nextVisiting)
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
  case .void, .anyError, .data, .textIndex: false
  case .opaque(_, let capability): capability.supportsEquatable
  case .set(let element):
    element == .data || supportsEquality(element, nominals: nominals, equatableGenerics: equatableGenerics, visiting: visiting)
  case .dictionary(let key, let value):
    (key == .data || supportsEquality(key, nominals: nominals, equatableGenerics: equatableGenerics, visiting: visiting))
      && supportsEquality(value, nominals: nominals, equatableGenerics: equatableGenerics, visiting: visiting)
  case .nominal(let id, let args):
    nominals?.supportsStructuralEquality(id, arguments: args, equatableGenerics: equatableGenerics, visiting: visiting) == true
  case .parameter(let name):
    equatableGenerics.contains(name)
  default:
    type.children.allSatisfy { supportsEquality($0, nominals: nominals, equatableGenerics: equatableGenerics, visiting: visiting) }
  }
}

func supportsHashability(_ type: VerificationType, nominals: NominalModels? = nil,
  hashableGenerics: Set<String> = [], visiting: Set<String> = []) -> Bool {
  switch type {
  case .void, .anyError, .data, .textIndex: false
  case .opaque(_, let capability): capability.supportsHashable
  case .parameter(let name): hashableGenerics.contains(name)
  case .nominal(let id, let args):
    nominals?.supportsStructuralHashability(id, arguments: args, hashableGenerics: hashableGenerics, visiting: visiting) == true
  default:
    type.children.allSatisfy { supportsHashability($0, nominals: nominals, hashableGenerics: hashableGenerics, visiting: visiting) }
  }
}

private func containsNonHashableOpaque(_ type: VerificationType, nominals: NominalModels, visiting: Set<String> = []) -> Bool {
  if case .opaque(_, let capability) = type { return !capability.supportsHashable }
  if type.children.contains(where: { containsNonHashableOpaque($0, nominals: nominals, visiting: visiting) }) { return true }
  if case .nominal(let id, let args) = type, !visiting.contains(id), !nominals.isBuilding(id),
    let constructors = try? nominals.substitutedConstructors(for: id, arguments: args) {
    let next = visiting.union([id])
    return constructors.contains { $0.fields.contains { containsNonHashableOpaque($0.type, nominals: nominals, visiting: next) } }
  }
  return false
}

private func validateHashableKeyType(_ type: VerificationType, context: String,
  generics: Set<String>, nominals: NominalModels) throws {
  if containsNonHashableOpaque(type, nominals: nominals) {
    let target = context == "Set element" ? "in Set" : "as Dictionary key"
    throw TranslationError("Opaque type used \(target) must be declared //@ extern opaque(hashable)")
  }
  if type != .data && !supportsHashability(type, nominals: nominals, hashableGenerics: generics) {
    throw TranslationError("\(context) type does not support modeled structural Hashable")
  }
}

extension VerificationType {
  var containsTypeParameter: Bool {
    if case .parameter = self { return true }
    return children.contains(where: \.containsTypeParameter)
  }
}
