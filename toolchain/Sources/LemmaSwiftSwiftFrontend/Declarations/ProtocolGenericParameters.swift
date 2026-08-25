// Protocol-associated names contribute implicit generic scope to every requirement, whether
// Swift spells them in the primary-associated list or as ordinary member declarations.

import SwiftSyntax

extension ProtocolDeclSyntax {
  var verificationGenericParameterNames: [String] {
    let primary = primaryAssociatedTypeClause?.primaryAssociatedTypes.map { $0.name.text } ?? []
    let collector = AssociatedTypeNameCollector(viewMode: .sourceAccurate)
    collector.walk(memberBlock)
    var seen: Set<String> = []
    return (primary + collector.names).filter { seen.insert($0).inserted }
  }
}

private final class AssociatedTypeNameCollector: SyntaxVisitor {
  var names: [String] = []

  override func visit(_ node: AssociatedTypeDeclSyntax) -> SyntaxVisitorContinueKind {
    names.append(node.name.text)
    return .skipChildren
  }
}
