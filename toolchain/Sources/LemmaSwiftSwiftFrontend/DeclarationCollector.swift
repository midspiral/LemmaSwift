import Foundation
import LemmaSwiftCompiler
import SwiftSyntax

final class DeclarationCollector: SyntaxVisitor {
  struct Result {
    let imports: [RawImport]
    let declarations: [RawDeclaration]
    let diagnostics: [CompilerDiagnostic]
    let attachedAnnotationOffsets: Set<Int>
  }

  private struct Context {
    let name: String
    let qualifiedName: String
    let symbolID: String
    let kind: RawDeclarationKind
  }

  private let moduleName: String?
  private let sourceMapper: SourceMapper
  private let syntaxBuilder: RawSyntaxBuilder
  private let typeBuilder = TypeReferenceBuilder()
  private let annotationAttachment: AnnotationAttachment

  private var contexts: [Context] = []
  private var collectedImports: [RawImport] = []
  private var collectedDeclarations: [RawDeclaration] = []
  private var collectedDiagnostics: [CompilerDiagnostic] = []
  private var attachedAnnotationOffsets: Set<Int> = []

  init(moduleName: String?, sourceMapper: SourceMapper) {
    self.moduleName = moduleName
    self.sourceMapper = sourceMapper
    syntaxBuilder = RawSyntaxBuilder(sourceMapper: sourceMapper)
    annotationAttachment = AnnotationAttachment(sourceMapper: sourceMapper)
    super.init(viewMode: .sourceAccurate)
  }

  var result: Result {
    Result(
      imports: collectedImports.sorted { $0.span.start.utf8Offset < $1.span.start.utf8Offset },
      declarations: collectedDeclarations.sorted {
        $0.span.start.utf8Offset < $1.span.start.utf8Offset
      },
      diagnostics: collectedDiagnostics,
      attachedAnnotationOffsets: attachedAnnotationOffsets
    )
  }

  override func visit(_ node: ImportDeclSyntax) -> SyntaxVisitorContinueKind {
    collectedImports.append(
      RawImport(path: node.path.trimmedDescription, span: sourceMapper.span(of: node))
    )
    return .skipChildren
  }

  override func visit(_ node: StructDeclSyntax) -> SyntaxVisitorContinueKind {
    collectNominal(
      name: node.name.text,
      kind: .structure,
      node: Syntax(node),
      modifiers: modifierNames(node.modifiers),
      attributes: attributeNames(node.attributes),
      inheritedTypes: node.inheritanceClause?.inheritedTypes.map { typeBuilder.build($0.type) }
        ?? [],
      genericParameters: node.genericParameterClause?.parameters.map { $0.name.text } ?? []
    )
    pushContext(name: node.name.text, kind: .structure)
    return .visitChildren
  }

  override func visitPost(_ node: StructDeclSyntax) {
    contexts.removeLast()
  }

  override func visit(_ node: EnumDeclSyntax) -> SyntaxVisitorContinueKind {
    collectNominal(
      name: node.name.text,
      kind: .enumeration,
      node: Syntax(node),
      modifiers: modifierNames(node.modifiers),
      attributes: attributeNames(node.attributes),
      inheritedTypes: node.inheritanceClause?.inheritedTypes.map { typeBuilder.build($0.type) }
        ?? [],
      genericParameters: node.genericParameterClause?.parameters.map { $0.name.text } ?? []
    )
    pushContext(name: node.name.text, kind: .enumeration)
    return .visitChildren
  }

  override func visitPost(_ node: EnumDeclSyntax) {
    contexts.removeLast()
  }

  override func visit(_ node: ProtocolDeclSyntax) -> SyntaxVisitorContinueKind {
    collectNominal(
      name: node.name.text,
      kind: .protocol,
      node: Syntax(node),
      modifiers: modifierNames(node.modifiers),
      attributes: attributeNames(node.attributes),
      inheritedTypes: node.inheritanceClause?.inheritedTypes.map { typeBuilder.build($0.type) }
        ?? [],
      genericParameters: node.primaryAssociatedTypeClause?.primaryAssociatedTypes.map {
        $0.name.text
      } ?? []
    )
    pushContext(name: node.name.text, kind: .protocol)
    return .visitChildren
  }

  override func visitPost(_ node: ProtocolDeclSyntax) {
    contexts.removeLast()
  }

