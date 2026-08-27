// Extracts functions and initializers — the declarations that carry a callable signature and a
// body, and therefore the only ones that can be selected for verification.
// Both funnel into one appender so the two paths cannot drift apart in what they record.

import LemmaSwiftCompiler
import SwiftSyntax

extension DeclarationScanner {

  func collectFunction(_ node: FunctionDeclSyntax) {
    let modifiers = modifierNames(node.modifiers)
    let kind = callableKind(hasBody: node.body != nil, modifiers: modifiers)
    let signature = signatureBuilder.build(
      node.signature, modifiers: modifiers, genericParameters: node.genericParameterClause)
    let annotations = annotations(
      declaration: Syntax(node),
      bodyFirstToken: node.body?.statements.first?.firstToken(viewMode: .sourceAccurate),
      declarationKind: kind,
      hasBody: node.body != nil
    )
    collectCallable(
      CallableDeclarationParts(
        name: node.name.text,
        kind: kind,
        modifiers: modifiers,
        attributes: attributeNames(node.attributes),
        signature: signature,
        annotations: annotations,
        body: rawBody(of: node.body, excluding: annotations),
        initializerBodyShape: nil,
        additionalEligibilityIssues: genericConstraintIssues(
          parameters: node.genericParameterClause,
          whereClause: node.genericWhereClause,
          span: sourceMapper.span(of: node)
        ),
        span: sourceMapper.span(of: node)
      )
    )
  }

  /// An initializer has no return clause to read, so its return type is the enclosing type —
  /// `"Self"` when there is no enclosing type, which cannot happen in valid Swift but keeps the
  /// signature total.
  func collectInitializer(_ node: InitializerDeclSyntax) {
    let modifiers = modifierNames(node.modifiers)
    let signature = signatureBuilder.build(
      parameters: node.signature.parameterClause.parameters,
      effectSpecifiers: node.signature.effectSpecifiers,
      returnType: enclosingTypeReference(),
      modifiers: modifiers,
      genericParameters: node.genericParameterClause
    )
    let annotations = annotations(
      declaration: Syntax(node),
      bodyFirstToken: node.body?.statements.first?.firstToken(viewMode: .sourceAccurate),
      declarationKind: .initializer,
      hasBody: node.body != nil
    )
    collectCallable(
      CallableDeclarationParts(
        name: "init",
        kind: .initializer,
        modifiers: modifiers,
        attributes: attributeNames(node.attributes),
        signature: signature,
        annotations: annotations,
        body: rawBody(of: node.body, excluding: annotations),
        initializerBodyShape: InitializerBodyShapeReader.shape(of: node),
        additionalEligibilityIssues: genericConstraintIssues(
          parameters: node.genericParameterClause,
          whereClause: node.genericWhereClause,
          span: sourceMapper.span(of: node)
        ),
        span: sourceMapper.span(of: node)
      )
    )
  }

  /// An initializer's result is the type that encloses it. At file scope there is no enclosing
  /// type, and "Self" is the only honest spelling available at this stage.
  private func enclosingTypeReference() -> RawTypeReference {
    let spelling = contexts.last?.qualifiedName ?? "Self"
    return RawTypeReference(kind: .named, spelling: spelling, name: spelling)
  }

  /// A missing body is recorded as `.absent` rather than as an empty one, so a protocol
  /// requirement is distinguishable from a function whose body happens to be empty.
  private func rawBody(
    of body: CodeBlockSyntax?,
    excluding annotations: [RawAnnotation]
  ) -> RawBody {
    preservedBody(
      of: body,
      excludingAnnotationOffsets: Set(annotations.map { $0.span.start.utf8Offset })
    )
  }

  private func collectCallable(_ parts: CallableDeclarationParts) {
    let qualifiedName = qualify(parts.name)
    collectedDeclarations.append(
      RawDeclaration(
        symbolID: stableCallableSymbolID(
          qualifiedName: qualifiedName,
          kind: parts.kind,
          signature: parts.signature
        ),
        kind: parts.kind,
        name: parts.name,
        qualifiedName: qualifiedName,
        parentSymbolID: contexts.last?.symbolID,
        modifiers: parts.modifiers,
        attributes: parts.attributes,
        callableSignature: parts.signature,
        annotations: parts.annotations,
        selection: selection(for: parts.annotations),
        body: parts.body,
        initializerBodyShape: parts.initializerBodyShape,
        eligibilityIssues:
          EligibilityRules.issues(
            kind: parts.kind,
            signature: parts.signature,
            annotations: parts.annotations,
            body: parts.body
          ) + parts.additionalEligibilityIssues
          + conditionalCompilationIssues(span: parts.span),
        span: parts.span
      )
    )
  }

  /// Constraints affect overload availability and executable operations on a type parameter.
  /// Until the semantic IR carries them, accepting one would silently verify a different generic
  /// signature. Unconstrained parameters remain useful for parametric sequence transformations.
  private func genericConstraintIssues(
    parameters: GenericParameterClauseSyntax?,
    whereClause: GenericWhereClauseSyntax?,
    span: SourceSpan
  ) -> [RawEligibilityIssue] {
    let hasInlineConstraint =
      parameters?.parameters.contains {
        $0.inheritedType != nil || $0.specifier != nil
      } ?? false
    guard hasInlineConstraint || whereClause != nil else { return [] }
    return [
      RawEligibilityIssue(
        code: "eligibility.generic-constraints",
        message:
          "Generic constraints and parameter packs are outside the current verification subset; "
          + "use unconstrained type parameters.",
        span: span
      )
    ]
  }
}

/// What a function or an initializer contributes to its Raw declaration. A function reads all of
/// it off its own syntax; an initializer synthesises the name "init" and the enclosing type as
/// its result, which is the only reason the two collectors differ at all.
private struct CallableDeclarationParts {
  let name: String
  let kind: RawDeclarationKind
  let modifiers: [String]
  let attributes: [String]
  let signature: RawCallableSignature
  let annotations: [RawAnnotation]
  let body: RawBody
  let initializerBodyShape: RawInitializerBodyShape?
  let additionalEligibilityIssues: [RawEligibilityIssue]
  let span: SourceSpan
}
