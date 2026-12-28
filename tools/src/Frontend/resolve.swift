import Foundation
import SwiftParser
import SwiftSyntax

struct DefaultArgSpec {
  let label: String?
  let defaultExpr: ExprSyntax?
}

struct ExternParamSpec {
  let label: String?
  let isModeled: Bool
  let type: VerificationType?
  let defaultExpr: ExprSyntax?
  let hasSafeOmittedDefault: Bool
  let isAutoclosure: Bool
  let acceptsOptional: Bool
}

struct FunctionSignature {
  let raw: RawFunction?
  let rawProperty: RawComputedProperty?
  var rawInitializer: RawInitializer? = nil
  let id: String
  let sourceName: String
  let generics: [String]
  let equatableGenerics: Set<String>
  var hashableGenerics: Set<String> = []
  let parameters: [VerificationParameter]
  let resultType: VerificationType
  let errorType: VerificationType?
  let ownerTypeID: String?
  let isStatic: Bool
  let isMutating: Bool
  let isComputedProperty: Bool
  var isInitializer: Bool = false
  var isFailableInit: Bool = false
  var isNever: Bool = false
  var externParamSpecs: [ExternParamSpec]? = nil
  var paramDefaults: [DefaultArgSpec] = []
  var declSession: CompilerSession? = nil
  var sameTypeSubst: [String: VerificationType] = [:]
  let receiverID: String?
  let contracts: [(kind: String, text: String)]

  var isExtern: Bool {
    contracts.contains { $0.kind == "extern" }
  }

  var dafnyResultType: VerificationType {
    if let errorType { return .result(success: resultType, failure: errorType) }
    return resultType
  }

  var syntaxNode: SyntaxProtocol {
    if let raw { return raw.syntax }
    if let rawInitializer { return rawInitializer.syntax }
    return rawProperty!.decl
  }
}

struct TranslationResult {
  let functions: [VerificationFunction]
  let datatypes: [VerificationDatatype]
  var opaqueTypes: [VerificationOpaqueType] = []
  let names: [String: String]
}

func registerOpaqueTypes(specifications: SpecificationSource, session: CompilerSession,
  nominals: NominalModels, file: String) throws {
  guard !specifications.opaqueProbes.isEmpty else { return }
  let tree = try parseSwiftSyntax(specifications.source)
  let collector = FunctionSyntaxCollector()
  collector.walk(tree)
  for probe in specifications.opaqueProbes {
    try locating(probe.opaque.syntax, file: file) {
      guard let decl = collector.functions.first(where: { $0.name.text == probe.name }),
        let param = decl.signature.parameterClause.parameters.first else {
        throw TranslationError("Missing compiler probe for opaque type '\(probe.opaque.typeName)'")
      }
      let paramName = param.secondName ?? param.firstName
      let paramSym = try session.symbol(at: paramName.positionAfterSkippingLeadingTrivia.utf8Offset)
      let canonical = paramSym.type.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !canonical.contains("<"), !canonical.contains("->"), !canonical.hasPrefix("(") else {
        throw TranslationError("//@ extern opaque(...) does not support generic or compound type '\(canonical)'")
      }
      let leafToken: TokenSyntax?
      if let ident = param.type.as(IdentifierTypeSyntax.self) {
        leafToken = ident.name
      } else if let member = param.type.as(MemberTypeSyntax.self) {
        leafToken = member.name
      } else {
        leafToken = nil
      }
      guard let leafToken else {
        throw TranslationError("//@ extern opaque(...) requires a named struct, enum, or class type")
      }
      let typeSym = try session.symbol(at: leafToken.positionAfterSkippingLeadingTrivia.utf8Offset)
      guard typeSym.kind.contains(".struct") || typeSym.kind.contains(".enum") || typeSym.kind.contains(".class") else {
        throw TranslationError("//@ extern opaque(...) must target a concrete struct, enum, or class, not '\(probe.opaque.typeName)'")
      }
      let simpleName = typeSym.name.isEmpty
        ? (canonical.split(separator: ".").last.map(String.init) ?? canonical)
        : typeSym.name
      let qualifiedSpelling: String
      if let mod = typeSym.moduleName, !canonical.hasPrefix(mod + "."), !canonical.contains(".") {
        qualifiedSpelling = "\(mod).\(canonical)"
      } else {
        qualifiedSpelling = canonical
      }
      try nominals.registerOpaqueType(
        id: typeSym.usr,
        name: simpleName,
        canonicalSpelling: qualifiedSpelling,
        shortSpelling: canonical,
        capability: probe.opaque.capability
      )
      if simpleName != canonical && simpleName != qualifiedSpelling {
        try nominals.registerOpaqueType(
          id: typeSym.usr,
          name: simpleName,
          canonicalSpelling: qualifiedSpelling,
          shortSpelling: simpleName,
          capability: probe.opaque.capability
        )
      }
    }
  }
}

func opaqueProbeDeclarations(for opaqueTypes: [RawOpaqueType], prefix: String) -> (source: String, probes: [SpecificationSource.OpaqueProbe]) {
  var text = ""
  var probes: [SpecificationSource.OpaqueProbe] = []
  for (index, opaque) in opaqueTypes.enumerated() {
    let probeName = "\(prefix)_opaque_\(index)"
    let body: String
    switch opaque.capability {
    case .opaque:
      body = "_ = x"
    case .equatable:
      body = "func __reqEq<__E: Swift.Equatable>(_: __E) {}; __reqEq(x)"
    case .hashable:
      body = "func __reqHash<__H: Swift.Hashable>(_: __H) {}; __reqHash(x)"
    }
    text += "\nprivate func \(probeName)(_ x: \(opaque.typeName)) { \(body) }\n"
    probes.append(SpecificationSource.OpaqueProbe(opaque: opaque, name: probeName))
  }
  return (text, probes)
}

private func externErrorInitProbeDeclarations(for initializers: [RawInitializer], prefix: String) -> String {
  var text = ""
  for (index, initializer) in initializers.enumerated()
    where initializer.contracts.contains(where: { $0.kind == "extern" }) {
    guard let ownerName = sourceOwner(initializer.syntax) else { continue }
    text += "\nprivate func \(prefix)_err_init_\(index)(_ x: \(ownerName)) { func __reqErr<__E: Swift.Error>(_: __E) {}; __reqErr(x) }\n"
  }
  return text
}

func translateSource(_ source: String, moduleName: String, file: String = "<input>", textProfile: String = "asciiNoCR") throws -> TranslationResult {
  let translated = try translateModuleCore(
    sources: [TranslationInput(path: "Input.swift", source: source)],
    displayPaths: ["Input.swift": file],
    moduleName: moduleName,
    textProfile: textProfile)
  return TranslationResult(
    functions: translated.functionsByIndex[0] ?? [],
    datatypes: translated.nominals.declarations,
    opaqueTypes: translated.nominals.opaqueDeclarations,
    names: translated.nominals.names)
}

func translateFunctions(raw: RawModule, specifications: SpecificationSource, session: CompilerSession,
  signatures: [FunctionSignature], allSignatures: [FunctionSignature], nominals: NominalModels,
  textProfile: String, file: String = "<input>") throws -> [VerificationFunction] {
  let ids = Set(allSignatures.map(\.id))
  let signaturesByID = Dictionary(uniqueKeysWithValues: allSignatures.map { ($0.id, $0) })
  let tree = try parseSwiftSyntax(specifications.source)
  let collector = FunctionSyntaxCollector()
  collector.walk(tree)
  let functionDeclarations = collector.functions
  var quantifiers: [String: GeneratedQuantifier] = [:]
  for helper in specifications.quantifierHelpers {
    let symbol = try session.symbol(at: helper.nameOffset)
    quantifiers[symbol.usr] = helper
  }
  let permHelperUSR = try session.symbol(at: specifications.permHelperOffset).usr
  let oldHelperUSR = try session.symbol(at: specifications.oldHelperOffset).usr
  let indexHelperUSR = try session.symbol(at: specifications.indexHelperOffset).usr
  let specLengthUSRs = Set(try specifications.specLengthOffsets.map { try session.symbol(at: $0).usr })
  let pureFunctions = Set(allSignatures.filter { $0.contracts.contains { $0.kind == "pure" } }.map(\.id))
  let implicitUnwraps = Set(allSignatures.compactMap { sig -> String? in
    guard let fn = sig.raw?.syntax,
      fn.signature.returnClause?.type.is(ImplicitlyUnwrappedOptionalTypeSyntax.self) == true else { return nil }
    return sig.id
  })
  let moduleContext = TranslationModuleContext(
    nominals: nominals, functions: ids, signaturesByID: signaturesByID,
    pureFunctions: pureFunctions, implicitUnwraps: implicitUnwraps,
    textProfile: textProfile, displayPath: file, quantifiers: quantifiers,
    permHelperUSR: permHelperUSR, oldHelperUSR: oldHelperUSR,
    indexHelperUSR: indexHelperUSR, specLengthUSRs: specLengthUSRs)
  let names = sourceFunctionNames(allSignatures)
  let result = try signatures.enumerated().map { index, function in
    let ownerNode: SwiftSyntax.SyntaxProtocol = function.syntaxNode
    let span = sourceSpan(of: ownerNode, file: file)
    return try nominals.withSameTypeSubst(function.sameTypeSubst) {
      do {
      let isExtern = function.contracts.contains { $0.kind == "extern" }
      let proof = ProofContext(source: specifications, owner: index, function: function, declarations: functionDeclarations, file: file)
      let functionContext = TranslationFunctionContext(
        generics: Set(function.generics),
        equatableGenerics: function.equatableGenerics,
        hashableGenerics: function.hashableGenerics,
        proofs: proof,
        initialParameterIDs: Set(function.parameters.map(\.id)))
      let variables = Dictionary(uniqueKeysWithValues: function.parameters.map { ($0.id, $0.type) })
      var translator = ExpressionTranslator(
        session: session, module: moduleContext, function: functionContext, variables: variables)
      translator.currentErrorType = function.errorType
      if let receiverID = function.receiverID, let ownerTypeID = function.ownerTypeID {
        if function.isInitializer {
          let selfType: VerificationType
          if ownerTypeID == "#ext:Foundation.Data" {
            selfType = .data
          } else {
            let ownerArgs = (nominals.catalog.types[ownerTypeID]?.genericParameters ?? []).map { function.sameTypeSubst[$0] ?? VerificationType.parameter($0) }
            selfType = try nominals.reference(ownerTypeID, arguments: ownerArgs)
          }
          translator.selfParam = (receiverID, ownerTypeID, selfType)
        } else if let selfType = function.parameters.first?.type {
          translator.selfParam = (receiverID, ownerTypeID, selfType)
        }
      }
      translator.refinements = try functionRefinements(function, session: session, nominals: nominals)
      translator.allowOld = false
      let requires = try proof.declaration("requires", translator: translator)
      let decreases = try proof.declaration("decreases", translator: translator)
      translator.allowOld = function.isMutating
      let ensures = try proof.declaration("ensures", translator: translator)
      let loweredBody: [VerificationStatement]
      if isExtern {
        loweredBody = []
      } else if let rawInit = function.rawInitializer, let ownerTypeID = function.ownerTypeID,
        let receiverID = function.receiverID, let selfParam = translator.selfParam {
        loweredBody = try lowerInitializerBody(rawInit, ownerTypeID: ownerTypeID, receiverID: receiverID,
          selfType: selfParam.type, isFailable: function.isFailableInit, translator: &translator)
      } else {
        if let rawFn = function.raw {
          guard let body = rawFn.syntax.body else { throw TranslationError("A verified function needs a body") }
          loweredBody = try translator.blockStatements(body, resultType: function.resultType,
            implicitReturn: function.resultType != .void)
        } else {
          let rawProp = function.rawProperty!
          loweredBody = try translator.statements(rawProp.getter, resultType: function.resultType,
            implicitReturn: function.resultType != .void, trailingBlock: rawProp.getterBlock)
        }
      }
      var result = VerificationFunction(
        id: function.id, sourceName: function.sourceName, generics: function.generics,
        parameters: function.parameters, resultType: function.resultType,
        requires: requires, ensures: ensures,
        body: loweredBody)
      result.isPure = translator.pureFunctions.contains(function.id)
      result.isOpaque = function.contracts.contains { $0.kind == "opaque" }
      result.isExtern = isExtern
      result.assumeFinal = function.contracts.contains { $0.kind == "assume_final" }
      result.isNever = function.isNever
      result.isMutating = function.isMutating
      result.receiverID = function.receiverID
      result.errorType = function.errorType
      result.equatableGenerics = function.equatableGenerics
      result.decreases = decreases
      result.refinements = translator.refinements
      var boundNames = try bindingNames(function, session: session).merging(names) { _, functionName in functionName }
      for (gid, gname) in translator.ghostNames { boundNames[gid] = gname }
      if let receiverID = function.receiverID { boundNames[receiverID] = "self" }
      result.names = boundNames
      return result
    } catch let error as TranslationError where error.span == nil {
      throw TranslationError(error.message, span: span)
    } catch let error as SwiftCompilerError {
      throw TranslationError(error.description, span: span)
    }
    }
  }
  try session.validateSnapshot()
  return result
}

