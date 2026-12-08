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
    if let type = current.as(StructDeclSyntax.self) {
      if immediateKind == nil { immediateKind = "struct" }
      parts.insert(type.name.text, at: 0)
      let gp = (type.genericParameterClause?.parameters ?? []).map { $0.trimmedDescription }
      generics.insert(contentsOf: gp, at: 0)
    } else if let type = current.as(EnumDeclSyntax.self) {
      if immediateKind == nil { immediateKind = "enum" }
      parts.insert(type.name.text, at: 0)
      let gp = (type.genericParameterClause?.parameters ?? []).map { $0.trimmedDescription }
      generics.insert(contentsOf: gp, at: 0)
    } else if let type = current.as(ClassDeclSyntax.self) {
      if immediateKind == nil { immediateKind = "class" }
      parts.insert(type.name.text, at: 0)
      let gp = (type.genericParameterClause?.parameters ?? []).map { $0.trimmedDescription }
      generics.insert(contentsOf: gp, at: 0)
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
  if let fn = item.syntax.as(FunctionDeclSyntax.self) {
    return functionSignatureHeader(fn)
  }
  if let initDecl = item.syntax.as(InitializerDeclSyntax.self) {
    return initializerSignatureHeader(initDecl)
  }
  if let prop = item.syntax.as(VariableDeclSyntax.self) {
    return propertySignatureHeader(prop, binding: prop.bindings.first)
  }
  if let s = item.syntax.as(StructDeclSyntax.self) {
    return "struct \(s.name.text)"
  }
  if let e = item.syntax.as(EnumDeclSyntax.self) {
    return "enum \(e.name.text)"
  }
  if let c = item.syntax.as(ClassDeclSyntax.self) {
    return "class \(c.name.text)"
  }
  if let p = item.syntax.as(ProtocolDeclSyntax.self) {
    return "protocol \(p.name.text)"
  }
  if let ext = item.syntax.as(ExtensionDeclSyntax.self) {
    return "extension \(ext.extendedType.trimmedDescription)"
  }
  return item.name
}

private func baseQualifiedName(owner: String?, name: String) -> String {
  owner.map { "\($0).\(name)" } ?? name
}

private func selectorQualifiedName(owner: String?, name: String, params: [ExtractedParam], isCallableWithParams: Bool) -> String {
  let base = baseQualifiedName(owner: owner, name: name)
  guard isCallableWithParams else { return base }
  let labels = params.map { "\($0.label):" }.joined()
  return "\(base)(\(labels))"
}

private func typedQualifiedName(owner: String?, name: String, params: [ExtractedParam], isCallableWithParams: Bool) -> String {
  let base = baseQualifiedName(owner: owner, name: name)
  guard isCallableWithParams else { return base }
  let parts = params.map { "\($0.label): \($0.swiftType)" }.joined(separator: ", ")
  return "\(base)(\(parts))"
}

