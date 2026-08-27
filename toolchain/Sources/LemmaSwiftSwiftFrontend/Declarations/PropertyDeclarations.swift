// Extracts stored and computed properties.
// One `var` declaration can introduce several bindings but carries a single annotation comment,
// so the annotations are read once here and shared by every binding the declaration produces.

import LemmaSwiftCompiler
import SwiftSyntax

extension DeclarationScanner {

  /// The annotations are read once, from the first binding, and shared by every binding in the
  /// declaration. Reading them per binding would report each annotation diagnostic again for
  /// every name in `var a = 1, b = 2`.
  func collectVariable(_ node: VariableDeclSyntax) {
    let modifiers = modifierNames(node.modifiers)
    let firstKind: RawDeclarationKind =
      node.bindings.first?.accessorBlock == nil ? .storedProperty : .computedProperty
    let annotations = annotations(
      declaration: Syntax(node),
      bodyFirstToken: bodyFirstToken(in: node.bindings.first?.accessorBlock),
      declarationKind: firstKind,
      hasBody: node.bindings.first?.accessorBlock != nil
    )

    for binding in node.bindings {
      collectBinding(binding, of: node, modifiers: modifiers, annotations: annotations)
    }
  }

  /// Every identifier introduced by a pattern receives its own Raw name. Tuple destructuring is
  /// not a verified field shape, but its names still block lexical capture of outer callables.
  private func collectBinding(
    _ binding: PatternBindingSyntax,
    of node: VariableDeclSyntax,
    modifiers: [String],
    annotations: [RawAnnotation]
  ) {
    let identifiers = patternBindingNames(in: binding.pattern)
    guard !identifiers.isEmpty else { return }

    let property = propertyBinding(
      from: binding,
      modifiers: modifiers,
      excluding: annotations
    )
    for identifier in identifiers {
      let qualifiedName = qualify(identifier)
      collectedDeclarations.append(
        RawDeclaration(
          symbolID: stableSymbolID(qualifiedName: qualifiedName, suffix: property.symbolIDSuffix),
          kind: property.kind,
          name: identifier,
          qualifiedName: qualifiedName,
          parentSymbolID: contexts.last?.symbolID,
          modifiers: modifiers,
          attributes: attributeNames(node.attributes),
          callableSignature: property.signature,
          annotations: annotations,
          selection: selection(for: annotations),
          body: property.body,
          eligibilityIssues: property.eligibilityIssues(annotations: annotations)
            + conditionalCompilationIssues(span: sourceMapper.span(of: binding)),
          span: sourceMapper.span(of: binding)
        )
      )
    }
  }

  /// An accessor block is what makes a property computed. A computed property is given a getter
  /// signature so later stages can treat it as a callable; a stored one has no signature and no
  /// body at all. The symbol ID suffixes differ so the two can never collide.
  private func propertyBinding(
    from binding: PatternBindingSyntax,
    modifiers: [String],
    excluding annotations: [RawAnnotation]
  ) -> PropertyBinding {
    let type = binding.typeAnnotation.map { typeBuilder.build($0.type) } ?? typeBuilder.inferred
    guard let accessorBlock = binding.accessorBlock else {
      // A stored property's type is what a struct's fields are made of, so it is recorded even
      // though a stored property has no body. Without an annotation the type is `<inferred>`,
      // which later stages refuse — there is no type checker here to infer it from the value.
      return PropertyBinding(
        kind: .storedProperty,
        symbolIDSuffix: "property",
        signature: signatureBuilder.propertySignature(type: type, modifiers: modifiers),
        body: RawBody(status: .absent, syntax: nil)
      )
    }
    return PropertyBinding(
      kind: .computedProperty,
      symbolIDSuffix: "get",
      signature: signatureBuilder.propertySignature(type: type, modifiers: modifiers),
      body: preservedBody(
        of: accessorBlock,
        excludingAnnotationOffsets: Set(annotations.map { $0.span.start.utf8Offset })
      )
    )
  }

  /// A shorthand getter's first accessor token is its first statement token. For an explicit
  /// accessor list it is `get`, so comments at the uninterrupted start of either property body
  /// still have one declaration-level attachment point.
  private func bodyFirstToken(in block: AccessorBlockSyntax?) -> TokenSyntax? {
    guard let block else { return nil }
    switch block.accessors {
    case .getter(let statements):
      return statements.first?.firstToken(viewMode: .sourceAccurate)
    case .accessors(let accessors):
      return accessors.first?.firstToken(viewMode: .sourceAccurate)
    }
  }
}

/// The parts of a property that depend on whether it is stored or computed.
private struct PropertyBinding {
  let kind: RawDeclarationKind
  let symbolIDSuffix: String
  let signature: RawCallableSignature?
  let body: RawBody

  func eligibilityIssues(annotations: [RawAnnotation]) -> [RawEligibilityIssue] {
    EligibilityRules.issues(
      kind: kind, signature: signature, annotations: annotations, body: body)
  }
}
