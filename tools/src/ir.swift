import SwiftSyntax

indirect enum VerificationType: Equatable {
  case int, natural, bool, sequence(VerificationType), parameter(String)
  case uint8, text, character, optional(VerificationType), set(VerificationType)
  case dictionary(key: VerificationType, value: VerificationType), nominal(String)
}

struct VerificationConstructor {
  let id: String
  let name: String
  let fields: [VerificationParameter]
}

struct VerificationDatatype {
  let id: String
  let name: String
  let constructors: [VerificationConstructor]
}

enum VerificationIntegerModel: String { case mathematical, swiftChecked }

enum QuantifierKind: String, CaseIterable {
  case forall, exists
}

struct RawFunction {
  let syntax: FunctionDeclSyntax
  let contracts: [(kind: String, text: String)]
}

struct RawModule {
  let source: String
  let functions: [RawFunction]
}

struct VerificationParameter {
  let id: String
  let type: VerificationType
}

enum CollectionOperationKind { case contains, allSatisfy, firstIndex, map, filter, reduce }

// Callbacks are read-only inline expressions, not first-class Swift values.
// Captures retain their declaration identities until the backend snapshots them.
struct VerificationCallback {
  let parameters: [VerificationParameter]
  let captures: [VerificationParameter]
  let body: VerificationExpression
}

struct VerificationCollectionOperation {
  let kind: CollectionOperationKind
  let input: VerificationExpression
  let callback: VerificationCallback
  let initial: VerificationExpression?

  init(kind: CollectionOperationKind, input: VerificationExpression,
    callback: VerificationCallback, initial: VerificationExpression? = nil) {
    self.kind = kind
    self.input = input
    self.callback = callback
    self.initial = initial
  }
}

// Evaluate input once. The payload binding exists only in the present branch.
// Body is an expression or a statement list; both use the same optional split.
struct VerificationOptionalMatch<Body> {
  let input: VerificationExpression
  let binding: VerificationParameter?
  let present: Body
  let absent: Body
}

// Enum statements and specification expressions use the same exhaustive match
// shape. Each binding is scoped to its constructor arm; nil ignores that slot.
struct VerificationMatch<Body> {
  let input: VerificationExpression
  let cases: [VerificationMatchCase<Body>]
}

struct VerificationMatchCase<Body> {
  let constructorID: String
  let bindings: [VerificationParameter?]
  let body: Body
}

struct VerificationFunction {
  let id: String
  let sourceName: String
  let generics: [String]
  let parameters: [VerificationParameter]
  let resultType: VerificationType
  let requires: [VerificationExpression]
  let ensures: [VerificationExpression]
  let body: [VerificationStatement]
  var isPure = false
  var decreases: [VerificationExpression] = []
  var refinements: [String: VerificationType] = [:]
  var names: [String: String] = [:]
}

indirect enum VerificationExpression {
  case variable(String, VerificationType)
  case integer(String)
  case typedInteger(String, VerificationType)
  case text(String)
  case boolean(Bool)
  case unary(String, VerificationExpression, VerificationType)
  case binary(String, VerificationExpression, VerificationExpression, VerificationType)
  case call(String, [VerificationExpression], VerificationType)
  case count(VerificationExpression)
  case index(VerificationExpression, VerificationExpression, VerificationType)
  case array([VerificationExpression], VerificationType)
  case conditional(VerificationExpression, VerificationExpression, VerificationExpression, VerificationType)
  case optionalMatch(VerificationOptionalMatch<VerificationExpression>)
  case matched(VerificationMatch<VerificationExpression>, VerificationType)
  case quantified(QuantifierKind, [VerificationParameter], VerificationExpression)
  case slice(VerificationExpression, VerificationExpression?, VerificationExpression?, VerificationType)
  // Arguments stay in source evaluation order. fieldOrder maps each datatype
  // field to its argument position for supported reordered memberwise inits.
  case construct(String, [VerificationExpression], VerificationType, fieldOrder: [Int]? = nil)
  case project(VerificationExpression, String, VerificationType)
  case builtin(String, [VerificationExpression], VerificationType)
  case collectionOperation(VerificationCollectionOperation)

  var type: VerificationType {
    switch self {
    case .variable(_, let type), .unary(_, _, let type), .binary(_, _, _, let type),
      .call(_, _, let type), .index(_, _, let type), .array(_, let type),
      .conditional(_, _, _, let type), .slice(_, _, _, let type), .typedInteger(_, let type),
      .construct(_, _, let type, _), .project(_, _, let type), .builtin(_, _, let type),
      .matched(_, let type): type
    case .integer, .count: .int
    case .optionalMatch(let match): match.present.type
    case .boolean, .quantified: .bool
    case .collectionOperation(let operation):
      switch operation.kind {
      case .contains, .allSatisfy: .bool
      case .firstIndex: .optional(.int)
      case .map: .sequence(operation.callback.body.type)
      case .filter: operation.input.type
      case .reduce: operation.callback.body.type
      }
    case .text: .text
    }
  }
}

indirect enum VerificationStatement {
  case bind(String, VerificationType, VerificationExpression)
  case assign(String, VerificationExpression)
  case update(String, VerificationExpression, VerificationExpression)
  case remove(String, VerificationExpression)
  case branch(VerificationExpression, [VerificationStatement], [VerificationStatement])
  case matched(VerificationMatch<[VerificationStatement]>)
  case optionalMatch(VerificationOptionalMatch<[VerificationStatement]>)
  case returned(VerificationExpression)
  case append(String, VerificationExpression)
  case refinedBind(String, VerificationType, VerificationExpression)
  case loop(VerificationExpression, invariants: [VerificationExpression],
    decreases: [VerificationExpression], body: [VerificationStatement])
  case asserted(VerificationExpression)
  case assumed(VerificationExpression)
  case broken, continued
  case forRange(String, lower: VerificationExpression, upper: VerificationExpression,
    inclusive: Bool, invariants: [VerificationExpression], body: [VerificationStatement])
  case forSequence(String, type: VerificationType, sequence: VerificationExpression,
    invariants: [VerificationExpression], body: [VerificationStatement])
  case setInsert(String, VerificationExpression)
  case setRemove(String, VerificationExpression)
  case dictionaryUpdate(String, VerificationExpression, VerificationExpression)
  case dictionaryRemove(String, VerificationExpression)
}

struct TranslationError: Error, CustomStringConvertible {
  let description: String
  init(_ description: String) { self.description = description }
}
