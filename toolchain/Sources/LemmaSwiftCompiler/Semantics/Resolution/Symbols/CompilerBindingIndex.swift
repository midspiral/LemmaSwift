// Maps compiler-produced USRs to LemmaSwift's stable declaration IDs. No Swift lexical search
// happens here: SourceKit has already selected overloads, applied shadowing, and distinguished
// value/type use.

enum CompilerBindingPurpose {
  case callable
  case type
  case value
}

enum CompilerBindingLookup {
  case declaration(RawDeclaration)
  case external(RawCompilerReference)
  case missing
}

struct CompilerBindingIndex: Sendable {
  private let declarationsBySymbolID: [String: RawDeclaration]
  private let declarationsByQualifiedName: [String: [RawDeclaration]]
  private let referencesByFile: [String: [RawCompilerReference]]
  let typeFactsByFile: [String: [RawCompilerTypeFact]]
  let moduleNames: Set<String>
  let specifications: SpecificationNameResolver

  init(in bundle: RawExtractionBundle) {
    let declarations = bundle.files.flatMap(\.declarations)
    declarationsBySymbolID = Dictionary(
      declarations.map { ($0.symbolID, $0) }, uniquingKeysWith: { first, _ in first })
    declarationsByQualifiedName = Dictionary(grouping: declarations, by: \.qualifiedName)
    referencesByFile = bundle.files.reduce(into: [:]) { result, file in
      let references = file.compilerBindings?.references ?? []
      result[file.sourcePath, default: []] += references
      for spanFile in Set(file.declarations.map(\.span.file)) where spanFile != file.sourcePath {
        result[spanFile, default: []] += references
      }
    }
    typeFactsByFile = bundle.files.reduce(into: [:]) { result, file in
      let facts = file.compilerBindings?.typeFacts ?? []
      result[file.sourcePath, default: []] += facts
      for spanFile in Set(file.declarations.map(\.span.file)) where spanFile != file.sourcePath {
        result[spanFile, default: []] += facts
      }
    }
    moduleNames = Set(bundle.files.compactMap(\.moduleName))
    specifications = SpecificationNameResolver(in: bundle)
  }

  func lookup(
    at span: SourceSpan,
    purpose: CompilerBindingPurpose,
    writtenName: String? = nil
  ) -> CompilerBindingLookup {
    let candidates = references(in: span).filter { reference in
      guard let writtenName else { return true }
      return referenceLeaf(reference.name) == referenceLeaf(writtenName)
    }
    guard let reference = preferredReference(in: candidates, purpose: purpose) else {
      return .missing
    }
    guard let symbolID = reference.targetSymbolID,
      let declaration = declarationsBySymbolID[symbolID]
    else {
      // RawRepresentable constructors may be synthesized outside the indexed declaration tree;
      // SourceKit also emits their local enum target at the same token.
      if purpose == .callable, reference.kind.contains(".function.constructor"),
        let declaration = declarationAtSamePosition(as: reference, in: candidates)
      {
        return .declaration(declaration)
      }
      return .external(reference)
    }
    return .declaration(declaration)
  }

  func specificationDeclaration(
    named name: String,
    from symbolID: String,
    typeOnly: Bool = false,
    at span: SourceSpan
  ) -> RawDeclaration? {
    guard specifications.contains(span) else { return nil }
    return specificationDeclaration(named: name, from: symbolID, typeOnly: typeOnly)
  }

  func specificationDeclaration(
    named name: String,
    from symbolID: String,
    typeOnly: Bool = false
  ) -> RawDeclaration? {
    let qualifiedName =
      typeOnly
      ? specifications.lexicalTypeTarget(for: name, from: symbolID)
      : specifications.lexicalTarget(for: name, from: symbolID)
    guard let qualifiedName else { return nil }
    let matches = declarationsByQualifiedName[qualifiedName] ?? []
    return matches.count == 1 ? matches[0] : nil
  }

  func specificationHasTypeTarget(named name: String, from symbolID: String) -> Bool {
    specifications.lexicalTypeTarget(for: name, from: symbolID) != nil
  }

  func declaration(symbolID: String) -> RawDeclaration? {
    declarationsBySymbolID[symbolID]
  }

  func declaration(canonicalTypeName: String) -> RawDeclaration? {
    let unqualified = moduleNames.reduce(canonicalTypeName) { name, module in
      name.hasPrefix("\(module).") ? String(name.dropFirst(module.count + 1)) : name
    }
    let matches = declarationsByQualifiedName[unqualified] ?? []
    return matches.count == 1 ? matches[0] : nil
  }

  func nominalDeclaration(owning declaration: RawDeclaration) -> RawDeclaration? {
    if let ownerID = declaration.parentSymbolID,
      let owner = declarationsBySymbolID[ownerID],
      owner.kind == .structure || owner.kind == .enumeration
    {
      return owner
    }
    let components = declaration.qualifiedName.split(separator: ".")
    guard components.count > 1 else { return nil }
    let ownerName = components.dropLast().joined(separator: ".")
    return declarationsByQualifiedName[ownerName]?.first {
      $0.kind == .structure || $0.kind == .enumeration
    }
  }

  func memberDeclaration(named name: String, of ownerSymbolID: String) -> RawDeclaration? {
    let matches = declarationsBySymbolID.values.filter {
      $0.parentSymbolID == ownerSymbolID && $0.name == name
    }
    return matches.count == 1 ? matches[0] : nil
  }

  func referencedSymbolIDs(in span: SourceSpan) -> Set<String> {
    Set(references(in: span).compactMap(\.targetSymbolID))
  }

  private func references(in span: SourceSpan) -> [RawCompilerReference] {
    referencesByFile[span.file, default: []].filter { contains($0, in: span) }
  }

  private func preferredReference(
    in references: [RawCompilerReference],
    purpose: CompilerBindingPurpose
  ) -> RawCompilerReference? {
    guard let lastPosition = references.map({ ($0.line, $0.column) }).max(by: { $0 < $1 })
    else { return nil }
    let terminal = references.filter { ($0.line, $0.column) == lastPosition }
    let matching = terminal.filter { matches($0, purpose: purpose) }
    return matching.first { $0.targetSymbolID != nil } ?? matching.first
  }

  private func matches(
    _ reference: RawCompilerReference,
    purpose: CompilerBindingPurpose
  ) -> Bool {
    switch purpose {
    case .callable:
      reference.kind.contains(".function.") || reference.kind.contains(".enumelement")
        || reference.kind.contains(".var.")
    case .type:
      [".struct", ".enum", ".class", ".protocol", ".typealias", ".associatedtype"]
        .contains { reference.kind.hasSuffix($0) }
    case .value:
      reference.kind.contains(".var.") || reference.kind.contains(".enumelement")
    }
  }

  private func declarationAtSamePosition(
    as reference: RawCompilerReference,
    in candidates: [RawCompilerReference]
  ) -> RawDeclaration? {
    candidates.lazy
      .filter { ($0.line, $0.column) == (reference.line, reference.column) }
      .compactMap(\.targetSymbolID)
      .compactMap { declarationsBySymbolID[$0] }
      .first { $0.kind == .structure || $0.kind == .enumeration }
  }

  private func contains(_ reference: RawCompilerReference, in span: SourceSpan) -> Bool {
    let point = (reference.line, reference.column)
    return point >= (span.start.line, span.start.column)
      && point <= (span.end.line, span.end.column)
  }

  private func referenceLeaf(_ name: String) -> String {
    let unqualified = name.split(separator: ".").last.map(String.init) ?? name
    return String(unqualified.prefix { $0 != "(" })
  }
}
