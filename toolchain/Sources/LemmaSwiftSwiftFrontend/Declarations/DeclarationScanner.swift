// Accumulates one Swift file's Raw IR while DeclarationCollector walks it.
// Owns the extraction state — what has been collected so far, and which type nesting the walk is
// currently inside — so the per-kind builders in this folder stay free of that bookkeeping.
// It is a class because the walk mutates it from a SyntaxVisitor and from four extension files.

import LemmaSwiftCompiler
import SwiftSyntax

final class DeclarationScanner {
  let moduleName: String?
  let sourceMapper: SourceMapper
  let typeBuilder = TypeReferenceBuilder()
  let syntaxBuilder: RawSyntaxBuilder
  let signatureBuilder: CallableSignatureBuilder
  let annotationAttachment: AnnotationAttachment

  var contexts: [DeclarationContext] = []
  var conditionalCompilationDepth = 0
  var collectedImports: [RawImport] = []
  var collectedDeclarations: [RawDeclaration] = []
  var collectedDiagnostics: [CompilerDiagnostic] = []
  var attachedAnnotationOffsets: Set<Int> = []

  let bodyLowerer: BodyLowerer

  init(moduleName: String?, sourceMapper: SourceMapper, foldErrors: FoldErrorIndex) {
    self.moduleName = moduleName
    self.sourceMapper = sourceMapper
    syntaxBuilder = RawSyntaxBuilder(sourceMapper: sourceMapper)
    signatureBuilder = CallableSignatureBuilder(sourceMapper: sourceMapper)
    annotationAttachment = AnnotationAttachment(sourceMapper: sourceMapper)
    bodyLowerer = BodyLowerer(
      sourceMapper: sourceMapper,
      annotationAttachment: annotationAttachment,
      foldErrors: foldErrors
    )
  }

  /// Preserves and lowers one declaration body. Statement annotations are parsed here, while
  /// the body's trivia is still in hand, so their diagnostics and attached offsets arrive
  /// through this path rather than the declaration-level attachment one. The lowered statements
  /// are what the resolver verifies; the token tree is retained for extraction fidelity.
  func preservedBody(
    of node: (some SyntaxProtocol)?,
    excludingAnnotationOffsets: Set<Int>
  ) -> RawBody {
    guard let node else { return RawBody(status: .absent, syntax: nil) }
    let lowered = bodyLowerer.lower(
      Syntax(node), excludingAnnotationOffsets: excludingAnnotationOffsets)
    collectedDiagnostics += lowered.diagnostics
    attachedAnnotationOffsets.formUnion(lowered.attachedOffsets)
    return RawBody(
      status: .syntaxPreserved,
      syntax: syntaxBuilder.build(node),
      unsupportedSyntax: syntaxBuilder.unsupportedSyntax(in: node),
      statements: lowered.statements,
      loweringFailure: lowered.failure
    )
  }

  /// Imports and declarations are ordered by source offset here rather than as they are walked,
  /// so the bundle does not depend on the order swift-syntax happens to visit nodes in.
  /// Diagnostics are left alone: SwiftSourceFrontend orders them by a different rule.
  var result: CollectedDeclarations {
    CollectedDeclarations(
      imports: collectedImports.sorted { $0.span.start.utf8Offset < $1.span.start.utf8Offset },
      declarations: collectedDeclarations.sorted {
        $0.span.start.utf8Offset < $1.span.start.utf8Offset
      },
      diagnostics: collectedDiagnostics,
      attachedAnnotationOffsets: attachedAnnotationOffsets
    )
  }

  func collectImport(_ node: ImportDeclSyntax) {
    collectedImports.append(
      RawImport(path: node.path.trimmedDescription, span: sourceMapper.span(of: node))
    )
  }

  // MARK: - Nesting, naming and symbol identity

  func pushContext(name: String, kind: RawDeclarationKind) {
    let qualifiedName = qualify(name)
    contexts.append(
      DeclarationContext(
        name: name,
        qualifiedName: qualifiedName,
        symbolID: stableSymbolID(qualifiedName: qualifiedName, suffix: kind.rawValue),
        kind: kind
      )
    )
  }

  /// The dotted name a declaration inherits from the types it is nested in. Callers qualify
  /// *before* pushing their own context, so a type's qualified name never contains itself twice.
  func qualify(_ name: String) -> String {
    let prefix = contexts.map(\.name)
    return (prefix + [name]).joined(separator: ".")
  }

  /// A function's kind depends on where it sits: a bodyless member of a protocol is a
  /// requirement, a top-level function is free, and everything else is a method.
  func callableKind(hasBody: Bool, modifiers: [String]) -> RawDeclarationKind {
    if contexts.last?.kind == .protocol, !hasBody { return .protocolRequirement }
    if contexts.isEmpty { return .freeFunction }
    if modifiers.contains("static") || modifiers.contains("class") { return .staticMethod }
    return .instanceMethod
  }

  /// Symbol IDs are the join key between extraction, resolution and proof artefacts, so their
  /// spelling is output: the suffixes callers pass in are literals, not enum raw values.
  func stableSymbolID(qualifiedName: String, suffix: String) -> String {
    "\(moduleName ?? "<module>")::\(qualifiedName).\(suffix)"
  }

  /// The parameter-list form, for declarations whose identity includes their signature.
  /// Only functions and initializers reach this, so the `.get` branch is currently unreachable:
  /// computed properties spell their own ID through `stableSymbolID(qualifiedName:suffix:)` with
  /// the `"get"` suffix. It is kept because removing it would change IDs if that ever changes.
  func stableCallableSymbolID(
    qualifiedName: String,
    kind: RawDeclarationKind,
    signature: RawCallableSignature
  ) -> String {
    let parameters = signature.parameters.map { parameter in
      "\(parameter.externalName ?? "_"):\(parameter.type.spelling)"
    }.joined(separator: ",")
    let suffix = kind == .computedProperty ? ".get" : ""
    return "\(moduleName ?? "<module>")::\(qualifiedName)(\(parameters))\(suffix)"
  }

  func modifierNames(_ modifiers: DeclModifierListSyntax) -> [String] {
    modifiers.map { $0.name.text }
  }

  func attributeNames(_ attributes: AttributeListSyntax) -> [String] {
    attributes.map(\.trimmedDescription)
  }
}

/// One entry of the enclosing-type stack the walk maintains.
struct DeclarationContext {
  let name: String
  let qualifiedName: String
  let symbolID: String
  let kind: RawDeclarationKind
}

/// Everything one file's walk produced, handed to SwiftSourceFrontend to assemble.
struct CollectedDeclarations {
  let imports: [RawImport]
  let declarations: [RawDeclaration]
  let diagnostics: [CompilerDiagnostic]
  let attachedAnnotationOffsets: Set<Int>
}
