import Foundation
import SwiftSyntax

enum ProfileTimer {
  static let enabled = ProcessInfo.processInfo.environment["LEMMASWIFT_PROFILE"] == "1"

  static func measure<T>(_ label: String, _ body: () throws -> T) rethrows -> T {
    guard enabled else { return try body() }
    let start = DispatchTime.now().uptimeNanoseconds
    defer {
      let elapsedMs = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000.0
      let line = String(format: "[profile] %-34s %8.1f ms\n", (label as NSString).utf8String!, elapsedMs)
      FileHandle.standardError.write(Data(line.utf8))
    }
    return try body()
  }
}

enum FixedIntKind: String, CaseIterable, Equatable {
  case uint16, uint32, uint64, int32, int64, uint

  var swiftName: String {
    switch self {
    case .uint16: "UInt16"
    case .uint32: "UInt32"
    case .uint64: "UInt64"
    case .int32: "Int32"
    case .int64: "Int64"
    case .uint: "UInt"
    }
  }

  var dafnyTypeName: String { "Swift" + swiftName }
  var asHelperName: String { "AsSwift" + swiftName }

  var minLiteral: String {
    switch self {
    case .uint16, .uint32, .uint64, .uint: "0"
    case .int32: "-2147483648"
    case .int64: "-9223372036854775808"
    }
  }

  var maxLiteral: String {
    switch self {
    case .uint16: "65535"
    case .uint32: "4294967295"
    case .uint64, .uint: "18446744073709551615"
    case .int32: "2147483647"
    case .int64: "9223372036854775807"
    }
  }

  var modulusLiteral: String {
    switch self {
    case .uint16: "65536"
    case .uint32, .int32: "4294967296"
    case .uint64, .int64, .uint: "18446744073709551616"
    }
  }

  var isSigned: Bool { self == .int32 || self == .int64 }

  var bitWidth: Int {
    switch self {
    case .uint16: 16
    case .uint32, .int32: 32
    case .uint64, .int64, .uint: 64
    }
  }
}

enum OpaqueCapability: String, Equatable {
  case opaque
  case equatable
  case hashable

  init?(annotationText: String) {
    switch annotationText {
    case "opaque": self = .opaque
    case "opaque(equatable)": self = .equatable
    case "opaque(hashable)": self = .hashable
    default: return nil
    }
  }

  var supportsEquatable: Bool { self == .equatable || self == .hashable }
  var supportsHashable: Bool { self == .hashable }
}

struct VerificationOpaqueType: Equatable {
  let id: String
  let name: String
  let capability: OpaqueCapability
}

indirect enum VerificationType: Equatable {
  case int, natural, bool, void, sequence(VerificationType), arraySlice(VerificationType), parameter(String)
  case uint8, fixedInt(FixedIntKind), data, uuid, text, textIndex, character, optional(VerificationType), set(VerificationType)
  case dictionary(key: VerificationType, value: VerificationType), nominal(String, [VerificationType] = [])
  case opaque(String, OpaqueCapability)
  case anyError
  case result(success: VerificationType, failure: VerificationType)
  case range(VerificationType), closedRange(VerificationType)
  case tuple([VerificationType])

  var isSequenceOrSlice: Bool {
    switch self {
    case .sequence, .arraySlice: true
    default: false
    }
  }

  var isIntegerLike: Bool {
    switch self {
    case .int, .uint8, .fixedInt: true
    default: false
    }
  }

  var children: [VerificationType] {
    switch self {
    case .sequence(let e), .arraySlice(let e), .optional(let e), .set(let e),
      .range(let e), .closedRange(let e): [e]
    case .dictionary(let k, let v): [k, v]
    case .result(let s, let f): [s, f]
    case .tuple(let es), .nominal(_, let es): es
    case .int, .natural, .bool, .void, .uint8, .fixedInt, .data, .uuid,
      .text, .textIndex, .character, .parameter, .opaque, .anyError: []
    }
  }

  var fixedBounds: (min: String, max: String, mod: String, isSigned: Bool, bitWidth: Int, asHelper: String)? {
    switch self {
    case .uint8: ("0", "255", "256", false, 8, "AsUInt8")
    case .fixedInt(let k): (k.minLiteral, k.maxLiteral, k.modulusLiteral, k.isSigned, k.bitWidth, k.asHelperName)
    default: nil
    }
  }

  func substituting(_ map: [String: VerificationType]) -> VerificationType {
    guard !map.isEmpty else { return self }
    switch self {
    case .parameter(let name): return map[name] ?? self
    case .sequence(let e): return .sequence(e.substituting(map))
    case .arraySlice(let e): return .arraySlice(e.substituting(map))
    case .optional(let e): return .optional(e.substituting(map))
    case .set(let e): return .set(e.substituting(map))
    case .dictionary(let k, let v): return .dictionary(key: k.substituting(map), value: v.substituting(map))
    case .nominal(let id, let args): return .nominal(id, args.map { $0.substituting(map) })
    case .result(let s, let f): return .result(success: s.substituting(map), failure: f.substituting(map))
    case .range(let e): return .range(e.substituting(map))
    case .closedRange(let e): return .closedRange(e.substituting(map))
    case .tuple(let elems): return .tuple(elems.map { $0.substituting(map) })
    default: return self
    }
  }
}

