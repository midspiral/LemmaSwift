import Foundation
import SwiftSyntax

struct FunctionSignature {
  let raw: RawFunction?
  let rawProperty: RawComputedProperty?
  var rawInitializer: RawInitializer? = nil
  let id: String
  let sourceName: String
  let generics: [String]
  let equatableGenerics: Set<String>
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
  var externParamSpecs: [(label: String?, isModeled: Bool, type: VerificationType?)]? = nil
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

private func SyntaxProtocol(_ node: some SwiftSyntax.SyntaxProtocol) -> SwiftSyntax.SyntaxProtocol { node }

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

private func opaqueProbeDeclarations(for opaqueTypes: [RawOpaqueType], prefix: String) -> (source: String, probes: [SpecificationSource.OpaqueProbe]) {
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
  let raw = try extractModule(source: source, file: file)
  let directory = FileManager.default.temporaryDirectory.appendingPathComponent("LemmaSwift-\(UUID().uuidString)")
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: directory) }
  let input = directory.appendingPathComponent("Input.swift")
  try source.write(to: input, atomically: true, encoding: .utf8)
  try SwiftCompiler.typecheck(arguments: SwiftCompiler.arguments(sourcePath: input.path, moduleName: moduleName))
  let opaqueProbeText = raw.opaqueTypes.isEmpty ? "" : opaqueProbeDeclarations(for: raw.opaqueTypes, prefix: "__lemma_opaque_check").source
  let errInitProbeText = externErrorInitProbeDeclarations(for: raw.initializers, prefix: "__lemma_err_init_check")
  if !opaqueProbeText.isEmpty || !errInitProbeText.isEmpty {
    try (source + opaqueProbeText + errInitProbeText).write(to: input, atomically: true, encoding: .utf8)
    do {
      try SwiftCompiler.typecheck(arguments: SwiftCompiler.arguments(sourcePath: input.path, moduleName: moduleName))
    } catch let error as SwiftCompilerError {
      let label = !errInitProbeText.isEmpty && opaqueProbeText.isEmpty
        ? "//@ extern error initializer requires an Error-conforming owner type"
        : "Opaque type conformance check failed"
      throw TranslationError("\(label): \(error.description)")
    }
  }
  let nestedTypes = try NestedTypeScopeTable(files: [(file, source)])
  let specifications = try SpecificationSource(raw: raw, file: file, nestedTypes: nestedTypes)
  try specifications.source.write(to: input, atomically: true, encoding: .utf8)
  let session = try CompilerSession(sourcePath: input.path, moduleName: moduleName)
  let nominals = try NominalModels(sessions: [session])
  try registerOpaqueTypes(specifications: specifications, session: session, nominals: nominals, file: file)
  let functionSigs = try raw.functions.enumerated().map { offset, rawFunction in
    try locating(rawFunction.syntax, file: file) {
      try signature(rawFunction, owner: offset, specifications: specifications, session: session, nominals: nominals)
    }
  }
  let propertySigs = try raw.computedProperties.enumerated().map { offset, rawProp in
    try locating(rawProp.decl, file: file) {
      try propertySignature(rawProp, owner: raw.functions.count + offset, specifications: specifications, session: session, nominals: nominals)
    }
  }
  let initSigs = try raw.initializers.enumerated().map { offset, rawInit in
    try locating(rawInit.syntax, file: file) {
      try initializerSignature(rawInit, owner: raw.functions.count + raw.computedProperties.count + offset,
        specifications: specifications, session: session, nominals: nominals)
    }
  }
  let signatures = functionSigs + propertySigs + initSigs
  let functions = try translateFunctions(raw: raw, specifications: specifications, session: session,
    signatures: signatures, allSignatures: signatures, nominals: nominals, textProfile: textProfile, file: file)
  return TranslationResult(functions: functions, datatypes: nominals.declarations,
    opaqueTypes: nominals.opaqueDeclarations, names: nominals.names)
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
  let names = sourceFunctionNames(allSignatures)
  let result = try signatures.enumerated().map { index, function in
    let ownerNode: SwiftSyntax.SyntaxProtocol = function.syntaxNode
    let span = sourceSpan(of: ownerNode, file: file)
    return try nominals.withSameTypeSubst(function.sameTypeSubst) {
      do {
      let isExtern = function.contracts.contains { $0.kind == "extern" }
      let generics = Set(function.generics)
      let variables = Dictionary(uniqueKeysWithValues: function.parameters.map { ($0.id, $0.type) })
      var translator = ExpressionTranslator(session: session, generics: generics, functions: ids, variables: variables, nominals: nominals)
      translator.textProfile = textProfile
      translator.displayPath = file
      translator.signaturesByID = signaturesByID
      translator.equatableGenerics = function.equatableGenerics
      translator.permHelperUSR = permHelperUSR
      translator.oldHelperUSR = oldHelperUSR
      translator.indexHelperUSR = indexHelperUSR
      translator.specLengthUSRs = specLengthUSRs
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
      let proof = ProofContext(source: specifications, owner: index, function: function, declarations: functionDeclarations, file: file)
      translator.proofs = proof
      translator.quantifiers = quantifiers
      translator.pureFunctions = Set(allSignatures.filter { $0.contracts.contains { $0.kind == "pure" } }.map(\.id))
      translator.implicitUnwraps = Set(allSignatures.compactMap { sig -> String? in
        guard let fn = sig.raw?.syntax,
          fn.signature.returnClause?.type.is(ImplicitlyUnwrappedOptionalTypeSyntax.self) == true else { return nil }
        return sig.id
      })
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
        let bodyStatements: CodeBlockItemListSyntax
        if let rawFn = function.raw {
          guard let body = rawFn.syntax.body else { throw TranslationError("A verified function needs a body") }
          bodyStatements = body.statements
        } else {
          bodyStatements = function.rawProperty!.getter
        }
        loweredBody = try translator.statements(bodyStatements, resultType: function.resultType,
          implicitReturn: function.resultType != .void)
      }
      var result = VerificationFunction(
        id: function.id, sourceName: function.sourceName, generics: function.generics,
        parameters: function.parameters, resultType: function.resultType,
        requires: requires, ensures: ensures,
        body: loweredBody)
      result.isPure = translator.pureFunctions.contains(function.id)
      result.isExtern = isExtern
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
  session: CompilerSession, nominals: NominalModels) throws -> (sameType: [String: VerificationType], equatable: Set<String>) {
  var sameType: [String: VerificationType] = [:]
  var equatable: Set<String> = []
  let allowedConformances: Set<String> = ["Equatable", "Swift.Equatable", "Hashable", "Swift.Hashable"]
  var parent = node.parent
  while let current = parent {
    if let ext = current.as(ExtensionDeclSyntax.self), let whereClause = ext.genericWhereClause {
      for req in whereClause.requirements {
        if let conformance = req.requirement.as(ConformanceRequirementSyntax.self),
           let left = conformance.leftType.as(IdentifierTypeSyntax.self),
           left.genericArgumentClause == nil,
           let name = try? swiftIdentifier(left.name),
           ownerGenerics.contains(name),
           allowedConformances.contains(conformance.rightType.trimmedDescription) {
          equatable.insert(name)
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
  return (sameType, equatable)
}

func signature(_ raw: RawFunction, owner: Int, specifications: SpecificationSource,
  session: CompilerSession, nominals: NominalModels) throws -> FunctionSignature {
  let syntax = raw.syntax
  var generics = try syntax.genericParameterClause?.parameters.map { try swiftIdentifier($0.name) } ?? []
  var equatableGenerics = equatableGenericParameters(syntax.genericParameterClause, whereClause: syntax.genericWhereClause)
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
  }
  let effectiveOwnerID = ownerTypeID ?? externalOwner?.id
  let scope = Set(generics)
  if isMutating {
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
  if isMutating && raw.contracts.contains(where: { $0.kind == "pure" }) {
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
  let isExtern = raw.contracts.contains { $0.kind == "extern" }
  var externSpecs: [(label: String?, isModeled: Bool, type: VerificationType?)]? = isExtern ? [] : nil
  for parameter in syntax.signature.parameterClause.parameters {
    let name = parameter.secondName ?? parameter.firstName
    let labelText = parameter.firstName.text == "_" ? nil : parameter.firstName.text
    if isExtern {
      let hasSpecialDefault = parameter.defaultValue != nil
      let hasAttr = !parameter.attributes.isEmpty || parameter.type.is(AttributedTypeSyntax.self)
      if hasSpecialDefault || hasAttr || name.identifier == nil {
        externSpecs?.append((label: labelText, isModeled: false, type: nil))
        continue
      }
      let binding = try session.symbol(at: name.positionAfterSkippingLeadingTrivia.utf8Offset)
      if let mapped = try? verificationType(binding.type, generics: scope, nominals: nominals) {
        parameters.append(VerificationParameter(id: binding.usr, type: mapped))
        externSpecs?.append((label: labelText, isModeled: true, type: mapped))
      } else {
        externSpecs?.append((label: labelText, isModeled: false, type: nil))
      }
    } else {
      guard name.identifier != nil else { throw TranslationError("Parameters must be named") }
      let binding = try session.symbol(at: name.positionAfterSkippingLeadingTrivia.utf8Offset)
      parameters.append(VerificationParameter(id: binding.usr,
        type: try verificationType(binding.type, generics: scope, nominals: nominals)))
    }
  }
  let hasThrows = syntax.signature.effectSpecifiers?.throwsClause != nil
  let isNeverExtern = isExtern && !hasThrows
    && ["Never", "Swift.Never"].contains(syntax.signature.returnClause?.type.trimmedDescription ?? "")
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
  return FunctionSignature(raw: raw, rawProperty: nil, id: function.usr, sourceName: resolvedSourceName,
    generics: generics, equatableGenerics: equatableGenerics, parameters: parameters,
    resultType: resultType, errorType: errorType, ownerTypeID: effectiveOwnerID, isStatic: isStatic, isMutating: isMutating,
    isComputedProperty: false, isNever: isNeverExtern, externParamSpecs: externSpecs, sameTypeSubst: extSameType,
    receiverID: receiverID, contracts: raw.contracts)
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
  let rawOwnerGenerics = ownerTypeID.flatMap { nominals.catalog.types[$0]?.genericParameters } ?? []
  let extConstraints = try enclosingExtensionConstraints(raw.decl, ownerGenerics: rawOwnerGenerics,
    session: session, nominals: nominals)
  let ownerGenerics = rawOwnerGenerics.filter { extConstraints.sameType[$0] == nil }
  let ownerEquatableGenerics = (ownerTypeID.flatMap { nominals.catalog.types[$0]?.equatableGenerics } ?? [])
    .union(extConstraints.equatable)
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
    let resultType = try verificationType(resultSymbol.type, generics: scope, nominals: nominals)
    return FunctionSignature(raw: nil, rawProperty: raw, id: property.usr, sourceName: raw.name.text,
      generics: ownerGenerics, equatableGenerics: ownerEquatableGenerics, parameters: parameters, resultType: resultType,
      errorType: nil, ownerTypeID: effectiveOwnerID, isStatic: isStatic, isMutating: false,
      isComputedProperty: true, sameTypeSubst: extConstraints.sameType, receiverID: receiverID, contracts: raw.contracts)
  }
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
    var externSpecs: [(label: String?, isModeled: Bool, type: VerificationType?)] = []
    for parameter in syntax.signature.parameterClause.parameters {
      let name = parameter.secondName ?? parameter.firstName
      let labelText = parameter.firstName.text == "_" ? nil : parameter.firstName.text
      let hasSpecialDefault = parameter.defaultValue != nil
      let hasAttr = !parameter.attributes.isEmpty || parameter.type.is(AttributedTypeSyntax.self)
      if hasSpecialDefault || hasAttr || name.identifier == nil {
        externSpecs.append((label: labelText, isModeled: false, type: nil))
        continue
      }
      let binding = try session.symbol(at: name.positionAfterSkippingLeadingTrivia.utf8Offset)
      if let mapped = try? verificationType(binding.type, generics: [], nominals: nominals),
        (hasContracts || mapped != .text) {
        parameters.append(VerificationParameter(id: binding.usr, type: mapped))
        externSpecs.append((label: labelText, isModeled: true, type: mapped))
      } else {
        externSpecs.append((label: labelText, isModeled: false, type: nil))
      }
    }
    return FunctionSignature(raw: nil, rawProperty: nil, rawInitializer: raw, id: initSym.usr, sourceName: "init",
      generics: [], equatableGenerics: [], parameters: parameters, resultType: .anyError,
      errorType: nil, ownerTypeID: rawOwnerTypeID, isStatic: true, isMutating: false,
      isComputedProperty: false, isInitializer: true, isFailableInit: false,
      externParamSpecs: externSpecs, sameTypeSubst: [:], receiverID: nil, contracts: raw.contracts)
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
  let extConstraints: (sameType: [String: VerificationType], equatable: Set<String>)
  let selfType: VerificationType
  if isModeledNominal, let id = rawOwnerTypeID, let decl = ownerDecl {
    ownerTypeID = id
    rawGenerics = decl.genericParameters
    ownerEquatableBase = decl.equatableGenerics
    extConstraints = try enclosingExtensionConstraints(syntax, ownerGenerics: rawGenerics,
      session: session, nominals: nominals)
    selfType = try nominals.reference(ownerTypeID, arguments: rawGenerics.map { extConstraints.sameType[$0] ?? .parameter($0) })
  } else if let ext = externalOwner, ext.type == .data {
    ownerTypeID = ext.id
    rawGenerics = []
    ownerEquatableBase = []
    extConstraints = (sameType: [:], equatable: [])
    selfType = .data
  } else {
    throw TranslationError("Verified initializers require a modeled struct, enum, or Foundation.Data owner")
  }
  let generics = rawGenerics.filter { extConstraints.sameType[$0] == nil }
  let equatableGenerics = ownerEquatableBase.union(extConstraints.equatable)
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
    return FunctionSignature(raw: nil, rawProperty: nil, rawInitializer: raw, id: initSym.usr, sourceName: "init",
      generics: generics, equatableGenerics: equatableGenerics, parameters: parameters, resultType: resultType,
      errorType: nil, ownerTypeID: ownerTypeID, isStatic: true, isMutating: false,
      isComputedProperty: false, isInitializer: true, isFailableInit: isFailable, sameTypeSubst: extConstraints.sameType,
      receiverID: receiverID, contracts: raw.contracts)
  }
}

private func lowerDataInitializerBody(_ body: CodeBlockSyntax, receiverID: String, isFailable: Bool,
  translator: inout ExpressionTranslator) throws -> [VerificationStatement] {
  let returnType: VerificationType = isFailable ? .optional(.data) : .data
  translator.dataInitTarget = (receiverID, isFailable)
  translator.selfParam = (receiverID, "#ext:Foundation.Data", .data)
  translator.variables[receiverID] = .data
  var output: [VerificationStatement] = [.declare(receiverID, .data)]
  output += try translator.statements(body.statements, resultType: returnType, implicitReturn: false)
  let finalResult: VerificationExpression = isFailable
    ? .builtin("optional.some", [.variable(receiverID, .data)], .optional(.data))
    : .variable(receiverID, .data)
  output.append(.returned(finalResult))
  return output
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
    enumOut += try translator.statements(body.statements, resultType: initReturnType, implicitReturn: false)
    let finalResult: VerificationExpression = isFailable
      ? .builtin("optional.some", [.variable(receiverID, selfType)], .optional(selfType))
      : .variable(receiverID, selfType)
    enumOut.append(.returned(finalResult))
    return enumOut
  }
  let constructor = try translator.nominals.substitutedConstructors(for: ownerTypeID, arguments: ownerArgs)[0]
  let items = Array(body.statements)
  var output: [VerificationStatement] = []
  var consumed = 0

  // Allow leading prelude statements (local bindings, guard-return-nil checks,
  // runtime assertions, and void/never extern checks) before `self.init(...)`
  // or stored-field initialization.
  while consumed < items.count {
    let item = items[consumed]
    let expr = item.item.as(ExprSyntax.self) ?? item.item.as(ExpressionStmtSyntax.self)?.expression
    if let call = expr?.as(FunctionCallExprSyntax.self),
      let member = call.calledExpression.as(MemberAccessExprSyntax.self),
      member.declName.baseName.text == "init",
      let baseRef = member.base?.as(DeclReferenceExprSyntax.self), baseRef.baseName.text == "self" {
      break
    }
    if let assignment = expr?.as(InfixOperatorExprSyntax.self),
      assignment.operator.is(AssignmentExprSyntax.self) {
      break
    }
    let isBoolGuard = item.item.as(GuardStmtSyntax.self).map { g in
      g.conditions.allSatisfy { $0.condition.is(ExprSyntax.self) }
    } ?? false
    if item.item.is(VariableDeclSyntax.self)
      || isBoolGuard
      || expr?.is(FunctionCallExprSyntax.self) == true {
      output += try translator.statements([item],
        resultType: isFailable ? .optional(selfType) : selfType, implicitReturn: false)
      consumed += 1
    } else {
      break
    }
  }

  // Handle delegating `self.init(...)`.
  if consumed < items.count,
    let expr = items[consumed].item.as(ExprSyntax.self) ?? items[consumed].item.as(ExpressionStmtSyntax.self)?.expression,
    let call = expr.as(FunctionCallExprSyntax.self),
    let member = call.calledExpression.as(MemberAccessExprSyntax.self),
    member.declName.baseName.text == "init",
    let baseRef = member.base?.as(DeclReferenceExprSyntax.self), baseRef.baseName.text == "self" {
    let initToken = member.declName.baseName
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
          absent: [.returned(.builtin("optional.none", [], .optional(selfType)))])))
        // Return early for simple delegating failable init if no more statements.
        if consumed + 1 == items.count {
          return Array(output.dropLast(2)) + [.returned(optExpr)]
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
    consumed += 1
  } else {
    // Collect leading direct stored-field assignments (`field = expr` or `self.field = expr`).
    var assigned: [String: VerificationExpression] = [:]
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
      let rhs = try translator.expression(assignment.rightOperand, expected: field.type)
      let tmpID = "#init_f:\(token.positionAfterSkippingLeadingTrivia.utf8Offset)"
      output.append(.bind(tmpID, field.type, rhs))
      assigned[field.id] = .variable(tmpID, field.type)
      consumed += 1
    }
    // Fill any remaining stored fields from their default initializers if declared in the same session.
    var fieldExprs: [VerificationExpression] = []
    var missingFields = false
    for field in constructor.fields {
      if let expr = assigned[field.id] {
        fieldExprs.append(expr)
      } else if let shapeField = shape.fields.first(where: { $0.id == field.id }),
        let defaultInit = shapeField.initializer {
        var defaultTranslator = ExpressionTranslator(session: shape.declaration.session,
          generics: translator.generics, functions: translator.functions, variables: [:], nominals: translator.nominals)
        defaultTranslator.textProfile = translator.textProfile
        defaultTranslator.displayPath = translator.displayPath
        defaultTranslator.signaturesByID = translator.signaturesByID
        defaultTranslator.equatableGenerics = translator.equatableGenerics
        let expr = try defaultTranslator.expression(defaultInit, expected: field.type)
        fieldExprs.append(expr)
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
        } else if let shapeField = shape.fields.first(where: { $0.id == field.id }),
          let defaultInit = shapeField.initializer {
          var defaultTranslator = ExpressionTranslator(session: shape.declaration.session,
            generics: translator.generics, functions: translator.functions, variables: [:], nominals: translator.nominals)
          defaultTranslator.textProfile = translator.textProfile
          defaultTranslator.displayPath = translator.displayPath
          defaultTranslator.signaturesByID = translator.signaturesByID
          defaultTranslator.equatableGenerics = translator.equatableGenerics
          let expr = try defaultTranslator.expression(defaultInit, expected: field.type)
          output.append(.bind(localID, field.type, expr))
        } else {
          output.append(.declare(localID, field.type))
        }
      }
      translator.initFieldLocals = fieldLocals
      let resultType: VerificationType = isFailable ? .optional(selfType) : selfType
      output += try translator.statements(remaining, resultType: resultType, implicitReturn: false)
      translator.initFieldLocals = [:]
      let built = VerificationExpression.construct(
        constructor.id,
        constructor.fields.map { .variable(fieldLocals[$0.id]!, $0.type) },
        selfType)
      output.append(.bind(receiverID, selfType, built))
      let finalSelf: VerificationExpression = isFailable
        ? .builtin("optional.some", [.variable(receiverID, selfType)], resultType)
        : .variable(receiverID, selfType)
      output.append(.returned(finalSelf))
      return output
    }
    output.append(.bind(receiverID, selfType, .construct(constructor.id, fieldExprs, selfType)))
  }

  translator.variables[receiverID] = selfType
  let resultType: VerificationType = isFailable ? .optional(selfType) : selfType
  let remaining = items.dropFirst(consumed)
  if !remaining.isEmpty {
    output += try translator.statements(remaining, resultType: resultType, implicitReturn: false)
  }
  let finalSelf: VerificationExpression = isFailable
    ? .builtin("optional.some", [.variable(receiverID, selfType)], resultType)
    : .variable(receiverID, selfType)
  output.append(.returned(finalSelf))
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

