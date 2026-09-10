import Foundation
import SwiftSyntax

private struct Directive {
  let offset: Int
  let kind: String
  let text: String
}

private func directives(in trivia: Trivia, at start: AbsolutePosition) throws -> [Directive] {
  var offset = start.utf8Offset
  var result: [Directive] = []
  for piece in trivia {
    defer { offset += piece.sourceLength.utf8Length }
    guard case .lineComment(let comment) = piece, comment.hasPrefix("//@") else { continue }
    let components = comment.dropFirst(3).split(maxSplits: 1, whereSeparator: \.isWhitespace)
    let kind = components.first.map(String.init) ?? ""
    let text = components.dropFirst().first.map(String.init)?
      .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    guard ["verify", "pure", "requires", "ensures"].contains(kind) else {
      throw TranslationError("unsupported specification directive: //@ \(kind)")
    }
    if ["verify", "pure"].contains(kind), !text.isEmpty {
      throw TranslationError("//@ \(kind) does not accept arguments")
    }
    if ["requires", "ensures"].contains(kind), text.isEmpty {
      throw TranslationError("//@ \(kind) needs an expression")
    }
    result.append(Directive(offset: offset, kind: kind, text: text))
  }
  return result
}

private func validateDeclaration(_ function: FunctionDeclSyntax, selected: Bool) throws {
  guard case .identifier = function.name.tokenKind else {
    throw TranslationError("custom operator functions are unsupported")
  }
  let access = ["private", "fileprivate", "internal", "public", "package"]
  guard function.attributes.isEmpty,
    function.modifiers.allSatisfy({ access.contains($0.name.text) && $0.detail == nil })
  else {
    throw TranslationError("function attributes and non-access modifiers are unsupported")
  }
  guard selected else { return }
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
  let unsupported = UnsupportedSyntax()
  unsupported.walk(parsed)
  if let reason = unsupported.reason { throw TranslationError(reason) }
  var functions: [RawFunction] = []
  var consumed = Set<Int>()
  for item in parsed.statements {
    if let imported = item.item.as(ImportDeclSyntax.self) {
      guard imported.path.trimmedDescription == "Swift", imported.attributes.isEmpty,
        imported.modifiers.isEmpty, imported.importKindSpecifier == nil
      else { throw TranslationError("only plain import Swift is supported") }
      continue
    }
    guard let function = item.item.as(FunctionDeclSyntax.self) else {
      throw TranslationError("only free functions and import Swift are supported at file scope")
    }
    let annotations = try directives(in: function.leadingTrivia, at: function.position)
    let selected = annotations.contains { $0.kind == "verify" }
    try validateDeclaration(function, selected: selected)
    guard annotations.isEmpty || selected else {
      throw TranslationError("specifications require an explicit //@ verify on their function")
    }
    for marker in ["verify", "pure"] where annotations.filter({ $0.kind == marker }).count > 1 {
      throw TranslationError("duplicate //@ \(marker) directive")
    }
    consumed.formUnion(annotations.map(\.offset))
    if selected {
      functions.append(RawFunction(syntax: function,
        contracts: annotations.map { (kind: $0.kind, text: $0.text) }))
    }
  }
  // Inspect every trivia position so misplaced or nested contracts cannot vanish.
  for token in parsed.tokens(viewMode: .sourceAccurate) {
    let annotations = try directives(in: token.leadingTrivia, at: token.position)
      + directives(in: token.trailingTrivia, at: token.endPositionBeforeTrailingTrivia)
    for annotation in annotations {
      guard consumed.contains(annotation.offset) else {
        throw TranslationError("orphan specification: //@ \(annotation.kind) must precede a free function")
      }
      let before = source.utf8.prefix(annotation.offset)
      let line = before.reversed().prefix(while: { $0 != 10 && $0 != 13 })
      guard line.allSatisfy({ $0 == 32 || $0 == 9 }) else {
        throw TranslationError("specifications must appear on their own lines")
      }
    }
  }
  guard !functions.isEmpty else { throw TranslationError("no //@ verify functions found") }
  return RawModule(source: source, functions: functions)
}
