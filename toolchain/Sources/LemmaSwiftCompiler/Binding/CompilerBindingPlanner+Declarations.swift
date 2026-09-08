extension CompilerBindingPlanBuilder {
  mutating func recordDeclaration(_ declaration: RawDeclaration) {
    let context = CompilerBindingContext(
      declarationSymbolID: declaration.symbolID,
      declarationKind: declaration.kind,
      declarationName: declaration.qualifiedName
    )

    recordQuery(
      kind: .cursorInfo,
      reason: .declarationIdentity,
      span: declaration.span,
      writtenName: declaration.qualifiedName,
      context: context
    )

    for attribute in declaration.attributes {
      recordQuery(
        kind: .macroExpansion,
        reason: .macroExpansion,
        span: declaration.span,
        writtenName: attribute,
        context: context
      )
    }

    recordSignatureQueries(for: declaration, context: context)
    recordAnnotationQueries(declaration.annotations, context: context)
    if let value = declaration.enumRawValue {
      recordExpression(value, context: context, resultReason: .expressionResultType)
    }
    for statement in declaration.body.statements ?? [] {
      recordStatement(statement, context: context)
    }
  }

  private mutating func recordSignatureQueries(
    for declaration: RawDeclaration,
    context: CompilerBindingContext
  ) {
    if let signature = declaration.callableSignature {
      for parameter in signature.parameters {
        recordTypeReference(parameter.type, span: parameter.span, context: context)
      }
      recordTypeReference(signature.returnType, span: declaration.span, context: context)
      recordGenericParameters(signature.genericParameters, span: declaration.span, context: context)
    }

    if let signature = declaration.nominalSignature {
      for inherited in signature.inheritedTypes {
        recordTypeReference(
          inherited,
          span: declaration.span,
          context: context,
          reason: .inheritedTypeReference
        )
        recordQuery(
          kind: .conformanceWitness,
          reason: .conformanceRequirement,
          span: declaration.span,
          writtenName: inherited.spelling,
          context: context
        )
      }
      recordGenericParameters(signature.genericParameters, span: declaration.span, context: context)
    }
  }

  private mutating func recordAnnotationQueries(
    _ annotations: [RawAnnotation],
    context: CompilerBindingContext
  ) {
    for annotation in annotations {
      if let expression = annotation.expression {
        recordExpression(
          ParsedExpression.fromSpecification(expression, span: annotation.span),
          context: context,
          resultReason: .expressionResultType
        )
      }
      if let refinement = annotation.typeRefinement {
        recordQuery(
          kind: .references,
          reason: .typeRefinementTarget,
          span: refinement.span,
          writtenName: refinement.target,
          context: context
        )
      }
    }
  }

  mutating func recordTypeReference(
    _ type: RawTypeReference,
    span: SourceSpan,
    context: CompilerBindingContext,
    reason: CompilerBindingQueryReason = .typeReference
  ) {
    if let name = type.name {
      recordQuery(
        kind: .cursorInfo,
        reason: reason,
        span: span,
        writtenName: name,
        context: context
      )
    }
    for child in type.children {
      recordTypeReference(child, span: span, context: context, reason: .typeReference)
    }
  }

  private mutating func recordGenericParameters(
    _ names: [String],
    span: SourceSpan,
    context: CompilerBindingContext
  ) {
    for name in names {
      recordQuery(
        kind: .cursorInfo,
        reason: .genericParameterIdentity,
        span: span,
        writtenName: name,
        context: context
      )
    }
  }
}
