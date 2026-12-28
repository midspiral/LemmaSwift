import Foundation
import SwiftSyntax

struct SourceAnnotation {
  let offset: Int
  let kind: String
  let text: String

  var refinement: (target: String, type: String)? {
    let words = text.split(whereSeparator: \.isWhitespace)
    guard kind == "type", words.count == 2 else { return nil }
    return (String(words[0]), String(words[1]))
  }
}

// Placement belongs to Swift syntax. Consumers query by original UTF-8 offset;
// the final audit ensures that no annotation silently disappears.
final class SourceAnnotations {
  let all: [SourceAnnotation]
  var declarations: [Int: [SourceAnnotation]] = [:]
  var statements: [Int: [SourceAnnotation]] = [:]
  var blockTrailing: [Int: [SourceAnnotation]] = [:]
  var loops: [Int: [SourceAnnotation]] = [:]
  var consumed = Set<Int>()
  private let byOffset: [Int: SourceAnnotation]

  init(source: String, tree: SourceFileSyntax, file: String = "<input>") throws {
    var annotations: [SourceAnnotation] = []
    for token in tree.tokens(viewMode: .sourceAccurate) {
      annotations += try Self.read(token.leadingTrivia, at: token.position, tree: tree, file: file)
      annotations += try Self.read(token.trailingTrivia, at: token.endPositionBeforeTrailingTrivia, tree: tree, file: file)
    }
    all = annotations.sorted { $0.offset < $1.offset }
    byOffset = Dictionary(uniqueKeysWithValues: all.map { ($0.offset, $0) })
    for annotation in all {
      let line = source.utf8.prefix(annotation.offset).reversed().prefix { $0 != 10 && $0 != 13 }
      guard line.allSatisfy({ $0 == 32 || $0 == 9 }) else {
        throw TranslationError("specifications must appear on their own lines",
          span: sourceSpan(at: annotation.offset, in: tree, file: file))
      }
    }
    let scanner = AnnotationScanner(annotations: self, file: file)
    scanner.walk(tree)
    if let error = scanner.error { throw error }
    if let orphan = all.first(where: { !consumed.contains($0.offset) }) {
      throw TranslationError("orphan specification: //@ \(orphan.kind) is not directly attached to a declaration, loop, or statement",
        span: sourceSpan(at: orphan.offset, in: tree, file: file))
    }
  }

  func declaration(_ syntax: some SyntaxProtocol) -> [SourceAnnotation] {
    declarations[syntax.positionAfterSkippingLeadingTrivia.utf8Offset] ?? []
  }
  func statement(_ syntax: some SyntaxProtocol) -> [SourceAnnotation] {
    statements[syntax.positionAfterSkippingLeadingTrivia.utf8Offset] ?? []
  }
  func trailing(_ block: CodeBlockSyntax) -> [SourceAnnotation] {
    blockTrailing[block.rightBrace.positionAfterSkippingLeadingTrivia.utf8Offset] ?? []
  }
  func loop(_ syntax: some SyntaxProtocol) -> [SourceAnnotation] {
    loops[syntax.positionAfterSkippingLeadingTrivia.utf8Offset] ?? []
  }

  func attached(to token: TokenSyntax?) -> [SourceAnnotation] {
    guard let token else { return [] }
    var offset = token.position.utf8Offset
    let records = token.leadingTrivia.map { piece -> (TriviaPiece, Int) in
      defer { offset += piece.sourceLength.utf8Length }
      return (piece, offset)
    }
    var annotations: [SourceAnnotation] = []
    var newlines = 0
    scan: for (piece, offset) in records.reversed() {
      switch piece {
      case .spaces, .tabs: continue
      case .newlines(let count), .carriageReturns(let count), .carriageReturnLineFeeds(let count):
        newlines += count
        if newlines > 1 { break scan }
      case .lineComment:
        guard let annotation = byOffset[offset] else { break scan }
        annotations.append(annotation)
        newlines = 0
      default: break scan
      }
    }
    return annotations.reversed()
  }

  func take(_ annotations: [SourceAnnotation], kinds: Set<String>) -> [SourceAnnotation] {
    let accepted = annotations.filter { kinds.contains($0.kind) && !consumed.contains($0.offset) }
    consumed.formUnion(accepted.map(\.offset))
    return accepted
  }