private func enclosingExtensionConstraints(_ node: some SyntaxProtocol, ownerGenerics: [String],
  session: CompilerSession, nominals: NominalModels) throws -> (sameType: [String: VerificationType], equatable: Set<String>, hashable: Set<String>) {
  var sameType: [String: VerificationType] = [:]
  var equatable: Set<String> = []
  var hashable: Set<String> = []
  var parent = node.parent
  while let current = parent {
    if let ext = current.as(ExtensionDeclSyntax.self), let whereClause = ext.genericWhereClause {
      for req in whereClause.requirements {
        if let conformance = req.requirement.as(ConformanceRequirementSyntax.self),
           let left = conformance.leftType.as(IdentifierTypeSyntax.self),
           left.genericArgumentClause == nil,
           let name = try? swiftIdentifier(left.name),
           ownerGenerics.contains(name),
           let resolved = resolvedSwiftEqualityConstraint(conformance.rightType, session: session) {
          if resolved.isEquatable { equatable.insert(name) }
          if resolved.isHashable { hashable.insert(name) }
        } else if let eq = req.requirement.as(SameTypeRequirementSyntax.self),
                  case .type(let leftType) = eq.leftType,
                  case .type(let rightType) = eq.rightType,
                  let left = leftType.as(IdentifierTypeSyntax.self),
                  left.genericArgumentClause == nil,
                  let name = try? swiftIdentifier(left.name),
                  ownerGenerics.contains(name) {
          let resolved: VerificationType
          if let direct = try? verificationType(rightType.trimmedDescription, generics: Set(ownerGenerics), nominals: nominals) {
            resolved = direct
          } else {
            let leaf: TokenSyntax? = rightType.as(MemberTypeSyntax.self)?.name ?? rightType.as(IdentifierTypeSyntax.self)?.name
            if let leaf, let sym = try? session.symbol(at: leaf.positionAfterSkippingLeadingTrivia.utf8Offset),
               let module = sym.moduleName {
              let parsed = try parseSwiftSyntax("typealias __T = \(sym.type)")
              if let alias = parsed.statements.first?.item.as(TypeAliasDeclSyntax.self),
                 let meta = alias.initializer.value.as(MetatypeTypeSyntax.self) {
                let base = meta.baseType.trimmedDescription
                let qual = (base.hasPrefix("Swift.") || base.hasPrefix("Foundation.") || base.hasPrefix(module + ".") || base.hasPrefix("(")) ? base : "\(module).\(base)"
                resolved = try verificationType(qual, generics: Set(ownerGenerics), nominals: nominals)
              } else {
                throw TranslationError("Unsupported constrained extension same-type target: \(rightType.trimmedDescription)")
              }
            } else {
              throw TranslationError("Unsupported constrained extension same-type target: \(rightType.trimmedDescription)")
            }
          }
          sameType[name] = resolved
        } else {
          throw TranslationError("Constrained extension requirement is unsupported: \(req.trimmedDescription)")
        }
      }
    }
    parent = current.parent
  }
  return (sameType, equatable, hashable)
}

func signature(_ raw: RawFunction, owner: Int, specifications: SpecificationSource,
  session: CompilerSession, nominals: NominalModels) throws -> FunctionSignature {
  let syntax = raw.syntax
  var generics = try syntax.genericParameterClause?.parameters.map { try swiftIdentifier($0.name) } ?? []
  let fnConstraints = try resolvedGenericConstraints(syntax.genericParameterClause,
    whereClause: syntax.genericWhereClause, session: session, requireKnownSwiftProtocol: true)
  var equatableGenerics = fnConstraints.equatable
  var hashableGenerics = fnConstraints.hashable
  let function = try session.symbol(at: syntax.name.positionAfterSkippingLeadingTrivia.utf8Offset)
  let isStatic = syntax.modifiers.contains { $0.name.text == "static" }
  let isMutating = syntax.modifiers.contains { $0.name.text == "mutating" }
  let rawOwnerTypeID = nominals.catalog.owners[function.usr]
  let opaqueOwner = rawOwnerTypeID.flatMap { nominals.opaqueTypesByID[$0] }
  let ownerTypeID = opaqueOwner == nil ? rawOwnerTypeID.flatMap { nominals.catalog.types[$0] != nil ? $0 : nil } : nil
  let externalOwner: (id: String, type: VerificationType)?
  if let opaqueOwner {
    externalOwner = (opaqueOwner.id, .opaque(opaqueOwner.id, opaqueOwner.capability))
  } else if ownerTypeID == nil {
    externalOwner = externalExtensionOwnerType(syntax, session: session, nominals: nominals)
  } else {
    externalOwner = nil
  }
  var extSameType: [String: VerificationType] = [:]
  if let ownerTypeID, let ownerDecl = nominals.catalog.types[ownerTypeID] {
    let extConstraints = try enclosingExtensionConstraints(syntax, ownerGenerics: ownerDecl.genericParameters,
      session: session, nominals: nominals)
    extSameType = extConstraints.sameType
    for gp in ownerDecl.genericParameters where extSameType[gp] == nil && !generics.contains(gp) {
      generics.append(gp)
    }
    equatableGenerics.formUnion(ownerDecl.equatableGenerics.filter { extSameType[$0] == nil })
    equatableGenerics.formUnion(extConstraints.equatable.filter { extSameType[$0] == nil })
    hashableGenerics.formUnion(ownerDecl.hashableGenerics.filter { extSameType[$0] == nil })
    hashableGenerics.formUnion(extConstraints.hashable.filter { extSameType[$0] == nil })
  }
  let effectiveOwnerID = ownerTypeID ?? externalOwner?.id
  if isInsideExtension(syntax) && effectiveOwnerID == nil {
    throw TranslationError("Extensions on unmodeled types, classes, or protocols are unsupported")
  }
  let scope = Set(generics)
  let isExtern = raw.contracts.contains { $0.kind == "extern" }
  let isPure = raw.contracts.contains { $0.kind == "pure" }
  if isMutating {
    if isExtern {
      throw TranslationError("mutating //@ extern methods are unsupported")
    }
    if let externalOwner, case .opaque = externalOwner.type {
      throw TranslationError("mutating methods are not supported on opaque types")
    }
    if let externalOwner, externalOwner.type == .uuid {
      throw TranslationError("mutating methods are not supported on Foundation.UUID")
    }
    if effectiveOwnerID == nil {
      throw TranslationError("mutating requires a modeled struct, enum, or Foundation.Data owner")
    }
  }
  if isMutating && isPure {
    throw TranslationError("a mutating method cannot be annotated //@ pure")
  }
  return try nominals.withSameTypeSubst(extSameType) {
  var parameters: [VerificationParameter] = []
  var receiverID: String? = nil
  if let ownerTypeID, !isStatic {
    let ownerArgs = (nominals.catalog.types[ownerTypeID]?.genericParameters ?? []).map { extSameType[$0] ?? VerificationType.parameter($0) }
    let selfType = try nominals.reference(ownerTypeID, arguments: ownerArgs)
    let id = "self#\(function.usr)"
    receiverID = id
    parameters.append(VerificationParameter(id: id, type: selfType))
  } else if let externalOwner, !isStatic {
    let id = "self#\(function.usr)"
    receiverID = id
    parameters.append(VerificationParameter(id: id, type: externalOwner.type))
  }
  var externSpecs: [ExternParamSpec]? = isExtern ? [] : nil
  for parameter in syntax.signature.parameterClause.parameters {
    if isExtern {
      let classified = try classifyExternParameter(
        parameter, generics: scope, session: session, nominals: nominals, ignoreTextParam: false)
      if let param = classified.param {
        parameters.append(param)
      }
      externSpecs?.append(classified.spec)
    } else {
      let name = parameter.secondName ?? parameter.firstName
      guard name.identifier != nil else { throw TranslationError("Parameters must be named") }
      let binding = try session.symbol(at: name.positionAfterSkippingLeadingTrivia.utf8Offset)
      parameters.append(VerificationParameter(id: binding.usr,
        type: try verificationType(binding.type, generics: scope, nominals: nominals)))
    }
  }
  if isExtern && isPure && externSpecs?.contains(where: { !$0.isModeled }) == true {
    throw TranslationError("//@ extern //@ pure functions cannot omit unmodeled or defaulted parameters")
  }
  let hasThrows = syntax.signature.effectSpecifiers?.throwsClause != nil
  let isNeverExtern = isExtern && !hasThrows
    && ["Never", "Swift.Never"].contains(syntax.signature.returnClause?.type.trimmedDescription ?? "")
  if isNeverExtern && isPure {
    throw TranslationError("//@ extern //@ pure functions cannot return Never")
  }
  let resultType: VerificationType
  let errorType: VerificationType?
  if isNeverExtern {
    resultType = .void
    errorType = nil
  } else if hasThrows {
    let collector = FunctionSyntaxCollector()
    collector.walk(try parseSwiftSyntax(specifications.source))
    guard let probe = specifications.helpers.first(where: { $0.owner == owner && $0.annotation.offset < 0 }),
      let declaration = collector.functions.first(where: { $0.name.text == probe.name }),
      let result = declaration.signature.parameterClause.parameters.last else {
      throw TranslationError("Missing compiler result-type probe for throwing function")
    }
    let resultName = result.secondName ?? result.firstName
    let resultSymbol = try session.symbol(at: resultName.positionAfterSkippingLeadingTrivia.utf8Offset)
    let probed = try verificationType(resultSymbol.type, generics: scope, nominals: nominals)
    guard case .result(let success, let failure) = probed else {
      throw TranslationError("Compiler probe for throwing function did not resolve to Swift.Result")
    }
    resultType = success
    errorType = failure
  } else if syntax.signature.returnClause == nil {
    resultType = .void
    errorType = nil
  } else {
    let collector = FunctionSyntaxCollector()
    collector.walk(try parseSwiftSyntax(specifications.source))
    guard let probe = specifications.helpers.first(where: { $0.owner == owner && $0.annotation.offset < 0 }),
      let declaration = collector.functions.first(where: { $0.name.text == probe.name }),
      let result = declaration.signature.parameterClause.parameters.last else {
      throw TranslationError("Missing compiler result-type probe")
    }
    let resultName = result.secondName ?? result.firstName
    let resultSymbol = try session.symbol(at: resultName.positionAfterSkippingLeadingTrivia.utf8Offset)
    resultType = try verificationType(resultSymbol.type, generics: scope, nominals: nominals)
    errorType = nil
  }
  let operatorNames: [String: String] = ["<": "op_lt", "-": "op_sub", "+": "op_add", "^": "op_xor"]
  let resolvedSourceName = operatorNames[syntax.name.text] ?? syntax.name.text
  let defaults = syntax.signature.parameterClause.parameters.map { param in
    DefaultArgSpec(label: param.firstName.text == "_" ? nil : param.firstName.text, defaultExpr: param.defaultValue?.value)
  }
  return FunctionSignature(raw: raw, rawProperty: nil, id: function.usr, sourceName: resolvedSourceName,
    generics: generics, equatableGenerics: equatableGenerics, hashableGenerics: hashableGenerics, parameters: parameters,
    resultType: resultType, errorType: errorType, ownerTypeID: effectiveOwnerID, isStatic: isStatic, isMutating: isMutating,
    isComputedProperty: false, isNever: isNeverExtern, externParamSpecs: externSpecs, paramDefaults: defaults,
    declSession: session, sameTypeSubst: extSameType, receiverID: receiverID, contracts: raw.contracts)
  }
}

