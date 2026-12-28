import Foundation
import SwiftSyntax

final class UnselectedContractCollector: SyntaxVisitor {
  let attachment: SourceAnnotations
  let selectedOffsets: Set<Int>
  var items: [RawUnselectedContract] = []

  init(attachment: SourceAnnotations, selectedOffsets: Set<Int>) {
    self.attachment = attachment
    self.selectedOffsets = selectedOffsets
    super.init(viewMode: .sourceAccurate)
  }

  private func record(_ node: some DeclSyntaxProtocol, kind: String, name: String) {
    let offset = node.positionAfterSkippingLeadingTrivia.utf8Offset
    guard !selectedOffsets.contains(offset) else { return }
    let annotations = attachment.declaration(node)
    guard annotations.contains(where: { $0.kind == "contract" }) else { return }
    items.append(RawUnselectedContract(
      kind: kind,
      name: name,
      syntax: DeclSyntax(node),
      contracts: annotations.map { (kind: $0.kind, text: $0.text) }
    ))
  }

  override func visit(_ node: FunctionDeclSyntax) -> SyntaxVisitorContinueKind {
    record(node, kind: "function", name: node.name.text)
    return .visitChildren
  }

  override func visit(_ node: InitializerDeclSyntax) -> SyntaxVisitorContinueKind {
    record(node, kind: "initializer", name: "init\(node.optionalMark?.text ?? "")")
    return .visitChildren
  }

  override func visit(_ node: VariableDeclSyntax) -> SyntaxVisitorContinueKind {
    let isComputed = node.bindings.contains { $0.accessorBlock != nil }
    let name = node.bindings.first?.pattern.as(IdentifierPatternSyntax.self)?.identifier.text
      ?? node.bindings.first?.pattern.trimmedDescription
      ?? "_"
    record(node, kind: isComputed ? "computedProperty" : "storedProperty", name: name)
    return .visitChildren
  }

  override func visit(_ node: StructDeclSyntax) -> SyntaxVisitorContinueKind {
    record(node, kind: "struct", name: node.name.text)
    return .visitChildren
  }

  override func visit(_ node: EnumDeclSyntax) -> SyntaxVisitorContinueKind {
    record(node, kind: "enum", name: node.name.text)
    return .visitChildren
  }

  override func visit(_ node: ClassDeclSyntax) -> SyntaxVisitorContinueKind {
    record(node, kind: "class", name: node.name.text)
    return .visitChildren
  }

  override func visit(_ node: ProtocolDeclSyntax) -> SyntaxVisitorContinueKind {
    record(node, kind: "protocol", name: node.name.text)
    return .visitChildren
  }

  override func visit(_ node: ExtensionDeclSyntax) -> SyntaxVisitorContinueKind {
    record(node, kind: "extension", name: node.extendedType.trimmedDescription)
    return .visitChildren
  }
}

private struct ExtractedContractClause: Encodable {
  let kind: String
  let expression: String
}

private struct ExtractedTypeRefinement: Encodable {
  let target: String
  let type: String
}

private struct ExtractedParam: Encodable {
  let label: String
  let name: String
  let swiftType: String
}

private struct ExtractedCallable: Encodable {
  var id: String
  let kind: String
  let name: String
  let owner: String?
  let ownerKind: String?
  let ownerGenerics: [String]
  let modifiers: [String]
  let typeParams: [String]
  let whereClause: String?
  let params: [ExtractedParam]
  let returnType: String
  let throwsType: String?
  let failable: String?
  let signature: String
  let line: Int
  let verified: Bool
  let extern: Bool
  let pure: Bool
  let opaque: Bool
  let assumeFinal: Bool
  let contract: [String]
  let requires: [String]
  let ensures: [String]
  let decreases: [String]
  let typeRefinements: [ExtractedTypeRefinement]
  let syntax: String
  let contracts: [ExtractedContractClause]
}

private struct ExtractedUnselectedContract: Encodable {
  var id: String
  let kind: String
  let name: String
  let owner: String?
  let ownerKind: String?
  let ownerGenerics: [String]
  let signature: String
  let line: Int
  let contract: [String]
  let requires: [String]
  let ensures: [String]
  let contracts: [ExtractedContractClause]
}

