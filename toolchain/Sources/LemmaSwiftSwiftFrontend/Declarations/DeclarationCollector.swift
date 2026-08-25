// Walks one parsed Swift file and hands every declaration to DeclarationScanner.
// swift-syntax forbids `override` in an extension, so all 20 visit hooks have to live in this one
// file; what each of them builds lives in the scanner's siblings in this folder.

import LemmaSwiftCompiler
import SwiftSyntax

final class DeclarationCollector: SyntaxVisitor {
  private let scanner: DeclarationScanner

  init(moduleName: String?, sourceMapper: SourceMapper, foldErrors: FoldErrorIndex) {
    scanner = DeclarationScanner(
      moduleName: moduleName, sourceMapper: sourceMapper, foldErrors: foldErrors)
    super.init(viewMode: .sourceAccurate)
  }

  var result: CollectedDeclarations { scanner.result }

  override func visit(_ node: ImportDeclSyntax) -> SyntaxVisitorContinueKind {
    scanner.collectImport(node)
    return .skipChildren
  }

  // MARK: - Type declarations
  //
  // These six declaration-group hooks return `.visitChildren` because they can contain nested
  // declarations. The conditional-compilation hook below also visits children, but only to retain
  // every branch as conservative namespace evidence. Each group names its own kind and generic
  // parameters here; everything shared comes from DeclGroupSyntax.

  override func visit(_ node: StructDeclSyntax) -> SyntaxVisitorContinueKind {
    scanner.enterNominal(
      node,
      name: node.name.text,
      kind: .structure,
      genericParameters: node.genericParameterClause?.parameters.map { $0.name.text } ?? []
    )
    return .visitChildren
  }

  override func visitPost(_ node: StructDeclSyntax) {
    scanner.exitNominal()
  }

  override func visit(_ node: EnumDeclSyntax) -> SyntaxVisitorContinueKind {
    scanner.enterNominal(
      node,
      name: node.name.text,
      kind: .enumeration,
      genericParameters: node.genericParameterClause?.parameters.map { $0.name.text } ?? []
    )
    return .visitChildren
  }

  override func visitPost(_ node: EnumDeclSyntax) {
    scanner.exitNominal()
  }

  override func visit(_ node: ProtocolDeclSyntax) -> SyntaxVisitorContinueKind {
    scanner.enterNominal(
      node,
      name: node.name.text,
      kind: .protocol,
      genericParameters: node.verificationGenericParameterNames
    )
    return .visitChildren
  }

  override func visitPost(_ node: ProtocolDeclSyntax) {
    scanner.exitNominal()
  }

  override func visit(_ node: ClassDeclSyntax) -> SyntaxVisitorContinueKind {
    scanner.enterNominal(
      node,
      name: node.name.text,
      kind: .class,
      genericParameters: node.genericParameterClause?.parameters.map { $0.name.text } ?? []
    )
    return .visitChildren
  }

  override func visitPost(_ node: ClassDeclSyntax) {
    scanner.exitNominal()
  }

  override func visit(_ node: ActorDeclSyntax) -> SyntaxVisitorContinueKind {
    scanner.enterNominal(
      node,
      name: node.name.text,
      kind: .actor,
      genericParameters: node.genericParameterClause?.parameters.map { $0.name.text } ?? []
    )
    return .visitChildren
  }

  override func visitPost(_ node: ActorDeclSyntax) {
    scanner.exitNominal()
  }

  override func visit(_ node: ExtensionDeclSyntax) -> SyntaxVisitorContinueKind {
    scanner.enterNominal(
      node,
      name: node.extendedType.trimmedDescription,
      kind: .extension,
      genericParameters: []
    )
    return .visitChildren
  }

  override func visitPost(_ node: ExtensionDeclSyntax) {
    scanner.exitNominal()
  }

  override func visit(_ node: IfConfigDeclSyntax) -> SyntaxVisitorContinueKind {
    scanner.enterConditionalCompilation()
    return .visitChildren
  }

  override func visitPost(_ node: IfConfigDeclSyntax) {
    scanner.exitConditionalCompilation()
  }

  override func visit(_ node: TypeAliasDeclSyntax) -> SyntaxVisitorContinueKind {
    scanner.collectTypeAlias(node)
    return .skipChildren
  }

  override func visit(_ node: EnumCaseDeclSyntax) -> SyntaxVisitorContinueKind {
    scanner.collectEnumCases(node)
    return .skipChildren
  }

  // MARK: - Function and property declarations

  override func visit(_ node: FunctionDeclSyntax) -> SyntaxVisitorContinueKind {
    scanner.collectFunction(node)
    return .skipChildren
  }

  override func visit(_ node: InitializerDeclSyntax) -> SyntaxVisitorContinueKind {
    scanner.collectInitializer(node)
    return .skipChildren
  }

  override func visit(_ node: VariableDeclSyntax) -> SyntaxVisitorContinueKind {
    scanner.collectVariable(node)
    return .skipChildren
  }
}