func externalExtensionOwnerType(_ node: some SyntaxProtocol, session: CompilerSession,
  nominals: NominalModels) -> (id: String, type: VerificationType)? {
  var parent = node.parent
  while let current = parent {
    if let ext = current.as(ExtensionDeclSyntax.self) {
      let spelling = ext.extendedType.trimmedDescription
      if spelling == "Data" || spelling == "Foundation.Data" {
        return ("#ext:Foundation.Data", .data)
      }
      if spelling == "UUID" || spelling == "Foundation.UUID" {
        return ("#ext:Foundation.UUID", .uuid)
      }
      if spelling == "String" || spelling == "Swift.String" {
        return ("#ext:Swift.String", .text)
      }
      let leafToken: TokenSyntax? = ext.extendedType.as(MemberTypeSyntax.self)?.name
        ?? ext.extendedType.as(IdentifierTypeSyntax.self)?.name
      if let leafToken,
        let sym = try? session.symbol(at: leafToken.positionAfterSkippingLeadingTrivia.utf8Offset),
        let opaque = nominals.opaqueTypesByID[sym.usr] {
        return (opaque.id, .opaque(opaque.id, opaque.capability))
      }
      return nil
    }
    if current.is(StructDeclSyntax.self) || current.is(EnumDeclSyntax.self) { return nil }
    parent = current.parent
  }
  return nil
}

func propertySignature(_ raw: RawComputedProperty, owner: Int, specifications: SpecificationSource,
  session: CompilerSession, nominals: NominalModels) throws -> FunctionSignature {
  let property = try session.symbol(at: raw.name.positionAfterSkippingLeadingTrivia.utf8Offset)
  let isStatic = raw.decl.modifiers.contains { $0.name.text == "static" }
  let rawOwnerTypeID = nominals.catalog.owners[property.usr]
  let opaqueOwner = rawOwnerTypeID.flatMap { nominals.opaqueTypesByID[$0] }
  let ownerTypeID = opaqueOwner == nil ? rawOwnerTypeID.flatMap { nominals.catalog.types[$0] != nil ? $0 : nil } : nil
  let externalOwner: (id: String, type: VerificationType)?
  if let opaqueOwner {
    externalOwner = (opaqueOwner.id, .opaque(opaqueOwner.id, opaqueOwner.capability))
  } else if ownerTypeID == nil {
    externalOwner = externalExtensionOwnerType(raw.decl, session: session, nominals: nominals)
  } else {
    externalOwner = nil
  }
  let effectiveOwnerID = ownerTypeID ?? externalOwner?.id
  if isInsideExtension(raw.decl) && effectiveOwnerID == nil {
    throw TranslationError("Extensions on unmodeled types, classes, or protocols are unsupported")
  }
  let rawOwnerGenerics = ownerTypeID.flatMap { nominals.catalog.types[$0]?.genericParameters } ?? []
  let extConstraints = try enclosingExtensionConstraints(raw.decl, ownerGenerics: rawOwnerGenerics,
    session: session, nominals: nominals)
  let ownerGenerics = rawOwnerGenerics.filter { extConstraints.sameType[$0] == nil }
  let ownerEquatableGenerics = (ownerTypeID.flatMap { nominals.catalog.types[$0]?.equatableGenerics } ?? [])
    .union(extConstraints.equatable)
    .filter { extConstraints.sameType[$0] == nil }
  let ownerHashableGenerics = (ownerTypeID.flatMap { nominals.catalog.types[$0]?.hashableGenerics } ?? [])
    .union(extConstraints.hashable)
    .filter { extConstraints.sameType[$0] == nil }
  let scope = Set(ownerGenerics)
  var parameters: [VerificationParameter] = []
  var receiverID: String? = nil
  if let ownerTypeID, !isStatic {
    let selfType = try nominals.reference(ownerTypeID, arguments: rawOwnerGenerics.map { extConstraints.sameType[$0] ?? .parameter($0) })
    let id = "self#\(property.usr)"
    receiverID = id
    parameters.append(VerificationParameter(id: id, type: selfType))
  } else if let externalOwner, !isStatic {
    let id = "self#\(property.usr)"
    receiverID = id
    parameters.append(VerificationParameter(id: id, type: externalOwner.type))
  }
  let collector = FunctionSyntaxCollector()
  collector.walk(try parseSwiftSyntax(specifications.source))
  guard let probe = specifications.helpers.first(where: { $0.owner == owner && $0.annotation.offset < 0 }),
    let declaration = collector.functions.first(where: { $0.name.text == probe.name }) else {
    throw TranslationError("Missing compiler result-type probe for computed property")
  }
  let resultToken: TokenSyntax
  if let result = declaration.signature.parameterClause.parameters.last {
    resultToken = result.secondName ?? result.firstName
  } else if let letDecl = declaration.body?.statements.first?.item.as(VariableDeclSyntax.self),
    let pat = letDecl.bindings.first?.pattern.as(IdentifierPatternSyntax.self) {
    resultToken = pat.identifier
  } else {
    throw TranslationError("Missing compiler result-type probe for computed property")
  }
  return try nominals.withSameTypeSubst(extConstraints.sameType) {
    let resultSymbol = try session.symbol(at: resultToken.positionAfterSkippingLeadingTrivia.utf8Offset)
    let mappedType = try verificationType(resultSymbol.type, generics: scope, nominals: nominals)
    let resultType: VerificationType
    let errorType: VerificationType?
    if propertyThrowsClause(raw.binding) != nil, case .result(let ok, let err) = mappedType {
      resultType = ok
      errorType = err
    } else {
      resultType = mappedType
      errorType = nil
    }
    return FunctionSignature(raw: nil, rawProperty: raw, id: property.usr, sourceName: raw.name.text,
      generics: ownerGenerics, equatableGenerics: ownerEquatableGenerics, hashableGenerics: ownerHashableGenerics, parameters: parameters, resultType: resultType,
      errorType: errorType, ownerTypeID: effectiveOwnerID, isStatic: isStatic, isMutating: false,
      isComputedProperty: true, sameTypeSubst: extConstraints.sameType, receiverID: receiverID, contracts: raw.contracts)
  }
}

func propertyThrowsClause(_ binding: PatternBindingSyntax) -> ThrowsClauseSyntax? {
  guard let accessors = binding.accessorBlock,
    let decls = accessors.accessors.as(AccessorDeclListSyntax.self),
    let getDecl = decls.first(where: { $0.accessorSpecifier.text == "get" }) else {
    return nil
  }
  return getDecl.effectSpecifiers?.throwsClause
}

func initializerSignature(_ raw: RawInitializer, owner: Int, specifications: SpecificationSource,
  session: CompilerSession, nominals: NominalModels) throws -> FunctionSignature {
  let syntax = raw.syntax
  let initSym = try session.symbol(at: syntax.initKeyword.positionAfterSkippingLeadingTrivia.utf8Offset)
  let rawOwnerTypeID = nominals.catalog.owners[initSym.usr]
  if raw.contracts.contains(where: { $0.kind == "extern" }) {
    guard syntax.optionalMark == nil else {
      throw TranslationError("//@ extern error initializers cannot be failable")
    }
    let hasContracts = raw.contracts.contains { $0.kind == "requires" || $0.kind == "ensures" }
    var parameters: [VerificationParameter] = []
    var externSpecs: [ExternParamSpec] = []
    for parameter in syntax.signature.parameterClause.parameters {
      let classified = try classifyExternParameter(
        parameter, generics: [], session: session, nominals: nominals, ignoreTextParam: !hasContracts)
      if let param = classified.param {
        parameters.append(param)
      }
      externSpecs.append(classified.spec)
    }
    return FunctionSignature(raw: nil, rawProperty: nil, rawInitializer: raw, id: initSym.usr, sourceName: "init",
      generics: [], equatableGenerics: [], parameters: parameters, resultType: .anyError,
      errorType: nil, ownerTypeID: rawOwnerTypeID, isStatic: true, isMutating: false,
      isComputedProperty: false, isInitializer: true, isFailableInit: false,
      externParamSpecs: externSpecs, declSession: session, sameTypeSubst: [:], receiverID: nil, contracts: raw.contracts)
  }
  if let rawOwnerTypeID, nominals.opaqueTypesByID[rawOwnerTypeID] != nil {
    throw TranslationError("Verified initializers are not supported on opaque types")
  }
  let ownerDecl = rawOwnerTypeID.flatMap { nominals.catalog.types[$0] }
  let isModeledNominal = ownerDecl.map { $0.kind == .structure || $0.kind == .enumeration } ?? false
  let externalOwner = isModeledNominal ? nil : externalExtensionOwnerType(syntax, session: session, nominals: nominals)
  let ownerTypeID: String
  let rawGenerics: [String]
  let ownerEquatableBase: Set<String>
  let ownerHashableBase: Set<String>
  let extConstraints: (sameType: [String: VerificationType], equatable: Set<String>, hashable: Set<String>)
  let selfType: VerificationType
  if isModeledNominal, let id = rawOwnerTypeID, let decl = ownerDecl {
    ownerTypeID = id
    rawGenerics = decl.genericParameters
    ownerEquatableBase = decl.equatableGenerics
    ownerHashableBase = decl.hashableGenerics
    extConstraints = try enclosingExtensionConstraints(syntax, ownerGenerics: rawGenerics,
      session: session, nominals: nominals)
    selfType = try nominals.reference(ownerTypeID, arguments: rawGenerics.map { extConstraints.sameType[$0] ?? .parameter($0) })
  } else if let ext = externalOwner, ext.type == .data {
    ownerTypeID = ext.id
    rawGenerics = []
    ownerEquatableBase = []
    ownerHashableBase = []
    extConstraints = (sameType: [:], equatable: [], hashable: [])
    selfType = .data
  } else {
    throw TranslationError("Verified initializers require a modeled struct, enum, or Foundation.Data owner")
  }
  let generics = rawGenerics.filter { extConstraints.sameType[$0] == nil }
  let equatableGenerics = ownerEquatableBase.union(extConstraints.equatable)
    .filter { extConstraints.sameType[$0] == nil }
  let hashableGenerics = ownerHashableBase.union(extConstraints.hashable)
    .filter { extConstraints.sameType[$0] == nil }
  let scope = Set(generics)
  let isFailable = syntax.optionalMark != nil
  let resultType: VerificationType = isFailable ? .optional(selfType) : selfType
  let receiverID = "self#\(initSym.usr)"
  return try nominals.withSameTypeSubst(extConstraints.sameType) {
    let parameters = try syntax.signature.parameterClause.parameters.map { parameter -> VerificationParameter in
      let name = parameter.secondName ?? parameter.firstName
      guard name.identifier != nil else { throw TranslationError("Parameters must be named") }
      let binding = try session.symbol(at: name.positionAfterSkippingLeadingTrivia.utf8Offset)
      return VerificationParameter(id: binding.usr, type: try verificationType(binding.type, generics: scope, nominals: nominals))
    }
    let defaults = syntax.signature.parameterClause.parameters.map { param in
      DefaultArgSpec(label: param.firstName.text == "_" ? nil : param.firstName.text, defaultExpr: param.defaultValue?.value)
    }
    return FunctionSignature(raw: nil, rawProperty: nil, rawInitializer: raw, id: initSym.usr, sourceName: "init",
      generics: generics, equatableGenerics: equatableGenerics, hashableGenerics: hashableGenerics, parameters: parameters, resultType: resultType,
      errorType: nil, ownerTypeID: ownerTypeID, isStatic: true, isMutating: false,
      isComputedProperty: false, isInitializer: true, isFailableInit: isFailable, paramDefaults: defaults,
      declSession: session, sameTypeSubst: extConstraints.sameType, receiverID: receiverID, contracts: raw.contracts)
  }
}