private let forbiddenStubExtensionTypes: Set<String> = [
  "Int", "Int8", "Int16", "Int32", "Int64",
  "UInt", "UInt8", "UInt16", "UInt32", "UInt64",
  "Bool", "String", "Substring", "Character", "UnicodeScalar",
  "Array", "ArraySlice", "Set", "Dictionary", "Optional", "Result",
  "Data", "UUID", "Range", "ClosedRange",
  "Sequence", "Collection", "Equatable", "Hashable", "Comparable", "Error",
]

private func validateStubModuleExtensions(_ stub: StubModuleInput) throws {
  let parsed = try parseSwiftSyntax(stub.source)
  final class ExtChecker: SyntaxVisitor {
    var violation: String?
    init() { super.init(viewMode: .sourceAccurate) }
    override func visit(_ node: ExtensionDeclSyntax) -> SyntaxVisitorContinueKind {
      if violation != nil { return .skipChildren }
      let raw = node.extendedType.trimmedDescription
      let baseName: String
      if let ident = node.extendedType.as(IdentifierTypeSyntax.self) {
        baseName = ident.name.text
      } else if let member = node.extendedType.as(MemberTypeSyntax.self),
        ["Swift", "Foundation"].contains(member.baseType.trimmedDescription) {
        baseName = member.name.text
      } else {
        baseName = raw
      }
      if forbiddenStubExtensionTypes.contains(baseName) {
        violation = raw
        return .skipChildren
      }
      return .skipChildren
    }
  }
  let checker = ExtChecker()
  checker.walk(parsed)
  if let bad = checker.violation {
    throw TranslationError("Stub module '\(stub.name)' (\(stub.path)) may not extend modeled stdlib/Foundation type '\(bad)'")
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
      let afterOK = range.upperBound == masked.endIndex
        || !isIdent(masked[range.upperBound])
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
  func isAllowedStubSymbol(_ sym: CompilerSymbol) -> Bool {
    if allowedOpaqueUSRs.contains(sym.usr) { return true }
    if (sym.name == "==" || sym.name == "!="),
      typeMentionsStubModule(sym.type, stubModules: stubModules, allowedOpaqueSpellings: equatableOpaqueSpellings) == nil {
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
        if let mod = sym.moduleName, stubModules.contains(mod), !isAllowedStubSymbol(sym) {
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

func translateModule(sources: [TranslationInput], moduleName: String,
  integerModel: String, textProfile: String, context: SwiftCompilationContext = .init(),
  verificationPaths: Set<String>? = nil, stubModules: [StubModuleInput] = []) throws -> [String: String] {
  guard let integer = VerificationIntegerModel(rawValue: integerModel) else {
    throw TranslationError("Unknown integer model: \(integerModel)")
  }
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
      try validateStubModuleExtensions(stub)
      let stubSourceURL = stubDir.appendingPathComponent("\(stub.name).swift")
      try stub.source.write(to: stubSourceURL, atomically: true, encoding: .utf8)
      try SwiftCompiler.emitStubModule(name: stub.name, sourcePath: stubSourceURL.path,
        outputDirectory: stubDir.path, contextArguments: resolvedArgs)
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
  // Non-selected sources provide compiler bindings and nominal declarations,
  // but their annotations are not interpreted as verification instructions.
  let raw = try inputs.map { input in
    try selectedPaths.contains(input.path) ? extractModule(source: input.source, file: input.path)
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
    let hasOpaqueProbes = raw.contains { !$0.opaqueTypes.isEmpty }
    let hasErrInitProbes = raw.contains { r in r.initializers.contains { $0.contracts.contains { $0.kind == "extern" } } }
    if hasOpaqueProbes || hasErrInitProbes {
      var modifiedIndices: [Int] = []
      for index in inputs.indices {
        let opaqueProbeText = raw[index].opaqueTypes.isEmpty ? "" : opaqueProbeDeclarations(for: raw[index].opaqueTypes, prefix: "__lemma_opaque_check_\(index)").source
        let errInitProbeText = externErrorInitProbeDeclarations(for: raw[index].initializers, prefix: "__lemma_err_init_check_\(index)")
        if !opaqueProbeText.isEmpty || !errInitProbeText.isEmpty {
          try (inputs[index].source + opaqueProbeText + errInitProbeText).write(to: URL(fileURLWithPath: paths[index]), atomically: true, encoding: .utf8)
          modifiedIndices.append(index)
        }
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
  let nestedTypes = try NestedTypeScopeTable(files: inputs.map { ($0.path, $0.source) })
  let specifications: [SpecificationSource?] = try inputs.indices.map { index in
    selectedPaths.contains(inputs[index].path) ? try SpecificationSource(raw: raw[index], file: inputs[index].path, nestedTypes: nestedTypes) : nil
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
    let session = try CompilerSession(sourcePath: paths[index], moduleName: moduleName,
      sourcePaths: paths, context: compilerContext)
    sessions[index] = session
  }
  let nominals = try NominalModels(sessions: inputs.indices.compactMap { sessions[$0] })
  for index in inputs.indices {
    guard let session = sessions[index], let specification = specifications[index] else { continue }
    try registerOpaqueTypes(specifications: specification, session: session, nominals: nominals, file: inputs[index].path)
  }
  if !stubModuleNames.isEmpty {
    for index in inputs.indices {
      guard let session = sessions[index], let specification = specifications[index] else { continue }
      try enforceStubModuleIsolation(raw: raw[index], specifications: specification,
        session: session, stubModules: stubModuleNames, nominals: nominals, file: inputs[index].path)
    }
  }
  for index in inputs.indices {
    guard let session = sessions[index], let specification = specifications[index] else { continue }
    let file = inputs[index].path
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
      textProfile: textProfile, file: inputs[index].path)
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
  var options = DafnyOptions()
  options.integerModel = integer
  options.textProfile = textProfile
  options.includeSupport = false
  options.functions = inputs.indices.flatMap { functions[$0] ?? [] }
  options.datatypes = nominals.declarations
  options.opaqueTypes = nominals.opaqueDeclarations
  options.names = nominals.names
  var artifacts = ["__LemmaSwiftSupport.dfy": try emitDafnySupport(options: options)]
  for index in inputs.indices {
    guard let declarations = functions[index], !declarations.isEmpty else { continue }
    let path = String(inputs[index].path.dropLast(".swift".count)) + ".dfy"
    artifacts[path] = try emitDafny(declarations, options: options)
  }
  for session in sessions.values { try session.validateSnapshot() }
  return artifacts
}

// MARK: - SourceKit specification-query helpers

struct GeneratedQuantifier {
  let kind: QuantifierKind
  let domain: VerificationType
  let nameOffset: Int
}

struct NestedTypeScopeTable {
  struct Entry: Hashable {
    let name: String
    let file: String
    let isPrivate: Bool
  }

  let membersByOwner: [String: [Entry]]
  let genericOwners: Set<String>

  init(files: [(file: String, source: String)] = []) throws {
    var membersByOwner: [String: [Entry]] = [:]
    var genericOwners: Set<String> = []
    for (file, source) in files {
      let tree = try parseSwiftSyntax(source)
      let visitor = Visitor(file: file)
      visitor.walk(tree)
      for (owner, entries) in visitor.membersByOwner {
        membersByOwner[owner, default: []].append(contentsOf: entries)
      }
      genericOwners.formUnion(visitor.genericOwners)
    }
    self.membersByOwner = membersByOwner
    self.genericOwners = genericOwners
  }

  func ancestorQualifiers(ownerName: String?, file: String) -> [String: String] {
    guard let ownerName else { return [:] }
    let parts = ownerName.split(separator: ".").map(String.init)
    guard parts.count > 1 else { return [:] }
    var excluded = Set<String>([parts.last!])
    if let ownMembers = membersByOwner[ownerName] {
      for entry in ownMembers where !entry.isPrivate || entry.file == file {
        excluded.insert(entry.name)
      }
    }
    var qualifiers: [String: String] = [:]
    for depth in stride(from: parts.count - 1, through: 1, by: -1) {
      let ancestor = parts[0..<depth].joined(separator: ".")
      if genericOwners.contains(ancestor) { continue }
      guard let entries = membersByOwner[ancestor] else { continue }
      for entry in entries where !entry.isPrivate || entry.file == file {
        guard !excluded.contains(entry.name), qualifiers[entry.name] == nil else { continue }
        qualifiers[entry.name] = "\(ancestor).\(entry.name)"
      }
    }
    return qualifiers
  }

  func qualifyEdits(in syntax: some SyntaxProtocol, start: Int, existingEdits: [SourceEdit],
    ownerName: String?, file: String) -> [SourceEdit] {
    let qualifiers = ancestorQualifiers(ownerName: ownerName, file: file)
    guard !qualifiers.isEmpty else { return [] }
    let collector = TypeQualificationCollector(qualifiers: qualifiers)
    collector.walk(syntax)
    var edits: [SourceEdit] = []
    for (rangeInFile, replacement) in collector.replacements {
      let rel = (rangeInFile.lowerBound - start)..<(rangeInFile.upperBound - start)
      guard rel.lowerBound >= 0 else { continue }
      let overlaps = existingEdits.contains { existing in
        !(rel.upperBound <= existing.range.lowerBound || existing.range.upperBound <= rel.lowerBound)
      }
      if !overlaps {
        edits.append(SourceEdit(range: rel, replacement: replacement))
      }
    }
    return edits
  }

  func qualifyTypeSyntax(_ typeSyntax: TypeSyntax, ownerName: String?, file: String) -> String {
    let qualifiers = ancestorQualifiers(ownerName: ownerName, file: file)
    guard !qualifiers.isEmpty else { return typeSyntax.trimmedDescription }
    let start = typeSyntax.positionAfterSkippingLeadingTrivia.utf8Offset
    let edits = qualifyEdits(in: typeSyntax, start: start, existingEdits: [], ownerName: ownerName, file: file)
    guard !edits.isEmpty else { return typeSyntax.trimmedDescription }
    return EditedSource(original: typeSyntax.trimmedDescription, edits: edits).text
  }

  private final class TypeQualificationCollector: SyntaxVisitor {
    let qualifiers: [String: String]
    var replacements: [(Range<Int>, String)] = []

    init(qualifiers: [String: String]) {
      self.qualifiers = qualifiers
      super.init(viewMode: .sourceAccurate)
    }

    override func visit(_ node: IdentifierTypeSyntax) -> SyntaxVisitorContinueKind {
      if let qualified = qualifiers[node.name.text] {
        let range = node.name.positionAfterSkippingLeadingTrivia.utf8Offset..<node.name.endPositionBeforeTrailingTrivia.utf8Offset
        replacements.append((range, qualified))
      }
      return .visitChildren
    }
  }

  private final class Visitor: SyntaxVisitor {
    let file: String
    var scope: [String] = []
    var membersByOwner: [String: [Entry]] = [:]
    var genericOwners: Set<String> = []

    init(file: String) {
      self.file = file
      super.init(viewMode: .sourceAccurate)
    }

    private func record(_ name: String, modifiers: DeclModifierListSyntax, isGeneric: Bool) {
      if !scope.isEmpty {
        let owner = scope.joined(separator: ".")
        let isPrivate = modifiers.contains { $0.name.text == "private" }
        membersByOwner[owner, default: []].append(Entry(name: name, file: file, isPrivate: isPrivate))
      }
      scope.append(name)
      if isGeneric {
        genericOwners.insert(scope.joined(separator: "."))
      }
    }

    override func visit(_ node: StructDeclSyntax) -> SyntaxVisitorContinueKind {
      record(node.name.text, modifiers: node.modifiers, isGeneric: node.genericParameterClause != nil)
      return .visitChildren
    }
    override func visitPost(_ node: StructDeclSyntax) { scope.removeLast() }

    override func visit(_ node: EnumDeclSyntax) -> SyntaxVisitorContinueKind {
      record(node.name.text, modifiers: node.modifiers, isGeneric: node.genericParameterClause != nil)
      return .visitChildren
    }
    override func visitPost(_ node: EnumDeclSyntax) { scope.removeLast() }

    override func visit(_ node: ClassDeclSyntax) -> SyntaxVisitorContinueKind {
      record(node.name.text, modifiers: node.modifiers, isGeneric: node.genericParameterClause != nil)
      return .visitChildren
    }
    override func visitPost(_ node: ClassDeclSyntax) { scope.removeLast() }

    override func visit(_ node: TypeAliasDeclSyntax) -> SyntaxVisitorContinueKind {
      if !scope.isEmpty {
        let owner = scope.joined(separator: ".")
        let isPrivate = node.modifiers.contains { $0.name.text == "private" }
        membersByOwner[owner, default: []].append(Entry(name: node.name.text, file: file, isPrivate: isPrivate))
      }
      return .skipChildren
    }

    override func visit(_ node: ExtensionDeclSyntax) -> SyntaxVisitorContinueKind {
      let extParts = node.extendedType.trimmedDescription.split(separator: ".").map(String.init)
      scope.append(contentsOf: extParts)
      return .visitChildren
    }
    override func visitPost(_ node: ExtensionDeclSyntax) {
      let count = node.extendedType.trimmedDescription.split(separator: ".").count
      scope.removeLast(count)
    }
  }
}

struct SpecificationSource {
  struct GhostClause {
    let offset: Int
    let insertion: Int
    let isDecl: Bool
    let name: String
    let typeAnnotation: String?
    let swiftStmt: String
  }
  struct Helper {
    let annotation: SourceAnnotation
    let owner: Int
    let name: String
    let resultName: String
    let marker: String?
    let ghost: GhostClause?
    let precedingGhosts: [GhostClause]
    let start: Int
    let edited: EditedSource
  }
  struct OpaqueProbe {
    let opaque: RawOpaqueType
    let name: String
  }
  let source: String
  let helpers: [Helper]
  let opaqueProbes: [OpaqueProbe]
  let quantifierHelpers: [GeneratedQuantifier]
  let permHelperOffset: Int
  let oldHelperOffset: Int
  let indexHelperOffset: Int
  let specLengthOffsets: [Int]
  let annotations: SourceAnnotations
  let prefix: String
  let originalTree: SourceFileSyntax
  let file: String

  init(raw: RawModule, file: String = "<input>", nestedTypes: NestedTypeScopeTable = try! NestedTypeScopeTable()) throws {
    let tree = try parseSwiftSyntax(raw.source)
    originalTree = tree
    self.file = file
    annotations = try SourceAnnotations(source: raw.source, tree: tree, file: file)
    prefix = "__lemma_" + UUID().uuidString.replacingOccurrences(of: "-", with: "")
    var source = raw.source
    var helpers: [Helper] = []
    var quantifierHelpers: [GeneratedQuantifier] = []
    for kind in QuantifierKind.allCases {
      for domain in QuantifierDomain.allCases {
        let name = quantifierHelperName(prefix: prefix, kind: kind, domain: domain)
        let declaration = "\nfunc \(name)(_ predicate: (Swift.Int) -> Swift.Bool) -> Swift.Bool { true }\n"
        let tree = try parseSwiftSyntax(declaration)
        guard let function = tree.statements.first?.item.as(FunctionDeclSyntax.self) else {
          throw TranslationError("Invalid generated quantifier declaration")
        }
        // Record the compiler-query position at generation, not by later name matching.
        let nameOffset = source.utf8.count + function.name.positionAfterSkippingLeadingTrivia.utf8Offset
        quantifierHelpers.append(GeneratedQuantifier(kind: kind, domain: domain.verificationType, nameOffset: nameOffset))
        source += declaration
      }
    }
    let permDecl = "\nfunc \(prefix)_perm<__LemmaElem>(_ a: [__LemmaElem], _ b: [__LemmaElem]) -> Swift.Bool { true }\n"
    let permTree = try parseSwiftSyntax(permDecl)
    guard let permFn = permTree.statements.first?.item.as(FunctionDeclSyntax.self) else {
      throw TranslationError("Invalid generated perm declaration")
    }
    permHelperOffset = source.utf8.count + permFn.name.positionAfterSkippingLeadingTrivia.utf8Offset
    source += permDecl
    let oldDecl = "\nfunc \(prefix)_old<__LemmaOld>(_ value: __LemmaOld) -> __LemmaOld { value }\n"
    let oldTree = try parseSwiftSyntax(oldDecl)
    guard let oldFn = oldTree.statements.first?.item.as(FunctionDeclSyntax.self) else {
      throw TranslationError("Invalid generated old declaration")
    }
    oldHelperOffset = source.utf8.count + oldFn.name.positionAfterSkippingLeadingTrivia.utf8Offset
    source += oldDecl
    let indexDecl = "\nprivate let \(prefix)_index: Swift.Int = 0\n"
    let indexTree = try parseSwiftSyntax(indexDecl)
    guard let indexVar = indexTree.statements.first?.item.as(VariableDeclSyntax.self),
      let indexPat = indexVar.bindings.first?.pattern.as(IdentifierPatternSyntax.self) else {
      throw TranslationError("Invalid generated index declaration")
    }
    indexHelperOffset = source.utf8.count + indexPat.identifier.positionAfterSkippingLeadingTrivia.utf8Offset
    source += indexDecl
    var lengthOffsets: [Int] = []
    for stdType in ["Swift.Array", "Swift.Set", "Swift.Dictionary", "Swift.String"] {
      let extDecl = "\nprivate extension \(stdType) { var length: Swift.Int { 0 } }\n"
      let extTree = try parseSwiftSyntax(extDecl)
      if let ext = extTree.statements.first?.item.as(ExtensionDeclSyntax.self),
        let prop = ext.memberBlock.members.first?.decl.as(VariableDeclSyntax.self),
        let pattern = prop.bindings.first?.pattern.as(IdentifierPatternSyntax.self) {
        lengthOffsets.append(source.utf8.count + pattern.identifier.positionAfterSkippingLeadingTrivia.utf8Offset)
      }
      source += extDecl
    }
    specLengthOffsets = lengthOffsets
    for (owner, function) in raw.functions.enumerated() {
      let isExtern = function.contracts.contains { $0.kind == "extern" }
      let isNeverExtern = isExtern && function.syntax.signature.effectSpecifiers?.throwsClause == nil
        && ["Never", "Swift.Never"].contains(function.syntax.signature.returnClause?.type.trimmedDescription ?? "")
      let sites = ProofSites(function: function.syntax, annotations: annotations, includeBody: !isExtern)
      // A compiler-typed value probe supplies the result type without parsing
      // SourceKit's display signature or resolving a source type name ourselves.
      if !isNeverExtern && (function.syntax.signature.returnClause != nil || function.syntax.signature.effectSpecifiers?.throwsClause != nil) {
        sites.clauses.insert((SourceAnnotation(offset: -owner - 1, kind: "ensures", text: "true"), nil), at: 0)
      }
      var ghosts: [GhostClause] = []
      for (annotation, insertion) in sites.clauses where annotation.kind == "ghost" {
        guard let insertion else { continue }
        let span = sourceSpan(at: annotation.offset, in: tree, file: file)
        let parsedGhost = try Self.parseGhost(annotation.text, offset: annotation.offset,
          insertion: insertion, helperPrefix: prefix, span: span)
        ghosts.append(parsedGhost)
      }
      for (annotation, insertion) in sites.clauses {
        let name = "\(prefix)_check_\(helpers.count)"
        let resultName = "\(name)_result"
        let marker = insertion.map { _ in "\(name)_value" }
        let span = annotation.offset >= 0 ? sourceSpan(at: annotation.offset, in: tree, file: file) : sourceSpan(of: function.syntax, file: file)
        let preceding = insertion != nil ? ghosts.filter { $0.offset < annotation.offset } : []
        if annotation.kind == "ghost" {
          guard let ghost = ghosts.first(where: { $0.offset == annotation.offset }) else { continue }
          let ownerName = sourceOwner(function.syntax)
          let baseEdited = try Self.cloneGhost(function.syntax, name: name, marker: marker!,
            ghost: ghost, precedingGhosts: preceding)
          let qualEdits = nestedTypes.qualifyEdits(in: function.syntax,
            start: function.syntax.positionAfterSkippingLeadingTrivia.utf8Offset,
            existingEdits: baseEdited.edits, ownerName: ownerName, file: file)
          let edited = EditedSource(original: baseEdited.original, edits: baseEdited.edits + qualEdits)
          let wrapper = ownerName.map { "\nextension \($0)\(sourceExtensionWhereClause(function.syntax)) {\n" } ?? "\n"
          let start = source.utf8.count + wrapper.utf8.count
          source += wrapper + edited.text + (ownerName == nil ? "\n" : "\n}\n")
          helpers.append(Helper(annotation: annotation, owner: owner, name: name,
            resultName: resultName, marker: marker, ghost: ghost, precedingGhosts: preceding,
            start: start, edited: edited))
          continue
        }
        let expression: ExprSyntax
        do {
          expression = try parseSpecification(annotation.text, resultName: resultName, helperPrefix: prefix)
        } catch let error as TranslationError where error.span == nil {
          throw TranslationError(error.message, span: span)
        }
        let ownerName = sourceOwner(function.syntax)
        let baseEdited = try Self.clone(function.syntax, name: name, resultName: resultName,
          marker: marker, insertion: insertion, annotation: annotation, expression: expression,
          precedingGhosts: preceding, nestedTypes: nestedTypes, ownerName: ownerName, file: file)
        let qualEdits = nestedTypes.qualifyEdits(in: function.syntax,
          start: function.syntax.positionAfterSkippingLeadingTrivia.utf8Offset,
          existingEdits: baseEdited.edits, ownerName: ownerName, file: file)
        let edited = EditedSource(original: baseEdited.original, edits: baseEdited.edits + qualEdits)
        let wrapper = ownerName.map { "\nextension \($0)\(sourceExtensionWhereClause(function.syntax)) {\n" } ?? "\n"
        let start = source.utf8.count + wrapper.utf8.count
        source += wrapper + edited.text + (ownerName == nil ? "\n" : "\n}\n")
        helpers.append(Helper(annotation: annotation, owner: owner, name: name,
          resultName: resultName, marker: marker, ghost: nil, precedingGhosts: preceding,
          start: start, edited: edited))
      }
    }
    for (propIndex, property) in raw.computedProperties.enumerated() {
      let owner = raw.functions.count + propIndex
      let isStatic = property.decl.modifiers.contains { $0.name.text == "static" }
      let staticPrefix = isStatic ? "static " : ""
      let (ownerName, accessPrefix) = propertyHelperOwner(property.decl, isStatic: isStatic)
      var clauses: [SourceAnnotation] = [SourceAnnotation(offset: -owner - 1, kind: "ensures", text: "true")]
      clauses += annotations.declaration(property.decl).filter { ["requires", "ensures", "decreases"].contains($0.kind) }
      for annotation in clauses {
        let name = "\(prefix)_check_\(helpers.count)"
        let resultName = "\(name)_result"
        let span = annotation.offset >= 0 ? sourceSpan(at: annotation.offset, in: tree, file: file) : sourceSpan(of: property.decl, file: file)
        let expression: ExprSyntax
        do {
          expression = try parseSpecification(annotation.text, resultName: resultName, helperPrefix: prefix)
        } catch let error as TranslationError where error.span == nil {
          throw TranslationError(error.message, span: span)
        }
        let expectedType = annotation.kind == "decreases" ? "Swift.Int" : "Swift.Bool"
        let text: String
        if annotation.kind == "ensures" {
          let touch = annotation.offset < 0 ? "_ = \(resultName); " : ""
          text = "\(staticPrefix)func \(name)() -> \(expectedType) { let \(resultName) = \(accessPrefix)\(property.name.text); \(touch)return \(expression.trimmedDescription) }"
        } else {
          text = "\(staticPrefix)func \(name)() -> \(expectedType) { return \(expression.trimmedDescription) }"
        }
        let wrapper = ownerName.map { "\nextension \($0)\(sourceExtensionWhereClause(property.decl)) {\n" } ?? "\n"
        let start = source.utf8.count + wrapper.utf8.count
        source += wrapper + text + (ownerName == nil ? "\n" : "\n}\n")
        helpers.append(Helper(annotation: annotation, owner: owner, name: name,
          resultName: resultName, marker: nil, ghost: nil, precedingGhosts: [],
          start: start, edited: EditedSource(original: text, edits: [])))
      }
    }
    for (initIndex, initializer) in raw.initializers.enumerated() {
      let owner = raw.functions.count + raw.computedProperties.count + initIndex
      let isExtern = initializer.contracts.contains { $0.kind == "extern" }
      let sites = ProofSites(initializer: initializer.syntax, annotations: annotations, includeBody: !isExtern)
      var ghosts: [GhostClause] = []
      for (annotation, insertion) in sites.clauses where annotation.kind == "ghost" {
        guard let insertion else { continue }
        let span = sourceSpan(at: annotation.offset, in: tree, file: file)
        let parsedGhost = try Self.parseGhost(annotation.text, offset: annotation.offset,
          insertion: insertion, helperPrefix: prefix, span: span)
        ghosts.append(parsedGhost)
      }
      for (annotation, insertion) in sites.clauses {
        let name = "\(prefix)_check_\(helpers.count)"
        let resultName = "\(name)_result"
        let marker = insertion.map { _ in "\(name)_value" }
        let span = annotation.offset >= 0 ? sourceSpan(at: annotation.offset, in: tree, file: file) : sourceSpan(of: initializer.syntax, file: file)
        let preceding = insertion != nil ? ghosts.filter { $0.offset < annotation.offset } : []
        if annotation.kind == "ghost" {
          guard let ghost = ghosts.first(where: { $0.offset == annotation.offset }) else { continue }
          let ownerName = sourceOwner(initializer.syntax)
          let baseEdited = try Self.cloneInitGhost(initializer.syntax, name: name, marker: marker!,
            ghost: ghost, precedingGhosts: preceding)
          let qualEdits = nestedTypes.qualifyEdits(in: initializer.syntax,
            start: initializer.syntax.positionAfterSkippingLeadingTrivia.utf8Offset,
            existingEdits: baseEdited.edits, ownerName: ownerName, file: file)
          let edited = EditedSource(original: baseEdited.original, edits: baseEdited.edits + qualEdits)
          let wrapper = ownerName.map { "\nextension \($0)\(sourceExtensionWhereClause(initializer.syntax)) {\n" } ?? "\n"
          let start = source.utf8.count + wrapper.utf8.count
          source += wrapper + edited.text + (ownerName == nil ? "\n" : "\n}\n")
          helpers.append(Helper(annotation: annotation, owner: owner, name: name,
            resultName: resultName, marker: marker, ghost: ghost, precedingGhosts: preceding,
            start: start, edited: edited))
          continue
        }
        let expression: ExprSyntax
        do {
          expression = try parseSpecification(annotation.text, resultName: resultName, helperPrefix: prefix)
        } catch let error as TranslationError where error.span == nil {
          throw TranslationError(error.message, span: span)
        }
        let ownerName = sourceOwner(initializer.syntax)
        let baseEdited = try Self.cloneInit(initializer.syntax, name: name, resultName: resultName,
          marker: marker, insertion: insertion, annotation: annotation, expression: expression,
          precedingGhosts: preceding, isExtern: isExtern)
        let qualEdits = nestedTypes.qualifyEdits(in: initializer.syntax,
          start: initializer.syntax.positionAfterSkippingLeadingTrivia.utf8Offset,
          existingEdits: baseEdited.edits, ownerName: ownerName, file: file)
        let edited = EditedSource(original: baseEdited.original, edits: baseEdited.edits + qualEdits)
        let wrapper = ownerName.map { "\nextension \($0)\(sourceExtensionWhereClause(initializer.syntax)) {\n" } ?? "\n"
        let start = source.utf8.count + wrapper.utf8.count
        source += wrapper + edited.text + (ownerName == nil ? "\n" : "\n}\n")
        helpers.append(Helper(annotation: annotation, owner: owner, name: name,
          resultName: resultName, marker: marker, ghost: nil, precedingGhosts: preceding,
          start: start, edited: edited))
      }
    }
    let opaqueGenerated = opaqueProbeDeclarations(for: raw.opaqueTypes, prefix: prefix)
    source += opaqueGenerated.source
    self.source = source
    self.helpers = helpers
    self.opaqueProbes = opaqueGenerated.probes
    self.quantifierHelpers = quantifierHelpers
  }

  private static func parseGhost(_ text: String, offset: Int, insertion: Int,
    helperPrefix: String, span: SourceSpan) throws -> GhostClause {
    let trimmed = text.trimmingCharacters(in: .whitespaces)
    let isDecl = trimmed.hasPrefix("let ") || trimmed.hasPrefix("var ")
    let rest = isDecl ? String(trimmed.dropFirst(4)).trimmingCharacters(in: .whitespaces) : trimmed
    guard let eqIndex = rest.firstIndex(of: "=") else {
      throw TranslationError("//@ ghost requires 'let name = expr' or 'name = expr'", span: span)
    }
    let lhs = rest[..<eqIndex].trimmingCharacters(in: .whitespaces)
    let rhsRaw = rest[rest.index(after: eqIndex)...].trimmingCharacters(in: .whitespaces)
    let rhsExpr: ExprSyntax
    do {
      rhsExpr = try parseSpecification(rhsRaw, resultName: "__lemma_ghost_unused", helperPrefix: helperPrefix)
    } catch let error as TranslationError where error.span == nil {
      throw TranslationError(error.message, span: span)
    } catch let error as SwiftCompilerError {
      throw TranslationError(error.description, span: span)
    }
    let name: String
    let typeAnnot: String?
    if isDecl, let colon = lhs.firstIndex(of: ":") {
      name = lhs[..<colon].trimmingCharacters(in: .whitespaces)
      typeAnnot = lhs[lhs.index(after: colon)...].trimmingCharacters(in: .whitespaces)
    } else {
      name = lhs
      typeAnnot = nil
    }
    guard !name.isEmpty, name.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }) else {
      throw TranslationError("Invalid ghost variable name '\(name)'", span: span)
    }
    let stmt: String
    if isDecl {
      let typeSuffix = typeAnnot.map { ": \($0)" } ?? ""
      stmt = "var \(name)\(typeSuffix) = \(rhsExpr.trimmedDescription)\n_ = \(name)\n"
    } else {
      stmt = "\(name) = \(rhsExpr.trimmedDescription)\n"
    }
    return GhostClause(offset: offset, insertion: insertion, isDecl: isDecl, name: name,
      typeAnnotation: typeAnnot, swiftStmt: stmt)
  }

  private static func renderPrecedingGhosts(_ ghosts: [GhostClause], start: Int) -> [Int: String] {
    let mutatedNames = Set(ghosts.filter { !$0.isDecl }.map(\.name))
    var byInsertion: [Int: String] = [:]
    for g in ghosts {
      let off = g.insertion - start
      let stmt: String
      if g.isDecl && !mutatedNames.contains(g.name) && g.swiftStmt.hasPrefix("var ") {
        stmt = "let " + g.swiftStmt.dropFirst(4)
      } else {
        stmt = g.swiftStmt
      }
      byInsertion[off, default: ""] += stmt
    }
    return byInsertion
  }

  private static func cloneGhost(_ function: FunctionDeclSyntax, name: String, marker: String,
    ghost: GhostClause, precedingGhosts: [GhostClause]) throws -> EditedSource {
    guard function.body != nil else { throw TranslationError("Ghost variable requires a function body") }
    let start = function.positionAfterSkippingLeadingTrivia.utf8Offset
    func range(_ syntax: some SyntaxProtocol) -> Range<Int> {
      (syntax.positionAfterSkippingLeadingTrivia.utf8Offset - start)..<(syntax.endPositionBeforeTrailingTrivia.utf8Offset - start)
    }
    let nameReplacement = function.name.leadingTrivia.isEmpty ? " " + name : name
    var edits = [SourceEdit(range: range(function.name), replacement: nameReplacement)]
    var byInsertion = renderPrecedingGhosts(precedingGhosts, start: start)
    let ghostOff = ghost.insertion - start
    let typeSuffix = ghost.typeAnnotation.map { ": \($0)" } ?? ""
    // Extract the rewritten RHS from swiftStmt (after `= `)
    let rhsStart = ghost.swiftStmt.range(of: "= ")!.upperBound
    let rhsLine = String(ghost.swiftStmt[rhsStart...]).components(separatedBy: "\n").first ?? ""
    byInsertion[ghostOff, default: ""] += "let \(marker)\(typeSuffix) = \(rhsLine)\n_ = \(marker)\n"
    for (off, text) in byInsertion.sorted(by: { $0.key < $1.key }) {
      edits.append(SourceEdit(range: off..<off, replacement: text))
    }
    return EditedSource(original: function.trimmedDescription, edits: edits)
  }

  private static func clone(_ function: FunctionDeclSyntax, name: String, resultName: String,
    marker: String?, insertion: Int?, annotation: SourceAnnotation, expression: ExprSyntax,
    precedingGhosts: [GhostClause] = [], nestedTypes: NestedTypeScopeTable = try! NestedTypeScopeTable(),
    ownerName: String? = nil, file: String = "<input>") throws -> EditedSource {
    let start = function.positionAfterSkippingLeadingTrivia.utf8Offset
    func range(_ syntax: some SyntaxProtocol) -> Range<Int> {
      (syntax.positionAfterSkippingLeadingTrivia.utf8Offset - start)..<(syntax.endPositionBeforeTrailingTrivia.utf8Offset - start)
    }
    let nameReplacement = function.name.leadingTrivia.isEmpty ? " " + name : name
    var edits = [SourceEdit(range: range(function.name), replacement: nameReplacement)]
    for modifier in function.modifiers where modifier.name.text == "mutating" {
      if insertion == nil {
        edits.append(SourceEdit(range: range(modifier), replacement: ""))
      }
    }
    let expectedType = annotation.kind == "decreases" ? "Swift.Int" : "Swift.Bool"
    if let insertion, let marker {
      guard function.body != nil else { throw TranslationError("Specification helper needs a source body") }
      var byInsertion = renderPrecedingGhosts(precedingGhosts, start: start)
      let offset = insertion - start
      byInsertion[offset, default: ""] += "let \(marker): \(expectedType) = \(expression.trimmedDescription)\n_ = \(marker)\n"
      for (off, text) in byInsertion.sorted(by: { $0.key < $1.key }) {
        edits.append(SourceEdit(range: off..<off, replacement: text))
      }
    } else {
      if let effects = function.signature.effectSpecifiers {
        edits.append(SourceEdit(range: range(effects), replacement: ""))
      }
      let throwsClause = function.signature.effectSpecifiers?.throwsClause
      let qualifiedThrowsError: String? = throwsClause.map { clause in
        clause.type.map { nestedTypes.qualifyTypeSyntax($0, ownerName: ownerName, file: file) }
          ?? "any Swift.Error"
      }
      let bodyEnd = function.endPositionBeforeTrailingTrivia.utf8Offset - start
      if let result = function.signature.returnClause {
        edits.append(SourceEdit(range: range(result.type), replacement: expectedType))
        if let body = function.body {
          edits.append(SourceEdit(range: range(body), replacement: "{ return \(expression.trimmedDescription) }"))
        } else {
          edits.append(SourceEdit(range: bodyEnd..<bodyEnd, replacement: " { return \(expression.trimmedDescription) }"))
        }
        if annotation.kind == "ensures" {
          let parameters = function.signature.parameterClause
          let offset = parameters.rightParen.positionAfterSkippingLeadingTrivia.utf8Offset - start
          let separator = parameters.parameters.isEmpty || parameters.parameters.last?.trailingComma != nil ? "" : ", "
          let baseResultType = result.type.as(ImplicitlyUnwrappedOptionalTypeSyntax.self)
            .map { nestedTypes.qualifyTypeSyntax($0.wrappedType, ownerName: ownerName, file: file) + "?" }
            ?? nestedTypes.qualifyTypeSyntax(result.type, ownerName: ownerName, file: file)
          let resultType = qualifiedThrowsError.map { "Swift.Result<\(baseResultType), \($0)>" } ?? baseResultType
          edits.append(SourceEdit(range: offset..<offset,
            replacement: "\(separator)\(resultName): \(resultType)"))
        }
      } else {
        if let body = function.body {
          edits.append(SourceEdit(range: range(body), replacement: "-> \(expectedType) { return \(expression.trimmedDescription) }"))
        } else {
          edits.append(SourceEdit(range: bodyEnd..<bodyEnd, replacement: " -> \(expectedType) { return \(expression.trimmedDescription) }"))
        }
        if annotation.kind == "ensures", let qualifiedThrowsError {
          let parameters = function.signature.parameterClause
          let offset = parameters.rightParen.positionAfterSkippingLeadingTrivia.utf8Offset - start
          let separator = parameters.parameters.isEmpty || parameters.parameters.last?.trailingComma != nil ? "" : ", "
          edits.append(SourceEdit(range: offset..<offset,
            replacement: "\(separator)\(resultName): Swift.Result<Swift.Void, \(qualifiedThrowsError)>"))
        }
      }
    }
    return EditedSource(original: function.trimmedDescription, edits: edits)
  }

  private static func initBodyHelperEdits(_ initializer: InitializerDeclSyntax, start: Int) -> [SourceEdit] {
    var edits: [SourceEdit] = []
    guard let body = initializer.body else { return edits }
    if initializer.optionalMark != nil {
      let rparenEnd = initializer.signature.parameterClause.rightParen.endPositionBeforeTrailingTrivia.utf8Offset - start
      edits.append(SourceEdit(range: rparenEnd..<rparenEnd, replacement: " -> Self?"))
    }
    let finder = SelfInitFinder()
    finder.walk(body)
    for member in finder.members {
      let r = (member.positionAfterSkippingLeadingTrivia.utf8Offset - start)..<(member.endPositionBeforeTrailingTrivia.utf8Offset - start)
      edits.append(SourceEdit(range: r, replacement: "self = Self"))
    }
    if initializer.optionalMark != nil {
      let rbrace = body.rightBrace.positionAfterSkippingLeadingTrivia.utf8Offset - start
      edits.append(SourceEdit(range: rbrace..<rbrace, replacement: "\nreturn self\n"))
    }
    return edits
  }

  private static func cloneInitGhost(_ initializer: InitializerDeclSyntax, name: String, marker: String,
    ghost: GhostClause, precedingGhosts: [GhostClause]) throws -> EditedSource {
    guard initializer.body != nil else { throw TranslationError("Ghost variable requires an initializer body") }
    let start = initializer.positionAfterSkippingLeadingTrivia.utf8Offset
    var edits: [SourceEdit] = []
    let initEnd = (initializer.optionalMark?.endPositionBeforeTrailingTrivia ?? initializer.initKeyword.endPositionBeforeTrailingTrivia).utf8Offset - start
    let initStart = initializer.initKeyword.positionAfterSkippingLeadingTrivia.utf8Offset - start
    edits.append(SourceEdit(range: initStart..<initEnd, replacement: "mutating func \(name)"))
    edits += initBodyHelperEdits(initializer, start: start)
    var byInsertion = renderPrecedingGhosts(precedingGhosts, start: start)
    let ghostOff = ghost.insertion - start
    let typeSuffix = ghost.typeAnnotation.map { ": \($0)" } ?? ""
    let rhsStart = ghost.swiftStmt.range(of: "= ")!.upperBound
    let rhsLine = String(ghost.swiftStmt[rhsStart...]).components(separatedBy: "\n").first ?? ""
    byInsertion[ghostOff, default: ""] += "let \(marker)\(typeSuffix) = \(rhsLine)\n_ = \(marker)\n"
    for (off, text) in byInsertion.sorted(by: { $0.key < $1.key }) {
      edits.append(SourceEdit(range: off..<off, replacement: text))
    }
    return EditedSource(original: initializer.trimmedDescription, edits: edits)
  }

  private static func cloneInit(_ initializer: InitializerDeclSyntax, name: String, resultName: String,
    marker: String?, insertion: Int?, annotation: SourceAnnotation, expression: ExprSyntax,
    precedingGhosts: [GhostClause] = [], isExtern: Bool = false) throws -> EditedSource {
    let start = initializer.positionAfterSkippingLeadingTrivia.utf8Offset
    func range(_ syntax: some SyntaxProtocol) -> Range<Int> {
      (syntax.positionAfterSkippingLeadingTrivia.utf8Offset - start)..<(syntax.endPositionBeforeTrailingTrivia.utf8Offset - start)
    }
    var edits: [SourceEdit] = []
    let initEnd = (initializer.optionalMark?.endPositionBeforeTrailingTrivia ?? initializer.initKeyword.endPositionBeforeTrailingTrivia).utf8Offset - start
    let initStart = initializer.initKeyword.positionAfterSkippingLeadingTrivia.utf8Offset - start
    let expectedType = annotation.kind == "decreases" ? "Swift.Int" : "Swift.Bool"
    if let insertion, let marker {
      guard initializer.body != nil else { throw TranslationError("Specification helper needs a source body") }
      edits.append(SourceEdit(range: initStart..<initEnd, replacement: "mutating func \(name)"))
      edits += initBodyHelperEdits(initializer, start: start)
      var byInsertion = renderPrecedingGhosts(precedingGhosts, start: start)
      let offset = insertion - start
      byInsertion[offset, default: ""] += "let \(marker): \(expectedType) = \(expression.trimmedDescription)\n_ = \(marker)\n"
      for (off, text) in byInsertion.sorted(by: { $0.key < $1.key }) {
        edits.append(SourceEdit(range: off..<off, replacement: text))
      }
    } else {
      for modifier in initializer.modifiers where modifier.name.text == "convenience" || modifier.name.text == "required" {
        edits.append(SourceEdit(range: range(modifier), replacement: ""))
      }
      edits.append(SourceEdit(range: initStart..<initEnd, replacement: "static func \(name)"))
      if annotation.kind == "ensures" {
        let parameters = initializer.signature.parameterClause
        let offset = parameters.rightParen.positionAfterSkippingLeadingTrivia.utf8Offset - start
        let separator = parameters.parameters.isEmpty || parameters.parameters.last?.trailingComma != nil ? "" : ", "
        let resultType = isExtern ? "any Swift.Error" : (initializer.optionalMark != nil ? "Self?" : "Self")
        edits.append(SourceEdit(range: offset..<offset, replacement: "\(separator)\(resultName): \(resultType)"))
      }
      if let body = initializer.body {
        edits.append(SourceEdit(range: range(body), replacement: "-> \(expectedType) { return \(expression.trimmedDescription) }"))
      } else {
        let bodyEnd = initializer.endPositionBeforeTrailingTrivia.utf8Offset - start
        edits.append(SourceEdit(range: bodyEnd..<bodyEnd, replacement: " -> \(expectedType) { return \(expression.trimmedDescription) }"))
      }
    }
    return EditedSource(original: initializer.trimmedDescription, edits: edits)
  }
}

private final class SelfInitFinder: SyntaxVisitor {
  var members: [MemberAccessExprSyntax] = []
  init() { super.init(viewMode: .sourceAccurate) }
  override func visit(_ node: MemberAccessExprSyntax) -> SyntaxVisitorContinueKind {
    if node.declName.baseName.text == "init",
      let baseRef = node.base?.as(DeclReferenceExprSyntax.self), baseRef.baseName.text == "self" {
      members.append(node)
      return .skipChildren
    }
    return .visitChildren
  }
}

final class ProofSites: SyntaxVisitor {
  let annotations: SourceAnnotations
  var clauses: [(SourceAnnotation, Int?)] = []

  init(function: FunctionDeclSyntax, annotations: SourceAnnotations, includeBody: Bool = true) {
    self.annotations = annotations
    super.init(viewMode: .sourceAccurate)
    clauses = annotations.declaration(function).filter {
      ["requires", "ensures", "decreases"].contains($0.kind)
    }.map { ($0, nil) }
    if includeBody, let body = function.body { walk(body) }
  }

  init(initializer: InitializerDeclSyntax, annotations: SourceAnnotations, includeBody: Bool = true) {
    self.annotations = annotations
    super.init(viewMode: .sourceAccurate)
    clauses = annotations.declaration(initializer).filter {
      ["requires", "ensures", "decreases"].contains($0.kind)
    }.map { ($0, nil) }
    if includeBody, let body = initializer.body { walk(body) }
  }

  override func visit(_ node: CodeBlockItemSyntax) -> SyntaxVisitorContinueKind {
    clauses += annotations.statement(node).map { ($0, node.positionAfterSkippingLeadingTrivia.utf8Offset) }
    return .visitChildren
  }
  override func visit(_ node: CodeBlockSyntax) -> SyntaxVisitorContinueKind {
    clauses += annotations.trailing(node).map { ($0, node.rightBrace.positionAfterSkippingLeadingTrivia.utf8Offset) }
    return .visitChildren
  }
  override func visit(_ node: WhileStmtSyntax) -> SyntaxVisitorContinueKind {
    clauses += annotations.loop(node).map { ($0, node.positionAfterSkippingLeadingTrivia.utf8Offset) }
    return .visitChildren
  }
  override func visit(_ node: ForStmtSyntax) -> SyntaxVisitorContinueKind {
    clauses += annotations.loop(node).map { ($0, node.body.leftBrace.endPosition.utf8Offset) }
    return .visitChildren
  }
}

// MARK: - Binding helper evidence back to source

struct ProofContext {
  let source: SpecificationSource
  let owner: Int
  let function: FunctionSignature
  let declarations: [FunctionDeclSyntax]
  var file: String = "<input>"

  func value(_ annotation: SourceAnnotation, translator original: ExpressionTranslator) throws -> VerificationExpression {
    let fallbackNode: SwiftSyntax.SyntaxProtocol = function.syntaxNode
    let span = annotation.offset >= 0
      ? sourceSpan(at: annotation.offset, in: source.originalTree, file: file)
      : sourceSpan(of: fallbackNode, file: file)
    do {
      return try translateAnnotation(annotation, translator: original)
    } catch let error as TranslationError where error.span == nil {
      throw TranslationError(error.message, span: span)
    } catch let error as SwiftCompilerError {
      throw TranslationError(error.description, span: span)
    }
  }

  private func translateAnnotation(_ annotation: SourceAnnotation, translator original: ExpressionTranslator) throws -> VerificationExpression {
    guard let helper = source.helpers.first(where: { $0.owner == owner && $0.annotation.offset == annotation.offset }),
      let declaration = declarations.first(where: { $0.name.text == helper.name }) else {
      throw TranslationError("Missing compiler-checked specification helper")
    }
    var translator = original
    translator.inSpecification = true
    translator.variables = [:]
    if let receiverID = function.receiverID, let ownerTypeID = function.ownerTypeID {
      if function.isInitializer {
        if helper.marker != nil, let selfParam = original.selfParam {
          translator.selfParam = selfParam
          translator.variables[receiverID] = selfParam.type
        } else {
          translator.selfParam = nil
        }
      } else if let selfType = function.parameters.first?.type {
        translator.selfParam = (receiverID, ownerTypeID, selfType)
        translator.variables[receiverID] = selfType
      }
    }
    if let rawFn = function.raw {
      let sourceStart = rawFn.syntax.positionAfterSkippingLeadingTrivia.utf8Offset
      let locals = LocalSyntaxCollector(function: rawFn.syntax, includeBody: helper.marker != nil)
      for identifier in locals.identifiers where identifier.identifier != nil {
        let sourceOffset = identifier.positionAfterSkippingLeadingTrivia.utf8Offset
        let binding = try original.session.symbol(at: sourceOffset)
        guard let type = original.variables[binding.usr] else { continue }
        let clonedOffset = helper.start + helper.edited.translatedOffset(sourceOffset - sourceStart)
        let cloned = try original.session.symbol(at: clonedOffset)
        translator.variables[cloned.usr] = type
        translator.aliases[cloned.usr] = binding.usr
      }
    } else if let rawInit = function.rawInitializer {
      let sourceStart = rawInit.syntax.positionAfterSkippingLeadingTrivia.utf8Offset
      let locals = LocalSyntaxCollector(initializer: rawInit.syntax, includeBody: helper.marker != nil)
      for identifier in locals.identifiers where identifier.identifier != nil {
        let sourceOffset = identifier.positionAfterSkippingLeadingTrivia.utf8Offset
        let binding = try original.session.symbol(at: sourceOffset)
        guard let type = original.variables[binding.usr] else { continue }
        let clonedOffset = helper.start + helper.edited.translatedOffset(sourceOffset - sourceStart)
        let cloned = try original.session.symbol(at: clonedOffset)
        translator.variables[cloned.usr] = type
        translator.aliases[cloned.usr] = binding.usr
      }
    }
    // Bind previously declared ghost variables injected into this helper clone.
    if !helper.precedingGhosts.isEmpty {
      let ghostDeclNames = Set(helper.precedingGhosts.filter(\.isDecl).map(\.name))
      let collector = LocalSyntaxCollector(function: declaration, includeBody: true)
      for token in collector.identifiers {
        guard let ident = token.identifier?.name, ghostDeclNames.contains(ident) else { continue }
        let ghostID = "ghost#\(owner)#\(ident)"
        guard let type = original.variables[ghostID] else { continue }
        let cloned = try original.session.symbol(at: token.positionAfterSkippingLeadingTrivia.utf8Offset)
        translator.variables[cloned.usr] = type
        translator.aliases[cloned.usr] = ghostID
      }
    }
    if helper.annotation.kind == "ensures", function.dafnyResultType != .void {
      if let parameter = declaration.signature.parameterClause.parameters.last {
        let name = parameter.secondName ?? parameter.firstName
        let binding = try original.session.symbol(at: name.positionAfterSkippingLeadingTrivia.utf8Offset)
        translator.variables[binding.usr] = function.dafnyResultType
        translator.aliases[binding.usr] = "result"
      } else if let letDecl = declaration.body?.statements.first?.item.as(VariableDeclSyntax.self),
        let pat = letDecl.bindings.first?.pattern.as(IdentifierPatternSyntax.self) {
        let binding = try original.session.symbol(at: pat.identifier.positionAfterSkippingLeadingTrivia.utf8Offset)
        translator.variables[binding.usr] = function.dafnyResultType
        translator.aliases[binding.usr] = "result"
      }
    }
    let expression: ExprSyntax
    if let marker = helper.marker {
      let scanner = ProofExpressionFinder(name: marker)
      scanner.walk(declaration)
      guard let found = scanner.expression else { throw TranslationError("Missing body specification expression") }
      expression = found
    } else {
      guard let returned = declaration.body?.statements.last?.item.as(ReturnStmtSyntax.self),
        let value = returned.expression else { throw TranslationError("Missing declaration specification expression") }
      expression = value
    }
    let value = try translator.expression(expression, expected: annotation.kind == "decreases" ? .int : .bool)
    guard value.type == (annotation.kind == "decreases" ? .int : .bool) else {
      throw TranslationError("Wrong type for //@ \(annotation.kind)")
    }
    return value
  }

  func ghost(_ annotation: SourceAnnotation, translator original: inout ExpressionTranslator) throws -> VerificationStatement {
    let span = sourceSpan(at: annotation.offset, in: source.originalTree, file: file)
    do {
      guard let helper = source.helpers.first(where: { $0.owner == owner && $0.annotation.offset == annotation.offset }),
        let ghost = helper.ghost, let marker = helper.marker,
        let declaration = declarations.first(where: { $0.name.text == helper.name }) else {
        throw TranslationError("Missing compiler-checked ghost helper")
      }
      var translator = original
      translator.inSpecification = true
      translator.variables = [:]
      if let receiverID = function.receiverID, let ownerTypeID = function.ownerTypeID {
        if function.isInitializer, let selfParam = original.selfParam {
          translator.selfParam = selfParam
          translator.variables[receiverID] = selfParam.type
        } else if let selfType = function.parameters.first?.type {
          translator.selfParam = (receiverID, ownerTypeID, selfType)
          translator.variables[receiverID] = selfType
        }
      }
      if let rawFn = function.raw {
        let sourceStart = rawFn.syntax.positionAfterSkippingLeadingTrivia.utf8Offset
        let locals = LocalSyntaxCollector(function: rawFn.syntax, includeBody: true)
        for identifier in locals.identifiers where identifier.identifier != nil {
          let sourceOffset = identifier.positionAfterSkippingLeadingTrivia.utf8Offset
          let binding = try original.session.symbol(at: sourceOffset)
          guard let type = original.variables[binding.usr] else { continue }
          let clonedOffset = helper.start + helper.edited.translatedOffset(sourceOffset - sourceStart)
          let cloned = try original.session.symbol(at: clonedOffset)
          translator.variables[cloned.usr] = type
          translator.aliases[cloned.usr] = binding.usr
        }
      } else if let rawInit = function.rawInitializer {
        let sourceStart = rawInit.syntax.positionAfterSkippingLeadingTrivia.utf8Offset
        let locals = LocalSyntaxCollector(initializer: rawInit.syntax, includeBody: true)
        for identifier in locals.identifiers where identifier.identifier != nil {
          let sourceOffset = identifier.positionAfterSkippingLeadingTrivia.utf8Offset
          let binding = try original.session.symbol(at: sourceOffset)
          guard let type = original.variables[binding.usr] else { continue }
          let clonedOffset = helper.start + helper.edited.translatedOffset(sourceOffset - sourceStart)
          let cloned = try original.session.symbol(at: clonedOffset)
          translator.variables[cloned.usr] = type
          translator.aliases[cloned.usr] = binding.usr
        }
      }
      if !helper.precedingGhosts.isEmpty {
        let ghostDeclNames = Set(helper.precedingGhosts.filter(\.isDecl).map(\.name))
        let collector = LocalSyntaxCollector(function: declaration, includeBody: true)
        for token in collector.identifiers {
          guard let ident = token.identifier?.name, ghostDeclNames.contains(ident) else { continue }
          let ghostID = "ghost#\(owner)#\(ident)"
          guard let type = original.variables[ghostID] else { continue }
          let cloned = try original.session.symbol(at: token.positionAfterSkippingLeadingTrivia.utf8Offset)
          translator.variables[cloned.usr] = type
          translator.aliases[cloned.usr] = ghostID
        }
      }
      let scanner = ProofExpressionFinder(name: marker)
      scanner.walk(declaration)
      guard let found = scanner.expression, let patternToken = scanner.patternToken else {
        throw TranslationError("Missing ghost expression in helper")
      }
      let markerSym = try original.session.symbol(at: patternToken.positionAfterSkippingLeadingTrivia.utf8Offset)
      let type = try verificationType(markerSym.type, generics: original.generics, nominals: original.nominals)
      let value = try translator.expression(found, expected: type)
      let ghostID = "ghost#\(owner)#\(ghost.name)"
      if ghost.isDecl {
        original.variables[ghostID] = type
        original.ghostNames[ghostID] = ghost.name
        return .ghostBind(ghostID, type, value)
      } else {
        guard original.variables[ghostID] == type else {
          throw TranslationError("Ghost assignment target '\(ghost.name)' was not declared or has mismatched type")
        }
        return .ghostAssign(ghostID, value)
      }
    } catch let error as TranslationError where error.span == nil {
      throw TranslationError(error.message, span: span)
    } catch let error as SwiftCompilerError {
      throw TranslationError(error.description, span: span)
    }
  }

  func declaration(_ kind: String, translator: ExpressionTranslator) throws -> [VerificationExpression] {
    let declNode: SwiftSyntax.SyntaxProtocol = function.syntaxNode
    return try source.annotations.declaration(declNode).filter { $0.kind == kind }
      .map { try value($0, translator: translator) }
  }

  func loop(_ node: some SyntaxProtocol, kind: String, translator: ExpressionTranslator) throws -> [VerificationExpression] {
    try source.annotations.loop(node).filter { $0.kind == kind }.map { try value($0, translator: translator) }
  }
}

private final class ProofExpressionFinder: SyntaxVisitor {
  let name: String
  var expression: ExprSyntax?
  var patternToken: TokenSyntax?
  init(name: String) { self.name = name; super.init(viewMode: .sourceAccurate) }
  override func visit(_ node: PatternBindingSyntax) -> SyntaxVisitorContinueKind {
    if let pattern = node.pattern.as(IdentifierPatternSyntax.self), pattern.identifier.text == name {
      expression = node.initializer?.value
      patternToken = pattern.identifier
    }
    return .visitChildren
  }
}

// MARK: - Source offsets and proof names

struct SourceEdit {
  let range: Range<Int>
  let replacement: String
}

// Byte edits use SwiftSyntax positions only; no Swift tokenization or lookup lives here.
struct EditedSource {
  let original: String
  let edits: [SourceEdit]

  var text: String {
    var bytes = Array(original.utf8)
    for edit in edits.sorted(by: { $0.range.lowerBound > $1.range.lowerBound }) {
      bytes.replaceSubrange(edit.range, with: edit.replacement.utf8)
    }
    return String(decoding: bytes, as: UTF8.self)
  }

  func translatedOffset(_ originalOffset: Int) -> Int {
    originalOffset + edits.filter { $0.range.upperBound <= originalOffset }
      .reduce(0) { $0 + $1.replacement.utf8.count - $1.range.count }
  }
}

func sourceFunctionNames(_ signatures: [FunctionSignature]) -> [String: String] {
  return Dictionary(uniqueKeysWithValues: signatures.map { function in
    let node: SwiftSyntax.SyntaxProtocol = function.syntaxNode
    let prefix = sourceOwner(node).map { $0.replacingOccurrences(of: ".", with: "_") + "_" } ?? ""
    let base = prefix + function.sourceName
    return (function.id, base)
  })
}

func bindingNames(_ function: FunctionSignature, session: CompilerSession) throws -> [String: String] {
  let identifiers: [TokenSyntax]
  if let rawFn = function.raw {
    identifiers = LocalSyntaxCollector(function: rawFn.syntax).identifiers
  } else if let rawInit = function.rawInitializer {
    identifiers = LocalSyntaxCollector(initializer: rawInit.syntax).identifiers
  } else {
    return [:]
  }
  var names: [String: String] = [:]
  for token in identifiers {
    guard let base = token.identifier?.name else { continue }
    let binding = try session.symbol(at: token.positionAfterSkippingLeadingTrivia.utf8Offset)
    // These are preferences, not allocated names. Only the backend knows the
    // complete emitted scope, including escaped names and generated bindings.
    names[binding.usr] = base
  }
  return names
}

func functionRefinements(_ function: FunctionSignature, session: CompilerSession, nominals: NominalModels) throws -> [String: VerificationType] {
  let targets: [TokenSyntax]
  if let rawFn = function.raw {
    targets = LocalSyntaxCollector(function: rawFn.syntax).identifiers
  } else if let rawInit = function.rawInitializer {
    targets = LocalSyntaxCollector(initializer: rawInit.syntax).identifiers
  } else {
    targets = []
  }
  var result: [String: VerificationType] = [:]
  for clause in function.contracts where clause.kind == "type" {
    let words = clause.text.split(whereSeparator: \.isWhitespace).map(String.init)
    guard words.count == 2, ["int", "nat"].contains(words[1]) else { throw TranslationError("Invalid type refinement") }
    let id: String
    if words[0] == "\\result" {
      guard function.resultType == .int else { throw TranslationError("Only Swift Int can be refined") }
      id = "result"
    } else {
      let bindings = targets.filter { $0.identifier?.name == words[0] }
      guard bindings.count == 1, let token = bindings.first else {
        throw TranslationError("Unknown or ambiguous refinement target '\(words[0])'")
      }
      let symbol = try session.symbol(at: token.positionAfterSkippingLeadingTrivia.utf8Offset)
      guard try verificationType(symbol.type, generics: Set(function.generics), nominals: nominals) == .int else {
        throw TranslationError("Only Swift Int can be refined")
      }
      id = symbol.usr
    }
    guard result[id] == nil else { throw TranslationError("Duplicate refinement target") }
    result[id] = words[1] == "nat" ? .natural : .int
  }
  return result
}