struct VerificationConstructor {
  let id: String
  let name: String
  let fields: [VerificationParameter]
}

struct VerificationDatatype {
  let id: String
  let name: String
  var generics: [String] = []
  var equatableGenerics: Set<String> = []
  let constructors: [VerificationConstructor]
}

enum BuiltinOp: String, Equatable, Hashable {
  // Core / control / meta
  case voidUnit = "void.unit"
  case specOld = "spec.old"
  case errorErase = "error.erase"
  case tupleMake = "tuple.make"

  // Optional
  case optionalNone = "optional.none"
  case optionalSome = "optional.some"
  case optionalIsSome = "optional.isSome"
  case optionalValue = "optional.value"

  // Result
  case resultSuccess = "result.success"
  case resultFailure = "result.failure"

  // Integers & fixed-width integers
  case uint8Convert = "uint8.convert"
  case intConvert = "int.convert"
  case intIsMultiple = "int.isMultiple"
  case intBigEndian = "int.bigEndian"
  case intRandomInRange = "int.randomInRange"
  case intRandomInClosedRange = "int.randomInClosedRange"
  case fixedConvert = "fixed.convert"
  case fixedBitPattern = "fixed.bitPattern"
  case fixedTruncatingIfNeeded = "fixed.truncatingIfNeeded"
  case fixedExactly = "fixed.exactly"
  case fixedAddOverflow = "fixed.addOverflow"
  case fixedSubOverflow = "fixed.subOverflow"
  case fixedAdvanced = "fixed.advanced"

  // Ranges
  case rangeMake = "range.make"
  case closedRangeMake = "closedRange.make"
  case rangeLowerBound = "range.lowerBound"
  case rangeUpperBound = "range.upperBound"
  case rangeContains = "range.contains"
  case closedRangeContains = "closedRange.contains"
  case rangeIsEmpty = "range.isEmpty"

  // Foundation.Data
  case dataEmpty = "data.empty"
  case dataZeroFilled = "data.zeroFilled"
  case dataFromBytes = "data.fromBytes"
  case dataBytes = "data.bytes"
  case dataCount = "data.count"
  case dataIsEmpty = "data.isEmpty"
  case dataStartIndex = "data.startIndex"
  case dataEndIndex = "data.endIndex"
  case dataIndex = "data.index"
  case dataSlice = "data.slice"
  case dataSliceTo = "data.sliceTo"
  case dataSliceFrom = "data.sliceFrom"
  case dataConcat = "data.concat"
  case dataConcatSeq = "data.concatSeq"
  case dataAppendByte = "data.appendByte"
  case dataInsertByte = "data.insertByte"
  case dataAppendData = "data.appendData"
  case dataRemoveFirst = "data.removeFirst"
  case dataRemoveFirstN = "data.removeFirstN"
  case dataFirstByte = "data.firstByte"
  case dataPrefix = "data.prefix"
  case dataDropFirst = "data.dropFirst"
  case dataStartsWith = "data.startsWith"
  case dataEqual = "data.equal"
  case dataShiftOptionalIndex = "data.shiftOptionalIndex"
  case dataUnknownStartIndex = "data.unknownStartIndex"

