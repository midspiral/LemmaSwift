// The leaves of the lower stage: total one-to-one maps from resolved types and typed
// operators onto their verification-IR counterparts. Every switch here is exhaustive with
// no `default`, so a new semantic case fails the build instead of lowering to the wrong thing.

extension VerificationLowerer {
  func lower(_ type: SemanticType) -> VerificationType {
    switch type {
    case .void: .void
    case .boolean: .boolean
    case .boundedInteger(let bits, let signed): .boundedInteger(bits: bits, signed: signed)
    case .genericParameter(let name): .genericParameter(name)
    case .optional(let wrapped): .optional(lower(wrapped))
    case .sequence(let element): .sequence(lower(element))
    // A symbol ID is not a name anything can spell — `Core::Point.structure` — so the module's
    // own declaration is what supplies the qualified name a backend can print.
    case .string: .string
    case .character: .character
    case .dictionary(let key, let value): .dictionary(key: lower(key), value: lower(value))
    case .set(let element): .set(element: lower(element))
    case .nominal(let symbolID): .named(nominalNames[symbolID] ?? symbolID)
    }
  }

  func lower(_ rawValue: TypedRawValue) -> VerificationRawValue {
    switch rawValue {
    case .integer(let value): .integer(value)
    case .text(let value): .text(value)
    }
  }

  func lower(_ operation: TypedUnaryOperator) -> VerificationUnaryOperator {
    switch operation {
    case .logicalNot: .logicalNot
    case .negate: .negate
    }
  }

  func lower(_ operation: TypedBinaryOperator) -> VerificationBinaryOperator {
    switch operation {
    case .add: .add
    case .subtract: .subtract
    case .multiply: .multiply
    case .divide: .divide
    case .remainder: .remainder
    case .bitwiseAnd: .bitwiseAnd
    case .shiftLeft: .shiftLeft
    case .lessThan: .lessThan
    case .lessThanOrEqual: .lessThanOrEqual
    case .greaterThan: .greaterThan
    case .greaterThanOrEqual: .greaterThanOrEqual
    case .equal: .equal
    case .notEqual: .notEqual
    case .logicalAnd: .logicalAnd
    case .logicalOr: .logicalOr
    case .implies: .implies
    case .equivalent: .equivalent
    }
  }
}
