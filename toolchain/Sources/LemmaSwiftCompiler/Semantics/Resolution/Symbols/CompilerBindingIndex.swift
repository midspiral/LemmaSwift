enum CompilerBindingPurpose { case callable, type, value }

enum CompilerBindingLookup {
  case declaration(RawDeclaration)
  case external(RawCompilerReference)
  case missing
}

/// A read-only view of the identities and types selected by SourceKit.
struct CompilerBindingIndex: Sendable {
  private let declarations: [RawDeclaration]
  private let byID: [String: RawDeclaration]
  private let byName: [String: [RawDeclaration]]
  private let references: [String: [RawCompilerReference]]
  let typeFactsByFile: [String: [RawCompilerTypeFact]]
  let moduleNames: Set<String>
  let specifications: SpecificationNameResolver

  init(in bundle: RawExtractionBundle) {
    declarations = bundle.files.flatMap(\.declarations)
    byID = Dictionary(declarations.map { ($0.symbolID, $0) }, uniquingKeysWith: { a, _ in a })
    byName = Dictionary(grouping: declarations, by: \.qualifiedName)
    references = Self.fileValues(in: bundle) { $0.compilerBindings?.references ?? [] }
    typeFactsByFile = Self.fileValues(in: bundle) { $0.compilerBindings?.typeFacts ?? [] }
    moduleNames = Set(bundle.files.compactMap(\.moduleName))
    specifications = SpecificationNameResolver(in: bundle)
  }

  func lookup(
    at span: SourceSpan, purpose: CompilerBindingPurpose, writtenName: String? = nil
  ) -> CompilerBindingLookup {
    let candidates = references(in: span).filter {
      writtenName == nil || leaf($0.name) == leaf(writtenName!)
    }
    guard let position = candidates.map({ ($0.line, $0.column) }).max(by: { $0 < $1 }) else {
      return .missing
    }
    let matches = candidates.filter {
      ($0.line, $0.column) == position && matchesPurpose($0, purpose)
    }
    guard let reference = matches.first(where: { $0.targetSymbolID != nil }) ?? matches.first else {
      return .missing
    }
    if let id = reference.targetSymbolID, let declaration = byID[id] {
      return .declaration(declaration)
    }
    if purpose == .callable, reference.kind.contains(".function.constructor"),
      let declaration = candidates.filter({ ($0.line, $0.column) == position })
        .compactMap({ $0.targetSymbolID }).compactMap({ byID[$0] })
        .first(where: { $0.kind == .structure || $0.kind == .enumeration })
    {
      return .declaration(declaration)
    }
    return .external(reference)
  }

  func specificationDeclaration(
    named name: String, from symbolID: String, typeOnly: Bool = false,
    at span: SourceSpan? = nil
  ) -> RawDeclaration? {
    guard span == nil || specifications.contains(span!) else { return nil }
    let qualified = typeOnly
      ? specifications.lexicalTypeTarget(for: name, from: symbolID)
      : specifications.lexicalTarget(for: name, from: symbolID)
    guard let qualified, let matches = byName[qualified], matches.count == 1 else { return nil }
    return matches[0]
  }

  func specificationHasTypeTarget(named name: String, from symbolID: String) -> Bool {
    specifications.lexicalTypeTarget(for: name, from: symbolID) != nil
  }

  func declaration(symbolID: String) -> RawDeclaration? { byID[symbolID] }

  func declaration(canonicalTypeName name: String) -> RawDeclaration? {
    let local = moduleNames.reduce(name) { value, module in
      value.hasPrefix("\(module).") ? String(value.dropFirst(module.count + 1)) : value
    }
    guard let matches = byName[local], matches.count == 1 else { return nil }
    return matches[0]
  }

  func nominalDeclaration(owning declaration: RawDeclaration) -> RawDeclaration? {
    if let parent = declaration.parentSymbolID, let owner = byID[parent], owner.isNominal {
      return owner
    }
    let ownerName = declaration.qualifiedName.split(separator: ".").dropLast().joined(separator: ".")
    return byName[ownerName]?.first(where: \.isNominal)
  }

  func memberDeclaration(named name: String, of ownerID: String) -> RawDeclaration? {
    let matches = declarations.filter { $0.parentSymbolID == ownerID && $0.name == name }
    return matches.count == 1 ? matches[0] : nil
  }

  func referencedSymbolIDs(in span: SourceSpan) -> Set<String> {
    Set(references(in: span).compactMap(\.targetSymbolID))
  }

  private func references(in span: SourceSpan) -> [RawCompilerReference] {
    references[span.file, default: []].filter {
      ($0.line, $0.column) >= (span.start.line, span.start.column)
        && ($0.line, $0.column) <= (span.end.line, span.end.column)
    }
  }

  private func matchesPurpose(
    _ reference: RawCompilerReference, _ purpose: CompilerBindingPurpose
  ) -> Bool {
    switch purpose {
    case .callable:
      reference.kind.contains(".function.") || reference.kind.contains(".enumelement")
        || reference.kind.contains(".var.")
    case .type:
      [".struct", ".enum", ".class", ".protocol", ".typealias", ".associatedtype"]
        .contains(where: reference.kind.hasSuffix)
    case .value: reference.kind.contains(".var.") || reference.kind.contains(".enumelement")
    }
  }

  private func leaf(_ name: String) -> String {
    String((name.split(separator: ".").last.map(String.init) ?? name).prefix { $0 != "(" })
  }

  private static func fileValues<T: Sendable>(
    in bundle: RawExtractionBundle, _ values: (RawSourceFile) -> [T]
  ) -> [String: [T]] {
    bundle.files.reduce(into: [:]) { result, file in
      for path in Set([file.sourcePath] + file.declarations.map(\.span.file)) {
        result[path, default: []] += values(file)
      }
    }
  }
}

private extension RawDeclaration {
  var isNominal: Bool { kind == .structure || kind == .enumeration }
}