  override func visit(_ node: ClassDeclSyntax) -> SyntaxVisitorContinueKind {
    collectNominal(
      name: node.name.text,
      kind: .class,
      node: Syntax(node),
      modifiers: modifierNames(node.modifiers),
      attributes: attributeNames(node.attributes),
      inheritedTypes: node.inheritanceClause?.inheritedTypes.map { typeBuilder.build($0.type) }
        ?? [],
      genericParameters: node.genericParameterClause?.parameters.map { $0.name.text } ?? []
    )
    pushContext(name: node.name.text, kind: .class)
    return .visitChildren
  }

  override func visitPost(_ node: ClassDeclSyntax) {
    contexts.removeLast()
  }

  override func visit(_ node: ExtensionDeclSyntax) -> SyntaxVisitorContinueKind {
    let name = node.extendedType.trimmedDescription
    collectNominal(
      name: name,
      kind: .extension,
      node: Syntax(node),
      modifiers: modifierNames(node.modifiers),
      attributes: attributeNames(node.attributes),
      inheritedTypes: node.inheritanceClause?.inheritedTypes.map { typeBuilder.build($0.type) }
        ?? [],
      genericParameters: []
    )
    pushContext(name: name, kind: .extension)
    return .visitChildren
  }

  override func visitPost(_ node: ExtensionDeclSyntax) {
    contexts.removeLast()
  }

  override func visit(_ node: TypeAliasDeclSyntax) -> SyntaxVisitorContinueKind {
    let qualifiedName = qualify(node.name.text)
    let annotations = annotations(
      declaration: Syntax(node),
      bodyFirstToken: nil,
      declarationKind: .typeAlias,
      hasBody: false
    )
    collectedDeclarations.append(
      RawDeclaration(
        symbolID: stableSymbolID(qualifiedName: qualifiedName, suffix: "typealias"),
        kind: .typeAlias,
        name: node.name.text,
        qualifiedName: qualifiedName,
        parentSymbolID: contexts.last?.symbolID,
        modifiers: modifierNames(node.modifiers),
        attributes: attributeNames(node.attributes),
        nominalSignature: RawNominalSignature(
          inheritedTypes: [typeBuilder.build(node.initializer.value)],
          genericParameters: node.genericParameterClause?.parameters.map { $0.name.text } ?? []
        ),
        annotations: annotations,
        selection: selection(for: annotations),
        eligibilityIssues: eligibilityIssues(
          kind: .typeAlias,
          signature: nil,
          annotations: annotations,
          body: nil
        ),
        span: sourceMapper.span(of: node)
      )
    )
    return .skipChildren
  }

  override func visit(_ node: EnumCaseDeclSyntax) -> SyntaxVisitorContinueKind {
    for element in node.elements {
      let qualifiedName = qualify(element.name.text)
      collectedDeclarations.append(
        RawDeclaration(
          symbolID: stableSymbolID(qualifiedName: qualifiedName, suffix: "case"),
          kind: .enumCase,
          name: element.name.text,
          qualifiedName: qualifiedName,
          parentSymbolID: contexts.last?.symbolID,
          modifiers: modifierNames(node.modifiers),
          attributes: attributeNames(node.attributes),
          span: sourceMapper.span(of: element)
        )
      )
    }
    return .skipChildren
  }

  override func visit(_ node: FunctionDeclSyntax) -> SyntaxVisitorContinueKind {
    let modifiers = modifierNames(node.modifiers)
    let kind = callableKind(hasBody: node.body != nil, modifiers: modifiers)
    let signature = callableSignature(
      node.signature, modifiers: modifiers, genericParameters: node.genericParameterClause)
    let annotations = annotations(
      declaration: Syntax(node),
      bodyFirstToken: node.body?.statements.first?.firstToken(viewMode: .sourceAccurate),
      declarationKind: kind,
      hasBody: node.body != nil
    )
    let qualifiedName = qualify(node.name.text)
    let body = node.body.map(rawBody) ?? RawBody(status: .absent, syntax: nil)

    collectedDeclarations.append(
      RawDeclaration(
        symbolID: stableCallableSymbolID(
          qualifiedName: qualifiedName,
          kind: kind,
          signature: signature
        ),
        kind: kind,
        name: node.name.text,
        qualifiedName: qualifiedName,
        parentSymbolID: contexts.last?.symbolID,
        modifiers: modifiers,
        attributes: attributeNames(node.attributes),
        callableSignature: signature,
        annotations: annotations,
        selection: selection(for: annotations),
        body: body,
        eligibilityIssues: eligibilityIssues(
          kind: kind,
          signature: signature,
          annotations: annotations,
          body: body
        ),
        span: sourceMapper.span(of: node)
      )
    )
    return .skipChildren
  }