  // Collections, Arrays & Sequences
  case collectionIsEmpty = "collection.isEmpty"
  case collectionCount = "collection.count"
  case arrayConcat = "array.concat"
  case arrayRepeating = "array.repeating"
  case arrayFromSlice = "array.fromSlice"
  case arrayInsertAt = "array.insertAt"
  case arrayRemoveAt = "array.removeAt"
  case arrayFirst = "array.first"
  case arrayLast = "array.last"
  case arrayStartIndex = "array.startIndex"
  case arrayContains = "array.contains"
  case arrayDropFirst = "array.dropFirst"
  case arrayPrefix = "array.prefix"
  case arraySuffix = "array.suffix"
  case seqReversed = "seq.reversed"
  case seqPerm = "seq.perm"

  // Sets
  case setLiteral = "set.literal"
  case setFromSeq = "set.fromSeq"
  case setContains = "set.contains"
  case setUnion = "set.union"
  case setIntersection = "set.intersection"
  case setSubtracting = "set.subtracting"
  case setIsSubset = "set.isSubset"
  case setIsSuperset = "set.isSuperset"
  case setIsStrictSubset = "set.isStrictSubset"
  case setIsStrictSuperset = "set.isStrictSuperset"
  case setIsDisjoint = "set.isDisjoint"

  // Dictionaries
  case dictionaryDistinctLiteral = "dictionary.distinctLiteral"
  case dictionaryLiteral = "dictionary.literal"
  case dictionaryLookup = "dictionary.lookup"
  case dictionaryUpdateKey = "dictionary.updateKey"
  case dictionaryRemoveKey = "dictionary.removeKey"
  case dictionaryKeys = "dictionary.keys"
  case dictionaryContains = "dictionary.contains"

  // Characters & Text
  case charLiteral = "char.literal"
  case textCount = "text.count"
  case textIsEmpty = "text.isEmpty"
  case textConcat = "text.concat"
  case textAppendChar = "text.appendChar"
  case textFromChar = "text.fromChar"
  case textDropFirst = "text.dropFirst"
  case textDropLast = "text.dropLast"
  case textPrefix = "text.prefix"
  case textChars = "text.chars"
  case textUppercased = "text.uppercased"
  case textLowercased = "text.lowercased"
  case textFirst = "text.first"
  case textStartIndex = "text.startIndex"
  case textEndIndex = "text.endIndex"
  case textIndexOffset = "text.indexOffset"
  case textIndexEqual = "text.indexEqual"
  case textSlicePrefix = "text.slicePrefix"
  case textSliceSuffix = "text.sliceSuffix"
  case textSliceRange = "text.sliceRange"
  case textCharAtIndex = "text.charAtIndex"
  case textEqual = "text.equal"
  case textLess = "text.less"
  case textGreater = "text.greater"
  case textLessOrEqual = "text.lessOrEqual"
  case textGreaterOrEqual = "text.greaterOrEqual"
  case textSequenceContains = "text.sequenceContains"
  case textHasPrefix = "text.hasPrefix"
  case textHasSuffix = "text.hasSuffix"
  case textParseInt = "text.parseInt"
  case textParseIntRadix = "text.parseIntRadix"
}

enum CollectionClosureOp: String {
  case map, compactMap, filter, allSatisfy, containsWhere, firstWhere, firstIndexWhere, lastIndexWhere
}

enum VerificationIntegerModel: String { case mathematical, swiftChecked }

enum QuantifierKind: String, CaseIterable {
  case forall, exists
}

struct RawFunction {
  let syntax: FunctionDeclSyntax
  let contracts: [(kind: String, text: String)]
}

struct RawComputedProperty {
  let decl: VariableDeclSyntax
  let binding: PatternBindingSyntax
  let name: TokenSyntax
  let getter: CodeBlockItemListSyntax
  let getterBlock: CodeBlockSyntax?
  let contracts: [(kind: String, text: String)]
}

struct RawInitializer {
  let syntax: InitializerDeclSyntax
  let contracts: [(kind: String, text: String)]
}