  static func validate(_ annotations: [SourceAnnotation]) throws {
    for marker in ["verify", "pure", "opaque", "extern", "assume_final", "decreases"] {
      guard annotations.filter({ $0.kind == marker }).count <= 1 else {
        throw TranslationError("duplicate //@ \(marker) directive")
      }
    }
    var targets = Set<String>()
    for annotation in annotations {
      if let refinement = annotation.refinement, !targets.insert(refinement.target).inserted {
        throw TranslationError("duplicate //@ type target '\(refinement.target)'")
      }
    }
    if annotations.contains(where: { $0.kind == "verify" }), annotations.contains(where: { $0.kind == "extern" }) {
      throw TranslationError("a declaration cannot be both verified and external")
    }
    if annotations.contains(where: { $0.kind == "opaque" }) {
      guard annotations.contains(where: { $0.kind == "pure" }) else {
        throw TranslationError("//@ opaque requires //@ pure")
      }
      guard !annotations.contains(where: { $0.kind == "extern" }) else {
        throw TranslationError("//@ opaque cannot be combined with //@ extern")
      }
    }
    if annotations.contains(where: { $0.kind == "assume_final" }) {
      guard annotations.contains(where: { $0.kind == "verify" }) else {
        throw TranslationError("//@ assume_final requires //@ verify")
      }
    }
  }

  private static func read(_ trivia: Trivia, at start: AbsolutePosition,
    tree: SourceFileSyntax, file: String) throws -> [SourceAnnotation] {
    var offset = start.utf8Offset
    var result: [SourceAnnotation] = []
    for piece in trivia {
      let pieceOffset = offset
      defer { offset += piece.sourceLength.utf8Length }
      guard case .lineComment(let comment) = piece, comment.hasPrefix("//@") else { continue }
      let span = sourceSpan(at: pieceOffset, in: tree, file: file)
      let words = comment.dropFirst(3).split(maxSplits: 1, whereSeparator: \.isWhitespace)
      let kind = words.first.map(String.init) ?? ""
      let text = words.dropFirst().first.map(String.init)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      let markers: Set<String> = ["verify", "pure", "opaque", "extern", "assume_final"]
      let clauses: Set<String> = ["contract", "requires", "ensures", "decreases", "type", "invariant", "assert", "assume", "ghost"]
      guard markers.contains(kind) || clauses.contains(kind) else {
        throw TranslationError("unsupported specification directive: //@ \(kind)", span: span)
      }
      if kind == "extern" {
        guard text.isEmpty || OpaqueCapability(annotationText: text) != nil else {
          throw TranslationError("//@ extern accepts no arguments or one of opaque, opaque(equatable), opaque(hashable)", span: span)
        }
      } else {
        guard markers.contains(kind) ? text.isEmpty : !text.isEmpty else {
          throw TranslationError("//@ \(kind) \(markers.contains(kind) ? "does not accept arguments" : "needs an argument")", span: span)
        }
      }
      let annotation = SourceAnnotation(offset: pieceOffset, kind: kind, text: text)
      if kind == "type" {
        guard let refinement = annotation.refinement, ["int", "nat"].contains(refinement.type) else {
          throw TranslationError("//@ type requires a binding name followed by int or nat", span: span)
        }
      }
      result.append(annotation)
    }
    return result
  }
}

final class AnnotationScanner: SyntaxVisitor {
  let annotations: SourceAnnotations
  let file: String
  var error: Error?
  let declarationKinds: Set<String> = ["contract", "verify", "pure", "opaque", "extern", "assume_final", "requires", "ensures", "decreases", "type"]

  init(annotations: SourceAnnotations, file: String = "<input>") {
    self.annotations = annotations
    self.file = file
    super.init(viewMode: .sourceAccurate)
  }

  private func isNestedLocalFunction(_ node: FunctionDeclSyntax) -> Bool {
    var current = node.parent
    while let parent = current {
      if parent.is(CodeBlockSyntax.self) || parent.is(AccessorBlockSyntax.self) { return true }
      if parent.is(StructDeclSyntax.self) || parent.is(EnumDeclSyntax.self)
        || parent.is(ClassDeclSyntax.self) || parent.is(ExtensionDeclSyntax.self)
        || parent.is(ProtocolDeclSyntax.self) || parent.is(ActorDeclSyntax.self) {
        return false
      }
      current = parent.parent
    }
    return false
  }