  override func visit(_ node: InitializerDeclSyntax) -> SyntaxVisitorContinueKind {
    let modifiers = modifierNames(node.modifiers)
    let returnType = RawTypeReference(
      kind: .named,
      spelling: contexts.last?.qualifiedName ?? "Self",
      name: contexts.last?.qualifiedName ?? "Self"
    )
    let signature = callableSignature(
      parameters: node.signature.parameterClause.parameters,
      effectSpecifiers: node.signature.effectSpecifiers,
      returnType: returnType,
      modifiers: modifiers,
      genericParameters: node.genericParameterClause
    )
    let annotations = annotations(
      declaration: Syntax(node),
      bodyFirstToken: node.body?.statements.first?.firstToken(viewMode: .sourceAccurate),
      declarationKind: .initializer,
      hasBody: node.body != nil
    )
    let qualifiedName = qualify("init")
    let body = node.body.map(rawBody) ?? RawBody(status: .absent, syntax: nil)

    collectedDeclarations.append(
      RawDeclaration(
        symbolID: stableCallableSymbolID(
          qualifiedName: qualifiedName,
          kind: .initializer,
          signature: signature
        ),
        kind: .initializer,
        name: "init",
        qualifiedName: qualifiedName,
        parentSymbolID: contexts.last?.symbolID,
        modifiers: modifiers,
        attributes: attributeNames(node.attributes),
        callableSignature: signature,
        annotations: annotations,
        selection: selection(for: annotations),
        body: body,
        eligibilityIssues: eligibilityIssues(
          kind: .initializer,
          signature: signature,
          annotations: annotations,
          body: body
        ),
        span: sourceMapper.span(of: node)
      )
    )
    return .skipChildren
  }

  override func visit(_ node: VariableDeclSyntax) -> SyntaxVisitorContinueKind {
    let modifiers = modifierNames(node.modifiers)
    let firstKind: RawDeclarationKind =
      node.bindings.first?.accessorBlock == nil ? .storedProperty : .computedProperty
    let annotations = annotations(
      declaration: Syntax(node),
      bodyFirstToken: nil,
      declarationKind: firstKind,
      hasBody: node.bindings.first?.accessorBlock != nil
    )

    for binding in node.bindings {
      guard let identifier = binding.pattern.as(IdentifierPatternSyntax.self)?.identifier.text
      else {
        continue
      }
      let kind: RawDeclarationKind =
        binding.accessorBlock == nil ? .storedProperty : .computedProperty
      let qualifiedName = qualify(identifier)
      let type = binding.typeAnnotation.map { typeBuilder.build($0.type) } ?? typeBuilder.inferred
      let signature =
        kind == .computedProperty
        ? RawCallableSignature(
          parameters: [],
          returnType: type,
          effects: RawCallableEffects(
            isStatic: modifiers.contains("static") || modifiers.contains("class"),
            isMutating: modifiers.contains("mutating"),
            isAsync: false,
            throwsKind: .none,
            thrownType: nil
          )
        )
        : nil
      let body = binding.accessorBlock.map(rawBody) ?? RawBody(status: .absent, syntax: nil)
      let suffix = kind == .computedProperty ? "get" : "property"

      collectedDeclarations.append(
        RawDeclaration(
          symbolID: stableSymbolID(qualifiedName: qualifiedName, suffix: suffix),
          kind: kind,
          name: identifier,
          qualifiedName: qualifiedName,
          parentSymbolID: contexts.last?.symbolID,
          modifiers: modifiers,
          attributes: attributeNames(node.attributes),
          callableSignature: signature,
          annotations: annotations,
          selection: selection(for: annotations),
          body: body,
          eligibilityIssues: eligibilityIssues(
            kind: kind,
            signature: signature,
            annotations: annotations,
            body: body
          ),
          span: sourceMapper.span(of: binding)
        )
      )
    }
    return .skipChildren
  }

