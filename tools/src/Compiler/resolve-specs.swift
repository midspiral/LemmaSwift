import Foundation
import SwiftSyntax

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

  init(files: [(file: String, source: String, tree: SourceFileSyntax?)] = []) throws {
    var membersByOwner: [String: [Entry]] = [:]
    var genericOwners: Set<String> = []
    for (file, source, preParsed) in files {
      let tree = try preParsed ?? parseSwiftSyntax(source)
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
    var excluded = Set<String>()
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
    let rhs: String
    let swiftStmt: String

    func markerStatement(marker: String) -> String {
      let typeSuffix = typeAnnotation.map { ": \($0)" } ?? ""
      return "let \(marker)\(typeSuffix) = \(rhs)\n_ = \(marker)\n"
    }

    func combinedStatement(marker: String, isMutated: Bool) -> String {
      let typeSuffix = typeAnnotation.map { ": \($0)" } ?? ""
      let bindStmt: String
      if isDecl {
        let kw = isMutated ? "var" : "let"
        bindStmt = "\(kw) \(name)\(typeSuffix) = \(marker)\n_ = \(name)\n"
      } else {
        bindStmt = "\(name) = \(marker)\n"
      }
      return markerStatement(marker: marker) + bindStmt
    }
  }
  struct BodyClauseInsertion {
    let offset: Int
    let insertion: Int
    let statement: String
  }
  struct MarkerBinding {
    let expression: ExprSyntax
    let patternToken: TokenSyntax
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
  struct HelperLookupKey: Hashable {
    let owner: Int
    let offset: Int
  }
  let source: String
  let helpers: [Helper]
  let opaqueProbes: [OpaqueProbe]
  let quantifierHelpers: [GeneratedQuantifier]
  let impliesHelperOffset: Int
  let iffHelperOffset: Int
  let permHelperOffset: Int
  let oldHelperOffset: Int
  let indexHelperOffset: Int
  let specLengthOffsets: [Int]
  let annotations: SourceAnnotations
  let prefix: String
  let originalTree: SourceFileSyntax
  let file: String
  private let helperDeclarationsByName: [String: FunctionDeclSyntax]
  private let markerBindingsByName: [String: MarkerBinding]
  private let probeHelpersByOwner: [Int: Helper]
  private let helpersByKey: [HelperLookupKey: Helper]

  func helperDeclaration(named name: String) -> FunctionDeclSyntax? {
    helperDeclarationsByName[name]
  }

  func markerBinding(named marker: String) -> MarkerBinding? {
    markerBindingsByName[marker]
  }

  func probeHelper(forOwner owner: Int) -> Helper? {
    probeHelpersByOwner[owner]
  }

  func helper(owner: Int, offset: Int) -> Helper? {
    helpersByKey[HelperLookupKey(owner: owner, offset: offset)]
  }

  init(raw: RawModule, file: String = "<input>", nestedTypes: NestedTypeScopeTable = try! NestedTypeScopeTable()) throws {
    let tree = try raw.parsedTree ?? parseSwiftSyntax(raw.source)
    originalTree = tree
    self.file = file
    annotations = try SourceAnnotations(source: raw.source, tree: tree, file: file)
    let specPrefix = "__lemma_" + UUID().uuidString.replacingOccurrences(of: "-", with: "")
    self.prefix = specPrefix
    let verifiedNodes: [Syntax] = raw.functions.map { Syntax($0.syntax) }
      + raw.computedProperties.map { Syntax($0.decl) }
      + raw.initializers.map { Syntax($0.syntax) }
    var source = Self.exposePrivateNestedOwners(in: raw.source, for: verifiedNodes)
    let helpersStartOffset = source.utf8.count
    let prelude = try Self.appendPreludeHelpers(to: &source, prefix: specPrefix)
    self.quantifierHelpers = prelude.quantifiers
    self.impliesHelperOffset = prelude.impliesOffset
    self.iffHelperOffset = prelude.iffOffset
    self.permHelperOffset = prelude.permOffset
    self.oldHelperOffset = prelude.oldOffset
    self.indexHelperOffset = prelude.indexOffset
    self.specLengthOffsets = prelude.lengthOffsets
    var helpers: [Helper] = []
    let builder = HelperBuilder(prefix: specPrefix, tree: tree, file: file, annotations: annotations, nestedTypes: nestedTypes)
    try builder.appendFunctionHelpers(raw.functions, to: &source, helpers: &helpers)
    try builder.appendPropertyHelpers(raw.computedProperties, ownerBase: raw.functions.count, to: &source, helpers: &helpers)
    try builder.appendInitializerHelpers(raw.initializers, ownerBase: raw.functions.count + raw.computedProperties.count, to: &source, helpers: &helpers)
    let opaqueGenerated = opaqueProbeDeclarations(for: raw.opaqueTypes, prefix: specPrefix)
    source += opaqueGenerated.source
    self.source = source
    self.helpers = helpers
    self.opaqueProbes = opaqueGenerated.probes
    var probeByOwner: [Int: Helper] = [:]
    var byKey: [HelperLookupKey: Helper] = [:]
    for helper in helpers {
      if helper.annotation.offset < 0, probeByOwner[helper.owner] == nil {
        probeByOwner[helper.owner] = helper
      }
      let key = HelperLookupKey(owner: helper.owner, offset: helper.annotation.offset)
      if byKey[key] == nil { byKey[key] = helper }
    }
    self.probeHelpersByOwner = probeByOwner
    self.helpersByKey = byKey
    if helpers.isEmpty && opaqueGenerated.probes.isEmpty {
      self.helperDeclarationsByName = [:]
      self.markerBindingsByName = [:]
    } else {
      let specTree = try parseSwiftSyntax(source)
      let collector = FunctionSyntaxCollector()
      for item in specTree.statements where item.positionAfterSkippingLeadingTrivia.utf8Offset >= helpersStartOffset {
        collector.walk(item)
      }
      var declsByName: [String: FunctionDeclSyntax] = [:]
      declsByName.reserveCapacity(helpers.count + opaqueGenerated.probes.count)
      for fn in collector.functions where fn.name.text.hasPrefix(specPrefix) {
        if declsByName[fn.name.text] == nil { declsByName[fn.name.text] = fn }
      }
      self.helperDeclarationsByName = declsByName
      let markerNames = Set(helpers.compactMap(\.marker))
      if markerNames.isEmpty {
        self.markerBindingsByName = [:]
      } else {
        let scanner = ProofMarkersCollector(targetNames: markerNames)
        for name in Set(helpers.filter { $0.marker != nil }.map(\.name)) {
          if let fn = declsByName[name] { scanner.walk(fn) }
        }
        self.markerBindingsByName = scanner.bindings
      }
    }
  }

  private struct PreludeOffsets {
    let quantifiers: [GeneratedQuantifier]
    let impliesOffset: Int
    let iffOffset: Int
    let permOffset: Int
    let oldOffset: Int
    let indexOffset: Int
    let lengthOffsets: [Int]
  }

  private static func appendPreludeHelpers(to source: inout String, prefix specPrefix: String) throws -> PreludeOffsets {
    func appendFunction(_ declaration: String, label: String) throws -> Int {
      let tree = try parseSwiftSyntax(declaration)
      guard let function = tree.statements.first?.item.as(FunctionDeclSyntax.self) else {
        throw TranslationError("Invalid generated \(label) declaration")
      }
      // Record the compiler-query position at generation, not by later name matching.
      let offset = source.utf8.count + function.name.positionAfterSkippingLeadingTrivia.utf8Offset
      source += declaration
      return offset
    }
    var quantifierHelpers: [GeneratedQuantifier] = []
    for kind in QuantifierKind.allCases {
      for domain in QuantifierDomain.allCases {
        let name = quantifierHelperName(prefix: specPrefix, kind: kind, domain: domain)
        let decl = "\nfunc \(name)(_ predicate: (Swift.Int) -> Swift.Bool) -> Swift.Bool { true }\n"
        let nameOffset = try appendFunction(decl, label: "quantifier")
        quantifierHelpers.append(GeneratedQuantifier(kind: kind, domain: domain.verificationType, nameOffset: nameOffset))
      }
    }
    let impliesOffset = try appendFunction(
      "\nfunc \(specPrefix)_implies(_ a: Swift.Bool, _ b: Swift.Bool) -> Swift.Bool { true }\n",
      label: "implies")
    let iffOffset = try appendFunction(
      "\nfunc \(specPrefix)_iff(_ a: Swift.Bool, _ b: Swift.Bool) -> Swift.Bool { true }\n",
      label: "iff")
    let permOffset = try appendFunction(
      "\nfunc \(specPrefix)_perm<__LemmaElem>(_ a: [__LemmaElem], _ b: [__LemmaElem]) -> Swift.Bool { true }\n",
      label: "perm")
    let oldOffset = try appendFunction(
      "\nfunc \(specPrefix)_old<__LemmaOld>(_ value: __LemmaOld) -> __LemmaOld { value }\n",
      label: "old")
    let indexDecl = "\nprivate let \(specPrefix)_index: Swift.Int = 0\n"
    let indexTree = try parseSwiftSyntax(indexDecl)
    guard let indexVar = indexTree.statements.first?.item.as(VariableDeclSyntax.self),
      let indexPat = indexVar.bindings.first?.pattern.as(IdentifierPatternSyntax.self) else {
      throw TranslationError("Invalid generated index declaration")
    }
    let indexOffset = source.utf8.count + indexPat.identifier.positionAfterSkippingLeadingTrivia.utf8Offset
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
    return PreludeOffsets(quantifiers: quantifierHelpers, impliesOffset: impliesOffset,
      iffOffset: iffOffset, permOffset: permOffset,
      oldOffset: oldOffset, indexOffset: indexOffset, lengthOffsets: lengthOffsets)
  }

  private struct HelperBuilder {
    let prefix: String
    let tree: SourceFileSyntax
    let file: String
    let annotations: SourceAnnotations
    let nestedTypes: NestedTypeScopeTable

    func parseGhosts(in clauses: [(SourceAnnotation, Int?)]) throws -> [GhostClause] {
      var ghosts: [GhostClause] = []
      for (annotation, insertion) in clauses where annotation.kind == "ghost" {
        guard let insertion else { continue }
        let span = sourceSpan(at: annotation.offset, in: tree, file: file)
        ghosts.append(try SpecificationSource.parseGhost(annotation.text, offset: annotation.offset,
          insertion: insertion, helperPrefix: prefix, span: span))
      }
      return ghosts
    }

    func parseSpec(_ text: String, resultName: String, span: () -> SourceSpan) throws -> ExprSyntax {
      do {
        return try parseSpecification(text, resultName: resultName, helperPrefix: prefix)
      } catch let error as TranslationError where error.span == nil {
        throw TranslationError(error.message, span: span())
      }
    }

    func appendHelper(
      to source: inout String,
      helpers: inout [Helper],
      owner: Int,
      ownerName: String?,
      enclosingDecl: some SyntaxProtocol,
      headerPrefix: String = "",
      edited: EditedSource,
      annotation: SourceAnnotation,
      name: String,
      resultName: String,
      marker: String?,
      ghost: GhostClause?,
      precedingGhosts: [GhostClause]
    ) {
      let extHeader = ownerName.map { "\nextension \($0)\(sourceExtensionWhereClause(enclosingDecl)) {\n" } ?? "\n"
      let wrapper = extHeader + headerPrefix
      let start = source.utf8.count + wrapper.utf8.count
      source += wrapper + edited.text + (ownerName == nil ? "\n" : "\n}\n")
      helpers.append(Helper(annotation: annotation, owner: owner, name: name,
        resultName: resultName, marker: marker, ghost: ghost, precedingGhosts: precedingGhosts,
        start: start, edited: edited))
    }

    func appendQualifiedHelper(
      to source: inout String,
      helpers: inout [Helper],
      node: some SyntaxProtocol,
      owner: Int,
      baseEdited: EditedSource,
      annotation: SourceAnnotation,
      name: String,
      resultName: String,
      marker: String?,
      ghost: GhostClause?,
      precedingGhosts: [GhostClause]
    ) {
      let ownerName = sourceOwner(node)
      let qualEdits = nestedTypes.qualifyEdits(in: node,
        start: node.positionAfterSkippingLeadingTrivia.utf8Offset,
        existingEdits: baseEdited.edits, ownerName: ownerName, file: file)
      let edited = EditedSource(original: baseEdited.original, edits: baseEdited.edits + qualEdits)
      appendHelper(to: &source, helpers: &helpers, owner: owner, ownerName: ownerName, enclosingDecl: node,
        edited: edited, annotation: annotation, name: name, resultName: resultName, marker: marker,
        ghost: ghost, precedingGhosts: precedingGhosts)
    }

    func appendClauses(
      _ clauses: [(SourceAnnotation, Int?)],
      node: some SyntaxProtocol,
      owner: Int,
      to source: inout String,
      helpers: inout [Helper],
      makeDeclEdited: (_ name: String, _ resultName: String, _ annotation: SourceAnnotation,
        _ expression: ExprSyntax) throws -> EditedSource,
      makeCombinedBodyEdited: (_ name: String, _ insertions: [BodyClauseInsertion],
        _ hasGhost: Bool) throws -> EditedSource
    ) throws {
      let ghosts = try parseGhosts(in: clauses)
      let mutatedGhostNames = Set(ghosts.filter { !$0.isDecl }.map(\.name))
      var bodySpecs: [(annotation: SourceAnnotation, marker: String, ghost: GhostClause?,
        preceding: [GhostClause], insertion: BodyClauseInsertion)] = []

      for (annotation, insertion) in clauses {
        let makeSpan: () -> SourceSpan = {
          annotation.offset >= 0 ? sourceSpan(at: annotation.offset, in: tree, file: file) : sourceSpan(of: node, file: file)
        }
        if let insertion {
          let marker = "\(prefix)_check_\(helpers.count + bodySpecs.count)_value"
          let preceding = ghosts.filter { $0.offset < annotation.offset }
          let expectedType = annotation.kind == "decreases" ? "Swift.Int" : "Swift.Bool"
          if annotation.kind == "ghost" {
            guard let matched = ghosts.first(where: { $0.offset == annotation.offset }) else { continue }
            let stmt = matched.combinedStatement(marker: marker, isMutated: mutatedGhostNames.contains(matched.name))
            bodySpecs.append((annotation, marker, matched, preceding,
              BodyClauseInsertion(offset: annotation.offset, insertion: matched.insertion, statement: stmt)))
          } else {
            let expression = try parseSpec(annotation.text, resultName: "\(prefix)_body_\(owner)_result", span: makeSpan)
            let stmt = "let \(marker): \(expectedType) = \(expression.trimmedDescription)\n_ = \(marker)\n"
            bodySpecs.append((annotation, marker, nil, preceding,
              BodyClauseInsertion(offset: annotation.offset, insertion: insertion, statement: stmt)))
          }
        } else {
          let name = "\(prefix)_check_\(helpers.count)"
          let resultName = "\(name)_result"
          let expression = try parseSpec(annotation.text, resultName: resultName, span: makeSpan)
          let baseEdited = try makeDeclEdited(name, resultName, annotation, expression)
          appendQualifiedHelper(to: &source, helpers: &helpers, node: node, owner: owner, baseEdited: baseEdited,
            annotation: annotation, name: name, resultName: resultName, marker: nil,
            ghost: nil, precedingGhosts: [])
        }
      }

      if !bodySpecs.isEmpty {
        let bodyName = "\(prefix)_body_\(owner)"
        let resultName = "\(bodyName)_result"
        let baseEdited = try makeCombinedBodyEdited(bodyName, bodySpecs.map(\.insertion), !ghosts.isEmpty)
        let ownerName = sourceOwner(node)
        let qualEdits = nestedTypes.qualifyEdits(in: node,
          start: node.positionAfterSkippingLeadingTrivia.utf8Offset,
          existingEdits: baseEdited.edits, ownerName: ownerName, file: file)
        let edited = EditedSource(original: baseEdited.original, edits: baseEdited.edits + qualEdits)
        let extHeader = ownerName.map { "\nextension \($0)\(sourceExtensionWhereClause(node)) {\n" } ?? "\n"
        let start = source.utf8.count + extHeader.utf8.count
        source += extHeader + edited.text + (ownerName == nil ? "\n" : "\n}\n")
        for spec in bodySpecs {
          helpers.append(Helper(annotation: spec.annotation, owner: owner, name: bodyName,
            resultName: resultName, marker: spec.marker, ghost: spec.ghost,
            precedingGhosts: spec.preceding, start: start, edited: edited))
        }
      }
    }

    func appendFunctionHelpers(_ functions: [RawFunction], to source: inout String, helpers: inout [Helper]) throws {
      for (owner, function) in functions.enumerated() {
        let isExtern = function.contracts.contains { $0.kind == "extern" }
        let isNeverExtern = isExtern && function.syntax.signature.effectSpecifiers?.throwsClause == nil
          && ["Never", "Swift.Never"].contains(function.syntax.signature.returnClause?.type.trimmedDescription ?? "")
        let sites = ProofSites(function: function.syntax, annotations: annotations, includeBody: !isExtern)
        // A compiler-typed value probe supplies the result type without parsing
        // SourceKit's display signature or resolving a source type name ourselves.
        if !isNeverExtern && (function.syntax.signature.returnClause != nil || function.syntax.signature.effectSpecifiers?.throwsClause != nil) {
          sites.clauses.insert((SourceAnnotation(offset: -owner - 1, kind: "ensures", text: "true"), nil), at: 0)
        }
        let ownerName = sourceOwner(function.syntax)
        try appendClauses(sites.clauses, node: function.syntax, owner: owner, to: &source, helpers: &helpers,
          makeDeclEdited: { name, resultName, annotation, expression in
            try SpecificationSource.cloneDecl(function.syntax, name: name, resultName: resultName,
              annotation: annotation, expression: expression,
              nestedTypes: nestedTypes, ownerName: ownerName, file: file)
          },
          makeCombinedBodyEdited: { name, insertions, hasGhost in
            try SpecificationSource.cloneCombinedBody(function.syntax, name: name,
              insertions: insertions, hasGhost: hasGhost)
          })
      }
    }

    func appendPropertyHelpers(_ properties: [RawComputedProperty], ownerBase: Int, to source: inout String, helpers: inout [Helper]) throws {
      for (propIndex, property) in properties.enumerated() {
        let owner = ownerBase + propIndex
        let isStatic = property.decl.modifiers.contains { $0.name.text == "static" }
        let isExtern = property.contracts.contains { $0.kind == "extern" }
        let staticPrefix = isStatic ? "static " : ""
        let (ownerName, accessPrefix) = propertyHelperOwner(property.decl, isStatic: isStatic)
        let throwsClause = propertyThrowsClause(property.binding)
        let rawPropType = property.binding.typeAnnotation.map {
          nestedTypes.qualifyTypeSyntax($0.type, ownerName: ownerName, file: file)
        } ?? "Swift.Never"
        let throwsSuffix = throwsClause.map { clause in
          clause.type.map { " throws(\(nestedTypes.qualifyTypeSyntax($0, ownerName: ownerName, file: file)))" } ?? " throws"
        } ?? ""
        let sites = ProofSites(property: property, annotations: annotations, includeBody: !isExtern)
        let clauses: [(SourceAnnotation, Int?)] = [(SourceAnnotation(offset: -owner - 1, kind: "ensures", text: "true"), nil)] + sites.clauses
        let ghosts = try parseGhosts(in: sites.clauses)
        let mutatedGhostNames = Set(ghosts.filter { !$0.isDecl }.map(\.name))
        var bodySpecs: [(annotation: SourceAnnotation, marker: String, ghost: GhostClause?,
          preceding: [GhostClause], insertion: BodyClauseInsertion)] = []
        for (annotation, insertion) in clauses {
          let makeSpan: () -> SourceSpan = {
            annotation.offset >= 0 ? sourceSpan(at: annotation.offset, in: tree, file: file) : sourceSpan(of: property.decl, file: file)
          }
          let expectedType = annotation.kind == "decreases" ? "Swift.Int" : "Swift.Bool"
          if let insertion, property.getterBlock != nil || property.binding.accessorBlock != nil {
            let marker = "\(prefix)_check_\(helpers.count + bodySpecs.count)_value"
            let preceding = ghosts.filter { $0.offset < annotation.offset }
            if annotation.kind == "ghost" {
              guard let ghost = ghosts.first(where: { $0.offset == annotation.offset }) else { continue }
              let stmt = ghost.combinedStatement(marker: marker, isMutated: mutatedGhostNames.contains(ghost.name))
              bodySpecs.append((annotation, marker, ghost, preceding,
                BodyClauseInsertion(offset: annotation.offset, insertion: ghost.insertion, statement: stmt)))
            } else {
              let expression = try parseSpec(annotation.text, resultName: "\(prefix)_body_\(owner)_result", span: makeSpan)
              let stmt = "let \(marker): \(expectedType) = \(expression.trimmedDescription)\n_ = \(marker)\n"
              bodySpecs.append((annotation, marker, nil, preceding,
                BodyClauseInsertion(offset: annotation.offset, insertion: insertion, statement: stmt)))
            }
            continue
          }
          let name = "\(prefix)_check_\(helpers.count)"
          let resultName = "\(name)_result"
          let expression = try parseSpec(annotation.text, resultName: resultName, span: makeSpan)
          let text: String
          if annotation.kind == "ensures" {
            if let throwsClause {
              let errType = throwsClause.type.map { nestedTypes.qualifyTypeSyntax($0, ownerName: ownerName, file: file) }
                ?? "any Swift.Error"
              text = "\(staticPrefix)func \(name)(\(resultName): Swift.Result<\(rawPropType), \(errType)>) -> \(expectedType) { return \(expression.trimmedDescription) }"
            } else {
              let typeSuffix = property.binding.typeAnnotation.map {
                ": " + nestedTypes.qualifyTypeSyntax($0.type, ownerName: ownerName, file: file)
              } ?? ""
              text = "\(staticPrefix)func \(name)() -> \(expectedType) { let \(resultName)\(typeSuffix) = \(accessPrefix)\(property.name.text); _ = \(resultName); return \(expression.trimmedDescription) }"
            }
          } else {
            text = "\(staticPrefix)func \(name)() -> \(expectedType) { return \(expression.trimmedDescription) }"
          }
          appendHelper(to: &source, helpers: &helpers, owner: owner, ownerName: ownerName, enclosingDecl: property.decl,
            edited: EditedSource(original: text, edits: []), annotation: annotation, name: name,
            resultName: resultName, marker: nil, ghost: nil, precedingGhosts: [])
        }
        if !bodySpecs.isEmpty, let bodyNode: SwiftSyntax.SyntaxProtocol = property.getterBlock ?? property.binding.accessorBlock {
          let bodyName = "\(prefix)_body_\(owner)"
          let resultName = "\(bodyName)_result"
          let bodyStart = bodyNode.positionAfterSkippingLeadingTrivia.utf8Offset
          let edits = SpecificationSource.combinedBodyInsertionEdits(insertions: bodySpecs.map(\.insertion), start: bodyStart)
          let qualEdits = nestedTypes.qualifyEdits(in: bodyNode, start: bodyStart,
            existingEdits: edits, ownerName: ownerName, file: file)
          let edited = EditedSource(original: bodyNode.trimmedDescription, edits: edits + qualEdits)
          let fnHeader = "\(staticPrefix)func \(bodyName)()\(throwsSuffix) -> \(rawPropType) "
          let extHeader = ownerName.map { "\nextension \($0)\(sourceExtensionWhereClause(property.decl)) {\n" } ?? "\n"
          let wrapper = extHeader + fnHeader
          let start = source.utf8.count + wrapper.utf8.count
          source += wrapper + edited.text + (ownerName == nil ? "\n" : "\n}\n")
          for spec in bodySpecs {
            helpers.append(Helper(annotation: spec.annotation, owner: owner, name: bodyName,
              resultName: resultName, marker: spec.marker, ghost: spec.ghost,
              precedingGhosts: spec.preceding, start: start, edited: edited))
          }
        }
      }
    }

    func appendInitializerHelpers(_ initializers: [RawInitializer], ownerBase: Int, to source: inout String, helpers: inout [Helper]) throws {
      for (initIndex, initializer) in initializers.enumerated() {
        let owner = ownerBase + initIndex
        let isExtern = initializer.contracts.contains { $0.kind == "extern" }
        let sites = ProofSites(initializer: initializer.syntax, annotations: annotations, includeBody: !isExtern)
        try appendClauses(sites.clauses, node: initializer.syntax, owner: owner, to: &source, helpers: &helpers,
          makeDeclEdited: { name, resultName, annotation, expression in
            try SpecificationSource.cloneInitDecl(initializer.syntax, name: name, resultName: resultName,
              annotation: annotation, expression: expression, isExtern: isExtern)
          },
          makeCombinedBodyEdited: { name, insertions, hasGhost in
            try SpecificationSource.cloneInitCombinedBody(initializer.syntax, name: name,
              insertions: insertions, hasGhost: hasGhost)
          })
      }
    }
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
    let rhs = rhsExpr.trimmedDescription
    let stmt: String
    if isDecl {
      let typeSuffix = typeAnnot.map { ": \($0)" } ?? ""
      stmt = "var \(name)\(typeSuffix) = \(rhs)\n_ = \(name)\n"
    } else {
      stmt = "\(name) = \(rhs)\n"
    }
    return GhostClause(offset: offset, insertion: insertion, isDecl: isDecl, name: name,
      typeAnnotation: typeAnnot, rhs: rhs, swiftStmt: stmt)
  }

  private static func combinedBodyInsertionEdits(insertions: [BodyClauseInsertion], start: Int) -> [SourceEdit] {
    var byInsertion: [Int: [(offset: Int, stmt: String)]] = [:]
    for item in insertions {
      byInsertion[item.insertion - start, default: []].append((item.offset, item.statement))
    }
    return byInsertion.sorted(by: { $0.key < $1.key }).map { off, items in
      let combined = items.sorted(by: { $0.offset < $1.offset }).map(\.stmt).joined()
      return SourceEdit(range: off..<off, replacement: combined)
    }
  }

  /// Replaces `private` (7 UTF-8 bytes) with 7 spaces on nested type declarations
  /// that own verified members in the temporary specification query copy, so appended
  /// `extension Outer.Inner` helpers typecheck without shifting any source byte offset.
  private static func exposePrivateNestedOwners(in source: String, for nodes: [Syntax]) -> String {
    var ranges: [Range<Int>] = []
    var seen = Set<Int>()
    for node in nodes {
      var cursor: Syntax? = node.parent
      while let current = cursor {
        let modifiers: DeclModifierListSyntax? =
          current.as(StructDeclSyntax.self)?.modifiers
          ?? current.as(EnumDeclSyntax.self)?.modifiers
          ?? current.as(ClassDeclSyntax.self)?.modifiers
        if let modifiers, sourceOwner(current) != nil {
          for mod in modifiers where mod.name.text == "private" && mod.detail == nil {
            let start = mod.name.positionAfterSkippingLeadingTrivia.utf8Offset
            let end = mod.name.endPositionBeforeTrailingTrivia.utf8Offset
            if end - start == 7, seen.insert(start).inserted {
              ranges.append(start..<end)
            }
          }
        }
        cursor = current.parent
      }
    }
    guard !ranges.isEmpty else { return source }
    var bytes = Array(source.utf8)
    let space = UInt8(ascii: " ")
    for r in ranges where r.lowerBound >= 0 && r.upperBound <= bytes.count {
      for i in r { bytes[i] = space }
    }
    return String(decoding: bytes, as: UTF8.self)
  }

  private static func stripInlinableAttributes(_ attributes: AttributeListSyntax, start: Int) -> [SourceEdit] {
    var edits: [SourceEdit] = []
    for attr in attributes {
      if case .attribute(let a) = attr, a.attributeName.trimmedDescription == "inlinable" {
        let r = (attr.positionAfterSkippingLeadingTrivia.utf8Offset - start)..<(attr.endPositionBeforeTrailingTrivia.utf8Offset - start)
        edits.append(SourceEdit(range: r, replacement: ""))
      }
    }
    return edits
  }

  private static func cloneCombinedBody(_ function: FunctionDeclSyntax, name: String,
    insertions: [BodyClauseInsertion], hasGhost: Bool) throws -> EditedSource {
    guard function.body != nil else {
      throw TranslationError(hasGhost ? "Ghost variable requires a function body" : "Specification helper needs a source body")
    }
    let start = function.positionAfterSkippingLeadingTrivia.utf8Offset
    func range(_ syntax: some SyntaxProtocol) -> Range<Int> {
      (syntax.positionAfterSkippingLeadingTrivia.utf8Offset - start)..<(syntax.endPositionBeforeTrailingTrivia.utf8Offset - start)
    }
    let nameReplacement = function.name.leadingTrivia.isEmpty ? " " + name : name
    let edits = stripInlinableAttributes(function.attributes, start: start)
      + [SourceEdit(range: range(function.name), replacement: nameReplacement)]
      + combinedBodyInsertionEdits(insertions: insertions, start: start)
    return EditedSource(original: function.trimmedDescription, edits: edits)
  }

  private static func cloneDecl(_ function: FunctionDeclSyntax, name: String, resultName: String,
    annotation: SourceAnnotation, expression: ExprSyntax,
    nestedTypes: NestedTypeScopeTable = try! NestedTypeScopeTable(),
    ownerName: String? = nil, file: String = "<input>") throws -> EditedSource {
    let start = function.positionAfterSkippingLeadingTrivia.utf8Offset
    func range(_ syntax: some SyntaxProtocol) -> Range<Int> {
      (syntax.positionAfterSkippingLeadingTrivia.utf8Offset - start)..<(syntax.endPositionBeforeTrailingTrivia.utf8Offset - start)
    }
    let nameReplacement = function.name.leadingTrivia.isEmpty ? " " + name : name
    var edits = stripInlinableAttributes(function.attributes, start: start)
      + [SourceEdit(range: range(function.name), replacement: nameReplacement)]
    let expectedType = annotation.kind == "decreases" ? "Swift.Int" : "Swift.Bool"
    let exprText = expression.trimmedDescription
    for modifier in function.modifiers where modifier.name.text == "mutating" {
      edits.append(SourceEdit(range: range(modifier), replacement: ""))
    }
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
        edits.append(SourceEdit(range: range(body), replacement: "{ return \(exprText) }"))
      } else {
        edits.append(SourceEdit(range: bodyEnd..<bodyEnd, replacement: " { return \(exprText) }"))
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
        edits.append(SourceEdit(range: range(body), replacement: "-> \(expectedType) { return \(exprText) }"))
      } else {
        edits.append(SourceEdit(range: bodyEnd..<bodyEnd, replacement: " -> \(expectedType) { return \(exprText) }"))
      }
      if annotation.kind == "ensures", let qualifiedThrowsError {
        let parameters = function.signature.parameterClause
        let offset = parameters.rightParen.positionAfterSkippingLeadingTrivia.utf8Offset - start
        let separator = parameters.parameters.isEmpty || parameters.parameters.last?.trailingComma != nil ? "" : ", "
        edits.append(SourceEdit(range: offset..<offset,
          replacement: "\(separator)\(resultName): Swift.Result<Swift.Void, \(qualifiedThrowsError)>"))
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
    for (idx, member) in finder.members.enumerated() {
      let r = (member.positionAfterSkippingLeadingTrivia.utf8Offset - start)..<(member.endPositionBeforeTrailingTrivia.utf8Offset - start)
      if initializer.optionalMark != nil, let call = member.parent?.as(FunctionCallExprSyntax.self) {
        let callEnd = call.endPositionBeforeTrailingTrivia.utf8Offset - start
        edits.append(SourceEdit(range: r, replacement: "let _ls_opt\(idx): Self? = Self"))
        edits.append(SourceEdit(range: callEnd..<callEnd, replacement: "; guard let _ls_val\(idx) = _ls_opt\(idx) else { return nil }; self = _ls_val\(idx)"))
      } else {
        edits.append(SourceEdit(range: r, replacement: "self = Self"))
      }
    }
    if initializer.optionalMark != nil {
      let rbrace = body.rightBrace.positionAfterSkippingLeadingTrivia.utf8Offset - start
      edits.append(SourceEdit(range: rbrace..<rbrace, replacement: "\nreturn self\n"))
    }
    return edits
  }

  private static func cloneInitCombinedBody(_ initializer: InitializerDeclSyntax, name: String,
    insertions: [BodyClauseInsertion], hasGhost: Bool) throws -> EditedSource {
    guard initializer.body != nil else {
      throw TranslationError(hasGhost ? "Ghost variable requires an initializer body" : "Specification helper needs a source body")
    }
    let start = initializer.positionAfterSkippingLeadingTrivia.utf8Offset
    let initEnd = (initializer.optionalMark?.endPositionBeforeTrailingTrivia ?? initializer.initKeyword.endPositionBeforeTrailingTrivia).utf8Offset - start
    let initStart = initializer.initKeyword.positionAfterSkippingLeadingTrivia.utf8Offset - start
    var edits = stripInlinableAttributes(initializer.attributes, start: start)
    edits.append(SourceEdit(range: initStart..<initEnd, replacement: "mutating func \(name)"))
    edits += initBodyHelperEdits(initializer, start: start)
    edits += combinedBodyInsertionEdits(insertions: insertions, start: start)
    return EditedSource(original: initializer.trimmedDescription, edits: edits)
  }

  private static func cloneInitDecl(_ initializer: InitializerDeclSyntax, name: String, resultName: String,
    annotation: SourceAnnotation, expression: ExprSyntax, isExtern: Bool = false) throws -> EditedSource {
    let start = initializer.positionAfterSkippingLeadingTrivia.utf8Offset
    func range(_ syntax: some SyntaxProtocol) -> Range<Int> {
      (syntax.positionAfterSkippingLeadingTrivia.utf8Offset - start)..<(syntax.endPositionBeforeTrailingTrivia.utf8Offset - start)
    }
    var edits = stripInlinableAttributes(initializer.attributes, start: start)
    let initEnd = (initializer.optionalMark?.endPositionBeforeTrailingTrivia ?? initializer.initKeyword.endPositionBeforeTrailingTrivia).utf8Offset - start
    let initStart = initializer.initKeyword.positionAfterSkippingLeadingTrivia.utf8Offset - start
    let expectedType = annotation.kind == "decreases" ? "Swift.Int" : "Swift.Bool"
    let exprText = expression.trimmedDescription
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
      edits.append(SourceEdit(range: range(body), replacement: "-> \(expectedType) { return \(exprText) }"))
    } else {
      let bodyEnd = initializer.endPositionBeforeTrailingTrivia.utf8Offset - start
      edits.append(SourceEdit(range: bodyEnd..<bodyEnd, replacement: " -> \(expectedType) { return \(exprText) }"))
    }
    return EditedSource(original: initializer.trimmedDescription, edits: edits)
  }
}

