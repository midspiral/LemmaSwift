// Executable evidence for the swiftChecked proof claim. Unlike the historical emission tests,
// these fixtures hand the generated module to Dafny and require both safe paths and intended
// traps to behave as documented in DESIGN_SWIFT_CHECKED.md.

import Foundation
import LemmaSwiftCompiler
import LemmaSwiftSwiftFrontend
import Testing

@testable import LemmaSwiftDafny

private func emitSwiftDafny(
  _ source: String,
  integerModel: VerificationIntegerModel = .swiftChecked
) throws -> String {
  let raw = SwiftSourceFrontend().parse(
    source: source,
    sourcePath: "SwiftCheckedMatrix.swift",
    moduleName: "SwiftCheckedMatrix"
  )
  let typed = try SemanticResolver(defaultModuleName: "SwiftCheckedMatrix")
    .resolveOrThrow(RawExtractionBundle(files: [raw]))
  let lowered = try VerificationLowerer(integerModel: integerModel).lowerOrThrow(typed)
  return try DafnyBackend().emit(lowered)
}

private func runDafny(
  _ operation: DafnyOperation,
  on text: String
) throws -> DafnyProcessResult {
  let root = FileManager.default.temporaryDirectory
    .appendingPathComponent("LemmaSwift-swift-checked-\(UUID().uuidString)")
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: root) }

  try text.write(
    to: root.appendingPathComponent("Generated.dfy"),
    atomically: true,
    encoding: .utf8
  )
  let configurationURL = root.appendingPathComponent("dfyconfig.toml")
  try """
  includes = ["Generated.dfy"]

  [options]
  allow-warnings = false
  """.write(to: configurationURL, atomically: true, encoding: .utf8)

  return try DafnyRunner().run(operation, configurationURL: configurationURL)
}

/// Keeps the compiler from diagnosing deliberate constant trap boundaries while still executing
/// Swift's own reporting-overflow operations in the compiled test binary.
@inline(never)
private func compiledSwiftDivisionRemainderOverflow<T: FixedWidthInteger>(
  _ left: T,
  _ right: T
) -> (division: Bool, remainder: Bool) {
  (
    left.dividedReportingOverflow(by: right).overflow,
    left.remainderReportingOverflow(dividingBy: right).overflow
  )
}

private let safeSwiftCheckedSource = """
  public struct ByteRows {
    public let rows: [[UInt8]]
  }

  //@ pure
  //@ verify
  //@ requires -100 <= left && left <= 100
  //@ requires -100 <= right && right <= 100
  public func safeArithmetic(_ left: Int, _ right: Int) -> Int {
    let sum = left + right
    let difference = left - right
    let product = left * right
    return sum + difference + product
  }

  //@ pure
  //@ verify
  //@ requires -100 <= value && value <= 100
  public func safeNegation(_ value: Int) -> Int {
    return -value
  }

  //@ pure
  //@ verify
  //@ requires -100 <= left && left <= 100
  //@ requires 1 <= right && right <= 10
  public func safeDivision(_ left: Int, _ right: Int) -> Int {
    return left / right
  }

  //@ pure
  //@ verify
  //@ requires -100 <= left && left <= 100
  //@ requires 1 <= right && right <= 10
  public func safeRemainder(_ left: Int, _ right: Int) -> Int {
    return left % right
  }

  //@ pure
  //@ verify
  //@ requires value < 255
  public func safeByteIncrement(_ value: UInt8) -> UInt8 {
    return value + 1
  }

  //@ pure
  //@ verify
  //@ requires 0 <= amount && amount < 64
  public func safeBitSelection(_ mask: Int, _ amount: Int) -> Int {
    return mask & (1 << amount)
  }

  //@ pure
  //@ verify
  public func checkedIfCondition(_ value: Int) -> Bool {
    if value < 9223372036854775807 {
      return value + 1 > value
    } else {
      return false
    }
  }

  //@ pure
  //@ verify
  public func guardedAnd(_ value: Int) -> Bool {
    return value < 9223372036854775807 && value + 1 > value
  }

  //@ pure
  //@ verify
  public func guardedOr(_ value: Int) -> Bool {
    return value == 9223372036854775807 || value + 1 > value
  }

  //@ verify
  //@ requires 0 <= limit && limit <= 10
  public func checkedLoopCondition(_ limit: Int) -> Int {
    var index = 0
    //@ invariant 0 <= index && index <= limit
    //@ decreases limit - index
    while index + 1 <= limit {
      index = index + 1
    }
    return index
  }

  //@ verify
  //@ requires values.length < 9223372036854775807
  public func safeAppend(_ values: [Int], _ value: Int) -> [Int] {
    var result = values
    result.append(value)
    return result
  }

  //@ pure
  //@ verify
  public func preserveNestedBytes(_ value: ByteRows) -> ByteRows {
    return value
  }
  """

