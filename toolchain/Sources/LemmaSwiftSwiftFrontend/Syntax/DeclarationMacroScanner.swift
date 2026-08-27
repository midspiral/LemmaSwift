// Records the syntax-only uncertainty that Swift macro expansion leaves in a module's declaration
// namespace. SwiftParser does not load plugins or classify attributes by macro role, so any
// attribute must conservatively count as a possible attached peer, member, extension, accessor,
// or body macro. A freestanding declaration macro is unambiguously declaration-producing syntax.

import SwiftSyntax

enum DeclarationMacroScanner {
  static func hasPotentialDeclarationMacros(in tree: SourceFileSyntax) -> Bool {
    let scanner = PotentialDeclarationMacroVisitor()
    scanner.walk(tree)
    return scanner.foundPotentialDeclarationMacro
  }
}

private final class PotentialDeclarationMacroVisitor: SyntaxVisitor {
  private(set) var foundPotentialDeclarationMacro = false

  init() {
    super.init(viewMode: .sourceAccurate)
  }

  override func visit(_ node: AttributeSyntax) -> SyntaxVisitorContinueKind {
    foundPotentialDeclarationMacro = true
    return .skipChildren
  }

  override func visit(_ node: MacroExpansionDeclSyntax) -> SyntaxVisitorContinueKind {
    foundPotentialDeclarationMacro = true
    return .skipChildren
  }

  /// The parser cannot know a freestanding macro's role without loading its plugin, so it may
  /// represent declaration-producing `#name()` as an expression when it occupies a whole source
  /// or code-block item. Nested expression macros cannot add siblings and are handled separately
  /// by body eligibility.
  override func visit(_ node: MacroExpansionExprSyntax) -> SyntaxVisitorContinueKind {
    if Syntax(node).parent?.is(CodeBlockItemSyntax.self) == true {
      foundPotentialDeclarationMacro = true
    }
    return .skipChildren
  }
}