private func initReturnExpression(receiverID: String, selfType: VerificationType,
  isFailable: Bool) -> VerificationExpression {
  let selfRef = VerificationExpression.variable(receiverID, selfType)
  return isFailable ? .builtin(.optionalSome, [selfRef], .optional(selfType)) : selfRef
}

func isSelfInitCall(_ expr: ExprSyntax?) -> (call: FunctionCallExprSyntax, token: TokenSyntax)? {
  guard let call = expr?.as(FunctionCallExprSyntax.self),
    let member = call.calledExpression.as(MemberAccessExprSyntax.self),
    member.declName.baseName.text == "init",
    let baseRef = member.base?.as(DeclReferenceExprSyntax.self), baseRef.baseName.text == "self" else {
    return nil
  }
  return (call, member.declName.baseName)
}

private func lowerDataInitializerBody(_ body: CodeBlockSyntax, receiverID: String, isFailable: Bool,
  translator: inout ExpressionTranslator) throws -> [VerificationStatement] {
  let returnType: VerificationType = isFailable ? .optional(.data) : .data
  translator.dataInitTarget = (receiverID, isFailable)
  translator.selfParam = (receiverID, "#ext:Foundation.Data", .data)
  translator.variables[receiverID] = .data
  var output: [VerificationStatement] = [.declare(receiverID, .data)]
  output += try translator.blockStatements(body, resultType: returnType, implicitReturn: false)
  output.append(.returned(initReturnExpression(receiverID: receiverID, selfType: .data, isFailable: isFailable)))
  return output
}

private func lowerDelegatingSelfInit(
  call: FunctionCallExprSyntax, initToken: TokenSyntax, item: CodeBlockItemSyntax,
  isLastItem: Bool, body: CodeBlockSyntax,
  ownerTypeID: String, receiverID: String, selfType: VerificationType,
  constructor: VerificationConstructor, isFailable: Bool,
  output: inout [VerificationStatement], translator: inout ExpressionTranslator
) throws -> [VerificationStatement]? {
  output += try translator.statementAnnotations(item)
  let offset = initToken.positionAfterSkippingLeadingTrivia.utf8Offset
  let binding = try translator.session.symbol(at: offset)
  if let sig = translator.signaturesByID[binding.usr], sig.isInitializer {
    let fnType = try translator.compilerFunctionType(call.calledExpression)
    guard fnType.parameters.count == call.arguments.count else {
      throw TranslationError("Delegating self.init argument count differs from compiler signature")
    }
    let args = try zip(call.arguments, fnType.parameters).map { argument, parameter in
      try translator.expression(argument.expression, expected: verificationType(parameter.type.trimmedDescription,
        generics: translator.generics, nominals: translator.nominals))
    }
    if sig.isFailableInit {
      guard isFailable else { throw TranslationError("Non-failable init cannot delegate to failable init?") }
      let optID = "#init_delegate:\(offset)"
      let optExpr = VerificationExpression.call(sig.id, args, .optional(selfType))
      output.append(.bind(optID, .optional(selfType), optExpr))
      output.append(.optionalMatch(VerificationOptionalMatch(
        input: .variable(optID, .optional(selfType)),
        binding: VerificationParameter(id: receiverID, type: selfType),
        present: [],
        absent: [.returned(.builtin(.optionalNone, [], .optional(selfType)))])))
      if isLastItem {
        let trailing = try translator.trailingAnnotations(body)
        if trailing.isEmpty {
          return Array(output.dropLast(2)) + [.returned(optExpr)]
        }
        return output + trailing + [.returned(initReturnExpression(receiverID: receiverID, selfType: selfType, isFailable: true))]
      }
      throw TranslationError("Statements after delegating failable self.init are unsupported")
    }
    output.append(.bind(receiverID, selfType, .call(sig.id, args, selfType)))
  } else {
    let construction = try translator.nominals.catalog.construction(at: offset, session: translator.session,
      argumentCount: call.arguments.count, resultTypeID: ownerTypeID)
    let arguments = try zip(call.arguments, construction.argumentFieldIDs).map { argument, fieldID in
      guard let field = constructor.fields.first(where: { $0.id == fieldID }) else {
        throw TranslationError("Delegating self.init argument lacks its stored field")
      }
      return try translator.expression(argument.expression, expected: field.type)
    }
    let order = try constructor.fields.map { field -> Int in
      guard let index = construction.argumentFieldIDs.firstIndex(of: field.id) else {
        throw TranslationError("Delegating self.init arguments do not match stored fields")
      }
      return index
    }
    output.append(.bind(receiverID, selfType, .construct(constructor.id, arguments, selfType, fieldOrder: order)))
  }
  return nil
}

private func lowerStoredFieldInit(
  items: [CodeBlockItemSyntax], consumed: inout Int, body: CodeBlockSyntax,
  shape: NominalShape, constructor: VerificationConstructor,
  defaultValues: [String: VerificationExpression],
  receiverID: String, selfType: VerificationType, isFailable: Bool,
  output: inout [VerificationStatement], translator: inout ExpressionTranslator
) throws -> [VerificationStatement]? {
  // Collect leading direct stored-field assignments (`field = expr` or `self.field = expr`).
  var assigned: [String: VerificationExpression] = [:]
  var leadingOutput: [VerificationStatement] = []
  let fieldsByID = Dictionary(uniqueKeysWithValues: constructor.fields.map { ($0.id, $0) })
  while consumed < items.count {
    let item = items[consumed]
    guard let expr = item.item.as(ExprSyntax.self) ?? item.item.as(ExpressionStmtSyntax.self)?.expression,
      let assignment = expr.as(InfixOperatorExprSyntax.self),
      assignment.operator.is(AssignmentExprSyntax.self) else { break }
    let fieldToken: TokenSyntax?
    if let ref = assignment.leftOperand.as(DeclReferenceExprSyntax.self) {
      fieldToken = ref.baseName
    } else if let member = assignment.leftOperand.as(MemberAccessExprSyntax.self),
      let baseRef = member.base?.as(DeclReferenceExprSyntax.self), baseRef.baseName.text == "self" {
      fieldToken = member.declName.baseName
    } else {
      fieldToken = nil
    }
    guard let token = fieldToken,
      let sym = try? translator.session.symbol(at: token.positionAfterSkippingLeadingTrivia.utf8Offset),
      let field = fieldsByID[sym.usr], assigned[field.id] == nil else { break }
    leadingOutput += try translator.statementAnnotations(item)
    let rhs = try translator.expression(assignment.rightOperand, expected: field.type)
    let tmpID = "#init_f:\(token.positionAfterSkippingLeadingTrivia.utf8Offset)"
    leadingOutput.append(.bind(tmpID, field.type, rhs))
    assigned[field.id] = .variable(tmpID, field.type)
    consumed += 1
  }
  output += leadingOutput
  // Fill any remaining stored fields from their pre-evaluated default initializers.
  var fieldExprs: [VerificationExpression] = []
  var missingFields = false
  for field in constructor.fields {
    if let expr = assigned[field.id] {
      fieldExprs.append(expr)
    } else if let defaultExpr = defaultValues[field.id] {
      fieldExprs.append(defaultExpr)
    } else {
      missingFields = true
      break
    }
  }
  if missingFields {
    let remaining = items.dropFirst(consumed)
    guard !remaining.isEmpty else {
      throw TranslationError("Verified initializer did not initialize all stored fields")
    }
    var fieldLocals: [String: String] = [:]
    for field in constructor.fields {
      let localID = "#init_field:\(field.id)"
      fieldLocals[field.id] = localID
      translator.variables[localID] = field.type
      if let expr = assigned[field.id] {
        output.append(.bind(localID, field.type, expr))
      } else if let defaultExpr = defaultValues[field.id] {
        output.append(.bind(localID, field.type, defaultExpr))
      } else {
        output.append(.declare(localID, field.type))
      }
    }
    translator.initFieldLocals = fieldLocals
    let resultType: VerificationType = isFailable ? .optional(selfType) : selfType
    output += try translator.statements(remaining, resultType: resultType, implicitReturn: false, trailingBlock: body)
    translator.initFieldLocals = [:]
    let built = VerificationExpression.construct(
      constructor.id,
      constructor.fields.map { .variable(fieldLocals[$0.id]!, $0.type) },
      selfType)
    output.append(.bind(receiverID, selfType, built))
    output.append(.returned(initReturnExpression(receiverID: receiverID, selfType: selfType, isFailable: isFailable)))
    return output
  }
  output.append(.bind(receiverID, selfType, .construct(constructor.id, fieldExprs, selfType)))
  return nil
}

private final class StructInitKindDetector: SyntaxVisitor {
  let storedFieldIDs: Set<String>
  let session: CompilerSession
  var assignsWholeSelf = false
  var assignsStoredField = false
  var callsSelfInit = false
  init(storedFieldIDs: Set<String>, session: CompilerSession) {
    self.storedFieldIDs = storedFieldIDs
    self.session = session
    super.init(viewMode: .sourceAccurate)
  }
  override func visit(_ node: ClosureExprSyntax) -> SyntaxVisitorContinueKind { .skipChildren }
  override func visit(_ node: FunctionDeclSyntax) -> SyntaxVisitorContinueKind { .skipChildren }
  override func visit(_ node: StructDeclSyntax) -> SyntaxVisitorContinueKind { .skipChildren }
  override func visit(_ node: EnumDeclSyntax) -> SyntaxVisitorContinueKind { .skipChildren }
  override func visit(_ node: ClassDeclSyntax) -> SyntaxVisitorContinueKind { .skipChildren }
  override func visit(_ node: InfixOperatorExprSyntax) -> SyntaxVisitorContinueKind {
    if node.operator.is(AssignmentExprSyntax.self) {
      if let ref = node.leftOperand.as(DeclReferenceExprSyntax.self) {
        if ref.baseName.text == "self" {
          assignsWholeSelf = true
        } else if let sym = try? session.symbol(at: ref.baseName.positionAfterSkippingLeadingTrivia.utf8Offset),
          storedFieldIDs.contains(sym.usr) {
          assignsStoredField = true
        }
      } else if let member = node.leftOperand.as(MemberAccessExprSyntax.self),
        let baseRef = member.base?.as(DeclReferenceExprSyntax.self), baseRef.baseName.text == "self" {
        assignsStoredField = true
      }
    }
    return .visitChildren
  }
  override func visit(_ node: FunctionCallExprSyntax) -> SyntaxVisitorContinueKind {
    if isSelfInitCall(ExprSyntax(node)) != nil { callsSelfInit = true }
    return .visitChildren
  }
}