private func disambiguateIDs(
  functions: inout [ExtractedCallable],
  initializers: inout [ExtractedCallable],
  computedProperties: inout [ExtractedCallable],
  unselected: inout [ExtractedUnselectedContract]
) {
  struct Entry {
    let base: String
    let selector: String
    let typed: String
    let line: Int
  }

  var entries: [Entry] = []
  for f in functions {
    entries.append(Entry(
      base: baseQualifiedName(owner: f.owner, name: f.name),
      selector: selectorQualifiedName(owner: f.owner, name: f.name, params: f.params, isCallableWithParams: true),
      typed: typedQualifiedName(owner: f.owner, name: f.name, params: f.params, isCallableWithParams: true),
      line: f.line
    ))
  }
  for i in initializers {
    entries.append(Entry(
      base: baseQualifiedName(owner: i.owner, name: i.name),
      selector: selectorQualifiedName(owner: i.owner, name: i.name, params: i.params, isCallableWithParams: true),
      typed: typedQualifiedName(owner: i.owner, name: i.name, params: i.params, isCallableWithParams: true),
      line: i.line
    ))
  }
  for p in computedProperties {
    let base = baseQualifiedName(owner: p.owner, name: p.name)
    entries.append(Entry(base: base, selector: base, typed: base, line: p.line))
  }
  for u in unselected {
    let base = baseQualifiedName(owner: u.owner, name: u.name)
    entries.append(Entry(base: base, selector: base, typed: base, line: u.line))
  }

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

  var functions = module.functions.map { fn -> ExtractedCallable in
    let meta = ownerMetadata(fn.syntax)
    let params = extractParams(fn.syntax.signature.parameterClause)
    let typeParams = (fn.syntax.genericParameterClause?.parameters ?? []).map { $0.trimmedDescription }
    let returnType = fn.syntax.signature.returnClause?.type.trimmedDescription ?? "Void"
    let whereText = fn.syntax.genericWhereClause?.trimmedDescription
    let line = sourceSpan(of: fn.syntax, file: file).line
    return ExtractedCallable(
      id: "",
      kind: "function",
      name: fn.syntax.name.text,
      owner: meta.owner,
      ownerKind: meta.ownerKind,
      ownerGenerics: meta.generics,
      modifiers: fn.syntax.modifiers.map { $0.trimmedDescription },
      typeParams: typeParams,
      whereClause: whereText,
      params: params,
      returnType: returnType,
      throwsType: extractThrowsType(fn.syntax.signature.effectSpecifiers),
      failable: nil,
      signature: functionSignatureHeader(fn.syntax),
      line: line,
      verified: fn.contracts.contains { $0.kind == "verify" },
      extern: fn.contracts.contains { $0.kind == "extern" },
      pure: fn.contracts.contains { $0.kind == "pure" },
      opaque: fn.contracts.contains { $0.kind == "opaque" },
      assumeFinal: fn.contracts.contains { $0.kind == "assume_final" },
      contract: fn.contracts.filter { $0.kind == "contract" }.map(\.text),
      requires: fn.contracts.filter { $0.kind == "requires" }.map(\.text),
      ensures: fn.contracts.filter { $0.kind == "ensures" }.map(\.text),
      decreases: fn.contracts.filter { $0.kind == "decreases" }.map(\.text),
      typeRefinements: extractTypeRefinements(fn.contracts),
      syntax: fn.syntax.trimmedDescription,
      contracts: encodeClauses(fn.contracts)
    )
  }

  var initializers = module.initializers.map { initItem -> ExtractedCallable in
    let meta = ownerMetadata(initItem.syntax)
    let failable = initItem.syntax.optionalMark?.text
    let params = extractParams(initItem.syntax.signature.parameterClause)
    let ownerType: String
    if let owner = meta.owner {
      let genericSuffix = meta.generics.isEmpty ? "" : "<\(meta.generics.map { $0.split(separator: ":").first.map { String($0).trimmingCharacters(in: .whitespaces) } ?? $0 }.joined(separator: ", "))>"
      ownerType = owner + genericSuffix + (failable ?? "")
    } else {
      ownerType = "Self" + (failable ?? "")
    }
    let line = sourceSpan(of: initItem.syntax, file: file).line
    return ExtractedCallable(
      id: "",
      kind: "initializer",
      name: "init\(failable ?? "")",
      owner: meta.owner,
      ownerKind: meta.ownerKind,
      ownerGenerics: meta.generics,
      modifiers: initItem.syntax.modifiers.map { $0.trimmedDescription },
      typeParams: (initItem.syntax.genericParameterClause?.parameters ?? []).map { $0.trimmedDescription },
      whereClause: initItem.syntax.genericWhereClause?.trimmedDescription,
      params: params,
      returnType: ownerType,
      throwsType: extractThrowsType(initItem.syntax.signature.effectSpecifiers),
      failable: failable,
      signature: initializerSignatureHeader(initItem.syntax),
      line: line,
      verified: initItem.contracts.contains { $0.kind == "verify" },
      extern: initItem.contracts.contains { $0.kind == "extern" },
      pure: initItem.contracts.contains { $0.kind == "pure" },
      opaque: initItem.contracts.contains { $0.kind == "opaque" },
      assumeFinal: initItem.contracts.contains { $0.kind == "assume_final" },
      contract: initItem.contracts.filter { $0.kind == "contract" }.map(\.text),
      requires: initItem.contracts.filter { $0.kind == "requires" }.map(\.text),
      ensures: initItem.contracts.filter { $0.kind == "ensures" }.map(\.text),
      decreases: initItem.contracts.filter { $0.kind == "decreases" }.map(\.text),
      typeRefinements: extractTypeRefinements(initItem.contracts),
      syntax: initItem.syntax.trimmedDescription,
      contracts: encodeClauses(initItem.contracts)
    )
  }

  var computedProperties = module.computedProperties.map { prop -> ExtractedCallable in
    let meta = ownerMetadata(prop.decl)
    let returnType = prop.binding.typeAnnotation?.type.trimmedDescription ?? ""
    let line = sourceSpan(of: prop.decl, file: file).line
    return ExtractedCallable(
      id: "",
      kind: "computedProperty",
      name: prop.name.text,
      owner: meta.owner,
      ownerKind: meta.ownerKind,
      ownerGenerics: meta.generics,
      modifiers: prop.decl.modifiers.map { $0.trimmedDescription },
      typeParams: [],
      whereClause: nil,
      params: [],
      returnType: returnType,
      throwsType: extractThrowsType(propertyThrowsClause(prop.binding)),
      failable: nil,
      signature: propertySignatureHeader(prop.decl, binding: prop.binding),
      line: line,
      verified: prop.contracts.contains { $0.kind == "verify" },
      extern: prop.contracts.contains { $0.kind == "extern" },
      pure: prop.contracts.contains { $0.kind == "pure" },
      opaque: prop.contracts.contains { $0.kind == "opaque" },
      assumeFinal: prop.contracts.contains { $0.kind == "assume_final" },
      contract: prop.contracts.filter { $0.kind == "contract" }.map(\.text),
      requires: prop.contracts.filter { $0.kind == "requires" }.map(\.text),
      ensures: prop.contracts.filter { $0.kind == "ensures" }.map(\.text),
      decreases: prop.contracts.filter { $0.kind == "decreases" }.map(\.text),
      typeRefinements: extractTypeRefinements(prop.contracts),
      syntax: prop.decl.trimmedDescription,
      contracts: encodeClauses(prop.contracts)
    )
  }

  var unselected = module.unselectedContracts.map { item -> ExtractedUnselectedContract in
    let meta = ownerMetadata(item.syntax)
    let line = sourceSpan(of: item.syntax, file: file).line
    return ExtractedUnselectedContract(
      id: "",
      kind: item.kind,
      name: item.name,
      owner: meta.owner,
      ownerKind: meta.ownerKind,
      ownerGenerics: meta.generics,
      signature: unselectedSignatureHeader(item),
      line: line,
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