private let trappingSwiftCheckedSource = """
  //@ pure
  //@ verify
  //@ requires value == 9223372036854775807
  public func overflowingIntermediate(_ value: Int) -> Int {
    return (value + 1) - 1
  }

  //@ pure
  //@ verify
  //@ requires enabled
  //@ requires value == 9223372036854775807
  public func evaluatedAndOverflow(_ enabled: Bool, _ value: Int) -> Bool {
    return enabled && value + 1 > value
  }

  //@ verify
  //@ requires values.length == 9223372036854775807
  public func appendAtMaximumCount(_ values: [Int], _ value: Int) -> [Int] {
    var result = values
    result.append(value)
    return result
  }

  //@ pure
  //@ verify
  //@ requires left == -9223372036854775807 - 1
  //@ requires right == -1
  public func divideMinimumByNegativeOne(_ left: Int, _ right: Int) -> Int {
    return left / right
  }

  //@ pure
  //@ verify
  //@ requires value == 255
  public func overflowingByte(_ value: UInt8) -> UInt8 {
    return value + 1
  }
  """

@Test
func safeSwiftCheckedMatrixVerifiesAndAuditsWithoutTrust() throws {
  let dafny = try emitSwiftDafny(safeSwiftCheckedSource)

  for expectedOperation in [
    "AddInt64(",
    "SubtractInt64(",
    "MultiplyInt64(",
    "NegateInt64(",
    "DivideInt64(",
    "RemainderInt64(",
    "AddUInt8(",
    "BitAndInt64(",
    "ShiftLeftInt64(",
    "assert InInt64(|result| + 1);",
  ] {
    #expect(dafny.contains(expectedOperation), "missing operation \(expectedOperation)")
  }

  let verification = try runDafny(.verify, on: dafny)
  #expect(verification.succeeded, "\(verification.stdout)\n\(verification.stderr)")
  #expect(verification.stdout.contains("0 errors"))

  let audit = try runDafny(.audit, on: dafny)
  #expect(audit.succeeded, "\(audit.stdout)\n\(audit.stderr)")
  let auditTranscript = audit.stdout + audit.stderr
  #expect(auditTranscript.contains("auditor completed with 0 findings"), "\(auditTranscript)")
}

@Test
func trappingSwiftCheckedMatrixRejectsEveryIntendedRuntimeTrap() throws {
  let dafny = try emitSwiftDafny(trappingSwiftCheckedSource)

  for declaration in [
    "overflowingIntermediate",
    "evaluatedAndOverflow",
    "appendAtMaximumCount",
    "divideMinimumByNegativeOne",
    "overflowingByte",
  ] {
    #expect(dafny.contains(declaration), "missing fixture declaration \(declaration)")
  }

  let verification = try runDafny(.verify, on: dafny)
  let transcript = verification.stdout + verification.stderr
  #expect(!verification.succeeded, "\(transcript)")
  #expect(transcript.contains("5 errors"), "\(transcript)")
}