struct RawOpaqueType {
  let syntax: DeclSyntax
  let typeName: String
  let capability: OpaqueCapability
}

struct RawUnselectedContract {
  let kind: String
  let name: String
  let syntax: DeclSyntax
  let contracts: [(kind: String, text: String)]
}

struct RawModule {
  let source: String
  let functions: [RawFunction]
  var computedProperties: [RawComputedProperty] = []
  var initializers: [RawInitializer] = []
  var opaqueTypes: [RawOpaqueType] = []
  var unselectedContracts: [RawUnselectedContract] = []
  var parsedTree: SourceFileSyntax? = nil
}

struct VerificationParameter {
  let id: String
  let type: VerificationType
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
  var isOpaque = false
  var isExtern = false
  var assumeFinal = false
  var isNever = false
  var isMutating = false
  var receiverID: String? = nil
  var errorType: VerificationType? = nil
  var equatableGenerics: Set<String> = []
  var decreases: [VerificationExpression] = []
  var refinements: [String: VerificationType] = [:]
  var names: [String: String] = [:]

  var dafnyResultType: VerificationType {
    if let errorType { return .result(success: resultType, failure: errorType) }
    return resultType
  }
}

enum VerificationPathStep {
  case field(String, VerificationType)
  case index(VerificationExpression, VerificationType)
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
  case letIn(VerificationParameter, VerificationExpression, VerificationExpression)
  case optionalMatch(VerificationOptionalMatch<VerificationExpression>)
  case matched(VerificationMatch<VerificationExpression>, VerificationType)
  case quantified(QuantifierKind, [VerificationParameter], VerificationExpression)
  case slice(VerificationExpression, VerificationExpression?, VerificationExpression?, VerificationType)
  // Arguments stay in source evaluation order. fieldOrder maps each datatype
  // field to its argument position for supported reordered memberwise inits.
  case construct(String, [VerificationExpression], VerificationType, fieldOrder: [Int]? = nil)
  case project(VerificationExpression, String, VerificationType)
  case collectionClosure(CollectionClosureOp, sequence: VerificationExpression,
    parameter: VerificationParameter, body: VerificationExpression, type: VerificationType)
  case dictionaryMerge(lhs: VerificationExpression, rhs: VerificationExpression,
    leftParam: VerificationParameter, rightParam: VerificationParameter,
    body: VerificationExpression, type: VerificationType)
  case zipMap(lhs: VerificationExpression, rhs: VerificationExpression,
    leftParam: VerificationParameter, rightParam: VerificationParameter,
    body: VerificationExpression, type: VerificationType)
  case tryPropagate(VerificationExpression, successType: VerificationType, errorType: VerificationType)
  case tryOptional(VerificationExpression, resultType: VerificationType, flatten: Bool)
  case builtin(BuiltinOp, [VerificationExpression], VerificationType)

  var type: VerificationType {
    switch self {
    case .variable(_, let type), .unary(_, _, let type), .binary(_, _, _, let type),
      .call(_, _, let type), .index(_, _, let type), .array(_, let type),
      .conditional(_, _, _, let type), .slice(_, _, _, let type), .typedInteger(_, let type),
      .construct(_, _, let type, _), .project(_, _, let type), .builtin(_, _, let type),
      .matched(_, let type), .collectionClosure(_, _, _, _, let type),
      .dictionaryMerge(_, _, _, _, _, let type), .zipMap(_, _, _, _, _, let type),
      .tryPropagate(_, let type, _),
      .tryOptional(_, let type, _): type
    case .integer, .count: .int
    case .letIn(_, _, let body): body.type
    case .optionalMatch(let match): match.present.type
    case .boolean, .quantified: .bool
    case .text: .text
    }
  }

  /// True only for total, deterministic, non-throwing atomic values whose evaluation
  /// cannot trap, throw, or observe/cause ordering effects relative to sibling operands.
  var isPureAtomic: Bool {
    switch self {
    case .variable, .integer, .typedInteger, .boolean, .text: true
    default: false
    }
  }

