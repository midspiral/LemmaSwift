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
      translator.initialParameterIDs = Set(function.parameters.map(\.id))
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
          loweredBody = try translator.statements(function.rawProperty!.getter, resultType: function.resultType,
            implicitReturn: function.resultType != .void)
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
  var externSpecs: [(label: String?, isModeled: Bool, type: VerificationType?)]? = isExtern ? [] : nil
  for parameter in syntax.signature.parameterClause.parameters {
    let name = parameter.secondName ?? parameter.firstName
    let labelText = parameter.firstName.text == "_" ? nil : parameter.firstName.text
    if isExtern {
      if isInOutParameter(parameter) {
        throw TranslationError("inout parameters are not supported on //@ extern declarations")
      }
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
      if isInOutParameter(parameter) {
        throw TranslationError("inout parameters are not supported on //@ extern declarations")
      }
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
  output += try translator.blockStatements(body, resultType: returnType, implicitReturn: false)
  let finalResult: VerificationExpression = isFailable
    ? .builtin(.optionalSome, [.variable(receiverID, .data)], .optional(.data))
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
    enumOut += try translator.blockStatements(body, resultType: initReturnType, implicitReturn: false)
    let finalResult: VerificationExpression = isFailable
      ? .builtin(.optionalSome, [.variable(receiverID, selfType)], .optional(selfType))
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
    output += try translator.statementAnnotations(items[consumed])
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
        // Return early for simple delegating failable init if no more statements.
        if consumed + 1 == items.count {
          let trailing = try translator.trailingAnnotations(body)
          if trailing.isEmpty {
            return Array(output.dropLast(2)) + [.returned(optExpr)]
          }
          return output + trailing + [.returned(.builtin(.optionalSome, [.variable(receiverID, selfType)], .optional(selfType)))]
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
    // Swift evaluates stored property default initializers before a non-delegating init body
    // runs, even for fields subsequently overwritten by `self.field = ...`.
    for field in constructor.fields where assigned[field.id] != nil {
      guard let shapeField = shape.fields.first(where: { $0.id == field.id }),
        let defaultInit = shapeField.initializer,
        !isTrivialDefaultInitializer(defaultInit) else { continue }
      var defaultTranslator = ExpressionTranslator(session: shape.declaration.session,
        generics: translator.generics, functions: translator.functions, variables: [:], nominals: translator.nominals)
      defaultTranslator.textProfile = translator.textProfile
      defaultTranslator.displayPath = translator.displayPath
      defaultTranslator.signaturesByID = translator.signaturesByID
      defaultTranslator.equatableGenerics = translator.equatableGenerics
      let defaultExpr = try defaultTranslator.expression(defaultInit, expected: field.type)
      output.append(.discard(defaultExpr))
    }
    output += leadingOutput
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
      output += try translator.statements(remaining, resultType: resultType, implicitReturn: false, trailingBlock: body)
      translator.initFieldLocals = [:]
      let built = VerificationExpression.construct(
        constructor.id,
        constructor.fields.map { .variable(fieldLocals[$0.id]!, $0.type) },
        selfType)
      output.append(.bind(receiverID, selfType, built))
      let finalSelf: VerificationExpression = isFailable
        ? .builtin(.optionalSome, [.variable(receiverID, selfType)], resultType)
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
    output += try translator.statements(remaining, resultType: resultType, implicitReturn: false, trailingBlock: body)
  } else {
    output += try translator.trailingAnnotations(body)
  }
  let finalSelf: VerificationExpression = isFailable
    ? .builtin(.optionalSome, [.variable(receiverID, selfType)], resultType)
    : .variable(receiverID, selfType)
  output.append(.returned(finalSelf))
  return output
}

private func isTrivialDefaultInitializer(_ syntax: ExprSyntax) -> Bool {
  if syntax.is(IntegerLiteralExprSyntax.self) || syntax.is(BooleanLiteralExprSyntax.self)
    || syntax.is(NilLiteralExprSyntax.self) {
    return true
  }
  if let str = syntax.as(StringLiteralExprSyntax.self) {
    return str.segments.allSatisfy { segment in
      guard let text = segment.as(StringSegmentSyntax.self) else { return false }
      return text.content.text.unicodeScalars.allSatisfy { $0.value >= 32 && $0.value < 127 }
    }
  }
  if let arr = syntax.as(ArrayExprSyntax.self) { return arr.elements.isEmpty }
  if let dict = syntax.as(DictionaryExprSyntax.self) { return dict.content.is(TokenSyntax.self) }
  if let prefix = syntax.as(PrefixOperatorExprSyntax.self),
    prefix.operator.text == "-", prefix.expression.is(IntegerLiteralExprSyntax.self) {
    return true
  }
  if let member = syntax.as(MemberAccessExprSyntax.self), member.base == nil { return true }
  return false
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

private func stubTypeBaseName(_ typeSyntax: TypeSyntax) -> String {
  if typeSyntax.is(ArrayTypeSyntax.self) { return "Array" }
  if typeSyntax.is(DictionaryTypeSyntax.self) { return "Dictionary" }
  if typeSyntax.is(OptionalTypeSyntax.self) { return "Optional" }
  if let ident = typeSyntax.as(IdentifierTypeSyntax.self) { return ident.name.text }
  if let member = typeSyntax.as(MemberTypeSyntax.self),
    ["Swift", "Foundation"].contains(member.baseType.trimmedDescription) {
    return member.name.text
  }
  return typeSyntax.trimmedDescription
}

private func validateStubModuleExtensions(_ stub: StubModuleInput) throws {
  let parsed = try parseSwiftSyntax(stub.source)
  final class AliasCollector: SyntaxVisitor {
    let moduleName: String
    var aliases: [String: String] = [:]
    init(moduleName: String) {
      self.moduleName = moduleName
      super.init(viewMode: .sourceAccurate)
    }
    override func visit(_ node: TypeAliasDeclSyntax) -> SyntaxVisitorContinueKind {
      let target = stubTypeBaseName(node.initializer.value)
      aliases[node.name.text] = target
      aliases["\(moduleName).\(node.name.text)"] = target
      return .skipChildren
    }
  }
  let aliasCollector = AliasCollector(moduleName: stub.name)
  aliasCollector.walk(parsed)
  final class ExtChecker: SyntaxVisitor {
    let aliases: [String: String]
    var violation: String?
    init(aliases: [String: String]) {
      self.aliases = aliases
      super.init(viewMode: .sourceAccurate)
    }
    override func visit(_ node: ExtensionDeclSyntax) -> SyntaxVisitorContinueKind {
      if violation != nil { return .skipChildren }
      let raw = node.extendedType.trimmedDescription
      var current = stubTypeBaseName(node.extendedType)
      var seen: Set<String> = []
      while !forbiddenStubExtensionTypes.contains(current),
            let next = aliases[current],
            seen.insert(current).inserted {
        current = next
      }
      if forbiddenStubExtensionTypes.contains(current) {
        violation = raw
        return .skipChildren
      }
      return .skipChildren
    }
  }
  let checker = ExtChecker(aliases: aliasCollector.aliases)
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