func lowerInitializerBody(_ raw: RawInitializer, ownerTypeID: String, receiverID: String,
  selfType: VerificationType, isFailable: Bool, translator: inout ExpressionTranslator) throws -> [VerificationStatement] {
  guard let body = raw.syntax.body else { throw TranslationError("A verified initializer needs a body") }
  if selfType == .data {
    return try lowerDataInitializerBody(body, receiverID: receiverID, isFailable: isFailable, translator: &translator)
  }
  guard case .nominal(_, let ownerArgs) = selfType else {
    throw TranslationError("Initializer owner must be a modeled struct")
  }
  let shape = try translator.nominals.catalog.shape(for: ownerTypeID)
  if shape.declaration.kind == .enumeration {
    let initReturnType: VerificationType = isFailable ? .optional(selfType) : selfType
    var enumOut: [VerificationStatement] = [.declare(receiverID, selfType)]
    enumOut += try translator.blockStatements(body, resultType: initReturnType, implicitReturn: false)
    enumOut.append(.returned(initReturnExpression(receiverID: receiverID, selfType: selfType, isFailable: isFailable)))
    return enumOut
  }
  let constructor = try translator.nominals.substitutedConstructors(for: ownerTypeID, arguments: ownerArgs)[0]
  let storedFieldIDs = Set(constructor.fields.map(\.id))
  let initKind = StructInitKindDetector(storedFieldIDs: storedFieldIDs, session: translator.session)
  initKind.walk(body)
  if initKind.assignsWholeSelf && !initKind.callsSelfInit && (!initKind.assignsStoredField || constructor.fields.count == 1) {
    let initReturnType: VerificationType = isFailable ? .optional(selfType) : selfType
    var wholeSelfOut: [VerificationStatement] = []
    let defaultTranslator = translator.subtranslator(session: shape.declaration.session)
    for field in constructor.fields {
      guard let shapeField = shape.fields.first(where: { $0.id == field.id }),
        let defaultInit = shapeField.initializer else { continue }
      wholeSelfOut.append(.discard(try defaultTranslator.expression(defaultInit, expected: field.type)))
    }
    wholeSelfOut.append(.declare(receiverID, selfType))
    translator.variables[receiverID] = selfType
    translator.inWholeSelfInit = true
    defer { translator.inWholeSelfInit = false }
    wholeSelfOut += try translator.blockStatements(body, resultType: initReturnType, implicitReturn: false)
    wholeSelfOut.append(.returned(initReturnExpression(receiverID: receiverID, selfType: selfType, isFailable: isFailable)))
    return wholeSelfOut
  }
  let items = Array(body.statements)
  var output: [VerificationStatement] = []
  var consumed = 0

  // Swift evaluates stored property default initializers once, in declaration order,
  // before entering a non-delegating initializer body (even if a prelude returns nil
  // early or a later statement overwrites the field). Delegating initializers leave
  // default evaluation to the delegated-to initializer.
  var defaultValues: [String: VerificationExpression] = [:]
  if !initKind.callsSelfInit {
    let defaultTranslator = translator.subtranslator(session: shape.declaration.session)
    for field in constructor.fields {
      guard let shapeField = shape.fields.first(where: { $0.id == field.id }),
        let defaultInit = shapeField.initializer else { continue }
      let defID = "#init_default:\(field.id)"
      output.append(.bind(defID, field.type, try defaultTranslator.expression(defaultInit, expected: field.type)))
      defaultValues[field.id] = .variable(defID, field.type)
    }
  }

  // Allow leading prelude statements before `self.init(...)` or stored-field initialization.
  while consumed < items.count {
    let item = items[consumed]
    let expr = item.item.as(ExprSyntax.self) ?? item.item.as(ExpressionStmtSyntax.self)?.expression
    if isSelfInitCall(expr) != nil { break }
    if let assignment = expr?.as(InfixOperatorExprSyntax.self),
      assignment.operator.is(AssignmentExprSyntax.self) { break }
    let isBoolGuard = item.item.as(GuardStmtSyntax.self).map { g in
      g.conditions.allSatisfy { $0.condition.is(ExprSyntax.self) }
    } ?? false
    let isPureControlPrelude: Bool = {
      guard expr?.is(SwitchExprSyntax.self) == true || expr?.is(IfExprSyntax.self) == true else { return false }
      let d = StructInitKindDetector(storedFieldIDs: storedFieldIDs, session: translator.session)
      d.walk(item)
      return !d.assignsWholeSelf && !d.assignsStoredField && !d.callsSelfInit
    }()
    if item.item.is(VariableDeclSyntax.self) || isBoolGuard || expr?.is(FunctionCallExprSyntax.self) == true || isPureControlPrelude {
      output += try translator.statements([item],
        resultType: isFailable ? .optional(selfType) : selfType, implicitReturn: false)
      consumed += 1
    } else {
      break
    }
  }

  if consumed < items.count,
    let expr = items[consumed].item.as(ExprSyntax.self) ?? items[consumed].item.as(ExpressionStmtSyntax.self)?.expression,
    let (call, initToken) = isSelfInitCall(expr) {
    if let early = try lowerDelegatingSelfInit(
      call: call, initToken: initToken, item: items[consumed],
      isLastItem: consumed + 1 == items.count, body: body,
      ownerTypeID: ownerTypeID, receiverID: receiverID, selfType: selfType,
      constructor: constructor, isFailable: isFailable,
      output: &output, translator: &translator) {
      return early
    }
    consumed += 1
  } else {
    guard !initKind.callsSelfInit else {
      throw TranslationError("Delegating self.init(...) must appear as a top-level initializer statement")
    }
    if let early = try lowerStoredFieldInit(
      items: items, consumed: &consumed, body: body,
      shape: shape, constructor: constructor,
      defaultValues: defaultValues,
      receiverID: receiverID, selfType: selfType, isFailable: isFailable,
      output: &output, translator: &translator) {
      return early
    }
  }

  translator.variables[receiverID] = selfType
  let resultType: VerificationType = isFailable ? .optional(selfType) : selfType
  let remaining = items.dropFirst(consumed)
  if !remaining.isEmpty {
    output += try translator.statements(remaining, resultType: resultType, implicitReturn: false, trailingBlock: body)
  } else {
    output += try translator.trailingAnnotations(body)
  }
  output.append(.returned(initReturnExpression(receiverID: receiverID, selfType: selfType, isFailable: isFailable)))
  return output
}

// MARK: - Complete-module translation

struct TranslationInput {
  let path: String
  let source: String
}

struct StubModuleInput {
  let name: String
  let path: String
  let source: String
}

private func isInsideExtension(_ node: some SyntaxProtocol) -> Bool {
  var current = node.parent
  while let parent = current {
    if parent.is(ExtensionDeclSyntax.self) { return true }
    if parent.is(StructDeclSyntax.self) || parent.is(EnumDeclSyntax.self)
      || parent.is(ClassDeclSyntax.self) || parent.is(ActorDeclSyntax.self)
      || parent.is(ProtocolDeclSyntax.self) {
      return false
    }
    current = parent.parent
  }
  return false
}

private func isInOutParameter(_ parameter: FunctionParameterSyntax) -> Bool {
  guard let attributed = parameter.type.as(AttributedTypeSyntax.self) else { return false }
  return attributed.specifiers.contains { $0.trimmedDescription == "inout" }
}

private let forbiddenStubExtensionTypes: Set<String> = [
  "Int", "Int8", "Int16", "Int32", "Int64",
  "UInt", "UInt8", "UInt16", "UInt32", "UInt64",
  "Bool", "String", "Substring", "Character", "UnicodeScalar",
  "Array", "ArraySlice", "Set", "Dictionary", "Optional", "Result",
  "Data", "UUID", "Range", "ClosedRange",
  "Sequence", "Collection", "MutableCollection", "BidirectionalCollection",
  "RandomAccessCollection", "RangeReplaceableCollection",
  "BinaryInteger", "FixedWidthInteger", "SignedInteger", "UnsignedInteger",
  "Numeric", "AdditiveArithmetic",
  "Equatable", "Hashable", "Comparable", "Error",
  "CustomStringConvertible", "CustomDebugStringConvertible",
  "Codable", "Encodable", "Decodable",
]

private func isForbiddenSwiftOrFoundationExtension(usr: String, name: String) -> Bool {
  guard usr.hasPrefix("s:e:s:") else { return false }
  let tail = usr.dropFirst("s:e:s:".count)
  if tail.hasPrefix("s7UnicodeO6ScalarV") { return true }
  if tail.hasPrefix("10Foundation4DataV") || tail.hasPrefix("10Foundation4UUIDV") { return true }
  if tail.hasPrefix("10Foundation") {
    return forbiddenStubExtensionTypes.contains(name)
  }
  let isSwiftStdlib: Bool
  if tail.hasPrefix("S") {
    isSwiftStdlib = true
  } else if tail.hasPrefix("s"), let second = tail.dropFirst().first, second.isASCII && second.isNumber {
    isSwiftStdlib = true
  } else {
    isSwiftStdlib = false
  }
  return isSwiftStdlib && forbiddenStubExtensionTypes.contains(name)
}

private func isForbiddenStubExtensionCursorSymbol(_ sym: CompilerSymbol) -> String? {
  guard let typeUSR = sym.typeUSR else { return nil }
  if typeUSR.hasPrefix("$s10Foundation4DataV") { return "Foundation.Data" }
  if typeUSR.hasPrefix("$s10Foundation4UUIDV") { return "Foundation.UUID" }
  if typeUSR.hasPrefix("$ss7UnicodeO6ScalarV") { return "Swift.Unicode.Scalar" }
  // Generic Optional typealias like `typealias Opt<T> = T?` has typeUSR `$sxSgmD` and type `T?.Type`.
  let baseType = sym.type.hasSuffix(".Type") ? String(sym.type.dropLast(".Type".count)) : sym.type
  if baseType.hasSuffix("?") && (typeUSR.hasSuffix("SgmD") || typeUSR.hasPrefix("$sSq")) {
    return "Swift.Optional"
  }
  if baseType.hasPrefix("[") && baseType.hasSuffix("]") {
    if typeUSR.hasPrefix("$sSay") { return "Swift.Array" }
    if typeUSR.hasPrefix("$sSD") { return "Swift.Dictionary" }
  }
  let isSwiftStdlib: Bool
  if typeUSR.hasPrefix("$sS") {
    isSwiftStdlib = true
  } else if typeUSR.hasPrefix("$ss"), let ch = typeUSR.dropFirst(3).first, ch.isASCII && ch.isNumber {
    isSwiftStdlib = true
  } else {
    isSwiftStdlib = false
  }
  guard isSwiftStdlib else { return nil }
  let stripped = baseType.split(separator: "<", maxSplits: 1).first.map(String.init) ?? baseType
  if forbiddenStubExtensionTypes.contains(stripped) { return "Swift.\(stripped)" }
  return nil
}

private func rightmostTypeIdentifierOffset(in type: TypeSyntax) -> Int? {
  if let member = type.as(MemberTypeSyntax.self) {
    return member.name.positionAfterSkippingLeadingTrivia.utf8Offset
  }
  if let ident = type.as(IdentifierTypeSyntax.self) {
    return ident.name.positionAfterSkippingLeadingTrivia.utf8Offset
  }
  return nil
}