private final class SelfInitFinder: SyntaxVisitor {
  var members: [MemberAccessExprSyntax] = []
  init() { super.init(viewMode: .sourceAccurate) }
  override func visit(_ node: ClosureExprSyntax) -> SyntaxVisitorContinueKind { .skipChildren }
  override func visit(_ node: FunctionDeclSyntax) -> SyntaxVisitorContinueKind { .skipChildren }
  override func visit(_ node: StructDeclSyntax) -> SyntaxVisitorContinueKind { .skipChildren }
  override func visit(_ node: EnumDeclSyntax) -> SyntaxVisitorContinueKind { .skipChildren }
  override func visit(_ node: ClassDeclSyntax) -> SyntaxVisitorContinueKind { .skipChildren }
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

  private init(decl: some SyntaxProtocol, body: Syntax?, annotations: SourceAnnotations, includeBody: Bool) {
    self.annotations = annotations
    super.init(viewMode: .sourceAccurate)
    clauses = annotations.declaration(decl).filter {
      ["requires", "ensures", "decreases"].contains($0.kind)
    }.map { ($0, nil) }
    if includeBody, let body { walk(body) }
  }

  convenience init(function: FunctionDeclSyntax, annotations: SourceAnnotations, includeBody: Bool = true) {
    self.init(decl: function, body: function.body.map(Syntax.init), annotations: annotations, includeBody: includeBody)
  }