  /// Visits every direct child expression alongside any parameters bound in that child's scope.
  func forEachChild(_ body: (VerificationExpression, [VerificationParameter]) throws -> Void) rethrows {
    switch self {
    case .variable, .integer, .typedInteger, .text, .boolean:
      break
    case .unary(_, let op, _), .count(let op), .project(let op, _, _),
      .tryPropagate(let op, _, _), .tryOptional(let op, _, _):
      try body(op, [])
    case .binary(_, let lhs, let rhs, _), .index(let lhs, let rhs, _):
      try body(lhs, []); try body(rhs, [])
    case .call(_, let args, _), .array(let args, _), .construct(_, let args, _, _), .builtin(_, let args, _):
      for arg in args { try body(arg, []) }
    case .conditional(let c, let y, let n, _):
      try body(c, []); try body(y, []); try body(n, [])
    case .letIn(let param, let value, let inner):
      try body(value, []); try body(inner, [param])
    case .optionalMatch(let m):
      try body(m.input, [])
      try body(m.present, m.binding.map { [$0] } ?? [])
      try body(m.absent, [])
    case .matched(let m, _):
      try body(m.input, [])
      for arm in m.cases { try body(arm.body, arm.bindings.compactMap { $0 }) }
    case .quantified(_, let params, let inner):
      try body(inner, params)
    case .slice(let seq, let lo, let hi, _):
      try body(seq, [])
      if let lo { try body(lo, []) }
      if let hi { try body(hi, []) }
    case .collectionClosure(_, let seq, let param, let inner, _):
      try body(seq, []); try body(inner, [param])
    case .dictionaryMerge(let lhs, let rhs, let p1, let p2, let inner, _),
      .zipMap(let lhs, let rhs, let p1, let p2, let inner, _):
      try body(lhs, []); try body(rhs, []); try body(inner, [p1, p2])
    }
  }
}