private func collectStubExtensions(in source: String) throws -> [ExtensionDeclSyntax] {
  let parsed = try parseSwiftSyntax(source)
  final class ExtCollector: SyntaxVisitor {
    var extensions: [ExtensionDeclSyntax] = []
    init() { super.init(viewMode: .sourceAccurate) }
    override func visit(_ node: ExtensionDeclSyntax) -> SyntaxVisitorContinueKind {
      extensions.append(node)
      return .skipChildren
    }
  }
  let collector = ExtCollector()
  collector.walk(parsed)
  return collector.extensions
}

private func validateStubModuleExtensionsSyntactic(_ stub: StubModuleInput, extensions: [ExtensionDeclSyntax]) throws {
  for node in extensions {
    let raw = node.extendedType.trimmedDescription
    let baseName: String
    if node.extendedType.is(ArrayTypeSyntax.self) {
      baseName = "Array"
    } else if node.extendedType.is(DictionaryTypeSyntax.self) {
      baseName = "Dictionary"
    } else if node.extendedType.is(OptionalTypeSyntax.self) {
      baseName = "Optional"
    } else if let ident = node.extendedType.as(IdentifierTypeSyntax.self) {
      baseName = ident.name.text
    } else if let member = node.extendedType.as(MemberTypeSyntax.self),
      ["Swift", "Foundation"].contains(member.baseType.trimmedDescription) {
      baseName = member.name.text
    } else {
      baseName = raw
    }
    if forbiddenStubExtensionTypes.contains(baseName) {
      throw TranslationError("Stub module '\(stub.name)' (\(stub.path)) may not extend modeled stdlib/Foundation type '\(raw)'")
    }
  }
}

private func validateStubModuleExtensionsSemantic(
  _ stub: StubModuleInput,
  extensions: [ExtensionDeclSyntax],
  stubSourcePath: String,
  stubDirectory: String,
  baseContext: SwiftCompilationContext
) throws {
  guard !extensions.isEmpty else { return }
  let stubArgs = SwiftCompiler.stubCompilerArguments(from: baseContext.arguments, outputDirectory: stubDirectory)
  let stubContext = SwiftCompilationContext(arguments: stubArgs, workingDirectory: baseContext.workingDirectory)
  let session = try CompilerSession(sourcePath: stubSourcePath, moduleName: stub.name, context: stubContext)
  // Check compiler-resolved extension declarations (covers direct, chained, nested,
  // generic, cross-stub, and `#if`-wrapped typealias extensions with members or conformances).
  for decl in session.report.declarations where decl.kind.hasPrefix("source.lang.swift.decl.extension.") {
    if isForbiddenSwiftOrFoundationExtension(usr: decl.usr, name: decl.name) {
      throw TranslationError("Stub module '\(stub.name)' (\(stub.path)) may not extend modeled stdlib/Foundation type '\(decl.name)' (resolved from extension at line \(decl.line))")
    }
  }
  // Also check empty extensions `{}` with no conformances via cursorinfo on each extendedType.
  for node in extensions {
    guard let offset = rightmostTypeIdentifierOffset(in: node.extendedType),
      let sym = try? session.symbol(at: offset),
      let forbidden = isForbiddenStubExtensionCursorSymbol(sym) else {
      continue
    }
    let raw = node.extendedType.trimmedDescription
    throw TranslationError("Stub module '\(stub.name)' (\(stub.path)) may not extend modeled stdlib/Foundation type '\(raw)' (resolves to '\(forbidden)')")
  }
}

private func maskAllowedOpaqueSpellings(_ spelling: String, allowedOpaqueSpellings: Set<String>) -> String {
  guard !allowedOpaqueSpellings.isEmpty else { return spelling }
  let isIdent: (Character) -> Bool = { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }
  var masked = spelling
  for allowed in allowedOpaqueSpellings.sorted(by: { $0.count > $1.count }) {
    var search = masked.startIndex
    while let range = masked.range(of: allowed, range: search..<masked.endIndex) {
      let beforeOK = range.lowerBound == masked.startIndex
        || !isIdent(masked[masked.index(before: range.lowerBound)])
      let rest = masked[range.upperBound...]
      let isMetatypeSuffix = rest.hasPrefix(".Type")
        && (rest.count == 5 || !isIdent(rest[rest.index(rest.startIndex, offsetBy: 5)]))
      let afterOK = range.upperBound == masked.endIndex
        || isMetatypeSuffix
        || (!isIdent(masked[range.upperBound]) && masked[range.upperBound] != ".")
      if beforeOK && afterOK {
        masked.replaceSubrange(range, with: "__OPAQUE__")
        search = masked.index(range.lowerBound, offsetBy: "__OPAQUE__".count)
      } else {
        search = range.upperBound
      }
    }
  }
  return masked
}

private func typeMentionsStubModule(_ spelling: String, stubModules: Set<String>,
  allowedOpaqueSpellings: Set<String> = []) -> String? {
  let effective = maskAllowedOpaqueSpellings(spelling, allowedOpaqueSpellings: allowedOpaqueSpellings)
  let isIdent: (Character) -> Bool = { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }
  for mod in stubModules {
    let needle = mod + "."
    var search = effective.startIndex
    while let range = effective.range(of: needle, range: search..<effective.endIndex) {
      let boundaryBefore = range.lowerBound == effective.startIndex
        || !isIdent(effective[effective.index(before: range.lowerBound)])
      if boundaryBefore { return mod }
      search = range.upperBound
    }
  }
  return nil
}

private func enforceStubModuleIsolation(
  raw: RawModule,
  specifications: SpecificationSource,
  session: CompilerSession,
  stubModules: Set<String>,
  nominals: NominalModels,
  file: String
) throws {
  guard !stubModules.isEmpty else { return }
  let allowedOpaqueUSRs = Set(nominals.opaqueTypesByID.keys)
  let allOpaqueSpellings = nominals.allOpaqueCanonicalSpellings
  let equatableOpaqueSpellings = nominals.equatableOpaqueCanonicalSpellings
  func isAllowedStubSymbol(_ sym: CompilerSymbol, token: TokenSyntax) -> Bool {
    if allowedOpaqueUSRs.contains(sym.usr) { return true }
    if sym.name == "==" || sym.name == "!=" {
      let off = token.positionAfterSkippingLeadingTrivia.utf8Offset
      let len = token.trimmedLength.utf8Length
      guard let fqType = session.type(at: off, length: len),
        typeMentionsStubModule(fqType, stubModules: stubModules, allowedOpaqueSpellings: equatableOpaqueSpellings) == nil,
        maskAllowedOpaqueSpellings(fqType, allowedOpaqueSpellings: equatableOpaqueSpellings).contains("__OPAQUE__") else {
        return false
      }
      return true
    }
    return false
  }
  final class TokenCollector: SyntaxVisitor {
    var tokens: [TokenSyntax] = []
    init() { super.init(viewMode: .sourceAccurate) }
    override func visit(_ node: DeclReferenceExprSyntax) -> SyntaxVisitorContinueKind {
      tokens.append(node.baseName); return .visitChildren
    }
    override func visit(_ node: MemberAccessExprSyntax) -> SyntaxVisitorContinueKind {
      tokens.append(node.declName.baseName); return .visitChildren
    }
    override func visit(_ node: BinaryOperatorExprSyntax) -> SyntaxVisitorContinueKind {
      tokens.append(node.operator); return .visitChildren
    }
    override func visit(_ node: PrefixOperatorExprSyntax) -> SyntaxVisitorContinueKind {
      tokens.append(node.operator); return .visitChildren
    }
    override func visit(_ node: IdentifierTypeSyntax) -> SyntaxVisitorContinueKind {
      tokens.append(node.name); return .visitChildren
    }
    override func visit(_ node: MemberTypeSyntax) -> SyntaxVisitorContinueKind {
      tokens.append(node.name); return .visitChildren
    }
  }
  func checkNode(_ node: some SyntaxProtocol, startOffset: Int, endOffset: Int, inOriginal: Bool) throws {
    let collector = TokenCollector()
    collector.walk(node)
    for token in collector.tokens {
      let off = token.positionAfterSkippingLeadingTrivia.utf8Offset
      if let sym = try? session.symbol(at: off) {
        if let mod = sym.moduleName, stubModules.contains(mod), !isAllowedStubSymbol(sym, token: token) {
          throw TranslationError(
            "Verified declaration references symbol '\(sym.name)' from stub module '\(mod)'; stubModules may only satisfy unverified sibling code",
            span: inOriginal ? sourceSpan(of: token, file: file) : nil)
        }
        for sec in sym.secondarySymbols {
          if let mod = sec.moduleName, stubModules.contains(mod), !allowedOpaqueUSRs.contains(sec.usr) {
            throw TranslationError(
              "Verified declaration references symbol '\(sec.name)' from stub module '\(mod)'; stubModules may only satisfy unverified sibling code",
              span: inOriginal ? sourceSpan(of: token, file: file) : nil)
          }
        }
        if let mod = typeMentionsStubModule(sym.type, stubModules: stubModules, allowedOpaqueSpellings: allOpaqueSpellings) {
          throw TranslationError(
            "Verified declaration references type '\(sym.type)' from stub module '\(mod)'; stubModules may only satisfy unverified sibling code",
            span: inOriginal ? sourceSpan(of: token, file: file) : nil)
        }
      }
    }
    for fact in session.report.types where fact.offset >= startOffset && fact.offset + fact.length <= endOffset {
      if let mod = typeMentionsStubModule(fact.type, stubModules: stubModules, allowedOpaqueSpellings: allOpaqueSpellings) {
        throw TranslationError(
          "Verified declaration has expression or variable type '\(fact.type)' from stub module '\(mod)'; stubModules may only satisfy unverified sibling code",
          span: inOriginal ? sourceSpan(of: node, file: file) : nil)
      }
    }
  }
  for fn in raw.functions {
    let isExtern = fn.contracts.contains { $0.kind == "extern" }
    let sigStart = fn.syntax.signature.positionAfterSkippingLeadingTrivia.utf8Offset
    let sigEnd = fn.syntax.signature.endPositionBeforeTrailingTrivia.utf8Offset
    try checkNode(fn.syntax.signature, startOffset: sigStart, endOffset: sigEnd, inOriginal: true)
    if !isExtern, let body = fn.syntax.body {
      try checkNode(body,
        startOffset: body.positionAfterSkippingLeadingTrivia.utf8Offset,
        endOffset: body.endPositionBeforeTrailingTrivia.utf8Offset, inOriginal: true)
    }
  }
  for prop in raw.computedProperties {
    let isExtern = prop.contracts.contains { $0.kind == "extern" }
    if let typeAnn = prop.binding.typeAnnotation {
      try checkNode(typeAnn,
        startOffset: typeAnn.positionAfterSkippingLeadingTrivia.utf8Offset,
        endOffset: typeAnn.endPositionBeforeTrailingTrivia.utf8Offset, inOriginal: true)
    }
    if !isExtern {
      try checkNode(prop.getter,
        startOffset: prop.getter.positionAfterSkippingLeadingTrivia.utf8Offset,
        endOffset: prop.getter.endPositionBeforeTrailingTrivia.utf8Offset, inOriginal: true)
    }
  }
  for ini in raw.initializers {
    let isExtern = ini.contracts.contains { $0.kind == "extern" }
    try checkNode(ini.syntax.signature,
      startOffset: ini.syntax.signature.positionAfterSkippingLeadingTrivia.utf8Offset,
      endOffset: ini.syntax.signature.endPositionBeforeTrailingTrivia.utf8Offset, inOriginal: true)
    if !isExtern, let body = ini.syntax.body {
      try checkNode(body,
        startOffset: body.positionAfterSkippingLeadingTrivia.utf8Offset,
        endOffset: body.endPositionBeforeTrailingTrivia.utf8Offset, inOriginal: true)
    }
  }
  // Also check synthesized specification helpers (covering //@ requires/ensures/invariant/assert/ghost).
  let specTree = try parseSwiftSyntax(specifications.source)
  let helperCollector = FunctionSyntaxCollector()
  helperCollector.walk(specTree)
  let helperNames = Set(specifications.helpers.map(\.name))
  for helperFn in helperCollector.functions where helperNames.contains(helperFn.name.text) {
    try checkNode(helperFn,
      startOffset: helperFn.positionAfterSkippingLeadingTrivia.utf8Offset,
      endOffset: helperFn.endPositionBeforeTrailingTrivia.utf8Offset, inOriginal: false)
  }
}

