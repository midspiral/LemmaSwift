// The Dafny definitions a generated module leans on: optional and sequence support, exact
// truncating division/remainder, and — in swiftChecked modules — range predicates and operators
// carrying Swift's trapping semantics as preconditions. Only demanded pieces are emitted.

/// Which prelude pieces one module turned out to need. Collected while rendering, so the
/// prelude can be written before the functions without rendering anything twice.
struct DafnyPreludeRequirements {
  private(set) var integerTypes: Set<DafnyIntegerType> = []
  private(set) var checkedOperators: Set<DafnyCheckedOperator> = []
  /// Integer `/` and `%` in Swift truncate toward zero, unlike Dafny's Euclidean operators.
  private(set) var needsTruncatingDivision = false
  private(set) var needsTruncatingRemainder = false
  /// Swift's optionals have no Dafny equivalent, so one is defined when a program uses them.
  private(set) var needsOptional = false
  /// Swift traps on an out-of-range index, so indexing goes through a checked helper.
  private(set) var needsSequenceIndex = false
  /// A Swift array's count is an `Int`, so extending it carries a bounded-length obligation.
  private(set) var needsSequenceAppend = false

  mutating func requireOptional() { needsOptional = true }
  mutating func requireTruncatingDivision() { needsTruncatingDivision = true }
  mutating func requireTruncatingRemainder() { needsTruncatingRemainder = true }
  mutating func requireSequenceIndex() { needsSequenceIndex = true }
  mutating func requireSequenceAppend() {
    needsSequenceAppend = true
    integerTypes.insert(DafnyIntegerType(bits: 64, isSigned: true))
  }

  mutating func require(_ type: DafnyIntegerType) {
    integerTypes.insert(type)
  }

  mutating func require(_ operation: DafnyCheckedOperator) {
    checkedOperators.insert(operation)
    integerTypes.insert(operation.type)
  }

  var isEmpty: Bool {
    integerTypes.isEmpty && checkedOperators.isEmpty && !needsOptional && !needsSequenceIndex
      && !needsSequenceAppend && !needsTruncatingDivision && !needsTruncatingRemainder
  }
}

/// One checked arithmetic operator, specialised to the integer type it works on.
struct DafnyCheckedOperator: Hashable, Comparable {
  enum Operation: String, Comparable {
    case add = "Add"
    case subtract = "Subtract"
    case multiply = "Multiply"
    case divide = "Divide"
    case remainder = "Remainder"
    case negate = "Negate"
    case bitwiseAnd = "BitAnd"
    case shiftLeft = "ShiftLeft"

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
  }

  let operation: Operation
  let type: DafnyIntegerType

  var name: String { "\(operation.rawValue)\(type.name)" }

  static func < (lhs: Self, rhs: Self) -> Bool { lhs.name < rhs.name }
}

enum DafnyPrelude {
  /// Rendered in a fixed order — constants, predicates, then operators sorted by name — so
  /// the same module always produces byte-identical text.
  static func render(_ requirements: DafnyPreludeRequirements) -> String {
    guard !requirements.isEmpty else { return "" }
    var output = ""

    if requirements.needsOptional {
      output += "datatype Option<T> = None | Some(value: T)\n\n"
    }
    if requirements.needsSequenceIndex {
      // Swift traps on an out-of-range subscript, so the bound is a proof obligation at every
      // use rather than an assumption. The postcondition exposes the underlying sequence lookup
      // to Dafny's extensionality reasoning: contracts state element laws through `SeqIndex`, and
      // those laws must still be strong enough to prove two sequences equal.
      output += "function SeqIndex<T>(elements: seq<T>, index: int): T\n"
      output += "  requires 0 <= index < |elements|\n"
      output += "  ensures SeqIndex(elements, index) == elements[index]\n"
      output += "{\n  elements[index]\n}\n\n"
      // Contracts use SeqIndex so every access retains Swift's trapping precondition. Dafny's
      // built-in sequence extensionality is stated with native indexing, so this checked lemma
      // bridges pointwise contracts back to actual sequence equality without an axiom.
      output += "lemma SeqExtensional<T>(left: seq<T>, right: seq<T>)\n"
      output += "  requires |left| == |right|\n"
      output += "  requires forall index :: 0 <= index < |left| ==> "
      output += "SeqIndex(left, index) == SeqIndex(right, index)\n"
      output += "  ensures left == right\n"
      output += "{\n"
      output += "  forall index | 0 <= index < |left|\n"
      output += "    ensures left[index] == right[index]\n"
      output += "  {\n"
      output += "    assert SeqIndex(left, index) == left[index];\n"
      output += "    assert SeqIndex(right, index) == right[index];\n"
      output += "  }\n"
      output += "}\n\n"
    }

    if requirements.needsTruncatingDivision {
      // This is the same integer operation LemmaScript names JSTruncDiv. The name stays shared so
      // arithmetic proof additions can move between the two generators without adapter lemmas.
      output += "function JSTruncDiv(a: int, b: int): int\n"
      output += "  requires b != 0\n"
      output += "{\n"
      output += "  var q := (if a < 0 then -a else a) / (if b < 0 then -b else b);\n"
      output += "  if (a < 0) != (b < 0) then -q else q\n"
      output += "}\n\n"
    }
    if requirements.needsTruncatingRemainder {
      output += "function JSRem(a: int, b: int): int\n"
      output += "  requires b != 0\n"
      output += "{\n"
      output += "  var r := (if a < 0 then -a else a) % (if b < 0 then -b else b);\n"
      output += "  if a < 0 then -r else r\n"
      output += "}\n\n"
    }

    for type in requirements.integerTypes.sorted() {
      output += "const \(type.name)Min: int := \(type.minimum)\n"
      output += "const \(type.name)Max: int := \(type.maximum)\n"
    }
    if !requirements.integerTypes.isEmpty { output += "\n" }

    for type in requirements.integerTypes.sorted() {
      output += "ghost predicate In\(type.name)(value: int) {\n"
      output += "  \(type.name)Min <= value <= \(type.name)Max\n"
      output += "}\n\n"
    }

    if requirements.needsSequenceAppend {
      // Dafny sequences are unbounded, while Swift's Array.count is an Int. The helper makes the
      // otherwise-silent difference an obligation at every append.
      output += "function SeqAppend<T>(elements: seq<T>, value: T): seq<T>\n"
      output += "  requires InInt64(|elements| + 1)\n"
      output += "  ensures |SeqAppend(elements, value)| == |elements| + 1\n"
      output += "  ensures forall index :: 0 <= index < |elements| ==> "
      output += "SeqIndex(SeqAppend(elements, value), index) == SeqIndex(elements, index)\n"
      output += "  ensures SeqIndex(SeqAppend(elements, value), |elements|) == value\n"
      output += "{\n  elements + [value]\n}\n\n"
    }

    if requirements.checkedOperators.contains(where: \.needsAbsoluteValue) {
      output += "function AbsInt(value: int): int {\n"
      output += "  if value < 0 then -value else value\n"
      output += "}\n\n"
    }

    let signedBitPatternTypes = Set(
      requirements.checkedOperators.compactMap { operation in
        operation.needsSignedBitPatternConversion ? operation.type : nil
      }
    )
    for type in signedBitPatternTypes.sorted() {
      output += "function \(type.name)Bits(value: int): int\n"
      output += "  requires In\(type.name)(value)\n"
      output += "  ensures 0 <= \(type.name)Bits(value) < \(type.modulus)\n"
      output += "{\n"
      output += "  if value < 0 then value + \(type.modulus) else value\n"
      output += "}\n\n"
    }

    for operation in requirements.checkedOperators.sorted() {
      output += render(operation)
    }

    return output
  }