@Test
func ordinaryCheckedHelpersRejectOutOfDomainOperandsEvenWhenTheResultFits() throws {
  let int64 = DafnyIntegerType(bits: 64, isSigned: true)
  var requirements = DafnyPreludeRequirements()
  for operation in [
    DafnyCheckedOperator.Operation.add,
    .subtract,
    .multiply,
    .negate,
  ] {
    requirements.require(DafnyCheckedOperator(operation: operation, type: int64))
  }
  let dafny =
    DafnyPrelude.render(requirements)
      + """
      function invalidAddLeft(): int {
        AddInt64(Int64Max + 1, -1)
      }

      function invalidAddRight(): int {
        AddInt64(Int64Max, Int64Min - 1)
      }

      function invalidSubtractLeft(): int {
        SubtractInt64(Int64Max + 1, 1)
      }

      function invalidSubtractRight(): int {
        SubtractInt64(Int64Min, Int64Min - 1)
      }

      function invalidMultiplyLeft(): int {
        MultiplyInt64(Int64Max + 1, 0)
      }

      function invalidMultiplyRight(): int {
        MultiplyInt64(0, Int64Max + 1)
      }

      function invalidNegateOperand(): int {
        NegateInt64(Int64Max + 1)
      }
      """

  let verification = try runDafny(.verify, on: dafny)
  let transcript = verification.stdout + verification.stderr
  #expect(!verification.succeeded, "\(transcript)")
  #expect(transcript.contains("7 errors"), "\(transcript)")
}

@Test
func generatedOperandOriginsDischargeSelfContainedHelperContracts() throws {
  let dafny = try emitSwiftDafny(
    """
    public struct Box {
      public let value: Int
    }

    //@ pure
    //@ verify
    //@ requires -10 <= value && value <= 10
    //@ ensures \\result == value + 1
    public func boundedIncrement(_ value: Int) -> Int {
      return value + 1
    }

    //@ pure
    //@ verify
    //@ requires -10 <= base && base <= 10
    //@ requires values.length > 0
    //@ requires -10 <= values[0] && values[0] <= 10
    //@ requires -10 <= box.value && box.value <= 10
    public func combineOrigins(_ base: Int, _ values: [Int], _ box: Box) -> Int {
      let fromCall = boundedIncrement(base)
      let fromCarriers = values[0] + box.value
      return fromCall + fromCarriers
    }
    """
  )

  #expect(dafny.contains("AddInt64(values[0], box.value)"))
  #expect(dafny.contains("AddInt64(fromCall, fromCarriers)"))
  let verification = try runDafny(.verify, on: dafny)
  #expect(verification.succeeded, "\(verification.stdout)\n\(verification.stderr)")
  #expect(verification.stdout.contains("0 errors"))
}

