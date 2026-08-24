// Reads an initializer body as syntax and records the one shape the resolver can admit for
// structural construction: a plain sequence of `self.<member> = <source>` assignments. This is
// the only stage that sees the body as swift-syntax — the preserved Raw body is a token tree
// the verified-body grammar cannot re-parse (it has no member-target assignment) — so the
// syntactic facts are extracted here and judged later, against fields and parameters the
// resolver owns.

import LemmaSwiftCompiler
import SwiftSyntax

enum InitializerBodyShapeReader {
  /// The recorded shape, or one marked non-plain when the declaration could never be memberwise:
  /// failable, throwing, asynchronous, or generic initializers are disqualified outright, since
  /// each produces or means something the synthesized memberwise initializer cannot.
  static func shape(of node: InitializerDeclSyntax) -> RawInitializerBodyShape {
    guard node.optionalMark == nil,
      node.signature.effectSpecifiers == nil,
      node.genericParameterClause == nil,
      let body = node.body
    else {
      return RawInitializerBodyShape(selfAssignments: [], isPlainAssignmentSequence: false)
    }
    return shape(of: body.statements)
  }

  private static func shape(of statements: CodeBlockItemListSyntax) -> RawInitializerBodyShape {
    var assignments: [RawSelfAssignment] = []
    for statement in statements {
      guard case .expr(let expression) = statement.item,
        let assignment = selfAssignment(in: expression)
      else {
        return RawInitializerBodyShape(selfAssignments: [], isPlainAssignmentSequence: false)
      }
      assignments.append(assignment)
    }
    return RawInitializerBodyShape(selfAssignments: assignments, isPlainAssignmentSequence: true)
  }

  /// Matches `self.<member> = <source>` whether the parser left the expression as a flat
  /// three-element sequence or an already-folded infix operator.
  private static func selfAssignment(in expression: ExprSyntax) -> RawSelfAssignment? {
    if let sequence = expression.as(SequenceExprSyntax.self) {
      let elements = Array(sequence.elements)
      guard elements.count == 3, elements[1].is(AssignmentExprSyntax.self) else { return nil }
      return selfAssignment(target: elements[0], value: elements[2])
    }
    if let infix = expression.as(InfixOperatorExprSyntax.self),
      infix.operator.is(AssignmentExprSyntax.self)
    {
      return selfAssignment(target: infix.leftOperand, value: infix.rightOperand)
    }
    return nil
  }

  private static func selfAssignment(target: ExprSyntax, value: ExprSyntax) -> RawSelfAssignment? {
    guard let member = target.as(MemberAccessExprSyntax.self),
      let base = member.base?.as(DeclReferenceExprSyntax.self),
      base.baseName.text == "self",
      member.declName.argumentNames == nil,
      let source = value.as(DeclReferenceExprSyntax.self),
      source.argumentNames == nil
    else { return nil }
    return RawSelfAssignment(
      member: member.declName.baseName.text,
      source: source.baseName.text
    )
  }
}