  private static func render(_ operation: DafnyCheckedOperator) -> String {
    let type = operation.type
    switch operation.operation {
    case .add, .subtract, .multiply:
      let symbol = operation.operation == .add ? "+" : operation.operation == .subtract ? "-" : "*"
      return """
        function \(operation.name)(left: int, right: int): int
          requires In\(type.name)(left \(symbol) right)
        {
          left \(symbol) right
        }


        """
    case .negate:
      return """
        function \(operation.name)(value: int): int
          requires In\(type.name)(-value)
        {
          -value
        }


        """
    case .divide:
      // Swift truncates toward zero; Dafny's `/` is Euclidean. They disagree whenever
      // exactly one operand is negative, so the quotient is built from magnitudes.
      return """
        function \(operation.name)(left: int, right: int): int
          requires right != 0
          requires In\(type.name)(left) && In\(type.name)(right)
          requires !(left == \(type.name)Min && right == -1)
        {
          var magnitude := AbsInt(left) / AbsInt(right);
          if (left < 0) != (right < 0) then -magnitude else magnitude
        }


        """
    case .remainder:
      // Defined from the truncating quotient, so the sign follows the dividend as in Swift.
      return """
        function \(operation.name)(left: int, right: int): int
          requires right != 0
          requires In\(type.name)(left) && In\(type.name)(right)
          requires !(left == \(type.name)Min && right == -1)
        {
          left - Divide\(type.name)(left, right) * right
        }


        """
    case .bitwiseAnd:
      let leftBits = bitPattern("left", type: type)
      let rightBits = bitPattern("right", type: type)
      return """
        function \(operation.name)(left: int, right: int): int
          requires In\(type.name)(left)
          requires In\(type.name)(right)
          ensures In\(type.name)(\(operation.name)(left, right))
        {
          var raw := (((\(leftBits) as bv\(type.bits)) & (\(rightBits) as bv\(type.bits))) as int);
          \(fromBitPattern("raw", type: type))
        }


        """
    case .shiftLeft:
      let leftBits = bitPattern("left", type: type)
      return """
        function \(operation.name)(left: int, amount: int): int
          requires In\(type.name)(left)
          requires In\(type.name)(amount)
          requires 0 <= amount < \(type.bits)
          ensures In\(type.name)(\(operation.name)(left, amount))
          ensures left == 1 && 1 <= amount < \(type.bits - (type.isSigned ? 1 : 0))
            ==> 2 <= \(operation.name)(left, amount)
        {
          var raw := (((\(leftBits) as bv\(type.bits)) << amount) as int);
          \(fromBitPattern("raw", type: type))
        }


        """
    }
  }

  private static func bitPattern(_ value: String, type: DafnyIntegerType) -> String {
    type.isSigned ? "\(type.name)Bits(\(value))" : value
  }

  private static func fromBitPattern(_ value: String, type: DafnyIntegerType) -> String {
    type.isSigned
      ? "if \(value) > \(type.name)Max then \(value) - \(type.modulus) else \(value)"
      : value
  }
}

extension DafnyCheckedOperator {
  /// Division and remainder are the only operators defined in terms of magnitudes.
  var needsAbsoluteValue: Bool {
    operation == .divide || operation == .remainder
  }

  var needsSignedBitPatternConversion: Bool {
    type.isSigned && (operation == .bitwiseAnd || operation == .shiftLeft)
  }
}