  private func collectNominal(
    name: String,
    kind: RawDeclarationKind,
    node: Syntax,
    modifiers: [String],
    attributes: [String],
    inheritedTypes: [RawTypeReference],
    genericParameters: [String]
  ) {
    let qualifiedName = qualify(name)
    let annotations = annotations(
      declaration: node,
      bodyFirstToken: nil,
      declarationKind: kind,
      hasBody: true
    )
    collectedDeclarations.append(
      RawDeclaration(
        symbolID: stableSymbolID(qualifiedName: qualifiedName, suffix: kind.rawValue),
        kind: kind,
        name: name,
        qualifiedName: qualifiedName,
        parentSymbolID: contexts.last?.symbolID,
        modifiers: modifiers,
        attributes: attributes,
        nominalSignature: RawNominalSignature(
          inheritedTypes: inheritedTypes,
          genericParameters: genericParameters
        ),
        annotations: annotations,
        selection: selection(for: annotations),
        eligibilityIssues: eligibilityIssues(
          kind: kind,
          signature: nil,
          annotations: annotations,
          body: nil
        ),
        span: sourceMapper.span(of: node)
      )
    )
  }

  private func pushContext(name: String, kind: RawDeclarationKind) {
    let qualifiedName = qualify(name)
    contexts.append(
      Context(
        name: name,
        qualifiedName: qualifiedName,
        symbolID: stableSymbolID(qualifiedName: qualifiedName, suffix: kind.rawValue),
        kind: kind
      )
    )
  }

  private func callableKind(hasBody: Bool, modifiers: [String]) -> RawDeclarationKind {
    if contexts.last?.kind == .protocol, !hasBody { return .protocolRequirement }
    if contexts.isEmpty { return .freeFunction }
    if modifiers.contains("static") || modifiers.contains("class") { return .staticMethod }
    return .instanceMethod
  }

  private func callableSignature(
    _ signature: FunctionSignatureSyntax,
    modifiers: [String],
    genericParameters: GenericParameterClauseSyntax?
  ) -> RawCallableSignature {
    callableSignature(
      parameters: signature.parameterClause.parameters,
      effectSpecifiers: signature.effectSpecifiers,
      returnType: signature.returnClause.map { typeBuilder.build($0.type) } ?? typeBuilder.void,
      modifiers: modifiers,
      genericParameters: genericParameters
    )
  }

  private func callableSignature(
    parameters: FunctionParameterListSyntax,
    effectSpecifiers: FunctionEffectSpecifiersSyntax?,
    returnType: RawTypeReference,
    modifiers: [String],
    genericParameters: GenericParameterClauseSyntax?
  ) -> RawCallableSignature {
    let throwsClause = effectSpecifiers?.throwsClause
    let thrownType = throwsClause?.type.map(typeBuilder.build)
    let throwsKind: RawThrowsKind =
      throwsClause == nil ? .none : (thrownType == nil ? .untyped : .typed)

    return RawCallableSignature(
      parameters: parameters.map(rawParameter),
      returnType: returnType,
      effects: RawCallableEffects(
        isStatic: modifiers.contains("static") || modifiers.contains("class"),
        isMutating: modifiers.contains("mutating"),
        isAsync: effectSpecifiers?.asyncSpecifier != nil,
        throwsKind: throwsKind,
        thrownType: thrownType
      ),
      genericParameters: genericParameters?.parameters.map { $0.name.text } ?? []
    )
  }

  private func rawParameter(_ parameter: FunctionParameterSyntax) -> RawParameter {
    let firstName = parameter.firstName.text
    let localName = parameter.secondName?.text ?? firstName
    let externalName = firstName == "_" ? nil : firstName
    let type = typeBuilder.build(parameter.type)
    return RawParameter(
      externalName: externalName,
      localName: localName,
      type: type,
      isInOut: parameter.type.trimmedDescription.hasPrefix("inout "),
      isVariadic: parameter.ellipsis != nil,
      hasDefaultValue: parameter.defaultValue != nil,
      span: sourceMapper.span(of: parameter)
    )
  }

  private func rawBody(_ body: some SyntaxProtocol) -> RawBody {
    RawBody(
      status: .syntaxPreserved,
      syntax: syntaxBuilder.build(body),
      unsupportedSyntax: syntaxBuilder.unsupportedSyntax(in: body)
    )
  }