private struct ExtractedModulePayload: Encodable {
  let schema: Int
  let lemmaswift: String
  let file: String
  let functions: [ExtractedCallable]
  let initializers: [ExtractedCallable]
  let computedProperties: [ExtractedCallable]
  let unselectedContracts: [ExtractedUnselectedContract]
}

private func ownerMetadata(_ node: some SyntaxProtocol) -> (owner: String?, ownerKind: String?, generics: [String]) {
  var parts: [String] = []
  var generics: [String] = []
  var immediateKind: String? = nil
  var parent = node.parent
  while let current = parent {
    let nominal: (String, String, GenericParameterClauseSyntax?)? =
      current.as(StructDeclSyntax.self).map { ("struct", $0.name.text, $0.genericParameterClause) }
      ?? current.as(EnumDeclSyntax.self).map { ("enum", $0.name.text, $0.genericParameterClause) }
      ?? current.as(ClassDeclSyntax.self).map { ("class", $0.name.text, $0.genericParameterClause) }
    if let (kind, name, genericClause) = nominal {
      if immediateKind == nil { immediateKind = kind }
      parts.insert(name, at: 0)
      generics.insert(contentsOf: (genericClause?.parameters ?? []).map { $0.trimmedDescription }, at: 0)
    } else if let ext = current.as(ExtensionDeclSyntax.self) {
      if immediateKind == nil { immediateKind = "extension" }
      parts.insert(ext.extendedType.trimmedDescription, at: 0)
    }
    parent = current.parent
  }
  return (parts.isEmpty ? nil : parts.joined(separator: "."), immediateKind, generics)
}

private func extractParams(_ clause: FunctionParameterClauseSyntax) -> [ExtractedParam] {
  clause.parameters.map { param in
    let label = param.firstName.text
    let name = (param.secondName ?? param.firstName).text
    return ExtractedParam(label: label, name: name, swiftType: param.type.trimmedDescription)
  }
}

private func extractThrowsType(_ throwsClause: ThrowsClauseSyntax?) -> String? {
  guard let throwsClause else { return nil }
  if let type = throwsClause.type { return type.trimmedDescription }
  return "Error"
}

private func extractThrowsType(_ effects: FunctionEffectSpecifiersSyntax?) -> String? {
  extractThrowsType(effects?.throwsClause)
}

private func propertyGetterEffects(_ binding: PatternBindingSyntax) -> AccessorEffectSpecifiersSyntax? {
  guard let accessors = binding.accessorBlock,
    let decls = accessors.accessors.as(AccessorDeclListSyntax.self),
    let getDecl = decls.first(where: { $0.accessorSpecifier.text == "get" }) else {
    return nil
  }
  return getDecl.effectSpecifiers
}

private func extractTypeRefinements(_ contracts: [(kind: String, text: String)]) -> [ExtractedTypeRefinement] {
  contracts.compactMap { clause in
    guard clause.kind == "type" else { return nil }
    let words = clause.text.split(whereSeparator: \.isWhitespace)
    guard words.count == 2 else { return nil }
    return ExtractedTypeRefinement(target: String(words[0]), type: String(words[1]))
  }
}

private func functionSignatureHeader(_ fn: FunctionDeclSyntax) -> String {
  fn.with(\.body, nil).trimmedDescription
}

private func initializerSignatureHeader(_ initDecl: InitializerDeclSyntax) -> String {
  initDecl.with(\.body, nil).trimmedDescription
}

private func propertySignatureHeader(_ decl: VariableDeclSyntax, binding: PatternBindingSyntax?) -> String {
  if let binding {
    let stripped = binding.with(\.accessorBlock, nil).with(\.initializer, nil)
    let base = decl.with(\.bindings, PatternBindingListSyntax([stripped])).trimmedDescription
    if let effects = propertyGetterEffects(binding) {
      return "\(base) { get \(effects.trimmedDescription) }"
    }
    return base
  }
  return decl.trimmedDescription
}