@Test
func directMinimumAndSafeDivisionRemainderBoundariesVerify() throws {
  let dafny = try emitSwiftDafny(
    """
    //@ pure
    //@ verify
    //@ ensures \\result == -9223372036854775808
    public func directMinimumLiteral() -> Int {
      return -9_223_372_036_854_775_808
    }

    //@ pure
    //@ verify
    //@ requires left == -9223372036854775808
    //@ requires right == 1
    //@ ensures \\result == -9223372036854775808
    public func divideMinimumByOne(_ left: Int, _ right: Int) -> Int {
      return left / right
    }

    //@ pure
    //@ verify
    //@ requires left == -9223372036854775808
    //@ requires right == 1
    //@ ensures \\result == 0
    public func remainderMinimumByOne(_ left: Int, _ right: Int) -> Int {
      return left % right
    }

    //@ pure
    //@ verify
    //@ requires left == 9223372036854775807
    //@ requires right == -1
    //@ ensures \\result == -9223372036854775807
    public func divideMaximumByNegativeOne(_ left: Int, _ right: Int) -> Int {
      return left / right
    }

    //@ pure
    //@ verify
    //@ requires left == 9223372036854775807
    //@ requires right == -1
    //@ ensures \\result == 0
    public func remainderMaximumByNegativeOne(_ left: Int, _ right: Int) -> Int {
      return left % right
    }

    //@ pure
    //@ verify
    //@ requires left == -7
    //@ requires right == 3
    //@ ensures \\result == -2
    public func divideNegativeByPositive(_ left: Int, _ right: Int) -> Int {
      return left / right
    }

    //@ pure
    //@ verify
    //@ requires left == -7
    //@ requires right == 3
    //@ ensures \\result == -1
    public func remainderNegativeByPositive(_ left: Int, _ right: Int) -> Int {
      return left % right
    }

    //@ pure
    //@ verify
    //@ requires left == 7
    //@ requires right == -3
    //@ ensures \\result == -2
    public func dividePositiveByNegative(_ left: Int, _ right: Int) -> Int {
      return left / right
    }

    //@ pure
    //@ verify
    //@ requires left == 7
    //@ requires right == -3
    //@ ensures \\result == 1
    public func remainderPositiveByNegative(_ left: Int, _ right: Int) -> Int {
      return left % right
    }

    //@ pure
    //@ verify
    //@ requires left == -7
    //@ requires right == -3
    //@ ensures \\result == 2
    public func divideNegativeByNegative(_ left: Int, _ right: Int) -> Int {
      return left / right
    }

    //@ pure
    //@ verify
    //@ requires left == -7
    //@ requires right == -3
    //@ ensures \\result == -1
    public func remainderNegativeByNegative(_ left: Int, _ right: Int) -> Int {
      return left % right
    }

    //@ pure
    //@ verify
    //@ requires left == 255
    //@ requires right == 1
    //@ ensures \\result == 255
    public func divideMaximumByteByOne(_ left: UInt8, _ right: UInt8) -> UInt8 {
      return left / right
    }

    //@ pure
    //@ verify
    //@ requires left == 255
    //@ requires right == 1
    //@ ensures \\result == 0
    public func remainderMaximumByteByOne(_ left: UInt8, _ right: UInt8) -> UInt8 {
      return left % right
    }
    """
  )

  #expect(dafny.contains("(-9223372036854775808)"))
  #expect(!dafny.contains("NegateInt64(9223372036854775808)"))
  #expect(dafny.contains("DivideInt64("))
  #expect(dafny.contains("RemainderInt64("))
  #expect(dafny.contains("DivideUInt8("))
  #expect(dafny.contains("RemainderUInt8("))

  let verification = try runDafny(.verify, on: dafny)
  #expect(verification.succeeded, "\(verification.stdout)\n\(verification.stderr)")
  #expect(verification.stdout.contains("0 errors"))
}

@Test
func divisionAndRemainderRuntimeBoundariesFailClosed() throws {
  let dafny = try emitSwiftDafny(
    """
    //@ pure
    //@ verify
    //@ requires right == 0
    public func divideByZero(_ left: Int, _ right: Int) -> Int {
      return left / right
    }

    //@ pure
    //@ verify
    //@ requires right == 0
    public func remainderByZero(_ left: Int, _ right: Int) -> Int {
      return left % right
    }

    //@ pure
    //@ verify
    //@ requires left == -9223372036854775808
    //@ requires right == -1
    public func divideMinimumByNegativeOneDirect(_ left: Int, _ right: Int) -> Int {
      return left / right
    }

    //@ pure
    //@ verify
    //@ requires left == -9223372036854775808
    //@ requires right == -1
    public func remainderMinimumByNegativeOne(_ left: Int, _ right: Int) -> Int {
      return left % right
    }

    //@ pure
    //@ verify
    //@ requires right == 0
    public func divideByteByZero(_ left: UInt8, _ right: UInt8) -> UInt8 {
      return left / right
    }

    //@ pure
    //@ verify
    //@ requires right == 0
    public func remainderByteByZero(_ left: UInt8, _ right: UInt8) -> UInt8 {
      return left % right
    }
    """
  )

  let verification = try runDafny(.verify, on: dafny)
  let transcript = verification.stdout + verification.stderr
  #expect(!verification.succeeded, "\(transcript)")
  #expect(transcript.contains("6 errors"), "\(transcript)")
}