private struct ModuleTranslation {
  let inputs: [TranslationInput]
  let functionsByIndex: [Int: [VerificationFunction]]
  let nominals: NominalModels
}

private func translateModuleCore(
  sources: [TranslationInput],
  displayPaths: [String: String] = [:],
  moduleName: String,
  textProfile: String,
  context: SwiftCompilationContext = .init(),
  verificationPaths: Set<String>? = nil,
  stubModules: [StubModuleInput] = []
) throws -> ModuleTranslation {
  guard ["asciiNoCR", "opaque"].contains(textProfile) else {
    throw TranslationError("Unsupported textProfile '\(textProfile)' (supported: asciiNoCR, opaque)")
  }
  let baseContext = try SwiftCompiler.resolvedContext(context)
  let directory = FileManager.default.temporaryDirectory.appendingPathComponent("LemmaSwiftModule-\(UUID().uuidString)")
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
  defer { try? FileManager.default.removeItem(at: directory) }
  let compilerContext: SwiftCompilationContext
  if !stubModules.isEmpty {
    let stubDir = directory.appendingPathComponent("__LemmaSwiftStubModules")
    try FileManager.default.createDirectory(at: stubDir, withIntermediateDirectories: true)
    let resolvedArgs = try SwiftCompiler.resolvedContextArguments(baseContext)
    for stub in stubModules {
      let stubExtensions = try collectStubExtensions(in: stub.source)
      try validateStubModuleExtensionsSyntactic(stub, extensions: stubExtensions)
      let stubSourceURL = stubDir.appendingPathComponent("\(stub.name).swift")
      try stub.source.write(to: stubSourceURL, atomically: true, encoding: .utf8)
      try SwiftCompiler.emitStubModule(name: stub.name, sourcePath: stubSourceURL.path,
        outputDirectory: stubDir.path, contextArguments: resolvedArgs)
      try validateStubModuleExtensionsSemantic(stub, extensions: stubExtensions,
        stubSourcePath: stubSourceURL.path, stubDirectory: stubDir.path,
        baseContext: baseContext)
    }
    compilerContext = SwiftCompilationContext(
      arguments: ["-I", stubDir.path] + baseContext.arguments,
      workingDirectory: baseContext.workingDirectory)
  } else {
    compilerContext = baseContext
  }
  let stubModuleNames = Set(stubModules.map(\.name))
  let inputs = sources.sorted { $0.path < $1.path }
  guard Set(inputs.map(\.path)).count == inputs.count else { throw TranslationError("Duplicate module source paths") }
  let selectedPaths = verificationPaths ?? Set(inputs.map(\.path))
  guard selectedPaths.isSubset(of: Set(inputs.map(\.path))) else {
    throw TranslationError("Verification source paths must belong to the compilation source set")
  }
  let displayPath: (TranslationInput) -> String = { displayPaths[$0.path] ?? $0.path }
  // Non-selected sources provide compiler bindings and nominal declarations,
  // but their annotations are not interpreted as verification instructions.
  let raw = try inputs.map { input in
    try selectedPaths.contains(input.path) ? extractModule(source: input.source, file: displayPath(input))
      : RawModule(source: input.source, functions: [])
  }
  let paths = try inputs.map { input -> String in
    guard safeRelativePath(input.path), input.path.hasSuffix(".swift") else { throw TranslationError("Unsafe module source path") }
    let file = directory.appendingPathComponent(input.path)
    try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try input.source.write(to: file, atomically: true, encoding: .utf8)
    return file.path
  }
  // Check the original module once, including files without selected functions.
  // Only then replace these owned temporary copies with SourceKit helper input.
  if let first = paths.first {
    try SwiftCompiler.typecheck(arguments: SwiftCompiler.arguments(sourcePath: first, moduleName: moduleName,
      sourcePaths: paths, context: compilerContext))
    let opaqueProbes = raw.indices.map { i in
      raw[i].opaqueTypes.isEmpty ? "" : opaqueProbeDeclarations(for: raw[i].opaqueTypes, prefix: "__lemma_opaque_check_\(i)").source
    }
    let errInitProbes = raw.indices.map { i in
      externErrorInitProbeDeclarations(for: raw[i].initializers, prefix: "__lemma_err_init_check_\(i)")
    }
    let hasOpaqueProbes = opaqueProbes.contains { !$0.isEmpty }
    let hasErrInitProbes = errInitProbes.contains { !$0.isEmpty }
    if hasOpaqueProbes || hasErrInitProbes {
      var modifiedIndices: [Int] = []
      for index in inputs.indices where !opaqueProbes[index].isEmpty || !errInitProbes[index].isEmpty {
        try (inputs[index].source + opaqueProbes[index] + errInitProbes[index]).write(
          to: URL(fileURLWithPath: paths[index]), atomically: true, encoding: .utf8)
        modifiedIndices.append(index)
      }
      do {
        try SwiftCompiler.typecheck(arguments: SwiftCompiler.arguments(sourcePath: first, moduleName: moduleName,
          sourcePaths: paths, context: compilerContext))
      } catch let error as SwiftCompilerError {
        let label = hasErrInitProbes && !hasOpaqueProbes
          ? "//@ extern error initializer requires an Error-conforming owner type"
          : "Opaque type conformance check failed"
        throw TranslationError("\(label): \(error.description)")
      }
      for index in modifiedIndices {
        try inputs[index].source.write(to: URL(fileURLWithPath: paths[index]), atomically: true, encoding: .utf8)
      }
    }
  }
  let nestedTypes = try NestedTypeScopeTable(files: inputs.map { (displayPath($0), $0.source) })
  let specifications: [SpecificationSource?] = try inputs.indices.map { index in
    selectedPaths.contains(inputs[index].path)
      ? try SpecificationSource(raw: raw[index], file: displayPath(inputs[index]), nestedTypes: nestedTypes)
      : nil
  }
  for index in inputs.indices {
    guard let specification = specifications[index] else { continue }
    try specification.source.write(to: URL(fileURLWithPath: paths[index]), atomically: true, encoding: .utf8)
  }
  var sessions: [Int: CompilerSession] = [:]
  var signatures: [Int: [FunctionSignature]] = [:]
  // Types may live in files without any selected functions. Collect the whole
  // compiler-checked module before mapping any function boundary.
  for index in inputs.indices {
    sessions[index] = try CompilerSession(sourcePath: paths[index], moduleName: moduleName,
      sourcePaths: paths, context: compilerContext)
  }
  let witnessLoader: (() throws -> WitnessTableEvidence)? = inputs.isEmpty ? nil : {
    let silDir = directory.appendingPathComponent("__LemmaSwiftSILGen")
    try FileManager.default.createDirectory(at: silDir, withIntermediateDirectories: true)
    let silPaths = try inputs.map { input -> String in
      let file = silDir.appendingPathComponent(input.path)
      try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
      try input.source.write(to: file, atomically: true, encoding: .utf8)
      return file.path
    }
    let silArgs = try SwiftCompiler.arguments(sourcePath: silPaths[0], moduleName: moduleName,
      sourcePaths: silPaths, context: compilerContext)
    return try SwiftCompiler.emitWitnessTableEvidence(arguments: silArgs)
  }
  let nominals = try NominalModels(sessions: inputs.indices.compactMap { sessions[$0] },
    witnessLoader: witnessLoader)
  for index in inputs.indices {
    guard let session = sessions[index], let specification = specifications[index] else { continue }
    try registerOpaqueTypes(specifications: specification, session: session, nominals: nominals, file: displayPath(inputs[index]))
  }
  if !stubModuleNames.isEmpty {
    for index in inputs.indices {
      guard let session = sessions[index], let specification = specifications[index] else { continue }
      try enforceStubModuleIsolation(raw: raw[index], specifications: specification,
        session: session, stubModules: stubModuleNames, nominals: nominals, file: displayPath(inputs[index]))
    }
  }
  for index in inputs.indices {
    guard let session = sessions[index], let specification = specifications[index] else { continue }
    let file = displayPath(inputs[index])
    let fnSigs = try raw[index].functions.enumerated().map { offset, rawFunction in
      try locating(rawFunction.syntax, file: file) {
        try signature(rawFunction, owner: offset, specifications: specification, session: session, nominals: nominals)
      }
    }
    let propSigs = try raw[index].computedProperties.enumerated().map { offset, rawProp in
      try locating(rawProp.decl, file: file) {
        try propertySignature(rawProp, owner: raw[index].functions.count + offset, specifications: specification, session: session, nominals: nominals)
      }
    }
    let initSigs = try raw[index].initializers.enumerated().map { offset, rawInit in
      try locating(rawInit.syntax, file: file) {
        try initializerSignature(rawInit, owner: raw[index].functions.count + raw[index].computedProperties.count + offset,
          specifications: specification, session: session, nominals: nominals)
      }
    }
    signatures[index] = fnSigs + propSigs + initSigs
  }
  let allSignatures = inputs.indices.flatMap { signatures[$0] ?? [] }
  var functions: [Int: [VerificationFunction]] = [:]
  for index in inputs.indices {
    guard let session = sessions[index], let own = signatures[index], let specification = specifications[index] else { continue }
    functions[index] = try translateFunctions(raw: raw[index], specifications: specification,
      session: session, signatures: own, allSignatures: allSignatures, nominals: nominals,
      textProfile: textProfile, file: displayPath(inputs[index]))
  }
  if !stubModuleNames.isEmpty {
    let allowedOpaqueSpellings = nominals.allOpaqueCanonicalSpellings
    for datatype in nominals.declarations {
      if let shape = try? nominals.catalog.shape(for: datatype.id) {
        for field in shape.fields {
          if let mod = typeMentionsStubModule(field.compilerType, stubModules: stubModuleNames,
            allowedOpaqueSpellings: allowedOpaqueSpellings) {
            throw TranslationError("Modeled type '\(datatype.name)' field '\(field.name)' uses type '\(field.compilerType)' from stub module '\(mod)'")
          }
        }
        for c in shape.cases {
          for p in c.payloads {
            if let mod = typeMentionsStubModule(p.compilerType, stubModules: stubModuleNames,
              allowedOpaqueSpellings: allowedOpaqueSpellings) {
              throw TranslationError("Modeled enum '\(datatype.name)' case '\(c.name)' uses payload type '\(p.compilerType)' from stub module '\(mod)'")
            }
          }
        }
      }
    }
  }
  for session in sessions.values { try session.validateSnapshot() }
  return ModuleTranslation(inputs: inputs, functionsByIndex: functions, nominals: nominals)
}