private func unselectedSignatureHeader(_ item: RawUnselectedContract) -> String {
  switch item.syntax.as(DeclSyntaxEnum.self) {
  case .functionDecl(let fn): functionSignatureHeader(fn)
  case .initializerDecl(let initDecl): initializerSignatureHeader(initDecl)
  case .variableDecl(let prop): propertySignatureHeader(prop, binding: prop.bindings.first)
  case .structDecl(let s): "struct \(s.name.text)"
  case .enumDecl(let e): "enum \(e.name.text)"
  case .classDecl(let c): "class \(c.name.text)"
  case .protocolDecl(let p): "protocol \(p.name.text)"
  case .extensionDecl(let ext): "extension \(ext.extendedType.trimmedDescription)"
  default: item.name
  }
}

private func disambiguateIDs(
  functions: inout [ExtractedCallable],
  initializers: inout [ExtractedCallable],
  computedProperties: inout [ExtractedCallable],
  unselected: inout [ExtractedUnselectedContract]
) {
  struct Entry { let base, selector, typed: String; let line: Int }
  func makeEntry(owner: String?, name: String, params: [ExtractedParam]?, line: Int) -> Entry {
    let base = owner.map { "\($0).\(name)" } ?? name
    guard let params else { return Entry(base: base, selector: base, typed: base, line: line) }
    let selector = "\(base)(\(params.map { "\($0.label):" }.joined()))"
    let typed = "\(base)(\(params.map { "\($0.label): \($0.swiftType)" }.joined(separator: ", ")))"
    return Entry(base: base, selector: selector, typed: typed, line: line)
  }

  let entries = functions.map { makeEntry(owner: $0.owner, name: $0.name, params: $0.params, line: $0.line) }
    + initializers.map { makeEntry(owner: $0.owner, name: $0.name, params: $0.params, line: $0.line) }
    + computedProperties.map { makeEntry(owner: $0.owner, name: $0.name, params: nil, line: $0.line) }
    + unselected.map { makeEntry(owner: $0.owner, name: $0.name, params: nil, line: $0.line) }

  let baseCounts = Dictionary(grouping: entries, by: \.base).mapValues(\.count)
  let selectorCounts = Dictionary(grouping: entries, by: \.selector).mapValues(\.count)
  let typedCounts = Dictionary(grouping: entries, by: \.typed).mapValues(\.count)

  func pick(_ e: Entry) -> String {
    if (baseCounts[e.base] ?? 0) == 1 { return e.base }
    if (selectorCounts[e.selector] ?? 0) == 1 { return e.selector }
    if (typedCounts[e.typed] ?? 0) == 1 { return e.typed }
    return "\(e.typed)@L\(e.line)"
  }

  var cursor = 0
  for idx in functions.indices { functions[idx].id = pick(entries[cursor]); cursor += 1 }
  for idx in initializers.indices { initializers[idx].id = pick(entries[cursor]); cursor += 1 }
  for idx in computedProperties.indices { computedProperties[idx].id = pick(entries[cursor]); cursor += 1 }
  for idx in unselected.indices { unselected[idx].id = pick(entries[cursor]); cursor += 1 }
}