  private func annotations(
    declaration: Syntax,
    bodyFirstToken: TokenSyntax?,
    declarationKind: RawDeclarationKind,
    hasBody: Bool
  ) -> [RawAnnotation] {
    let leadingComments = annotationAttachment.comments(
      preceding: declaration.firstToken(viewMode: .sourceAccurate),
      placement: .declarationLeading
    )
    let bodyComments = annotationAttachment.comments(
      preceding: bodyFirstToken,
      placement: .bodyPrefix
    )

    let leading = annotationAttachment.parse(
      comments: leadingComments,
      placement: .declarationLeading,
      diagnostics: &collectedDiagnostics,
      attachedOffsets: &attachedAnnotationOffsets
    )
    let body = annotationAttachment.parse(
      comments: bodyComments,
      placement: .bodyPrefix,
      diagnostics: &collectedDiagnostics,
      attachedOffsets: &attachedAnnotationOffsets
    )

    if !leading.isEmpty, !body.isEmpty {
      collectedDiagnostics.append(
        CompilerDiagnostic(
          severity: .error,
          code: "annotation.mixed-placement",
          message: "Do not mix declaration-leading and body-prefix annotations on one declaration.",
          span: body.first?.span
        )
      )
      return []
    }

    let annotations = leading.isEmpty ? body : leading
    validateAnnotations(annotations, declarationKind: declarationKind, hasBody: hasBody)
    return annotations
  }

  private func validateAnnotations(
    _ annotations: [RawAnnotation],
    declarationKind: RawDeclarationKind,
    hasBody: Bool
  ) {
    let callableKinds: Set<RawDeclarationKind> = [
      .freeFunction,
      .staticMethod,
      .instanceMethod,
      .initializer,
      .computedProperty,
      .protocolRequirement,
    ]

    if !callableKinds.contains(declarationKind),
      let annotation = annotations.first(where: { $0.kind != .contract })
    {
      collectedDiagnostics.append(
        CompilerDiagnostic(
          severity: .error,
          code: "annotation.unsupported-declaration",
          message: "Only 'contract' may annotate this declaration kind in M1.",
          span: annotation.span
        )
      )
    }

    for singleton in [AnnotationKind.verify, .extern, .pure] {
      let matches = annotations.filter { $0.kind == singleton }
      if matches.count > 1 {
        collectedDiagnostics.append(
          CompilerDiagnostic(
            severity: .error,
            code: "annotation.duplicate-\(singleton.rawValue)",
            message: "Annotation '\(singleton.rawValue)' may appear at most once.",
            span: matches[1].span
          )
        )
      }
    }

    if let annotation = annotations.first(where: { $0.kind == .extern }) {
      if annotation.placement != .declarationLeading {
        collectedDiagnostics.append(
          CompilerDiagnostic(
            severity: .error,
            code: "annotation.extern-placement",
            message: "Annotation 'extern' must be declaration-leading.",
            span: annotation.span
          )
        )
      }
      if declarationKind != .protocolRequirement || hasBody {
        collectedDiagnostics.append(
          CompilerDiagnostic(
            severity: .error,
            code: "annotation.extern-declaration",
            message: "M1 permits 'extern' only on bodyless protocol requirements.",
            span: annotation.span
          )
        )
      }
    }

    if let verify = annotations.first(where: { $0.kind == .verify }),
      annotations.contains(where: { $0.kind == .extern })
    {
      collectedDiagnostics.append(
        CompilerDiagnostic(
          severity: .error,
          code: "annotation.verify-extern-conflict",
          message: "A declaration cannot be both verified and external.",
          span: verify.span
        )
      )
    }

    if let verify = annotations.first(where: { $0.kind == .verify }), !hasBody {
      collectedDiagnostics.append(
        CompilerDiagnostic(
          severity: .error,
          code: "annotation.verify-without-body",
          message: "A verified declaration must have a Swift implementation body.",
          span: verify.span
        )
      )
    }

    let laterMilestoneDirectives: Set<AnnotationKind> = [.invariant, .decreases, .assert]
    for annotation in annotations where laterMilestoneDirectives.contains(annotation.kind) {
      collectedDiagnostics.append(
        CompilerDiagnostic(
          severity: .error,
          code: "annotation.loop-directive-unavailable",
          message: "Loop and statement directives are planned for the M3 Raw IR schema.",
          span: annotation.span
        )
      )
    }
  }

  private func selection(for annotations: [RawAnnotation]) -> RawSelection {
    if annotations.contains(where: { $0.kind == .extern }) { return .external }
    if annotations.contains(where: { $0.kind == .verify }) { return .selected }
    if !annotations.isEmpty { return .contractOnly }
    return .unannotated
  }