func translateModule(sources: [TranslationInput], moduleName: String,
  integerModel: String, textProfile: String, context: SwiftCompilationContext = .init(),
  verificationPaths: Set<String>? = nil, stubModules: [StubModuleInput] = []) throws -> [String: String] {
  guard let integer = VerificationIntegerModel(rawValue: integerModel) else {
    throw TranslationError("Unknown integer model: \(integerModel)")
  }
  let translated = try translateModuleCore(
    sources: sources, moduleName: moduleName, textProfile: textProfile,
    context: context, verificationPaths: verificationPaths, stubModules: stubModules)
  var options = DafnyOptions()
  options.integerModel = integer
  options.textProfile = textProfile
  options.includeSupport = false
  options.functions = translated.inputs.indices.flatMap { translated.functionsByIndex[$0] ?? [] }
  options.datatypes = translated.nominals.declarations
  options.opaqueTypes = translated.nominals.opaqueDeclarations
  options.names = translated.nominals.names
  var artifacts = ["__LemmaSwiftSupport.dfy": try emitDafnySupport(options: options)]
  for index in translated.inputs.indices {
    guard let declarations = translated.functionsByIndex[index], !declarations.isEmpty else { continue }
    let path = String(translated.inputs[index].path.dropLast(".swift".count)) + ".dfy"
    artifacts[path] = try emitDafny(declarations, options: options)
  }
  return artifacts
}

private func unwrapParens(_ expr: ExprSyntax) -> ExprSyntax {
  var current = expr
  while let tuple = current.as(TupleExprSyntax.self),
    tuple.elements.count == 1, let only = tuple.elements.first, only.label == nil {
    current = only.expression
  }
  return current
}

private func isMagicSourceLocationDefault(_ expr: ExprSyntax) -> Bool {
  guard let macro = unwrapParens(expr).as(MacroExpansionExprSyntax.self),
    macro.genericArgumentClause == nil,
    macro.arguments.isEmpty,
    macro.trailingClosure == nil,
    macro.additionalTrailingClosures.isEmpty else {
    return false
  }
  return ["file", "fileID", "filePath", "function", "line", "column"].contains(macro.macroName.text)
}

private func containsAutoclosure(_ list: AttributeListSyntax) -> Bool {
  list.contains { element in
    guard case .attribute(let attr) = element else { return false }
    return attr.attributeName.trimmedDescription == "autoclosure"
  }
}

private func unwrapAttributedType(_ syntax: TypeSyntax) -> TypeSyntax {
  var current = syntax
  while let attributed = current.as(AttributedTypeSyntax.self) {
    current = attributed.baseType
  }
  return current
}

private func unwrapOptionalStdlibType(_ syntax: TypeSyntax) -> (inner: TypeSyntax, isOptional: Bool) {
  var current = unwrapAttributedType(syntax)
  var wasOptional = false
  while true {
    if let optional = current.as(OptionalTypeSyntax.self) {
      current = unwrapAttributedType(optional.wrappedType)
      wasOptional = true
      continue
    }
    if let member = current.as(MemberTypeSyntax.self),
      member.baseType.trimmedDescription == "Swift",
      member.name.text == "Optional",
      let args = member.genericArgumentClause?.arguments,
      args.count == 1,
      let inner = args.first?.argument.as(TypeSyntax.self) {
      current = unwrapAttributedType(inner)
      wasOptional = true
      continue
    }
    break
  }
  return (current, wasOptional)
}

private func isCanonicalStdlibType(_ syntax: TypeSyntax, in allowed: Set<String>) -> Bool {
  let inner = unwrapOptionalStdlibType(syntax).inner
  if let member = inner.as(MemberTypeSyntax.self),
    member.genericArgumentClause == nil,
    member.baseType.trimmedDescription == "Swift" {
    return allowed.contains("Swift.\(member.name.text)")
  }
  return false
}

private func isCanonicalStdlibCollection(_ syntax: TypeSyntax, names: Set<String>,
  allowArraySugar: Bool, allowDictSugar: Bool) -> Bool {
  let inner = unwrapOptionalStdlibType(syntax).inner
  if allowArraySugar && inner.is(ArrayTypeSyntax.self) { return true }
  if allowDictSugar && inner.is(DictionaryTypeSyntax.self) { return true }
  if let member = inner.as(MemberTypeSyntax.self),
    member.baseType.trimmedDescription == "Swift" {
    return names.contains("Swift.\(member.name.text)")
  }
  return false
}

private func isSafeOmittedExternDefault(
  _ expr: ExprSyntax,
  parameter: FunctionParameterSyntax,
  bindingType: String?
) -> Bool {
  guard let bindingType else { return false }
  let parsed = Parser.parse(source: "typealias __LemmaType = \(bindingType)")
  guard !parsed.hasError, parsed.statements.count == 1,
    let decl = parsed.statements.first?.item.as(TypeAliasDeclSyntax.self) else {
    return false
  }
  var targetType = unwrapAttributedType(decl.initializer.value)
  let isAutoclosure = containsAutoclosure(parameter.attributes)
    || (parameter.type.as(AttributedTypeSyntax.self).map { containsAutoclosure($0.attributes) } ?? false)
  if isAutoclosure,
    let fn = targetType.as(FunctionTypeSyntax.self),
    fn.parameters.isEmpty,
    fn.effectSpecifiers == nil {
    targetType = unwrapAttributedType(fn.returnClause.type)
  }
  let value = unwrapParens(expr)
  if let macro = value.as(MacroExpansionExprSyntax.self),
    macro.genericArgumentClause == nil,
    macro.arguments.isEmpty,
    macro.trailingClosure == nil,
    macro.additionalTrailingClosures.isEmpty {
    switch macro.macroName.text {
    case "file", "fileID", "filePath", "function":
      return isCanonicalStdlibType(targetType, in: ["Swift.String", "Swift.StaticString"])
    case "line", "column":
      return isCanonicalStdlibType(targetType, in: [
        "Swift.Int", "Swift.UInt", "Swift.Int64", "Swift.Int32", "Swift.Int16", "Swift.Int8",
        "Swift.UInt64", "Swift.UInt32", "Swift.UInt16", "Swift.UInt8",
      ])
    default:
      return false
    }
  }
  if let stringLiteral = value.as(StringLiteralExprSyntax.self),
    stringLiteral.segments.allSatisfy({ $0.is(StringSegmentSyntax.self) }) {
    return isCanonicalStdlibType(targetType, in: ["Swift.String", "Swift.StaticString", "Swift.Substring"])
  }
  if value.is(IntegerLiteralExprSyntax.self) {
    return isCanonicalStdlibType(targetType, in: [
      "Swift.Int", "Swift.UInt", "Swift.Int64", "Swift.Int32", "Swift.Int16", "Swift.Int8",
      "Swift.UInt64", "Swift.UInt32", "Swift.UInt16", "Swift.UInt8", "Swift.Double", "Swift.Float",
    ])
  }
  if value.is(FloatLiteralExprSyntax.self) {
    return isCanonicalStdlibType(targetType, in: ["Swift.Double", "Swift.Float"])
  }
  if let prefix = value.as(PrefixOperatorExprSyntax.self),
    prefix.operator.text == "-" || prefix.operator.text == "+" {
    let operand = unwrapParens(prefix.expression)
    if operand.is(IntegerLiteralExprSyntax.self) {
      return isCanonicalStdlibType(targetType, in: [
        "Swift.Int", "Swift.Int64", "Swift.Int32", "Swift.Int16", "Swift.Int8", "Swift.Double", "Swift.Float",
      ])
    }
    if operand.is(FloatLiteralExprSyntax.self) {
      return isCanonicalStdlibType(targetType, in: ["Swift.Double", "Swift.Float"])
    }
  }
  if value.is(BooleanLiteralExprSyntax.self) {
    return isCanonicalStdlibType(targetType, in: ["Swift.Bool"])
  }
  if value.is(NilLiteralExprSyntax.self) {
    return unwrapOptionalStdlibType(targetType).isOptional
  }
  if let array = value.as(ArrayExprSyntax.self), array.elements.isEmpty {
    return isCanonicalStdlibCollection(targetType, names: ["Swift.Array", "Swift.Set"],
      allowArraySugar: true, allowDictSugar: false)
  }
  if let dict = value.as(DictionaryExprSyntax.self),
    dict.content.as(DictionaryElementListSyntax.self) == nil {
    return isCanonicalStdlibCollection(targetType, names: ["Swift.Dictionary"],
      allowArraySugar: false, allowDictSugar: true)
  }
  return false
}

private func classifyExternParameter(
  _ parameter: FunctionParameterSyntax,
  generics: Set<String>,
  session: CompilerSession,
  nominals: NominalModels,
  ignoreTextParam: Bool
) throws -> (param: VerificationParameter?, spec: ExternParamSpec) {
  if isInOutParameter(parameter) {
    throw TranslationError("inout parameters are not supported on //@ extern declarations")
  }
  let name = parameter.secondName ?? parameter.firstName
  let labelText = parameter.firstName.text == "_" ? nil : parameter.firstName.text
  let defaultExpr = parameter.defaultValue?.value
  let hasMagicDefault = defaultExpr.map(isMagicSourceLocationDefault) ?? false
  let hasAttr = !parameter.attributes.isEmpty || parameter.type.is(AttributedTypeSyntax.self)
  let binding: CompilerSymbol? = name.identifier != nil
    ? (try? session.symbol(at: name.positionAfterSkippingLeadingTrivia.utf8Offset))
    : nil
  let safeOmittedDefault = defaultExpr.map {
    isSafeOmittedExternDefault($0, parameter: parameter, bindingType: binding?.type)
  } ?? false
  let isAutoclosure = containsAutoclosure(parameter.attributes)
    || (parameter.type.as(AttributedTypeSyntax.self).map { containsAutoclosure($0.attributes) } ?? false)
  let acceptsOptional: Bool = {
    if let bindingType = binding?.type {
      let parsed = Parser.parse(source: "typealias __LemmaType = \(bindingType)")
      if !parsed.hasError, parsed.statements.count == 1,
        let decl = parsed.statements.first?.item.as(TypeAliasDeclSyntax.self) {
        var targetType = unwrapAttributedType(decl.initializer.value)
        if isAutoclosure,
          let fn = targetType.as(FunctionTypeSyntax.self),
          fn.parameters.isEmpty, fn.effectSpecifiers == nil {
          targetType = unwrapAttributedType(fn.returnClause.type)
        }
        return unwrapOptionalStdlibType(targetType).isOptional
      }
    }
    return unwrapOptionalStdlibType(unwrapAttributedType(parameter.type)).isOptional
  }()
  if hasMagicDefault || hasAttr || name.identifier == nil {
    return (nil, ExternParamSpec(label: labelText, isModeled: false, type: nil,
      defaultExpr: defaultExpr, hasSafeOmittedDefault: safeOmittedDefault,
      isAutoclosure: isAutoclosure, acceptsOptional: acceptsOptional))
  }
  if let binding,
    let mapped = try? verificationType(binding.type, generics: generics, nominals: nominals),
    !(ignoreTextParam && mapped == .text) {
    return (
      VerificationParameter(id: binding.usr, type: mapped),
      ExternParamSpec(label: labelText, isModeled: true, type: mapped,
        defaultExpr: defaultExpr, hasSafeOmittedDefault: safeOmittedDefault,
        isAutoclosure: isAutoclosure, acceptsOptional: acceptsOptional)
    )
  }
  return (nil, ExternParamSpec(label: labelText, isModeled: false, type: nil,
    defaultExpr: defaultExpr, hasSafeOmittedDefault: safeOmittedDefault,
    isAutoclosure: isAutoclosure, acceptsOptional: acceptsOptional))
}