  override func visit(_ node: FunctionDeclSyntax) -> SyntaxVisitorContinueKind {
    record {
      let leading = annotations.take(annotations.attached(to: node.firstToken(viewMode: .sourceAccurate)), kinds: declarationKinds)
      let prefix = annotations.take(bodyPrefix(node.body), kinds: declarationKinds)
      let combined = leading + prefix
      if isNestedLocalFunction(node), !combined.isEmpty {
        let span = sourceSpan(at: combined[0].offset, in: node.root.cast(SourceFileSyntax.self), file: file)
        throw TranslationError("Declaration annotations (//@ requires, //@ ensures, //@ verify, ...) are not supported on nested local functions; place //@ assert inside the body instead", span: span)
      }
      try SourceAnnotations.validate(combined)
      if combined.contains(where: { $0.kind == "verify" }), node.body == nil {
        throw TranslationError("verified declarations require an implementation body")
      }
      if combined.contains(where: { $0.kind == "extern" && !$0.text.isEmpty }) {
        throw TranslationError("//@ extern opaque(...) can only annotate a type or empty extension declaration")
      }
      if combined.contains(where: { $0.kind == "extern" }), prefix.contains(where: { $0.kind == "extern" }) {
        throw TranslationError("extern must be placed above the function declaration")
      }
      annotations.declarations[node.positionAfterSkippingLeadingTrivia.utf8Offset] = combined
    }
    return .visitChildren
  }

  override func visit(_ node: CodeBlockSyntax) -> SyntaxVisitorContinueKind {
    let trailing = annotations.take(annotations.attached(to: node.rightBrace), kinds: ["assert", "assume", "ghost"])
    if !trailing.isEmpty {
      annotations.blockTrailing[node.rightBrace.positionAfterSkippingLeadingTrivia.utf8Offset] = trailing
    }
    return .visitChildren
  }

  override func visit(_ node: CodeBlockItemSyntax) -> SyntaxVisitorContinueKind {
    guard node.parent?.parent?.is(CodeBlockSyntax.self) == true
      || node.parent?.parent?.is(AccessorBlockSyntax.self) == true
      || node.parent?.parent?.is(SwitchCaseSyntax.self) == true else { return .visitChildren }
    let clauses = annotations.take(annotations.attached(to: node.firstToken(viewMode: .sourceAccurate)), kinds: ["assert", "assume", "ghost"])
    annotations.statements[node.positionAfterSkippingLeadingTrivia.utf8Offset] = clauses
    return .visitChildren
  }

  override func visit(_ node: WhileStmtSyntax) -> SyntaxVisitorContinueKind {
    loop(node, body: node.body, isFor: false)
    return .visitChildren
  }
  override func visit(_ node: ForStmtSyntax) -> SyntaxVisitorContinueKind {
    loop(node, body: node.body, isFor: true)
    return .visitChildren
  }
  override func visit(_ node: StructDeclSyntax) -> SyntaxVisitorContinueKind { documentedType(node) }
  override func visit(_ node: EnumDeclSyntax) -> SyntaxVisitorContinueKind { documentedType(node) }
  override func visit(_ node: ClassDeclSyntax) -> SyntaxVisitorContinueKind { documentedType(node) }
  override func visit(_ node: ProtocolDeclSyntax) -> SyntaxVisitorContinueKind { documented(node) }
  override func visit(_ node: ExtensionDeclSyntax) -> SyntaxVisitorContinueKind { documentedType(node) }

  override func visit(_ node: InitializerDeclSyntax) -> SyntaxVisitorContinueKind {
    record {
      let leading = annotations.attached(to: node.firstToken(viewMode: .sourceAccurate))
      let clauses = annotations.take(leading + bodyPrefix(node.body), kinds: declarationKinds)
      try SourceAnnotations.validate(clauses)
      if clauses.contains(where: { $0.kind == "extern" && !$0.text.isEmpty }) {
        throw TranslationError("//@ extern opaque(...) can only annotate a type or empty extension declaration")
      }
      if clauses.contains(where: { $0.kind == "assume_final" }) {
        throw TranslationError("//@ assume_final can only annotate an instance method on a stateless non-final class")
      }
      annotations.declarations[node.positionAfterSkippingLeadingTrivia.utf8Offset] = clauses
    }
    return .visitChildren
  }