func encodeExtractedModule(_ module: RawModule, file: String, version: String) throws -> Data {
  func encodeClauses(_ contracts: [(kind: String, text: String)]) -> [ExtractedContractClause] {
    contracts.map { ExtractedContractClause(kind: $0.kind, expression: $0.text) }
  }

  func makeCallable(
    kind: String, name: String, node: some SyntaxProtocol,
    modifiers: DeclModifierListSyntax, typeParams: [String], whereClause: String?,
    params: [ExtractedParam], returnType: String, throwsType: String?, failable: String?,
    signature: String, contracts: [(kind: String, text: String)]
  ) -> ExtractedCallable {
    let meta = ownerMetadata(node)
    return ExtractedCallable(
      id: "", kind: kind, name: name,
      owner: meta.owner, ownerKind: meta.ownerKind, ownerGenerics: meta.generics,
      modifiers: modifiers.map { $0.trimmedDescription },
      typeParams: typeParams, whereClause: whereClause, params: params,
      returnType: returnType, throwsType: throwsType, failable: failable,
      signature: signature, line: sourceSpan(of: node, file: file).line,
      verified: contracts.contains { $0.kind == "verify" },
      extern: contracts.contains { $0.kind == "extern" },
      pure: contracts.contains { $0.kind == "pure" },
      opaque: contracts.contains { $0.kind == "opaque" },
      assumeFinal: contracts.contains { $0.kind == "assume_final" },
      contract: contracts.filter { $0.kind == "contract" }.map(\.text),
      requires: contracts.filter { $0.kind == "requires" }.map(\.text),
      ensures: contracts.filter { $0.kind == "ensures" }.map(\.text),
      decreases: contracts.filter { $0.kind == "decreases" }.map(\.text),
      typeRefinements: extractTypeRefinements(contracts),
      syntax: node.trimmedDescription,
      contracts: encodeClauses(contracts)
    )
  }

  var functions = module.functions.map { fn in
    makeCallable(
      kind: "function", name: fn.syntax.name.text, node: fn.syntax,
      modifiers: fn.syntax.modifiers,
      typeParams: (fn.syntax.genericParameterClause?.parameters ?? []).map { $0.trimmedDescription },
      whereClause: fn.syntax.genericWhereClause?.trimmedDescription,
      params: extractParams(fn.syntax.signature.parameterClause),
      returnType: fn.syntax.signature.returnClause?.type.trimmedDescription ?? "Void",
      throwsType: extractThrowsType(fn.syntax.signature.effectSpecifiers),
      failable: nil, signature: functionSignatureHeader(fn.syntax), contracts: fn.contracts
    )
  }

  var initializers = module.initializers.map { initItem -> ExtractedCallable in
    let meta = ownerMetadata(initItem.syntax)
    let failable = initItem.syntax.optionalMark?.text
    let ownerType: String
    if let owner = meta.owner {
      let genericNames = meta.generics.map {
        $0.split(separator: ":").first.map { String($0).trimmingCharacters(in: .whitespaces) } ?? $0
      }
      let genericSuffix = meta.generics.isEmpty ? "" : "<\(genericNames.joined(separator: ", "))>"
      ownerType = owner + genericSuffix + (failable ?? "")
    } else {
      ownerType = "Self" + (failable ?? "")
    }
    return makeCallable(
      kind: "initializer", name: "init\(failable ?? "")", node: initItem.syntax,
      modifiers: initItem.syntax.modifiers,
      typeParams: (initItem.syntax.genericParameterClause?.parameters ?? []).map { $0.trimmedDescription },
      whereClause: initItem.syntax.genericWhereClause?.trimmedDescription,
      params: extractParams(initItem.syntax.signature.parameterClause),
      returnType: ownerType,
      throwsType: extractThrowsType(initItem.syntax.signature.effectSpecifiers),
      failable: failable, signature: initializerSignatureHeader(initItem.syntax), contracts: initItem.contracts
    )
  }

  var computedProperties = module.computedProperties.map { prop in
    makeCallable(
      kind: "computedProperty", name: prop.name.text, node: prop.decl,
      modifiers: prop.decl.modifiers, typeParams: [], whereClause: nil, params: [],
      returnType: prop.binding.typeAnnotation?.type.trimmedDescription ?? "",
      throwsType: extractThrowsType(propertyThrowsClause(prop.binding)),
      failable: nil, signature: propertySignatureHeader(prop.decl, binding: prop.binding), contracts: prop.contracts
    )
  }

  var unselected = module.unselectedContracts.map { item -> ExtractedUnselectedContract in
    let meta = ownerMetadata(item.syntax)
    return ExtractedUnselectedContract(
      id: "", kind: item.kind, name: item.name,
      owner: meta.owner, ownerKind: meta.ownerKind, ownerGenerics: meta.generics,
      signature: unselectedSignatureHeader(item), line: sourceSpan(of: item.syntax, file: file).line,
      contract: item.contracts.filter { $0.kind == "contract" }.map(\.text),
      requires: item.contracts.filter { $0.kind == "requires" }.map(\.text),
      ensures: item.contracts.filter { $0.kind == "ensures" }.map(\.text),
      contracts: encodeClauses(item.contracts)
    )
  }

  disambiguateIDs(
    functions: &functions,
    initializers: &initializers,
    computedProperties: &computedProperties,
    unselected: &unselected
  )

  let payload = ExtractedModulePayload(
    schema: 1,
    lemmaswift: version,
    file: file,
    functions: functions,
    initializers: initializers,
    computedProperties: computedProperties,
    unselectedContracts: unselected
  )
  let encoder = JSONEncoder()
  encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
  return try encoder.encode(payload)
}
