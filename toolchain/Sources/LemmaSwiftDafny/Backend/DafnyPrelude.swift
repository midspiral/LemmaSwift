// The Dafny definitions a generated module leans on: optional support, exact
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
  /// Text concatenation under `swiftChecked` proves the combined length still fits Swift's
  /// `Int`, mirroring the checked arithmetic helpers.
  private(set) var needsCheckedTextConcat = false
  /// The utf8Bytes profile's text support: `UTF8Length` whenever a byte count or bound is
  /// spelled, and a `ConcatString` carrying byte-length additivity — with Swift's `Int` bound
  /// as its precondition under `swiftChecked`.
  private(set) var needsUTF8Length = false
  private(set) var needsScalarTextConcat = false
  private(set) var scalarTextConcatIsChecked = false
  /// The unicodeNFC profile's trusted normalization summary: the opaque `NFC` function, and the
  /// normal form of every literal the module spells, each an axiom of that function. Keyed by
  /// the literal's Dafny spelling, never by its Swift value: Swift's own `String` equality is
  /// canonical equivalence, so a value-keyed table would merge exactly the two spellings whose
  /// difference this profile exists to model.
  private(set) var needsCanonicalNormalization = false
  private(set) var normalizedLiterals: [String: String] = [:]
  /// The grapheme profile's trusted segmentation summary: the opaque `Clusters` function and
  /// the clusters of every literal the module spells, keyed by Dafny spelling like the normal
  /// forms. Segmentation implies normalization: the affix predicates compare clusters by NFC.
  private(set) var needsSegmentation = false
  private(set) var clusteredLiterals: [String: [String]] = [:]
  /// Interpolation renderings, defined in Dafny: decimal integers and `true`/`false`.
  private(set) var needsIntegerDescription = false
  private(set) var needsBooleanDescription = false
  /// The cluster slicing and lookup functions of the grapheme profile.
  private(set) var needsClusterOperations = false
  mutating func requireOptional() { needsOptional = true }
  mutating func requireCheckedTextConcat() {
    needsCheckedTextConcat = true
    integerTypes.insert(DafnyIntegerType(bits: 64, isSigned: true))
  }
  mutating func requireUTF8Length() { needsUTF8Length = true }
  mutating func requireCanonicalNormalization() { needsCanonicalNormalization = true }
  mutating func requireNormalizedLiteral(spelling: String, normalFormSpelling: String) {
    needsCanonicalNormalization = true
    normalizedLiterals[spelling] = normalFormSpelling
  }
  mutating func requireSegmentation() {
    needsSegmentation = true
    needsCanonicalNormalization = true
  }
  mutating func requireClusteredLiteral(spelling: String, clusterSpellings: [String]) {
    requireSegmentation()
    clusteredLiterals[spelling] = clusterSpellings
  }
  mutating func requireIntegerDescription() { needsIntegerDescription = true }
  mutating func requireBooleanDescription() { needsBooleanDescription = true }

  /// `IsASCII` is promised by every description rendering and used by normalization, so it is
  /// defined whenever any of them is.
  var needsASCIIPredicate: Bool {
    needsIntegerDescription || needsBooleanDescription || needsCanonicalNormalization
  }
  mutating func requireClusterOperations() {
    requireSegmentation()
    needsOptional = true
    needsClusterOperations = true
  }
  mutating func requireScalarTextConcat(checked: Bool) {
    needsUTF8Length = true
    needsScalarTextConcat = true
    guard checked else { return }
    scalarTextConcatIsChecked = true
    integerTypes.insert(DafnyIntegerType(bits: 64, isSigned: true))
  }
  mutating func requireTruncatingDivision() { needsTruncatingDivision = true }
  mutating func requireTruncatingRemainder() { needsTruncatingRemainder = true }

  mutating func require(_ type: DafnyIntegerType) {
    integerTypes.insert(type)
  }

  mutating func require(_ operation: DafnyCheckedOperator) {
    checkedOperators.insert(operation)
    integerTypes.insert(operation.type)
    if operation.operation == .divide { needsTruncatingDivision = true }
    if operation.operation == .remainder { needsTruncatingRemainder = true }
  }

  var isEmpty: Bool {
    integerTypes.isEmpty && checkedOperators.isEmpty && !needsOptional && !needsCheckedTextConcat
      && !needsUTF8Length && !needsScalarTextConcat && !needsCanonicalNormalization
      && !needsSegmentation && !needsIntegerDescription && !needsBooleanDescription
      && !needsTruncatingDivision && !needsTruncatingRemainder
  }

  /// Every top-level name the rendered support artifact defines. User declarations are checked
  /// against this set after requirements are known, before any project artifact is accepted.
  var declaredNames: Set<String> {
    var names: Set<String> = []
    if needsOptional { names.formUnion(["Option", "None", "Some"]) }
    if needsTruncatingDivision { names.insert("JSTruncDiv") }
    if needsTruncatingRemainder { names.insert("JSRem") }
    if needsCheckedTextConcat || needsScalarTextConcat { names.insert("ConcatString") }
    if needsUTF8Length {
      names.formUnion(["UTF8ScalarLength", "UTF8Length", "UTF8LengthAdditive"])
    }
    if needsCanonicalNormalization { names.formUnion(["NFC", "IsNFC", "NFCConcatCongruence"]) }
    if needsSegmentation {
      names.formUnion([
        "Clusters", "IsCluster", "Flatten", "FlattenLengthBound", "GraphemeCount", "HasPrefix",
        "HasSuffix",
      ])
    }
    if needsClusterOperations {
      names.formUnion([
        "ClustersOfPrefix", "ClustersOfSuffix", "MinInt", "PrefixClusters", "DropFirstClusters",
        "DropLastClusters", "FirstCluster", "LastCluster", "ContainsIn", "ContainsInIff",
        "ContainsCluster",
      ])
    }
    if needsIntegerDescription {
      names.formUnion(["DigitChar", "NatToString", "IntToString", "IsDecimalText"])
    }
    if needsBooleanDescription { names.insert("BoolToString") }
    if needsASCIIPredicate { names.insert("IsASCII") }
    for type in integerTypes {
      names.formUnion(["\(type.name)Min", "\(type.name)Max", "In\(type.name)"])
    }
    for type in Set(
      checkedOperators.compactMap {
        $0.needsSignedBitPatternConversion ? $0.type : nil
      })
    {
      names.insert("\(type.name)Bits")
    }
    names.formUnion(checkedOperators.map(\.name))
    return names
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
    if requirements.needsCheckedTextConcat {
      // Swift's `count` is an `Int`, so the concatenated length is bounded; Dafny's `|s|` is an
      // unbounded nat and would accept what Swift traps on.
      output += "function ConcatString(left: string, right: string): string\n"
      output += "  requires InInt64(|left| + |right|)\n"
      output += "{\n  left + right\n}\n\n"
    }
    output += DafnyTextPrelude.render(requirements)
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
          requires In\(type.name)(left)
          requires In\(type.name)(right)
          requires In\(type.name)(left \(symbol) right)
        {
          left \(symbol) right
        }


        """
    case .negate:
      return """
        function \(operation.name)(value: int): int
          requires In\(type.name)(value)
          requires In\(type.name)(-value)
        {
          -value
        }


        """
    case .divide:
      // The shared primitive fixes Swift's truncation semantics. This checked wrapper adds only
      // the runtime-trap domain, keeping specifications and executable expressions on one
      // quotient definition.
      return """
        function \(operation.name)(left: int, right: int): int
          requires right != 0
          requires In\(type.name)(left)
          requires In\(type.name)(right)
          requires !(left == \(type.name)Min && right == -1)
        {
          JSTruncDiv(left, right)
        }


        """
    case .remainder:
      // As with division, the shared primitive supplies the value semantics and this wrapper
      // supplies Swift's trapping domain.
      return """
        function \(operation.name)(left: int, right: int): int
          requires right != 0
          requires In\(type.name)(left)
          requires In\(type.name)(right)
          requires !(left == \(type.name)Min && right == -1)
        {
          JSRem(left, right)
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
  var needsSignedBitPatternConversion: Bool {
    type.isSigned && (operation == .bitwiseAnd || operation == .shiftLeft)
  }
}
