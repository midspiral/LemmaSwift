// Expression-tree traversal for verification reachability. Swift-source identities are later
// taken from SourceKit; these spellings remain useful only for the proof-comment language.

extension VerificationReferenceCollector {
  static func collectExpression(
    _ expression: ParsedExpression,
    into references: inout VerificationReferences
  ) {
    switch expression {
    case .sequence(let elements, _):
      for element in elements { collectExpression(element, into: &references) }
    case .unary(_, let operand, _):
      collectExpression(operand, into: &references)
    case .binary(_, let left, let right, _), .subscriptAccess(let left, let right, _):
      collectExpression(left, into: &references)
      collectExpression(right, into: &references)
    case .member(let base, _, _):
      if let name = dottedName(of: base) { references.typeNames.insert(name) }
      collectExpression(base, into: &references)
    case .call(let callee, let arguments, _):
      if let name = dottedName(of: callee) {
        references.callableNames.insert(name)
        if case .member(let base, _, _) = callee, let typeName = dottedName(of: base) {
          references.potentialEnumConstructors.insert(
            PotentialEnumConstructorReference(callableName: name, typeName: typeName))
        }
      } else {
        collectExpression(callee, into: &references)
      }
      for argument in arguments { collectExpression(argument.value, into: &references) }
    case .interpolation(let segments, _):
      for case .expression(let expression) in segments {
        collectExpression(expression, into: &references)
      }
    case .closure(_, let body, _), .quantifier(_, _, _, let body, _):
      collectExpression(body, into: &references)
    case .conditional(let condition, let thenValue, let elseValue, _):
      collectExpression(condition, into: &references)
      collectExpression(thenValue, into: &references)
      collectExpression(elseValue, into: &references)
    case .dictionaryLiteral(let entries, _):
      for entry in entries {
        collectExpression(entry.key, into: &references)
        collectExpression(entry.value, into: &references)
      }
    case .boolean, .integer, .nilLiteral, .identifier, .result, .unsupported, .string,
      .implicitMember:
      break
    }
  }

  private static func dottedName(of expression: ParsedExpression) -> String? {
    switch expression {
    case .identifier(let name, _): name
    case .member(let base, let member, _): dottedName(of: base).map { "\($0).\(member)" }
    default: nil
    }
  }
}
