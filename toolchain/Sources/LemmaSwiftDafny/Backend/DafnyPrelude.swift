// The fixed Dafny definitions a generated module leans on: range predicates for Swift's
// fixed-width integers, and operators that carry Swift's trapping semantics as
// preconditions. Only the pieces a module actually uses are emitted, so a proof file never
// carries definitions its functions do not mention.

/// Which prelude pieces one module turned out to need. Collected while rendering, so the
/// prelude can be written before the functions without rendering anything twice.
struct DafnyPreludeRequirements {
  private(set) var integerTypes: Set<DafnyIntegerType> = []
  private(set) var checkedOperators: Set<DafnyCheckedOperator> = []
  /// Swift's optionals have no Dafny equivalent, so one is defined when a program uses them.
  private(set) var needsOptional = false
  /// Swift traps on an out-of-range index, so indexing goes through a checked helper.
  private(set) var needsSequenceIndex = false

  mutating func requireOptional() { needsOptional = true }
  mutating func requireSequenceIndex() { needsSequenceIndex = true }

  mutating func require(_ type: DafnyIntegerType) {
    integerTypes.insert(type)
  }

  mutating func require(_ operation: DafnyCheckedOperator) {
    checkedOperators.insert(operation)
    integerTypes.insert(operation.type)
  }

  var isEmpty: Bool {
    integerTypes.isEmpty && checkedOperators.isEmpty && !needsOptional && !needsSequenceIndex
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
      // use rather than an assumption.
      output += "function SeqIndex<T>(elements: seq<T>, index: int): T\n"
      output += "  requires 0 <= index < |elements|\n"
      output += "{\n  elements[index]\n}\n\n"
    }


    for type in requirements.integerTypes.sorted() {
      output += "const \(type.name)Min: int := \(type.minimum)\n"
      output += "const \(type.name)Max: int := \(type.maximum)\n"
    }
    output += "\n"

    for type in requirements.integerTypes.sorted() {
      output += "ghost predicate In\(type.name)(value: int) {\n"
      output += "  \(type.name)Min <= value <= \(type.name)Max\n"
      output += "}\n\n"
    }

    if requirements.checkedOperators.contains(where: \.needsAbsoluteValue) {
      output += "function AbsInt(value: int): int {\n"
      output += "  if value < 0 then -value else value\n"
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
    }
  }
}

extension DafnyCheckedOperator {
  /// Division and remainder are the only operators defined in terms of magnitudes.
  var needsAbsoluteValue: Bool {
    operation == .divide || operation == .remainder
  }
}