  convenience init(initializer: InitializerDeclSyntax, annotations: SourceAnnotations, includeBody: Bool = true) {
    self.init(decl: initializer, body: initializer.body.map(Syntax.init), annotations: annotations, includeBody: includeBody)
  }

  convenience init(property: RawComputedProperty, annotations: SourceAnnotations, includeBody: Bool = true) {
    self.init(decl: property.decl, body: property.getterBlock.map(Syntax.init) ?? Syntax(property.getter),
      annotations: annotations, includeBody: includeBody)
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

private final class ReferencedIdentifierCollector: SyntaxVisitor {
  var names: Set<String> = []
  init() { super.init(viewMode: .sourceAccurate) }
  override func visit(_ node: DeclReferenceExprSyntax) -> SyntaxVisitorContinueKind {
    names.insert(node.baseName.identifier?.name ?? node.baseName.text)
    return .visitChildren
  }
}

private func referencedIdentifiers(in expr: ExprSyntax) -> Set<String> {
  let collector = ReferencedIdentifierCollector()
  collector.walk(expr)
  return collector.names
}

struct ProofContext {
  let source: SpecificationSource
  let owner: Int
  let function: FunctionSignature
  let file: String
  private let cachedHeaderLocals: (sourceStart: Int, identifiers: [TokenSyntax])?
  private let cachedBodyLocals: (sourceStart: Int, identifiers: [TokenSyntax])?

  init(source: SpecificationSource, owner: Int, function: FunctionSignature, file: String = "<input>") {
    self.source = source
    self.owner = owner
    self.function = function
    self.file = file
    self.cachedHeaderLocals = sourceLocals(for: function, includeBody: false)
    self.cachedBodyLocals = sourceLocals(for: function, includeBody: true)
  }

  func value(_ annotation: SourceAnnotation, translator original: ExpressionTranslator) throws -> VerificationExpression {
    func computeSpan() -> SourceSpan {
      annotation.offset >= 0
        ? sourceSpan(at: annotation.offset, in: source.originalTree, file: file)
        : sourceSpan(of: Syntax(fromProtocol: function.syntaxNode), file: file)
    }
    do {
      return try translateAnnotation(annotation, translator: original)
    } catch let error as TranslationError where error.span == nil {
      throw TranslationError(error.message, span: computeSpan())
    } catch let error as SwiftCompilerError {
      throw TranslationError(error.description, span: computeSpan())
    }
  }

  private func prepareHelperTranslator(
    helper: SpecificationSource.Helper,
    declaration: FunctionDeclSyntax,
    original: ExpressionTranslator,
    includeBody: Bool,
    referencedNames: Set<String>
  ) throws -> ExpressionTranslator {
    var translator = original
    translator.inSpecification = true
    translator.variables = [:]
    if let receiverID = function.receiverID, let ownerTypeID = function.ownerTypeID {
      if function.isInitializer {
        if includeBody, let selfParam = original.selfParam {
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
    var originalClonedOffsets: Set<Int> = []
    if let (sourceStart, identifiers) = (includeBody ? cachedBodyLocals : cachedHeaderLocals) {
      for identifier in identifiers {
        guard let name = identifier.identifier?.name else { continue }
        let sourceOffset = identifier.positionAfterSkippingLeadingTrivia.utf8Offset
        let clonedOffset = helper.start + helper.edited.translatedOffset(sourceOffset - sourceStart)
        originalClonedOffsets.insert(clonedOffset)
        guard referencedNames.contains(name) else { continue }
        let binding = try original.session.symbol(at: sourceOffset)
        guard let type = original.variables[binding.usr] else { continue }
        let cloned = try original.session.symbol(at: clonedOffset)
        translator.variables[cloned.usr] = type
        translator.aliases[cloned.usr] = original.aliases[binding.usr] ?? binding.usr
      }
    }
    // Bind previously declared ghost variables injected into this helper clone.
    if !helper.precedingGhosts.isEmpty {
      let ghostDeclNames = Set(helper.precedingGhosts.filter(\.isDecl).map(\.name))
        .intersection(referencedNames)
      if !ghostDeclNames.isEmpty {
        let collector = LocalSyntaxCollector(function: declaration, includeBody: true)
        for token in collector.identifiers {
          let tokenOffset = token.positionAfterSkippingLeadingTrivia.utf8Offset
          guard !originalClonedOffsets.contains(tokenOffset),
            let ident = token.identifier?.name, ghostDeclNames.contains(ident) else { continue }
          guard let ghostID = original.ghostIDsByName[ident],
            let type = original.variables[ghostID] else { continue }
          let cloned = try original.session.symbol(at: tokenOffset)
          translator.variables[cloned.usr] = type
          translator.aliases[cloned.usr] = ghostID
        }
      }
    }
    return translator
  }

  private func translateAnnotation(_ annotation: SourceAnnotation, translator original: ExpressionTranslator) throws -> VerificationExpression {
    guard let helper = source.helper(owner: owner, offset: annotation.offset),
      let declaration = source.helperDeclaration(named: helper.name) else {
      throw TranslationError("Missing compiler-checked specification helper")
    }
    let expression: ExprSyntax
    if let marker = helper.marker {
      guard let binding = source.markerBinding(named: marker) else {
        throw TranslationError("Missing body specification expression")
      }
      expression = binding.expression
    } else {
      guard let returned = declaration.body?.statements.last?.item.as(ReturnStmtSyntax.self),
        let value = returned.expression else { throw TranslationError("Missing declaration specification expression") }
      expression = value
    }
    let referencedNames = referencedIdentifiers(in: expression)
    var translator = try prepareHelperTranslator(
      helper: helper, declaration: declaration, original: original, includeBody: helper.marker != nil,
      referencedNames: referencedNames)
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
    let value = try translator.expression(expression, expected: annotation.kind == "decreases" ? .int : .bool)
    guard value.type == (annotation.kind == "decreases" ? .int : .bool) else {
      throw TranslationError("Wrong type for //@ \(annotation.kind)")
    }
    return value
  }

  func ghost(_ annotation: SourceAnnotation, translator original: inout ExpressionTranslator) throws -> VerificationStatement {
    do {
      guard let helper = source.helper(owner: owner, offset: annotation.offset),
        let ghost = helper.ghost, let marker = helper.marker,
        let declaration = source.helperDeclaration(named: helper.name) else {
        throw TranslationError("Missing compiler-checked ghost helper")
      }
      guard let binding = source.markerBinding(named: marker) else {
        throw TranslationError("Missing ghost expression in helper")
      }
      let found = binding.expression
      let patternToken = binding.patternToken
      let referencedNames = referencedIdentifiers(in: found)
      let translator = try prepareHelperTranslator(
        helper: helper, declaration: declaration, original: original, includeBody: true,
        referencedNames: referencedNames)
      let markerSym = try original.session.symbol(at: patternToken.positionAfterSkippingLeadingTrivia.utf8Offset)
      let type = try verificationType(markerSym.type, generics: original.generics, nominals: original.nominals)
      let value = try translator.expression(found, expected: type)
      if ghost.isDecl {
        let ghostID = "ghost#\(owner)#\(ghost.offset)"
        original.variables[ghostID] = type
        original.ghostNames[ghostID] = ghost.name
        original.ghostIDsByName[ghost.name] = ghostID
        return .ghostBind(ghostID, type, value)
      } else {
        guard let ghostID = original.ghostIDsByName[ghost.name],
          original.variables[ghostID] == type else {
          throw TranslationError("Ghost assignment target '\(ghost.name)' was not declared or has mismatched type")
        }
        return .ghostAssign(ghostID, value)
      }
    } catch let error as TranslationError where error.span == nil {
      throw TranslationError(error.message, span: sourceSpan(at: annotation.offset, in: source.originalTree, file: file))
    } catch let error as SwiftCompilerError {
      throw TranslationError(error.description, span: sourceSpan(at: annotation.offset, in: source.originalTree, file: file))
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

private final class ProofMarkersCollector: SyntaxVisitor {
  let targetNames: Set<String>
  var bindings: [String: SpecificationSource.MarkerBinding] = [:]
  init(targetNames: Set<String>) {
    self.targetNames = targetNames
    super.init(viewMode: .sourceAccurate)
  }
  override func visit(_ node: PatternBindingSyntax) -> SyntaxVisitorContinueKind {
    if let pattern = node.pattern.as(IdentifierPatternSyntax.self),
      targetNames.contains(pattern.identifier.text),
      let expr = node.initializer?.value {
      bindings[pattern.identifier.text] = SpecificationSource.MarkerBinding(
        expression: expr, patternToken: pattern.identifier)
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

private func sourceLocals(for function: FunctionSignature,
  includeBody: Bool = true) -> (sourceStart: Int, identifiers: [TokenSyntax])? {
  if let rawFn = function.raw {
    return (rawFn.syntax.positionAfterSkippingLeadingTrivia.utf8Offset,
      LocalSyntaxCollector(function: rawFn.syntax, includeBody: includeBody).identifiers)
  }
  if let rawInit = function.rawInitializer {
    return (rawInit.syntax.positionAfterSkippingLeadingTrivia.utf8Offset,
      LocalSyntaxCollector(initializer: rawInit.syntax, includeBody: includeBody).identifiers)
  }
  if let rawProp = function.rawProperty, includeBody,
    let bodyNode: SwiftSyntax.SyntaxProtocol = rawProp.getterBlock ?? rawProp.binding.accessorBlock {
    return (bodyNode.positionAfterSkippingLeadingTrivia.utf8Offset,
      LocalSyntaxCollector(statements: rawProp.getter).identifiers)
  }
  return nil
}

func bindingNames(_ function: FunctionSignature, session: CompilerSession) throws -> [String: String] {
  let identifiers = sourceLocals(for: function)?.identifiers
    ?? function.rawProperty.map { LocalSyntaxCollector(statements: $0.getter).identifiers }
    ?? []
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
  let targets = (function.raw != nil || function.rawInitializer != nil)
    ? (sourceLocals(for: function)?.identifiers ?? []) : []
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
