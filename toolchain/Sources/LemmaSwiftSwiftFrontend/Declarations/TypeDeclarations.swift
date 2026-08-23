// Extracts the declarations that introduce a name rather than a body: types, extensions, type
// aliases and enum cases. Entering a nominal declaration also pushes the naming context that
// every nested declaration is qualified against, which is why enter/exit live here.

import LemmaSwiftCompiler
import SwiftSyntax

extension DeclarationScanner {

  /// Records the type, then pushes it so the declarations inside it qualify against it.
  /// The order is load-bearing: `collectNominal` runs first so that the type's own qualified
  /// name and symbol ID do not contain the type twice.
  func enterNominal(
    _ node: some DeclGroupSyntax,
    name: String,
    kind: RawDeclarationKind,
    genericParameters: [String]
  ) {
    collectNominal(node, name: name, kind: kind, genericParameters: genericParameters)
    pushContext(name: name, kind: kind)
  }

  func exitNominal() {
    contexts.removeLast()
  }

  /// The `"typealias"` suffix is a literal and is deliberately not `RawDeclarationKind.typeAlias`
  /// (`"typeAlias"`): the symbol ID it produces is output, and changing its case would rename
  /// every type alias in every proof artefact.
  func collectTypeAlias(_ node: TypeAliasDeclSyntax) {
    let annotations = annotations(
      declaration: Syntax(node),
      bodyFirstToken: nil,
      declarationKind: .typeAlias,
      hasBody: false
    )
    collectNominalDeclaration(
      NominalDeclarationParts(
        name: node.name.text,
        kind: .typeAlias,
        symbolIDSuffix: "typealias",
        modifiers: modifierNames(node.modifiers),
        attributes: attributeNames(node.attributes),
        // The aliased type is recorded as an inherited type so the resolver has one place to
        // look for "what does this name stand for".
        signature: RawNominalSignature(
          inheritedTypes: [typeBuilder.build(node.initializer.value)],
          genericParameters: node.genericParameterClause?.parameters.map { $0.name.text } ?? []
        ),
        annotations: annotations,
        span: sourceMapper.span(of: node)
      )
    )
  }

  /// One `case a, b, c` declaration yields one RawDeclaration per element, each spanning only
  /// its own element so diagnostics point at the right name.
  func collectEnumCases(_ node: EnumCaseDeclSyntax) {
    for element in node.elements {
      let qualifiedName = qualify(element.name.text)
      var eligibilityIssues: [RawEligibilityIssue] = []
      if element.parameterClause != nil {
        eligibilityIssues.append(
          RawEligibilityIssue(
            code: "eligibility.enum.associated-values",
            message: "Enum associated values are outside the current verification subset.",
            span: sourceMapper.span(of: element)
          )
        )
      }
      if element.rawValue != nil {
        eligibilityIssues.append(
          RawEligibilityIssue(
            code: "eligibility.enum.raw-value",
            message: "Enum raw values are outside the current verification subset.",
            span: sourceMapper.span(of: element)
          )
        )
      }
      collectedDeclarations.append(
        RawDeclaration(
          symbolID: stableSymbolID(qualifiedName: qualifiedName, suffix: "case"),
          kind: .enumCase,
          name: element.name.text,
          qualifiedName: qualifiedName,
          parentSymbolID: contexts.last?.symbolID,
          modifiers: modifierNames(node.modifiers),
          attributes: attributeNames(node.attributes),
          eligibilityIssues: eligibilityIssues,
          span: sourceMapper.span(of: element)
        )
      )
    }
  }

  private func collectNominal(
    _ node: some DeclGroupSyntax,
    name: String,
    kind: RawDeclarationKind,
    genericParameters: [String]
  ) {
    let annotations = annotations(
      declaration: Syntax(node),
      bodyFirstToken: nil,
      declarationKind: kind,
      hasBody: true
    )
    collectNominalDeclaration(
      NominalDeclarationParts(
        name: name,
        kind: kind,
        symbolIDSuffix: kind.rawValue,
        modifiers: modifierNames(node.modifiers),
        attributes: attributeNames(node.attributes),
        signature: RawNominalSignature(
          inheritedTypes: inheritedTypeReferences(of: node),
          genericParameters: genericParameters
        ),
        annotations: annotations,
        span: sourceMapper.span(of: node)
      )
    )
  }

  private func inheritedTypeReferences(of node: some DeclGroupSyntax) -> [RawTypeReference] {
    node.inheritanceClause?.inheritedTypes.map { typeBuilder.build($0.type) } ?? []
  }

  /// Must be called before the declaration's own context is pushed: `qualify` and
  /// `parentSymbolID` both read the enclosing scope from `contexts`.
  private func collectNominalDeclaration(_ parts: NominalDeclarationParts) {
    let qualifiedName = qualify(parts.name)
    collectedDeclarations.append(
      RawDeclaration(
        symbolID: stableSymbolID(qualifiedName: qualifiedName, suffix: parts.symbolIDSuffix),
        kind: parts.kind,
        name: parts.name,
        qualifiedName: qualifiedName,
        parentSymbolID: contexts.last?.symbolID,
        modifiers: parts.modifiers,
        attributes: parts.attributes,
        nominalSignature: parts.signature,
        annotations: parts.annotations,
        selection: selection(for: parts.annotations),
        eligibilityIssues: EligibilityRules.issues(
          kind: parts.kind,
          signature: nil,
          annotations: parts.annotations,
          body: nil
        ),
        span: parts.span
      )
    )
  }
}

/// What a type, extension or type alias contributes to its Raw declaration. `symbolIDSuffix` is
/// carried explicitly because a type alias is keyed on the spelling "typealias" rather than on
/// its declaration kind's raw value, and that spelling is part of the stable symbol ID.
private struct NominalDeclarationParts {
  let name: String
  let kind: RawDeclarationKind
  let symbolIDSuffix: String
  let modifiers: [String]
  let attributes: [String]
  let signature: RawNominalSignature
  let annotations: [RawAnnotation]
  let span: SourceSpan
}
