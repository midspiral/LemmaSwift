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
    let verifiedNodes: [Syntax] = raw.functions.map { Syntax($0.syntax) }
      + raw.computedProperties.map { Syntax($0.decl) }
      + raw.initializers.map { Syntax($0.syntax) }
    var source = Self.exposePrivateNestedOwners(in: raw.source, for: verifiedNodes)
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
      let isExtern = property.contracts.contains { $0.kind == "extern" }
      let staticPrefix = isStatic ? "static " : ""
      let (ownerName, accessPrefix) = propertyHelperOwner(property.decl, isStatic: isStatic)
      let throwsClause = propertyThrowsClause(property.binding)
      let rawPropType = property.binding.typeAnnotation.map {
        nestedTypes.qualifyTypeSyntax($0.type, ownerName: ownerName, file: file)
      } ?? "Swift.Never"
      let throwsSuffix: String
      if let throwsClause {
        if let errSyntax = throwsClause.type {
          throwsSuffix = " throws(\(nestedTypes.qualifyTypeSyntax(errSyntax, ownerName: ownerName, file: file)))"
        } else {
          throwsSuffix = " throws"
        }
      } else {
        throwsSuffix = ""
      }
      var clauses: [(SourceAnnotation, Int?)] = [(SourceAnnotation(offset: -owner - 1, kind: "ensures", text: "true"), nil)]
      let sites = ProofSites(property: property, annotations: annotations, includeBody: !isExtern)
      clauses += sites.clauses
      var ghosts: [GhostClause] = []
      for (annotation, insertion) in sites.clauses where annotation.kind == "ghost" {
        guard let insertion else { continue }
        let span = sourceSpan(at: annotation.offset, in: tree, file: file)
        let parsedGhost = try Self.parseGhost(annotation.text, offset: annotation.offset,
          insertion: insertion, helperPrefix: prefix, span: span)
        ghosts.append(parsedGhost)
      }
      for (annotation, insertion) in clauses {
        let name = "\(prefix)_check_\(helpers.count)"
        let resultName = "\(name)_result"
        let marker = insertion.map { _ in "\(name)_value" }
        let span = annotation.offset >= 0 ? sourceSpan(at: annotation.offset, in: tree, file: file) : sourceSpan(of: property.decl, file: file)
        let preceding = insertion != nil ? ghosts.filter { $0.offset < annotation.offset } : []
        if let insertion, let bodyNode: SwiftSyntax.SyntaxProtocol = property.getterBlock ?? property.binding.accessorBlock {
          let bodyStart = bodyNode.positionAfterSkippingLeadingTrivia.utf8Offset
          var edits: [SourceEdit] = []
          var byInsertion = Self.renderPrecedingGhosts(preceding, start: bodyStart)
          let ghostObj: GhostClause?
          if annotation.kind == "ghost" {
            guard let ghost = ghosts.first(where: { $0.offset == annotation.offset }) else { continue }
            ghostObj = ghost
            let off = ghost.insertion - bodyStart
            let typeSuffix = ghost.typeAnnotation.map { ": \($0)" } ?? ""
            let rhsStart = ghost.swiftStmt.range(of: "= ")!.upperBound
            let rhsLine = String(ghost.swiftStmt[rhsStart...]).components(separatedBy: "\n").first ?? ""
            byInsertion[off, default: ""] += "let \(marker!)\(typeSuffix) = \(rhsLine)\n_ = \(marker!)\n"
          } else {
            ghostObj = nil
            let expression: ExprSyntax
            do {
              expression = try parseSpecification(annotation.text, resultName: resultName, helperPrefix: prefix)
            } catch let error as TranslationError where error.span == nil {
              throw TranslationError(error.message, span: span)
            }
            let expectedType = annotation.kind == "decreases" ? "Swift.Int" : "Swift.Bool"
            let off = insertion - bodyStart
            byInsertion[off, default: ""] += "let \(marker!): \(expectedType) = \(expression.trimmedDescription)\n_ = \(marker!)\n"
          }
          for (off, text) in byInsertion.sorted(by: { $0.key < $1.key }) {
            edits.append(SourceEdit(range: off..<off, replacement: text))
          }
          let qualEdits = nestedTypes.qualifyEdits(in: bodyNode, start: bodyStart,
            existingEdits: edits, ownerName: ownerName, file: file)
          let edited = EditedSource(original: bodyNode.trimmedDescription, edits: edits + qualEdits)
          let extHeader = ownerName.map { "\nextension \($0)\(sourceExtensionWhereClause(property.decl)) {\n" } ?? "\n"
          let fnHeader = "\(staticPrefix)func \(name)()\(throwsSuffix) -> \(rawPropType) "
          let wrapper = extHeader + fnHeader
          let start = source.utf8.count + wrapper.utf8.count
          source += wrapper + edited.text + (ownerName == nil ? "\n" : "\n}\n")
          helpers.append(Helper(annotation: annotation, owner: owner, name: name,
            resultName: resultName, marker: marker, ghost: ghostObj, precedingGhosts: preceding,
            start: start, edited: edited))
          continue
        }
        let expression: ExprSyntax
        do {
          expression = try parseSpecification(annotation.text, resultName: resultName, helperPrefix: prefix)
        } catch let error as TranslationError where error.span == nil {
          throw TranslationError(error.message, span: span)
        }
        let expectedType = annotation.kind == "decreases" ? "Swift.Int" : "Swift.Bool"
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

  private static func cloneGhost(_ function: FunctionDeclSyntax, name: String, marker: String,
    ghost: GhostClause, precedingGhosts: [GhostClause]) throws -> EditedSource {
    guard function.body != nil else { throw TranslationError("Ghost variable requires a function body") }
    let start = function.positionAfterSkippingLeadingTrivia.utf8Offset
    func range(_ syntax: some SyntaxProtocol) -> Range<Int> {
      (syntax.positionAfterSkippingLeadingTrivia.utf8Offset - start)..<(syntax.endPositionBeforeTrailingTrivia.utf8Offset - start)
    }
    let nameReplacement = function.name.leadingTrivia.isEmpty ? " " + name : name
    var edits = stripInlinableAttributes(function.attributes, start: start)
      + [SourceEdit(range: range(function.name), replacement: nameReplacement)]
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
    var edits = stripInlinableAttributes(function.attributes, start: start)
      + [SourceEdit(range: range(function.name), replacement: nameReplacement)]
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

  private static func cloneInitGhost(_ initializer: InitializerDeclSyntax, name: String, marker: String,
    ghost: GhostClause, precedingGhosts: [GhostClause]) throws -> EditedSource {
    guard initializer.body != nil else { throw TranslationError("Ghost variable requires an initializer body") }
    let start = initializer.positionAfterSkippingLeadingTrivia.utf8Offset
    var edits = stripInlinableAttributes(initializer.attributes, start: start)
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
    var edits = stripInlinableAttributes(initializer.attributes, start: start)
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

  init(property: RawComputedProperty, annotations: SourceAnnotations, includeBody: Bool = true) {
    self.annotations = annotations
    super.init(viewMode: .sourceAccurate)
    clauses = annotations.declaration(property.decl).filter {
      ["requires", "ensures", "decreases"].contains($0.kind)
    }.map { ($0, nil) }
    if includeBody {
      if let body = property.getterBlock {
        walk(body)
      } else {
        walk(property.getter)
      }
    }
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
    var originalClonedOffsets: Set<Int> = []
    if let rawFn = function.raw {
      let sourceStart = rawFn.syntax.positionAfterSkippingLeadingTrivia.utf8Offset
      let locals = LocalSyntaxCollector(function: rawFn.syntax, includeBody: helper.marker != nil)
      for identifier in locals.identifiers where identifier.identifier != nil {
        let sourceOffset = identifier.positionAfterSkippingLeadingTrivia.utf8Offset
        let clonedOffset = helper.start + helper.edited.translatedOffset(sourceOffset - sourceStart)
        originalClonedOffsets.insert(clonedOffset)
        let binding = try original.session.symbol(at: sourceOffset)
        guard let type = original.variables[binding.usr] else { continue }
        let cloned = try original.session.symbol(at: clonedOffset)
        translator.variables[cloned.usr] = type
        translator.aliases[cloned.usr] = binding.usr
      }
    } else if let rawInit = function.rawInitializer {
      let sourceStart = rawInit.syntax.positionAfterSkippingLeadingTrivia.utf8Offset
      let locals = LocalSyntaxCollector(initializer: rawInit.syntax, includeBody: helper.marker != nil)
      for identifier in locals.identifiers where identifier.identifier != nil {
        let sourceOffset = identifier.positionAfterSkippingLeadingTrivia.utf8Offset
        let clonedOffset = helper.start + helper.edited.translatedOffset(sourceOffset - sourceStart)
        originalClonedOffsets.insert(clonedOffset)
        let binding = try original.session.symbol(at: sourceOffset)
        guard let type = original.variables[binding.usr] else { continue }
        let cloned = try original.session.symbol(at: clonedOffset)
        translator.variables[cloned.usr] = type
        translator.aliases[cloned.usr] = binding.usr
      }
    } else if let rawProp = function.rawProperty, helper.marker != nil,
      let bodyNode: SwiftSyntax.SyntaxProtocol = rawProp.getterBlock ?? rawProp.binding.accessorBlock {
      let sourceStart = bodyNode.positionAfterSkippingLeadingTrivia.utf8Offset
      let locals = LocalSyntaxCollector(statements: rawProp.getter)
      for identifier in locals.identifiers where identifier.identifier != nil {
        let sourceOffset = identifier.positionAfterSkippingLeadingTrivia.utf8Offset
        let clonedOffset = helper.start + helper.edited.translatedOffset(sourceOffset - sourceStart)
        originalClonedOffsets.insert(clonedOffset)
        let binding = try original.session.symbol(at: sourceOffset)
        guard let type = original.variables[binding.usr] else { continue }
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
        let tokenOffset = token.positionAfterSkippingLeadingTrivia.utf8Offset
        guard !originalClonedOffsets.contains(tokenOffset),
          let ident = token.identifier?.name, ghostDeclNames.contains(ident) else { continue }
        let ghostID = "ghost#\(owner)#\(ident)"
        guard let type = original.variables[ghostID] else { continue }
        let cloned = try original.session.symbol(at: tokenOffset)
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
      var originalClonedOffsets: Set<Int> = []
      if let rawFn = function.raw {
        let sourceStart = rawFn.syntax.positionAfterSkippingLeadingTrivia.utf8Offset
        let locals = LocalSyntaxCollector(function: rawFn.syntax, includeBody: true)
        for identifier in locals.identifiers where identifier.identifier != nil {
          let sourceOffset = identifier.positionAfterSkippingLeadingTrivia.utf8Offset
          let clonedOffset = helper.start + helper.edited.translatedOffset(sourceOffset - sourceStart)
          originalClonedOffsets.insert(clonedOffset)
          let binding = try original.session.symbol(at: sourceOffset)
          guard let type = original.variables[binding.usr] else { continue }
          let cloned = try original.session.symbol(at: clonedOffset)
          translator.variables[cloned.usr] = type
          translator.aliases[cloned.usr] = binding.usr
        }
      } else if let rawInit = function.rawInitializer {
        let sourceStart = rawInit.syntax.positionAfterSkippingLeadingTrivia.utf8Offset
        let locals = LocalSyntaxCollector(initializer: rawInit.syntax, includeBody: true)
        for identifier in locals.identifiers where identifier.identifier != nil {
          let sourceOffset = identifier.positionAfterSkippingLeadingTrivia.utf8Offset
          let clonedOffset = helper.start + helper.edited.translatedOffset(sourceOffset - sourceStart)
          originalClonedOffsets.insert(clonedOffset)
          let binding = try original.session.symbol(at: sourceOffset)
          guard let type = original.variables[binding.usr] else { continue }
          let cloned = try original.session.symbol(at: clonedOffset)
          translator.variables[cloned.usr] = type
          translator.aliases[cloned.usr] = binding.usr
        }
      } else if let rawProp = function.rawProperty,
        let bodyNode: SwiftSyntax.SyntaxProtocol = rawProp.getterBlock ?? rawProp.binding.accessorBlock {
        let sourceStart = bodyNode.positionAfterSkippingLeadingTrivia.utf8Offset
        let locals = LocalSyntaxCollector(statements: rawProp.getter)
        for identifier in locals.identifiers where identifier.identifier != nil {
          let sourceOffset = identifier.positionAfterSkippingLeadingTrivia.utf8Offset
          let clonedOffset = helper.start + helper.edited.translatedOffset(sourceOffset - sourceStart)
          originalClonedOffsets.insert(clonedOffset)
          let binding = try original.session.symbol(at: sourceOffset)
          guard let type = original.variables[binding.usr] else { continue }
          let cloned = try original.session.symbol(at: clonedOffset)
          translator.variables[cloned.usr] = type
          translator.aliases[cloned.usr] = binding.usr
        }
      }
      if !helper.precedingGhosts.isEmpty {
        let ghostDeclNames = Set(helper.precedingGhosts.filter(\.isDecl).map(\.name))
        let collector = LocalSyntaxCollector(function: declaration, includeBody: true)
        for token in collector.identifiers {
          let tokenOffset = token.positionAfterSkippingLeadingTrivia.utf8Offset
          guard !originalClonedOffsets.contains(tokenOffset),
            let ident = token.identifier?.name, ghostDeclNames.contains(ident) else { continue }
          let ghostID = "ghost#\(owner)#\(ident)"
          guard let type = original.variables[ghostID] else { continue }
          let cloned = try original.session.symbol(at: tokenOffset)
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
  } else if let rawProp = function.rawProperty {
    identifiers = LocalSyntaxCollector(statements: rawProp.getter).identifiers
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