indirect enum VerificationStatement {
  case declare(String, VerificationType)
  case bind(String, VerificationType, VerificationExpression)
  case assign(String, VerificationExpression)
  case pathUpdate(String, [VerificationPathStep], VerificationExpression)
  case mutatingCall(targetID: String, path: [VerificationPathStep], calleeID: String,
    arguments: [VerificationExpression], bindResult: VerificationParameter?)
  case update(String, VerificationExpression, VerificationExpression)
  case insert(String, VerificationExpression, VerificationExpression)
  case remove(String, VerificationExpression)
  case branch(VerificationExpression, [VerificationStatement], [VerificationStatement])
  case matched(VerificationMatch<[VerificationStatement]>)
  case optionalMatch(VerificationOptionalMatch<[VerificationStatement]>)
  case returned(VerificationExpression?)
  case append(String, VerificationExpression)
  case refinedBind(String, VerificationType, VerificationExpression)
  case loop(VerificationExpression, invariants: [VerificationExpression],
    decreases: [VerificationExpression], body: [VerificationStatement])
  case asserted(VerificationExpression)
  case runtimeAssert(VerificationExpression)
  case assumed(VerificationExpression)
  case ghostBind(String, VerificationType, VerificationExpression)
  case ghostAssign(String, VerificationExpression)
  case broken, continued
  case forRange(String, indexID: String? = nil, lower: VerificationExpression, upper: VerificationExpression,
    inclusive: Bool, invariants: [VerificationExpression], body: [VerificationStatement])
  case forSequence(String, indexID: String? = nil, type: VerificationType, sequence: VerificationExpression,
    invariants: [VerificationExpression], body: [VerificationStatement])
  case setInsert(String, VerificationExpression)
  case setRemove(String, VerificationExpression)
  case dictionaryUpdate(String, VerificationExpression, VerificationExpression)
  case dictionaryRemove(String, VerificationExpression)
  case thrown(VerificationExpression)
  case doCatch(body: [VerificationStatement], errorParam: VerificationParameter, catchBody: [VerificationStatement])
  case labeledBlock(label: String, body: [VerificationStatement])
  case breakLabel(String)
  case discard(VerificationExpression)

  /// Visits every direct type, expression, bound local ID (in declaration order),
  /// and child statement block of this statement.
  func forEachDirectPart(
    onType: (VerificationType) -> Void = { _ in },
    onExpression: (VerificationExpression) -> Void = { _ in },
    onBinding: (String) -> Void = { _ in },
    onBlock: ([VerificationStatement]) -> Void = { _ in }
  ) {
    func visitSteps(_ steps: [VerificationPathStep]) {
      for step in steps {
        switch step {
        case .field(_, let type): onType(type)
        case .index(let idx, let type): onExpression(idx); onType(type)
        }
      }
    }
    switch self {
    case .declare(let id, let type):
      onBinding(id); onType(type)
    case .bind(let id, let type, let expr), .refinedBind(let id, let type, let expr),
      .ghostBind(let id, let type, let expr):
      onBinding(id); onType(type); onExpression(expr)
    case .assign(_, let expr), .ghostAssign(_, let expr), .discard(let expr),
      .asserted(let expr), .assumed(let expr), .runtimeAssert(let expr), .thrown(let expr),
      .remove(_, let expr), .append(_, let expr), .setInsert(_, let expr),
      .setRemove(_, let expr), .dictionaryRemove(_, let expr):
      onExpression(expr)
    case .update(_, let a, let b), .insert(_, let a, let b), .dictionaryUpdate(_, let a, let b):
      onExpression(a); onExpression(b)
    case .returned(let expr):
      if let expr { onExpression(expr) }
    case .pathUpdate(_, let steps, let expr):
      visitSteps(steps); onExpression(expr)
    case .mutatingCall(_, let steps, _, let args, let bind):
      visitSteps(steps)
      for arg in args { onExpression(arg) }
      if let bind { onBinding(bind.id); onType(bind.type) }
    case .branch(let cond, let yes, let no):
      onExpression(cond); onBlock(yes); onBlock(no)
    case .matched(let match):
      onExpression(match.input)
      for arm in match.cases {
        for binding in arm.bindings.compactMap({ $0 }) { onBinding(binding.id); onType(binding.type) }
        onBlock(arm.body)
      }
    case .optionalMatch(let match):
      onExpression(match.input)
      if let binding = match.binding { onBinding(binding.id); onType(binding.type) }
      onBlock(match.present); onBlock(match.absent)
    case .loop(let cond, let invs, let decs, let body):
      onExpression(cond)
      for inv in invs { onExpression(inv) }
      for dec in decs { onExpression(dec) }
      onBlock(body)
    case .forRange(let id, _, let lo, let hi, _, let invs, let body):
      onBinding(id); onExpression(lo); onExpression(hi)
      for inv in invs { onExpression(inv) }
      onBlock(body)
    case .forSequence(let id, _, let type, let seq, let invs, let body):
      onBinding(id); onType(type); onExpression(seq)
      for inv in invs { onExpression(inv) }
      onBlock(body)
    case .doCatch(let body, let err, let catchBody):
      onBlock(body); onBinding(err.id); onType(err.type); onBlock(catchBody)
    case .labeledBlock(_, let body):
      onBlock(body)
    case .breakLabel, .broken, .continued:
      break
    }
  }
}

struct SourceSpan: Equatable {
  let file: String
  let line: Int
  let column: Int
}

struct TranslationError: Error, CustomStringConvertible {
  let message: String
  let span: SourceSpan?

  init(_ message: String, span: SourceSpan? = nil) {
    self.message = message
    self.span = span
  }

  var description: String {
    if let span { return "\(span.file):\(span.line):\(span.column): \(message)" }
    return message
  }
}

func sourceSpan(of node: some SyntaxProtocol, file: String) -> SourceSpan {
  let location = SourceLocationConverter(fileName: file, tree: node.root)
    .location(for: node.positionAfterSkippingLeadingTrivia)
  return SourceSpan(file: file, line: location.line, column: location.column)
}

func sourceSpan(at offset: Int, in tree: SourceFileSyntax, file: String) -> SourceSpan {
  let location = SourceLocationConverter(fileName: file, tree: tree)
    .location(for: AbsolutePosition(utf8Offset: max(0, offset)))
  return SourceSpan(file: file, line: location.line, column: location.column)
}

func locating<T>(_ node: some SyntaxProtocol, file: String, _ body: () throws -> T) throws -> T {
  do { return try body() }
  catch let error as TranslationError where error.span == nil {
    throw TranslationError(error.message, span: sourceSpan(of: node, file: file))
  }
}