  private func eligibilityIssues(
    kind: RawDeclarationKind,
    signature: RawCallableSignature?,
    annotations: [RawAnnotation],
    body: RawBody?
  ) -> [RawEligibilityIssue] {
    guard !annotations.isEmpty else { return [] }
    guard !annotations.contains(where: { $0.kind == .extern }) else { return [] }

    var issues: [RawEligibilityIssue] = []
    let declarationSpan = annotations.first?.span

    if kind == .instanceMethod || kind == .computedProperty {
      issues.append(
        RawEligibilityIssue(
          code: "eligibility.instance-member",
          message: "The v0.1 semantic subset starts with free and static functions.",
          span: declarationSpan
        )
      )
    }
    if kind == .class {
      issues.append(
        RawEligibilityIssue(
          code: "eligibility.class",
          message: "Classes and reference identity are outside the v0.1 verification subset.",
          span: declarationSpan
        )
      )
    }
    if kind == .initializer {
      issues.append(
        RawEligibilityIssue(
          code: "eligibility.initializer",
          message: "Initializer semantics are outside the first verification slice.",
          span: declarationSpan
        )
      )
    }

    if let signature {
      if signature.effects.isAsync {
        issues.append(
          RawEligibilityIssue(
            code: "eligibility.async",
            message: "Async functions are outside the v0.1 verification subset.",
            span: declarationSpan
          )
        )
      }
      if signature.effects.throwsKind != .none {
        issues.append(
          RawEligibilityIssue(
            code: "eligibility.throws",
            message: "Throwing functions are outside the v0.1 verification subset.",
            span: declarationSpan
          )
        )
      }
      if signature.parameters.contains(where: \.isInOut) {
        issues.append(
          RawEligibilityIssue(
            code: "eligibility.inout",
            message: "Inout parameters are outside the v0.1 verification subset.",
            span: declarationSpan
          )
        )
      }

      let typeSpellings =
        signature.parameters.map(\.type.spelling) + [signature.returnType.spelling]
      let unsupportedTypes = ["String", "Character", "UUID", "Dictionary"]
      for unsupportedType in unsupportedTypes
      where typeSpellings.contains(where: { $0.contains(unsupportedType) }) {
        issues.append(
          RawEligibilityIssue(
            code: "eligibility.type.\(unsupportedType.lowercased())",
            message: "Type '\(unsupportedType)' does not yet have verified Swift semantics.",
            span: declarationSpan
          )
        )
      }
      if typeSpellings.contains(where: { $0.contains(":") && $0.contains("[") }) {
        issues.append(
          RawEligibilityIssue(
            code: "eligibility.dictionary",
            message: "Dictionary types are outside the v0.1 verification subset.",
            span: declarationSpan
          )
        )
      }
    }

    if let body {
      issues += body.unsupportedSyntax.map {
        RawEligibilityIssue(
          code: "eligibility.syntax.\($0.kind)", message: $0.reason, span: $0.span)
      }
    }

    let unsupportedSpecMembers = Set(["trim", "toUpperCase", "charCodeAt"])
    for annotation in annotations {
      guard let expression = annotation.expression else { continue }
      for member in specificationMembers(in: expression)
      where unsupportedSpecMembers.contains(member) {
        issues.append(
          RawEligibilityIssue(
            code: "eligibility.spec-member.\(member)",
            message: "Specification member '\(member)' has no Swift semantic mapping yet.",
            span: annotation.span
          )
        )
      }
    }

    var seen: Set<String> = []
    return issues.filter { seen.insert("\($0.code):\($0.span?.start.utf8Offset ?? -1)").inserted }
  }

  private func specificationMembers(in expression: SpecificationExpression) -> [String] {
    let own = expression.kind == .memberAccess ? expression.value.map { [$0] } ?? [] : []
    return own + expression.children.flatMap(specificationMembers)
  }

  private func modifierNames(_ modifiers: DeclModifierListSyntax) -> [String] {
    modifiers.map { $0.name.text }
  }

  private func attributeNames(_ attributes: AttributeListSyntax) -> [String] {
    attributes.map(\.trimmedDescription)
  }

  private func qualify(_ name: String) -> String {
    let prefix = contexts.map(\.name)
    return (prefix + [name]).joined(separator: ".")
  }

  private func stableSymbolID(qualifiedName: String, suffix: String) -> String {
    "\(moduleName ?? "<module>")::\(qualifiedName).\(suffix)"
  }

  private func stableCallableSymbolID(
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
}