@Test
func compiledSwiftPinsTheSameDivisionAndRemainderBoundaries() {
  let directMinimum: Int = -9_223_372_036_854_775_808
  #expect(directMinimum == Int.min)

  let safeSignedCases: [(left: Int, right: Int, quotient: Int, remainder: Int)] = [
    (.min, 1, .min, 0),
    (.max, -1, -.max, 0),
    (-7, 3, -2, -1),
    (7, -3, -2, 1),
    (-7, -3, 2, -1),
  ]
  for boundary in safeSignedCases {
    #expect(boundary.left / boundary.right == boundary.quotient)
    #expect(boundary.left % boundary.right == boundary.remainder)
  }
  #expect(UInt8.max / 1 == UInt8.max)
  #expect(UInt8.max % 1 == 0)

  let signedZero = compiledSwiftDivisionRemainderOverflow(Int.max, 0)
  let signedMinimum = compiledSwiftDivisionRemainderOverflow(Int.min, -1)
  #expect(signedZero.division && signedZero.remainder)
  #expect(signedMinimum.division && signedMinimum.remainder)

  let byteZero = compiledSwiftDivisionRemainderOverflow(UInt8.max, 0)
  #expect(byteZero.division && byteZero.remainder)
}

@Test
func recursiveSwiftCheckedCarriersVerifyThroughEverySupportedWrapper() throws {
  let dafny = try emitSwiftDafny(
    """
    public struct Node {
      public let value: Int
      public let children: [Node]
    }

    public struct WrappedNode {
      public let value: UInt8
      public let children: [[WrappedNode?]]
    }

    public struct Left {
      public let value: Int
      public let rights: [Right]
    }

    public struct Right {
      public let value: UInt8
      public let lefts: [Left]
    }

    //@ pure
    //@ verify
    //@ requires node.children.length > 0
    public func firstChild(_ node: Node) -> Node {
      return node.children[0]
    }

    //@ pure
    //@ verify
    public func makeNode(_ value: Int, _ children: [Node]) -> Node {
      return Node(value: value, children: children)
    }

    //@ pure
    //@ verify
    public func preserveWrapped(_ node: WrappedNode) -> WrappedNode {
      return node
    }

    //@ pure
    //@ verify
    //@ requires left.rights.length > 0
    public func firstRight(_ left: Left) -> Right {
      return left.rights[0]
    }
    """
  )

  for predicate in ["ValidNode", "ValidWrappedNode", "ValidLeft", "ValidRight"] {
    #expect(dafny.contains("least predicate \(predicate)("), "missing \(predicate)")
  }
  #expect(dafny.contains("requires (ValidNode(node))"))
  #expect(dafny.contains("ensures (ValidNode(firstChild(node)))"))
  #expect(dafny.contains("ValidWrappedNode(subject.children[lemmaIndex0][lemmaIndex1].value)"))
  #expect(dafny.contains("ValidRight(subject.rights[lemmaIndex0])"))
  #expect(dafny.contains("ValidLeft(subject.lefts[lemmaIndex0])"))

  let verification = try runDafny(.verify, on: dafny)
  #expect(verification.succeeded, "\(verification.stdout)\n\(verification.stderr)")
  #expect(verification.stdout.contains("0 errors"))

  let audit = try runDafny(.audit, on: dafny)
  let auditTranscript = audit.stdout + audit.stderr
  #expect(audit.succeeded, "\(auditTranscript)")
  #expect(auditTranscript.contains("auditor completed with 0 findings"), "\(auditTranscript)")
}

@Test
func mathematicalRecursiveCarriersRemainUnrestrictedExceptForTextValidity() throws {
  let dafny = try emitSwiftDafny(
    """
    public struct PlainNode {
      public let value: Int
      public let children: [PlainNode]
    }

    public struct TextNode {
      public let title: String
      public let children: [TextNode]
    }

    //@ pure
    //@ verify
    public func preservePlain(_ node: PlainNode) -> PlainNode {
      return node
    }

    //@ pure
    //@ verify
    public func preserveText(_ node: TextNode) -> TextNode {
      return node
    }
    """,
    integerModel: .mathematical
  )

  #expect(!dafny.contains("ValidPlainNode"))
  #expect(dafny.contains("least predicate ValidTextNode("))
  #expect(dafny.contains("requires (ValidTextNode(node))"))
  #expect(!dafny.contains("InInt64"))

  let verification = try runDafny(.verify, on: dafny)
  #expect(verification.succeeded, "\(verification.stdout)\n\(verification.stderr)")
  #expect(verification.stdout.contains("0 errors"))
}