  override func visit(_ node: VariableDeclSyntax) -> SyntaxVisitorContinueKind {
    record {
      let blocks = node.bindings.compactMap(\.accessorBlock)
      let leading = annotations.attached(to: node.firstToken(viewMode: .sourceAccurate))
      var prefix: [SourceAnnotation] = []
      for block in blocks {
        if let statements = block.accessors.as(CodeBlockItemListSyntax.self) {
          prefix += annotations.attached(to: statements.first?.firstToken(viewMode: .sourceAccurate) ?? block.rightBrace)
        } else if let accessors = block.accessors.as(AccessorDeclListSyntax.self), let getter = accessors.first {
          prefix += annotations.attached(to: getter.firstToken(viewMode: .sourceAccurate))
          prefix += bodyPrefix(getter.body)
        }
      }
      let isStoredStatic = node.modifiers.contains(where: { $0.name.text == "static" })
        && (node.bindingSpecifier.tokenKind == .keyword(.let) || node.bindingSpecifier.tokenKind == .keyword(.var))
      let kinds = (blocks.isEmpty && !isStoredStatic) ? Set(["contract"]) : declarationKinds
      let clauses = annotations.take(leading + prefix, kinds: kinds)
      try SourceAnnotations.validate(clauses)
      if clauses.contains(where: { $0.kind == "extern" && !$0.text.isEmpty }) {
        throw TranslationError("//@ extern opaque(...) can only annotate a type or empty extension declaration")
      }
      if clauses.contains(where: { $0.kind == "assume_final" }) {
        throw TranslationError("//@ assume_final can only annotate an instance method on a stateless non-final class")
      }
      if clauses.contains(where: { $0.kind == "extern" }) {
        guard !prefix.contains(where: { $0.kind == "extern" }) else {
          throw TranslationError("extern must be placed above the property declaration")
        }
      }
      annotations.declarations[node.positionAfterSkippingLeadingTrivia.utf8Offset] = clauses
    }
    return .visitChildren
  }

  override func visit(_ node: AccessorDeclSyntax) -> SyntaxVisitorContinueKind {
    record {
      let leading = annotations.attached(to: node.firstToken(viewMode: .sourceAccurate))
      let clauses = annotations.take(leading + bodyPrefix(node.body), kinds: declarationKinds)
      try SourceAnnotations.validate(clauses)
      if clauses.contains(where: { $0.kind == "extern" }) {
        throw TranslationError("extern must annotate the protocol requirement, not its accessor")
      }
      if clauses.contains(where: { $0.kind == "assume_final" }) {
        throw TranslationError("//@ assume_final can only annotate an instance method on a stateless non-final class")
      }
      annotations.declarations[node.positionAfterSkippingLeadingTrivia.utf8Offset] = clauses
    }
    return .visitChildren
  }

  private func documented(_ node: some SyntaxProtocol) -> SyntaxVisitorContinueKind {
    let clauses = annotations.take(annotations.attached(to: node.firstToken(viewMode: .sourceAccurate)), kinds: ["contract"])
    annotations.declarations[node.positionAfterSkippingLeadingTrivia.utf8Offset] = clauses
    return .visitChildren
  }

  private func documentedType(_ node: some SyntaxProtocol) -> SyntaxVisitorContinueKind {
    record {
      let clauses = annotations.take(annotations.attached(to: node.firstToken(viewMode: .sourceAccurate)), kinds: ["contract", "extern"])
      try SourceAnnotations.validate(clauses)
      if clauses.contains(where: { $0.kind == "extern" && OpaqueCapability(annotationText: $0.text) == nil }) {
        throw TranslationError("types and extensions require //@ extern opaque, //@ extern opaque(equatable), or //@ extern opaque(hashable)")
      }
      annotations.declarations[node.positionAfterSkippingLeadingTrivia.utf8Offset] = clauses
    }
    return .visitChildren
  }

  private func loop(_ node: some SyntaxProtocol, body: CodeBlockSyntax, isFor: Bool) {
    record {
      let leading = annotations.take(annotations.attached(to: node.firstToken(viewMode: .sourceAccurate)), kinds: ["invariant", "decreases"])
      let prefix = annotations.take(bodyPrefix(body), kinds: ["invariant", "decreases"])
      let combined = leading + prefix
      try SourceAnnotations.validate(combined)
      if isFor, combined.contains(where: { $0.kind == "decreases" }) {
        throw TranslationError("a for loop cannot declare decreases; its range supplies termination")
      }
      annotations.loops[node.positionAfterSkippingLeadingTrivia.utf8Offset] = combined
    }
  }

  private func bodyPrefix(_ body: CodeBlockSyntax?) -> [SourceAnnotation] {
    guard let body else { return [] }
    if let first = body.statements.first, first.item.is(FunctionDeclSyntax.self) {
      return []
    }
    return annotations.attached(to: body.statements.first?.firstToken(viewMode: .sourceAccurate) ?? body.rightBrace)
  }

  private func record(_ operation: () throws -> Void) {
    guard error == nil else { return }
    do { try operation() } catch { self.error = error }
  }
}
