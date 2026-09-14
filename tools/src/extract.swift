import Foundation
import SwiftSyntax

private func validateDeclaration(_ function: FunctionDeclSyntax, selected: Bool) throws {
  guard selected else { return }
  guard case .identifier = function.name.tokenKind else {
    throw TranslationError("custom operator functions are unsupported")
  }
  let access = ["private", "fileprivate", "internal", "public", "package", "static"]
  guard function.attributes.isEmpty,
    function.modifiers.allSatisfy({ access.contains($0.name.text) && $0.detail == nil })
  else {
    throw TranslationError("function attributes and non-access modifiers are unsupported")
  }
  try validateFunctionOwner(function)
  guard function.body != nil, function.signature.effectSpecifiers == nil,
    function.genericWhereClause == nil
  else {
    throw TranslationError("verified functions need a body and cannot have effects or where requirements")
  }
  for parameter in function.genericParameterClause?.parameters ?? [] {
    guard parameter.attributes.isEmpty, parameter.specifier == nil, parameter.inheritedType == nil else {
      throw TranslationError("only unconstrained, non-pack generic parameters are supported")
    }
  }
  for parameter in function.signature.parameterClause.parameters {
    guard parameter.attributes.isEmpty, parameter.modifiers.isEmpty,
      parameter.ellipsis == nil, parameter.defaultValue == nil,
      !parameter.type.is(AttributedTypeSyntax.self)
    else {
      throw TranslationError("parameter attributes, ownership, inout, variadics, and defaults are unsupported")
    }
  }
}

private final class UnsupportedSyntax: SyntaxVisitor {
  var reason: String?
  init() { super.init(viewMode: .sourceAccurate) }
  override func visit(_ node: IfConfigDeclSyntax) -> SyntaxVisitorContinueKind {
    reason = "conditional compilation is unsupported"
    return .skipChildren
  }
  override func visit(_ node: MacroExpansionExprSyntax) -> SyntaxVisitorContinueKind {
    reason = "macro expansion is unsupported"
    return .skipChildren
  }
  override func visit(_ node: MacroExpansionDeclSyntax) -> SyntaxVisitorContinueKind {
    reason = "macro expansion is unsupported"
    return .skipChildren
  }
}

func extractModule(source: String) throws -> RawModule {
  let parsed = try parseSwiftSyntax(source)
  var functions: [RawFunction] = []
  let attachment = try SourceAnnotations(source: source, tree: parsed)
  let declarations = FunctionSyntaxCollector()
  declarations.walk(parsed)
  for function in declarations.functions {
    let annotations = attachment.declaration(function)
    let selected = annotations.contains { $0.kind == "verify" }
    try validateDeclaration(function, selected: selected)
    if selected {
      let unsupported = UnsupportedSyntax()
      unsupported.walk(function)
      if let reason = unsupported.reason { throw TranslationError(reason) }
      functions.append(RawFunction(syntax: function,
        contracts: annotations.map { (kind: $0.kind, text: $0.text) }))
    }
  }
  let selectedOffsets = Set(functions.map { $0.syntax.positionAfterSkippingLeadingTrivia.utf8Offset })
  for (offset, annotations) in attachment.declarations {
    if annotations.contains(where: { $0.kind == "verify" }), !selectedOffsets.contains(offset) {
      throw TranslationError("Selected declaration is not yet supported; only functions can be verified")
    }
  }
  return RawModule(source: source, functions: functions)
}

private func validateFunctionOwner(_ function: FunctionDeclSyntax) throws {
  var parent = function.parent
  while let node = parent {
    if node.is(ClassDeclSyntax.self) || node.is(ActorDeclSyntax.self) || node.is(ProtocolDeclSyntax.self)
      || node.is(FunctionDeclSyntax.self) || node.is(IfConfigDeclSyntax.self) {
      throw TranslationError("Selected callable has an unsupported owner or conditional declaration")
    }
    if let type = node.as(StructDeclSyntax.self), type.genericParameterClause != nil {
      throw TranslationError("Generic nominal owners are unsupported")
    }
    if let type = node.as(EnumDeclSyntax.self), type.genericParameterClause != nil {
      throw TranslationError("Generic nominal owners are unsupported")
    }
    if let type = node.as(ExtensionDeclSyntax.self), type.genericWhereClause != nil {
      throw TranslationError("Constrained extensions are unsupported")
    }
    parent = node.parent
  }
}

// This is a source owner spelling for placing compiler-checked helpers, not type lookup.
func sourceOwner(_ function: FunctionDeclSyntax) -> String? {
  var parts: [String] = []
  var parent = function.parent
  while let node = parent {
    if let type = node.as(StructDeclSyntax.self) { parts.insert(type.name.text, at: 0) }
    if let type = node.as(EnumDeclSyntax.self) { parts.insert(type.name.text, at: 0) }
    if let extended = node.as(ExtensionDeclSyntax.self) {
      parts.insert(extended.extendedType.trimmedDescription, at: 0)
    }
    parent = node.parent
  }
  return parts.isEmpty ? nil : parts.joined(separator: ".")
}

final class FunctionSyntaxCollector: SyntaxVisitor {
  var functions: [FunctionDeclSyntax] = []
  init() { super.init(viewMode: .sourceAccurate) }
  override func visit(_ node: FunctionDeclSyntax) -> SyntaxVisitorContinueKind {
    functions.append(node)
    return .visitChildren
  }
}

final class LocalSyntaxCollector: SyntaxVisitor {
  var identifiers: [TokenSyntax] = []
  init(function: FunctionDeclSyntax, includeBody: Bool = true) {
    super.init(viewMode: .sourceAccurate)
    identifiers = function.signature.parameterClause.parameters.map { $0.secondName ?? $0.firstName }
    if includeBody, let body = function.body { walk(body) }
  }
  override func visit(_ node: IdentifierPatternSyntax) -> SyntaxVisitorContinueKind {
    identifiers.append(node.identifier)
    return .visitChildren
  }
  override func visit(_ node: FunctionDeclSyntax) -> SyntaxVisitorContinueKind { .skipChildren }
}
