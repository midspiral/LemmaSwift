// The whole pipeline in one assertion: annotated Swift in, Dafny out. These tests do not
// run Dafny — they pin the text handed to it, which is what the tool is responsible for.

import Foundation
import LemmaSwiftCompiler
import LemmaSwiftDafny
import LemmaSwiftSwiftFrontend
import LemmaSwiftWorkspace
import Testing

// Most of this historical corpus pins the stronger checked encoding. Tests of the product default
// pass `.mathematical` explicitly; configuration and lowering defaults are covered separately.
private func emitDafny(
  for source: String,
  integerModel: VerificationIntegerModel = .swiftChecked
) throws -> String {
  let raw = parseBoundSource(
    source: source, sourcePath: "Rules.swift", moduleName: "Core"
  )
  let typed = try SemanticResolver(defaultModuleName: "Core")
    .resolveOrThrow(RawExtractionBundle(files: [raw]))
  let lowered = try VerificationLowerer(integerModel: integerModel).lowerOrThrow(typed)
  return try DafnyBackend().emit(lowered)
}

private func emitDafnyPlan(
  for sources: [(path: String, text: String)],
  integerModel: VerificationIntegerModel = .mathematical
) throws -> DafnyModuleEmissionPlan {
  let rawFiles = compilerBoundBundle(
    sources.map { BoundSwiftSource(text: $0.text, path: $0.path, moduleName: "Core") }
  ).files
  let typed = try SemanticResolver(defaultModuleName: "Core")
    .resolveOrThrow(RawExtractionBundle(files: rawFiles))
  let lowered = try VerificationLowerer(integerModel: integerModel).lowerOrThrow(typed)
  return try DafnyBackend().emissionPlan(lowered)
}

private func verifyDafnyText(_ text: String) throws -> DafnyProcessResult {
  let root = FileManager.default.temporaryDirectory
    .appendingPathComponent("LemmaSwift-emission-\(UUID().uuidString)")
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: root) }
  try text.write(
    to: root.appendingPathComponent("Generated.dfy"),
    atomically: true,
    encoding: .utf8
  )
  let configURL = root.appendingPathComponent("dfyconfig.toml")
  try """
  includes = ["Generated.dfy"]

  [options]
  allow-warnings = false
  """.write(to: configURL, atomically: true, encoding: .utf8)
  return try DafnyRunner().verify(configurationURL: configURL)
}

private let workspaceModuleRenderer = ClosureDafnyModuleArtifactRenderer { unit in
  let rawFiles = compilerBoundBundle(
    unit.sources.map {
      BoundSwiftSource(
        text: $0.sourceText, path: $0.relativeSourcePath, moduleName: unit.moduleName)
    }
  ).files
  let typed = try SemanticResolver(defaultModuleName: unit.moduleName)
    .resolveOrThrow(RawExtractionBundle(files: rawFiles))
  let lowered = try VerificationLowerer(integerModel: unit.integerModel).lowerOrThrow(typed)
  let plan = try DafnyBackend().emissionPlan(lowered)
  return RenderedDafnyModule(
    moduleName: plan.moduleName,
    supportText: plan.supportText,
    sources: plan.sources.map {
      RenderedDafnySource(
        relativeSourcePath: $0.sourcePath,
        declarationSymbolIDs: $0.declarationSymbolIDs,
        dependencies: $0.dependencies.map {
          let kind: RenderedDafnyDependencyKind
          switch $0.kind {
          case .datatype: kind = .datatype
          case .verifiedCallable: kind = .verifiedCallable
          case .trustedCallable: kind = .trustedCallable
          }
          return RenderedDafnyDependency(
            symbolID: $0.symbolID,
            relativeSourcePath: $0.sourcePath,
            kind: kind
          )
        },
        text: $0.text
      )
    }
  )
}

@Test
func emitsCheckedArithmeticAndRangeObligationsForAScalarFunction() throws {
  let dafny = try emitDafny(
    for: """
      public enum Rules {
        //@ contract One past the completed count, never past the maximum.
        //@ pure
        //@ verify
        //@ requires completed >= 0
        //@ requires maximum > 0
        //@ ensures \\result >= 1
        //@ ensures \\result <= maximum
        public static func attemptNumber(completed: Int, maximum: Int) -> Int {
          if completed >= maximum {
            return maximum
          } else {
            return completed + 1
          }
        }
      }
      """
  )

  // Swift's fixed-width integers become Dafny `int` plus an explicit range predicate, so a
  // value Swift could not hold is not a value the proof is allowed to assume.
  #expect(dafny.contains("ghost predicate InInt64(value: int)"))
  #expect(dafny.contains("requires (InInt64(completed))"))
  #expect(dafny.contains("requires (InInt64(maximum))"))

  // Addition traps in Swift, so it must go through the checked operator rather than `+`.
  #expect(dafny.contains("function AddInt64(left: int, right: int): int"))
  #expect(dafny.contains("requires InInt64(left + right)"))
  #expect(dafny.contains("AddInt64(completed, 1)"))

  // The author's contract survives, and `\result` becomes the function applied to itself.
  #expect(dafny.contains("requires (completed >= 0)"))
  #expect(!dafny.contains("ensures (WordRules_attemptNumber"))
  #expect(dafny.contains("ensures (Rules_attemptNumber(completed, maximum) <= maximum)"))
  #expect(dafny.contains("ensures (InInt64(Rules_attemptNumber(completed, maximum)))"))
}

@Test
func emitsMathematicalIntegersWithoutOverflowObligations() throws {
  let dafny = try emitDafny(
    for: """
      public enum Rules {
        //@ contract Adds one using the mathematical integer model.
        //@ pure
        //@ verify
        //@ ensures \\result == value + 1
        public static func incremented(value: Int) -> Int {
          return value + 1
        }
      }
      """,
    integerModel: .mathematical
  )

  #expect(dafny.contains("// Integer model: mathematical; Swift overflow safety not verified."))
  #expect(!dafny.contains("InInt64"))
  #expect(!dafny.contains("AddInt64"))
  #expect(dafny.contains("lemma Rules_incremented_ensures(value: int)"))
  #expect(dafny.contains("ensures (Rules_incremented(value) == (value + 1))"))
  #expect(dafny.contains("\n    (value + 1)\n"))
}

@Test
func checkedIntegerModelKeepsSpecificationsMathematical() throws {
  let dafny = try emitDafny(
    for: """
      public enum Rules {
        //@ contract Adds one with checked Swift execution and a mathematical specification.
        //@ pure
        //@ verify
        //@ ensures \\result == value + 1
        public static func incremented(value: Int) -> Int {
          return value + 1
        }
      }
      """,
    integerModel: .swiftChecked
  )

  #expect(
    dafny.contains(
      "// Integer model: swiftChecked; Swift overflow safety is a proof obligation."
    )
  )
  #expect(dafny.contains("ensures (Rules_incremented(value) == (value + 1))"))
  #expect(dafny.contains("AddInt64(value, 1)"))
  #expect(!dafny.contains("ensures (Rules_incremented(value) == AddInt64(value, 1))"))
}

@Test
func mathematicalDivisionAndRemainderMatchSwiftTruncation() throws {
  let dafny = try emitDafny(
    for: """
      public enum Rules {
        //@ contract Divides with Swift's truncation toward zero.
        //@ pure
        //@ verify
        //@ requires right != 0
        public static func quotient(left: Int, right: Int) -> Int {
          return left / right
        }

        //@ contract Takes a remainder whose sign follows the dividend.
        //@ pure
        //@ verify
        //@ requires right != 0
        public static func remainder(left: Int, right: Int) -> Int {
          return left % right
        }
      }
      """,
    integerModel: .mathematical
  )

  #expect(dafny.contains("function JSTruncDiv(a: int, b: int): int"))
  #expect(dafny.contains("function JSRem(a: int, b: int): int"))
  #expect(dafny.contains("JSTruncDiv(left, right)"))
  #expect(dafny.contains("JSRem(left, right)"))
  #expect(!dafny.contains("DivideInt64"))
  #expect(!dafny.contains("RemainderInt64"))
  #expect(!dafny.contains("InInt64"))
}

@Test
func splitsCheckedHelperContractsButNotNestedConjunctions() throws {
  let dafny = try emitDafny(
    for: """
      public enum Rules {
        //@ contract Divides within small checked bounds.
        //@ pure
        //@ verify
        //@ requires -100 <= left && left <= 100
        //@ requires 1 <= right && right <= 10
        public static func quotient(left: Int, right: Int) -> Int {
          return left / right
        }
      }
      """,
    integerModel: .swiftChecked
  )

  #expect(
    dafny.contains(
      "requires right != 0\n    requires InInt64(left)\n    requires InInt64(right)"
    ))
  #expect(dafny.contains("requires !(left == Int64Min && right == -1)"))
  #expect(!dafny.contains("requires InInt64(left) && InInt64(right)"))
}

@Test
func emissionIsDeterministic() throws {
  let source = """
    public enum Rules {
      //@ contract Doubles a count.
      //@ pure
      //@ verify
      //@ requires value >= 0
      //@ ensures \\result >= value
      public static func doubled(value: Int) -> Int {
        return value + value
      }
    }
    """
  #expect(try emitDafny(for: source) == (try emitDafny(for: source)))
}

@Test
func preservesSourceDeclarationOrderAcrossDatatypesAndFunctions() throws {
  let dafny = try emitDafny(
    for: """
      //@ contract Deliberately sorts after alpha by name, but appears first in source.
      //@ pure
      //@ verify
      public func zeta(value: Int) -> Int {
        return value
      }

      public struct Middle {
        public let value: Int
      }

      //@ contract Deliberately sorts first by name, but appears last in source.
      //@ pure
      //@ verify
      public func alpha(value: Middle) -> Int {
        return value.value
      }
      """,
    integerModel: .mathematical
  )

  let zeta = try #require(dafny.range(of: "function zeta("))
  let middle = try #require(dafny.range(of: "datatype Middle ="))
  let alpha = try #require(dafny.range(of: "function alpha("))
  #expect(zeta.lowerBound < middle.lowerBound)
  #expect(middle.lowerBound < alpha.lowerBound)
}

@Test
func emitsGroupedDecimalLiteralsFromContractsAndSwiftBodies() throws {
  let dafny = try emitDafny(
    for: """
      public enum Rules {
        //@ contract Keeps large policy values readable in source and specifications.
        //@ pure
        //@ verify
        //@ ensures \\result == 100_000_000
        public static func maximumTabCents() -> Int {
          return 100_000_000
        }
      }
      """
  )

  #expect(dafny.contains("100000000"))
  #expect(!dafny.contains("100_000_000"))
}

@Test
func emitsRecursiveFunctionsWithDeclarationDecreases() throws {
  let dafny = try emitDafny(
    for: """
      public enum Rules {
        //@ contract Reaches zero by recursively consuming a nonnegative count.
        //@ pure
        //@ verify
        //@ requires value >= 0
        //@ ensures \\result
        //@ decreases value
        public static func reachesZero(value: Int) -> Bool {
          if value == 0 {
            return true
          }
          return Rules.reachesZero(value: value - 1)
        }
      }
      """
  )

  #expect(dafny.contains("decreases value"))
  #expect(dafny.contains("Rules_reachesZero(SubtractInt64(value, 1))"))
}

@Test
func emitsSequencesWithLengthAndElementObligations() throws {
  let dafny = try emitDafny(
    for: """
      public enum Rules {
        //@ contract How many values there are.
        //@ pure
        //@ verify
        //@ ensures \\result >= 0
        public static func total(values: [Int]) -> Int {
          return values.count
        }

        //@ contract The first value.
        //@ pure
        //@ verify
        //@ requires values.length >= 1
        //@ ensures \\result == values[0]
        public static func head(values: [Int]) -> Int {
          return values[0]
        }
      }
      """
  )
  #expect(dafny.contains("values: seq<int>"))
  // A Swift array's count is an Int, so its length is bounded; Dafny's |s| is an unbounded nat
  // and `count` would otherwise be unrepresentable.
  #expect(dafny.contains("requires (InInt64(|values|))"))
  // Every element carries its element type's obligation.
  #expect(
    dafny.contains(
      "forall lemmaIndex0 :: 0 <= lemmaIndex0 < |values| ==> InInt64(values[lemmaIndex0])"))
  // Dafny's native indexing carries the same in-range proof obligation as Swift's subscript.
  #expect(dafny.contains("values[0]"))
  #expect(!dafny.contains("SeqIndex"))
  #expect(!dafny.contains("SeqExtensional"))
  #expect(dafny.contains("|values|"))
}

@Test
func emitsNativeAppendWithLengthObligationInCheckedIntegerModel() throws {
  let dafny = try emitDafny(
    for: """
      public enum Rules {
        //@ contract Returns the input with one value appended.
        //@ pure
        //@ verify
        //@ requires values.length < Int.max
        //@ ensures \\result.length == values.length + 1
        //@ ensures \\result[\\result.length - 1] == value
        public static func appended(values: [Int], value: Int) -> [Int] {
          var result = values
          result.append(value)
          return result
        }
      }
      """
  )

  #expect(dafny.contains("assert InInt64(|result| + 1);\n    result := result + [value];"))
  #expect(!dafny.contains("SeqAppend"))
  #expect(!dafny.contains("SeqIndex"))
  #expect(!dafny.contains("SeqExtensional"))
}

@Test
func emitsStaticIntegerBoundsFromContractsAndBodies() throws {
  let dafny = try emitDafny(
    for: """
      public enum Rules {
        //@ contract Returns Swift's largest Int.
        //@ pure
        //@ verify
        //@ ensures \\result == Int.max
        public static func maximum() -> Int {
          return Int.max
        }

        //@ contract Returns Swift's largest byte.
        //@ pure
        //@ verify
        //@ ensures \\result == UInt8.max
        public static func byteMaximum() -> UInt8 {
          return UInt8.max
        }
      }
      """
  )

  #expect(dafny.contains("9223372036854775807"))
  #expect(dafny.contains("255"))
}

@Test
func emitsDirectAppendInTheMathematicalIntegerModel() throws {
  let dafny = try emitDafny(
    for: """
      public enum Rules {
        //@ contract Returns the input with one value appended.
        //@ pure
        //@ verify
        //@ ensures \\result.length == values.length + 1
        public static func appended(values: [Int], value: Int) -> [Int] {
          var result = values
          result.append(value)
          return result
        }
      }
      """,
    integerModel: .mathematical
  )

  #expect(dafny.contains("result := result + [value];"))
  #expect(!dafny.contains("SeqAppend"))
  #expect(!dafny.contains("InInt64"))
}

@Test
func emitsSwiftTypeInvariantsForMutableLocalsAtLoops() throws {
  let dafny = try emitDafny(
    for: """
      public enum Rules {
        //@ contract Builds a bounded sequence of zeros.
        //@ pure
        //@ verify
        //@ requires 0 <= count && count <= 16
        //@ ensures \\result.length == count
        public static func zeros(count: Int) -> [Int] {
          var result: [Int] = []
          var index = 0
          //@ invariant 0 <= index && index <= count
          //@ invariant result.length == index
          //@ decreases count - index
          while index < count {
            result.append(0)
            index = index + 1
          }
          return result
        }
      }
      """
  )

  #expect(dafny.contains("invariant (InInt64(index))"))
  #expect(
    dafny.contains(
      "invariant (InInt64(|result|))\n      invariant (forall lemmaIndex0 :: 0 <= lemmaIndex0 < |result| ==> InInt64(result[lemmaIndex0]))"
    ))
}

@Test
func splitsOnlyTopLevelContractConjunctionsInWellFormednessOrder() throws {
  let dafny = try emitDafny(
    for: """
      public enum Rules {
        //@ contract Returns a value within the stated bounds.
        //@ pure
        //@ verify
        //@ requires 0 <= value && value <= limit && limit <= 100
        //@ requires enabled ==> (0 <= value && value <= limit)
        //@ ensures \\result >= 0 && \\result <= limit
        public static func bounded(value: Int, limit: Int, enabled: Bool) -> Int {
          return value
        }

        //@ contract Reads after earlier conjuncts establish the index bounds.
        //@ pure
        //@ verify
        //@ requires 0 <= index && index < values.length && values[index] >= 0
        //@ ensures \\result >= 0
        public static func at(values: [Int], index: Int) -> Int {
          return values[index]
        }

        //@ contract Indexes after earlier postcondition conjuncts establish the result bounds.
        //@ pure
        //@ verify
        //@ requires values.length > 0
        //@ ensures 0 <= \\result && \\result < values.length && values[\\result] == values[0]
        public static func firstIndex(values: [Int]) -> Int {
          return 0
        }
      }
      """,
    integerModel: .mathematical
  )

  #expect(
    dafny.contains(
      "requires (0 <= value)\n    requires (value <= limit)\n    requires (limit <= 100)"
    ))
  #expect(
    dafny.contains(
      "requires (enabled ==> ((0 <= value) && (value <= limit)))"
    ))
  #expect(
    dafny.contains(
      "ensures (Rules_bounded(value, limit, enabled) >= 0)\n    ensures (Rules_bounded(value, limit, enabled) <= limit)"
    ))
  #expect(
    dafny.contains(
      "requires (0 <= index)\n    requires (index < |values|)\n    requires (values[index] >= 0)"
    ))
  #expect(
    dafny.contains(
      "ensures (0 <= Rules_firstIndex(values))\n    ensures (Rules_firstIndex(values) < |values|)\n    ensures (values[Rules_firstIndex(values)] == values[0])"
    ))
}

@Test
func emitsFixedWidthBitMasksAndBoundedLeftShifts() throws {
  let dafny = try emitDafny(
    for: """
      public enum Rules {
        //@ contract Selects one bit using Swift Int bit patterns.
        //@ pure
        //@ verify
        //@ requires 0 <= amount && amount < 64
        //@ ensures \\result == (mask & (1 << amount))
        public static func selectedBit(mask: Int, amount: Int) -> Int {
          return mask & (1 << amount)
        }

        //@ contract Uses Swift's precedence: bitwise AND binds more tightly than addition.
        //@ pure
        //@ verify
        //@ ensures \\result == 4
        public static func precedence() -> Int {
          return 4 + 2 & 1
        }
      }
      """
  )

  #expect(dafny.contains("function Int64Bits(value: int): int"))
  #expect(dafny.contains("function BitAndInt64(left: int, right: int): int"))
  #expect(dafny.contains("function ShiftLeftInt64(left: int, amount: int): int"))
  #expect(dafny.contains("requires 0 <= amount < 64"))
  #expect(dafny.contains("BitAndInt64(mask, ShiftLeftInt64(1, amount))"))
  #expect(dafny.contains("AddInt64(4, BitAndInt64(2, 1))"))
}

@Test
func modulePlanOwnsEveryDeclarationAndSharedHelperExactlyOnce() throws {
  let plan = try emitDafnyPlan(
    for: [
      (
        "Alpha.swift",
        """
        //@ pure
        //@ verify
        //@ requires divisor != 0
        public func quotient(value: Int, divisor: Int) -> Int {
          return value / divisor
        }
        """
      ),
      (
        "Beta.swift",
        """
        //@ pure
        //@ verify
        //@ requires divisor != 0
        public func adjusted(value: Int, divisor: Int) -> Int {
          return quotient(value: value, divisor: divisor) + 1
        }
        """
      ),
    ]
  )

  #expect(plan.sources.map(\.sourcePath) == ["Alpha.swift", "Beta.swift"])
  #expect(plan.supportText.components(separatedBy: "function JSTruncDiv").count - 1 == 1)
  #expect(plan.sources.allSatisfy { !$0.text.contains("function JSTruncDiv") })
  #expect(plan.sources.allSatisfy { !$0.text.contains("module Core_") })
  let ownedSymbols = plan.sources.flatMap(\.declarationSymbolIDs)
  #expect(Set(ownedSymbols).count == ownedSymbols.count)
  #expect(plan.sources[1].dependencies.contains { $0.sourcePath == "Alpha.swift" })
}

@Test
func completeModuleIgnoresUnreachableApplicationDeclarations() throws {
  let plan = try emitDafnyPlan(
    for: [
      (
        "Verified.swift",
        """
        public enum Rules {
          //@ pure
          //@ verify
          //@ ensures \\result == value
          public static func identity(value: Int) -> Int {
            value
          }
        }
        """
      ),
      (
        "Application.swift",
        """
        public protocol WordGameService {
          //@ extern
          //@ ensures \\result >= 0
          func load() async throws -> Int
        }

        public struct ApplicationState {
          public let service: any WordGameService
          public let route: AppRoute
        }
        """
      ),
    ]
  )

  #expect(plan.sources.map(\.sourcePath) == ["Verified.swift"])
  #expect(plan.sources[0].text.contains("function Rules_identity"))
  #expect(!plan.supportText.contains("WordGameService_load"))
  // The unrelated file is still part of the complete-module provenance even though none of its
  // declarations enter the proof model.
  #expect(plan.supportText.contains("Source: Application.swift"))
}

@Test
func reachableUnsupportedExternStillFailsClosed() throws {
  #expect(throws: SemanticResolutionError.self) {
    _ = try emitDafnyPlan(
      for: [
        (
          "Verified.swift",
          """
          public enum Rules {
            //@ pure
            //@ verify
            public static func current() -> Int {
              Clock.tick()
            }
          }
          """
        ),
        (
          "Clock.swift",
          """
          public protocol Clock {
            //@ extern
            static func tick() async -> Int
          }
          """
        ),
      ]
    )
  }
}

@Test
func wholeModuleProjectVerifiesCrossFileMutualRecursionInOneDafnyInvocation() throws {
  let plan = try emitDafnyPlan(
    for: [
      (
        "Even.swift",
        """
        //@ pure
        //@ verify
        //@ requires value >= 0
        //@ decreases value
        public func isEven(_ value: Int) -> Bool {
          if value == 0 {
            return true
          }
          return isOdd(value - 1)
        }
        """
      ),
      (
        "Odd.swift",
        """
        //@ pure
        //@ verify
        //@ requires value >= 0
        //@ decreases value
        public func isOdd(_ value: Int) -> Bool {
          if value == 0 {
            return false
          }
          return isEven(value - 1)
        }
        """
      ),
    ]
  )

  let root = FileManager.default.temporaryDirectory
    .appendingPathComponent("LemmaSwift-module-linkage-\(UUID().uuidString)")
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: root) }
  try plan.supportText.write(
    to: root.appendingPathComponent("__LemmaSwiftSupport.dfy"),
    atomically: true,
    encoding: .utf8
  )
  for source in plan.sources {
    let name = URL(fileURLWithPath: source.sourcePath).deletingPathExtension().lastPathComponent
    try source.text.write(
      to: root.appendingPathComponent("\(name).dfy"),
      atomically: true,
      encoding: .utf8
    )
  }
  let config = """
    includes = ["Even.dfy", "Odd.dfy", "__LemmaSwiftSupport.dfy"]

    [options]
    allow-warnings = false
    """
  let configURL = root.appendingPathComponent("dfyconfig.toml")
  try config.write(to: configURL, atomically: true, encoding: .utf8)

  let result = try DafnyRunner().verify(configurationURL: configURL)
  #expect(result.succeeded, "\(result.stdout)\n\(result.stderr)")
  #expect(result.stdout.contains("0 errors"))
  for source in plan.sources {
    #expect(source.dependencies.contains { $0.sourcePath == "Even.swift" })
    #expect(source.dependencies.contains { $0.sourcePath == "Odd.swift" })
  }
}

@Test
func wholeModuleProjectVerifiesCrossFileRecursiveCarrierValidityOnce() throws {
  let plan = try emitDafnyPlan(
    for: [
      (
        "Left.swift",
        """
        public struct Left {
          public let value: Int
          public let rights: [Right]
        }

        //@ pure
        //@ verify
        //@ requires left.rights.length > 0
        public func firstRight(_ left: Left) -> Right {
          return left.rights[0]
        }
        """
      ),
      (
        "Right.swift",
        """
        public struct Right {
          public let value: UInt8
          public let lefts: [Left]
        }
        """
      ),
    ],
    integerModel: .swiftChecked
  )

  let left = try #require(plan.sources.first { $0.sourcePath == "Left.swift" })
  let right = try #require(plan.sources.first { $0.sourcePath == "Right.swift" })
  #expect(left.text.contains("least predicate ValidLeft("))
  #expect(!left.text.contains("least predicate ValidRight("))
  #expect(right.text.contains("least predicate ValidRight("))
  #expect(!right.text.contains("least predicate ValidLeft("))

  let root = FileManager.default.temporaryDirectory
    .appendingPathComponent("LemmaSwift-recursive-carrier-linkage-\(UUID().uuidString)")
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: root) }
  try plan.supportText.write(
    to: root.appendingPathComponent("__LemmaSwiftSupport.dfy"),
    atomically: true,
    encoding: .utf8
  )
  for source in plan.sources {
    let name = URL(fileURLWithPath: source.sourcePath).deletingPathExtension().lastPathComponent
    try source.text.write(
      to: root.appendingPathComponent("\(name).dfy"),
      atomically: true,
      encoding: .utf8
    )
  }
  let configurationURL = root.appendingPathComponent("dfyconfig.toml")
  try """
  includes = ["Left.dfy", "Right.dfy", "__LemmaSwiftSupport.dfy"]

  [options]
  allow-warnings = false
  """.write(to: configurationURL, atomically: true, encoding: .utf8)

  let result = try DafnyRunner().verify(configurationURL: configurationURL)
  #expect(result.succeeded, "\(result.stdout)\n\(result.stderr)")
  #expect(result.stdout.contains("0 errors"))
  for source in plan.sources {
    #expect(source.dependencies.contains { $0.sourcePath == "Left.swift" })
    #expect(source.dependencies.contains { $0.sourcePath == "Right.swift" })
  }
}

@Test
func dafnyRejectsLoadingADeclarationTwice() throws {
  let root = FileManager.default.temporaryDirectory
    .appendingPathComponent("LemmaSwift-duplicate-owner-\(UUID().uuidString)")
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: root) }
  for name in ["First", "Second"] {
    try "function duplicate(value: int): int { value }\n".write(
      to: root.appendingPathComponent("\(name).dfy"),
      atomically: true,
      encoding: .utf8
    )
  }
  let configURL = root.appendingPathComponent("dfyconfig.toml")
  try """
  includes = ["First.dfy", "Second.dfy"]

  [options]
  allow-warnings = false
  """.write(to: configURL, atomically: true, encoding: .utf8)

  let result = try DafnyRunner().verify(configurationURL: configURL)
  #expect(!result.succeeded)
  #expect((result.stdout + result.stderr).contains("Duplicate member name"))
}

@Test
func workspaceWritesExplicitIndependentModuleProjectsAndVerifiesEachOnce() throws {
  let root = FileManager.default.temporaryDirectory
    .appendingPathComponent("LemmaSwift-module-workspace-\(UUID().uuidString)")
  defer { try? FileManager.default.removeItem(at: root) }
  for directory in ["Sources/Core", "Sources/Other", "Proofs/Core"] {
    try FileManager.default.createDirectory(
      at: root.appendingPathComponent(directory),
      withIntermediateDirectories: true
    )
  }
  try """
  //@ pure
  //@ verify
  //@ requires right != 0
  public func quotient(_ left: Int, _ right: Int) -> Int {
    left / right
  }
  """.write(
    to: root.appendingPathComponent("Sources/Core/Arithmetic.swift"),
    atomically: true,
    encoding: .utf8
  )
  try """
  //@ pure
  //@ verify
  //@ requires divisor != 0
  public func delegated(_ value: Int, _ divisor: Int) -> Int {
    quotient(value, divisor)
  }
  """.write(
    to: root.appendingPathComponent("Sources/Core/Caller.swift"),
    atomically: true,
    encoding: .utf8
  )
  // The same Dafny-facing name is legal in another configured module because its project is
  // verified independently.
  try """
  //@ pure
  //@ verify
  public func quotient(_ left: Int, _ right: Int) -> Int {
    left + right
  }
  """.write(
    to: root.appendingPathComponent("Sources/Other/Arithmetic.swift"),
    atomically: true,
    encoding: .utf8
  )
  try "method Stale() {}\n".write(
    to: root.appendingPathComponent("Proofs/Core/Stale.dfy"),
    atomically: true,
    encoding: .utf8
  )

  let configuration = try LemmaSwiftConfiguration.parse(
    """
    version = 1
    [[modules]]
    name = "Core"
    sourceRoot = "Sources/Core"
    proofRoot = "Proofs/Core"

    [[modules]]
    name = "Other"
    sourceRoot = "Sources/Other"
    proofRoot = "Proofs/Other"
    """,
    baseDirectory: root
  )
  let report = try ProofWorkspaceGenerator(
    configuration: configuration,
    moduleRenderer: workspaceModuleRenderer
  ).regenerate()

  #expect(
    report.configURLs == [
      root.appendingPathComponent("Proofs/Core/dfyconfig.toml"),
      root.appendingPathComponent("Proofs/Other/dfyconfig.toml"),
    ])
  let coreConfig = try String(contentsOf: report.configURLs[0], encoding: .utf8)
  #expect(coreConfig.contains("Arithmetic.dfy"))
  #expect(coreConfig.contains("Caller.dfy"))
  #expect(coreConfig.contains("__LemmaSwiftSupport.dfy"))
  #expect(!coreConfig.contains(".dfy.gen"))
  #expect(!coreConfig.contains("Stale.dfy"))
  #expect(!coreConfig.contains("**/*.dfy"))

  let coreSupport = try String(
    contentsOf: root.appendingPathComponent("Proofs/Core/__LemmaSwiftSupport.dfy"),
    encoding: .utf8
  )
  #expect(coreSupport.components(separatedBy: "function JSTruncDiv").count - 1 == 1)

  for configURL in report.configURLs {
    let result = try DafnyRunner().verify(configurationURL: configURL)
    #expect(result.succeeded, "\(configURL.path)\n\(result.stdout)\n\(result.stderr)")
  }

  let manifest = try ProofManifest.load(from: report.manifestURL)
  #expect(manifest.modules.map(\.moduleName) == ["Core", "Other"])
  let caller = try #require(
    manifest.entries.first { $0.sourcePath.hasSuffix("Sources/Core/Caller.swift") }
  )
  #expect(caller.dependencies.contains { $0.relativeSourcePath == "Arithmetic.swift" })
  #expect(try ProofWorkspaceFreshnessChecker(configuration: configuration).check().isFresh)

  let arithmeticURL = root.appendingPathComponent("Sources/Core/Arithmetic.swift")
  let arithmetic = try String(contentsOf: arithmeticURL, encoding: .utf8)
  try arithmetic.replacingOccurrences(of: "left / right", with: "0 + left / right").write(
    to: arithmeticURL,
    atomically: true,
    encoding: .utf8
  )
  let stale = try ProofWorkspaceFreshnessChecker(configuration: configuration).check()
  let staleCaller = try #require(
    stale.results.first { $0.sourcePath.hasSuffix("Sources/Core/Caller.swift") }
  )
  #expect(staleCaller.issues.contains(.staleDependencyHash))
  #expect(
    stale.results.first { $0.sourcePath.hasSuffix("Sources/Other/Arithmetic.swift") }?.isFresh
      == true
  )
  #expect(stale.moduleResults.first { $0.moduleName == "Core" }?.isFresh == false)
  #expect(stale.moduleResults.first { $0.moduleName == "Other" }?.isFresh == true)
}

@Test
func emitsCallsBetweenVerifiedFunctions() throws {
  let dafny = try emitDafny(
    for: """
      public enum Rules {
        //@ contract Clamps a count to a maximum.
        //@ pure
        //@ verify
        //@ requires value >= 0
        //@ requires limit >= 0
        //@ ensures \\result <= limit
        public static func clamped(value: Int, limit: Int) -> Int {
          if value >= limit {
            return limit
          } else {
            return value
          }
        }

        //@ contract Delegates to the clamp rule.
        //@ pure
        //@ verify
        //@ requires completed >= 0
        //@ requires maximum >= 1
        //@ ensures \\result <= maximum
        public static func attemptNumber(completed: Int, maximum: Int) -> Int {
          return Rules.clamped(value: completed, limit: maximum)
        }
      }
      """
  )
  // The call is emitted by the callee's Dafny name, not its symbol ID, which is not an identifier.
  #expect(dafny.contains("Rules_clamped(completed, maximum)"))
  #expect(!dafny.contains("Core::"))
}

@Test
func refusesCallsItCannotName() throws {
  // An unknown callee is refused at resolution rather than emitted as a name that would not
  // resolve in Dafny — the tool must not produce a proof about a function it never saw.
  let source = """
    public enum Rules {
      //@ contract Calls something that does not exist.
      //@ pure
      //@ verify
      //@ requires value >= 0
      //@ ensures \\result >= 0
      public static func broken(value: Int) -> Int {
        return Rules.missing(value: value)
      }
    }
    """
  #expect(throws: (any Error).self) { try emitDafny(for: source) }
}

@Test
func emitsValueReturningMethodCallsAsStatements() throws {
  let dafny = try emitDafny(
    for: """
      public enum Rules {
        //@ contract Adds one through a mutable implementation.
        //@ verify
        //@ requires value < Int.max
        //@ ensures \\result == value + 1
        public static func bumped(value: Int) -> Int {
          var result = value
          result = result + 1
          return result
        }

        //@ contract Calls a verified declaration that needs method form.
        //@ verify
        //@ requires value < Int.max
        //@ ensures \\result == value + 1
        public static func viaMethod(value: Int) -> Int {
          let result = Rules.bumped(value: value)
          return result
        }
      }
      """
  )

  #expect(dafny.contains("method Rules_bumped"))
  #expect(dafny.contains("method Rules_viaMethod"))
  #expect(dafny.contains("var result: int;"))
  #expect(dafny.contains("result := Rules_bumped(value);"))
}

@Test
func liftsNestedMethodCallsIntoLeftToRightTemporaries() throws {
  let dafny = try emitDafny(
    for: """
      //@ verify
      public func stepped(_ value: Int) -> Int {
        var result = value
        result = result + 1
        return result
      }

      //@ pure
      //@ verify
      public func added(_ left: Int, _ right: Int) -> Int {
        left + right
      }

      //@ verify
      public func nested(_ left: Int, _ right: Int) -> Int {
        return added(stepped(stepped(left)), stepped(right))
      }
      """,
    integerModel: .mathematical
  )

  let first = try #require(dafny.range(of: "callResult0 := stepped(left);"))
  let second = try #require(dafny.range(of: "callResult1 := stepped(callResult0);"))
  let third = try #require(dafny.range(of: "callResult2 := stepped(right);"))
  let final = try #require(dafny.range(of: "return added(callResult1, callResult2);"))
  #expect(first.lowerBound < second.lowerBound)
  #expect(second.lowerBound < third.lowerBound)
  #expect(third.lowerBound < final.lowerBound)

  let result = try verifyDafnyText(dafny)
  #expect(result.succeeded, "\(result.stdout)\n\(result.stderr)")
}

@Test
func liftedMethodCallsPreserveShortCircuitingAndLoopConditionOrder() throws {
  let dafny = try emitDafny(
    for: """
      //@ verify
      //@ ensures \\result == (left < right)
      public func isBelow(_ left: Int, _ right: Int) -> Bool {
        var observed = left
        observed = observed + 0
        return observed < right
      }

      //@ verify
      public func bothBelow(_ first: Int, _ second: Int, _ limit: Int) -> Bool {
        return isBelow(first, limit) && isBelow(second, limit)
      }

      //@ verify
      //@ requires limit >= 0
      public func count(to limit: Int) -> Int {
        var index = 0
        //@ invariant 0 <= index
        //@ decreases limit - index
        while isBelow(index, limit) {
          //@ assert index < limit
          index = index + 1
        }
        return index
      }
      """,
    integerModel: .mathematical
  )

  #expect(dafny.contains("if callResult"))
  #expect(dafny.contains("while true"))
  let conditionCalls = dafny.components(separatedBy: "isBelow(index, limit)").count - 1
  #expect(conditionCalls == 1, "the loop condition remains inside the iteration")

  let result = try verifyDafnyText(dafny)
  #expect(result.succeeded, "\(result.stdout)\n\(result.stderr)")
}

@Test
func rejectsAMisspelledArgumentLabel() throws {
  let source = """
    public enum Rules {
      //@ contract Identity.
      //@ pure
      //@ verify
      //@ requires value >= 0
      //@ ensures \\result >= 0
      public static func identity(value: Int) -> Int {
        return value
      }

      //@ contract Calls with the wrong label.
      //@ pure
      //@ verify
      //@ requires value >= 0
      //@ ensures \\result >= 0
      public static func caller(value: Int) -> Int {
        return Rules.identity(amount: value)
      }
    }
    """
  #expect(throws: (any Error).self) { try emitDafny(for: source) }
}

@Test
func emitsQuantifiedContractsOverSequenceContents() throws {
  let dafny = try emitDafny(
    for: """
      public enum Rules {
        //@ contract The first value, when every value is non-negative.
        //@ pure
        //@ verify
        //@ requires values.length >= 1
        //@ requires forall(i, 0 <= i && i < values.length ==> values[i] >= 0)
        //@ ensures \\result >= 0
        public static func head(values: [Int]) -> Int {
          return values[0]
        }
      }
      """
  )
  // The binder is an unbounded int — a quantified index is not a value the program holds — and
  // the whole quantifier is parenthesised so Dafny's `::` cannot swallow a following conjunct.
  #expect(dafny.contains("(forall i: int :: "))
  #expect(dafny.contains("values[i] >= 0"))
}

@Test
func emitsTypedQuantifiersAndBodyPrefixIntegerRefinements() throws {
  let dafny = try emitDafny(
    for: """
      public func countUp(to limit: Int) -> Int {
        //@ verify
        //@ type limit nat
        //@ type index nat
        //@ type \\result nat
        //@ ensures forall(value: nat, value < \\result ==> value < limit)
        var index = 0
        while index < limit {
          //@ invariant index <= limit
          index = index + 1
        }
        return index
      }
      """,
    integerModel: .mathematical
  )

  #expect(dafny.contains("method countUp(limit: nat) returns (res: nat)"))
  #expect(dafny.contains("var index: nat := 0;"))
  #expect(dafny.contains("forall value: nat ::"))
}

@Test
func rejectsTypeRefinementsThatWouldBeIgnored() {
  #expect(throws: (any Error).self) {
    try emitDafny(
      for: """
        //@ verify
        //@ type missing nat
        public func identity(_ value: Int) -> Int { value }
        """
    )
  }
  #expect(throws: (any Error).self) {
    try emitDafny(
      for: """
        //@ verify
        //@ type flag nat
        public func identity(_ flag: Bool) -> Bool { flag }
        """
    )
  }
}

@Test
func refusesQuantifiersOutsideAContract() throws {
  // A quantifier is a specification form. Allowing one in a body would imply the program can
  // evaluate it, which Swift cannot.
  let source = """
    public enum Rules {
      //@ contract Tries to quantify in a body.
      //@ pure
      //@ verify
      //@ requires value >= 0
      //@ ensures \\result >= 0
      public static func broken(value: Int) -> Int {
        return forall(i, i >= 0)
      }
    }
    """
  #expect(throws: (any Error).self) { try emitDafny(for: source) }
}

@Test
func emitsTheEarlyReturnShapeSwiftIsActuallyWrittenIn() throws {
  let dafny = try emitDafny(
    for: """
      public enum Rules {
        //@ contract Clamps into a range.
        //@ pure
        //@ verify
        //@ requires low <= high
        //@ ensures \\result >= low
        //@ ensures \\result <= high
        public static func clamp(value: Int, low: Int, high: Int) -> Int {
          if value < low {
            return low
          }
          if value > high {
            return high
          }
          return value
        }
      }
      """
  )
  // Two sequential early returns become nested if/else: the branch that returns leaves nothing
  // to fall through to, so the statements after it are exactly the other branch.
  #expect(dafny.contains("if (value < low) then"))
  #expect(dafny.contains("if (value > high) then"))
}

@Test
func emitsGuardAsItsNegatedBranch() throws {
  let dafny = try emitDafny(
    for: """
      public enum Rules {
        //@ contract Guards a floor, then returns the value.
        //@ pure
        //@ verify
        //@ requires low >= 0
        //@ ensures \\result >= low
        public static func atLeast(value: Int, low: Int) -> Int {
          guard value >= low else {
            return low
          }
          return value
        }
      }
      """
  )
  // `guard c else { ... }` is `if !c { ... }` with the same proof, so it is desugared in the
  // parser rather than carried through every later stage as its own form.
  #expect(dafny.contains("if (!(value >= low)) then"))
}

@Test
func emitsAMethodWhenTheBodyReassignsALocal() throws {
  let dafny = try emitDafny(
    for: """
      public enum Rules {
        //@ contract Adds a bonus when the score clears the bar.
        //@ verify
        //@ requires score >= 0
        //@ requires score <= 1000
        //@ ensures \\result >= score
        public static func awarded(score: Int) -> Int {
          var total = score
          if score >= 100 {
            total = score + 10
          }
          return total
        }
      }
      """
  )
  // Dafny functions are expressions, so reassignment forces a method — and `\result` becomes
  // the named out-parameter rather than the function applied to itself.
  #expect(dafny.contains("method Rules_awarded(score: int) returns (res: int)"))
  #expect(dafny.contains("ensures (res >= score)"))
  #expect(dafny.contains("total := AddInt64(score, 10);"))
  #expect(dafny.contains("return total;"))
  #expect(!dafny.contains("lemmaResult"))
  #expect(!dafny.contains("res := total;\n    return;"))
}

@Test
func emitsFunctionByMethodWhenPureIsExplicitOnAStatementBody() throws {
  let dafny = try emitDafny(
    for: """
      public enum Rules {
        //@ contract Keeps a statement implementation callable from specifications.
        //@ pure
        //@ verify
        //@ requires score >= 0
        //@ ensures \\result >= score
        public static func awarded(score: Int) -> Int {
          var total = score
          total = score + 1
          return total
        }
      }
      """,
    integerModel: .mathematical
  )

  #expect(dafny.contains("function Rules_awarded(score: int): int"))
  #expect(dafny.contains("\n  }\n  by method {"))
  #expect(dafny.contains("total := (score + 1);"))
  #expect(dafny.contains("return total;"))
  #expect(!dafny.contains("method Rules_awarded"))
  #expect(dafny.contains("lemma Rules_awarded_ensures(score: int)"))
  #expect(dafny.contains("ensures (Rules_awarded(score) >= score)"))
}

@Test
func freshensPureCompanionLemmasAwayFromSourceDeclarations() throws {
  let dafny = try emitDafny(
    for: """
      public enum Rules {
        //@ pure
        //@ verify
        //@ ensures \\result == value
        public static func value(_ value: Int) -> Int {
          value
        }

        //@ pure
        //@ verify
        public static func value_ensures(_ value: Int) -> Int {
          value
        }
      }
      """,
    integerModel: .mathematical
  )

  #expect(dafny.contains("function Rules_value_ensures(value: int): int"))
  #expect(dafny.contains("lemma Rules_value_ensures'(value: int)"))
}

@Test
func freshensMethodResultAwayFromSourceBindings() throws {
  let dafny = try emitDafny(
    for: """
      public enum Rules {
        //@ contract Uses the preferred result spelling as a source parameter.
        //@ verify
        //@ ensures \\result == res
        public static func adjusted(res: Int) -> Int {
          var total = res
          total = res
          return total
        }

        //@ contract Uses the preferred result spelling only as a local assignment target.
        //@ verify
        //@ ensures \\result == value
        public static func assigned(value: Int) -> Int {
          var res = value
          res = value
          return value
        }
      }
      """,
    integerModel: .mathematical
  )

  #expect(dafny.contains("method Rules_adjusted(res: int) returns (res': int)"))
  #expect(dafny.contains("ensures (res' == res)"))
  #expect(dafny.contains("return total;"))
  #expect(dafny.contains("method Rules_assigned(value: int) returns (res': int)"))
}

@Test
func freshensMethodResultAwayFromSpecificationBinders() throws {
  let dafny = try emitDafny(
    for: """
      public enum Rules {
        //@ contract Keeps a quantified res distinct from the method result.
        //@ verify
        //@ requires value >= 0
        //@ ensures forall(res, res >= 0 ==> \\result >= 0)
        public static func nonnegative(value: Int) -> Int {
          var total = value
          total = value
          return total
        }
      }
      """,
    integerModel: .mathematical
  )

  #expect(dafny.contains("method Rules_nonnegative(value: int) returns (res': int)"))
  #expect(dafny.contains("(forall res: int :: ((res >= 0) ==> (res' >= 0)))"))
}

@Test
func freshensMethodResultAwayFromCalledDeclarations() throws {
  let dafny = try emitDafny(
    for: """
      //@ contract A declaration whose name is the preferred method result spelling.
      //@ pure
      //@ verify
      //@ ensures \\result == value
      public func res(_ value: Int) -> Int {
        return value
      }

      //@ contract Calls res from a statement-form body.
      //@ verify
      //@ ensures \\result == value
      public func caller(_ value: Int) -> Int {
        var total = value
        total = res(total)
        return total
      }
      """,
    integerModel: .mathematical
  )

  #expect(dafny.contains("function res(value: int): int"))
  #expect(dafny.contains("method caller(value: int) returns (res': int)"))
  #expect(dafny.contains("total := res(total);"))
  #expect(dafny.contains("return total;"))
}

@Test
func emitsTailCallsToValueReturningMethods() throws {
  let dafny = try emitDafny(
    for: """
      public enum Rules {
        //@ contract Reassigns, so it becomes a method.
        //@ verify
        //@ requires value >= 0
        //@ ensures \\result >= 0
        public static func bumped(value: Int) -> Int {
          var total = value
          if value >= 1 {
            total = value
          }
          return total
        }

        //@ contract Tries to call it.
        //@ verify
        //@ requires value >= 0
        //@ ensures \\result >= 0
        public static func caller(value: Int) -> Int {
          return Rules.bumped(value: value)
        }
      }
      """)
  #expect(dafny.contains("method Rules_bumped"))
  #expect(dafny.contains("method Rules_caller"))
  #expect(dafny.contains("res := Rules_bumped(value);\n    return;"))
}

@Test
func emitsLoopsWithTheInvariantsWrittenAboveThem() throws {
  let dafny = try emitDafny(
    for: """
      public enum Rules {
        //@ contract Counts how many values clear the bar.
        //@ verify
        //@ requires bar >= 0
        //@ ensures \\result >= 0
        //@ ensures \\result <= values.length
        public static func countAtLeast(values: [Int], bar: Int) -> Int {
          var index = 0
          var count = 0
          //@ invariant 0 <= index && index <= values.length
          while index < values.count {
            //@ invariant 0 <= count && count <= index
            //@ decreases values.length - index
            if values[index] >= bar {
              count = count + 1
            }
            index = index + 1
          }
          return count
        }
      }
      """
  )
  // Leading and body-prefix clauses describe the same loop and compose in source order.
  #expect(dafny.contains("while (index < |values|)"))
  #expect(dafny.contains("invariant (0 <= index)\n      invariant (index <= |values|)"))
  #expect(dafny.contains("invariant (0 <= count)\n      invariant (count <= index)"))
  #expect(dafny.contains("decreases "))
  // A loop forces the statement form, while indexing remains native Dafny syntax.
  #expect(dafny.contains("method Rules_countAtLeast"))
  #expect(dafny.contains("values[index]"))
}

@Test
func givesTheEnclosingLoopPrecedenceAtTheNestedLoopAttachmentOverlap() throws {
  let dafny = try emitDafny(
    for: """
      //@ verify
      public func nested(_ limit: Int) -> Int {
        var outer = 0
        while outer < limit {
          //@ invariant outer <= limit
          while outer < limit {
            //@ invariant outer >= 0
            outer = outer + 1
          }
        }
        return outer
      }
      """,
    integerModel: .mathematical
  )

  let outerInvariant = dafny.range(of: "invariant (outer <= limit)")
  let innerLoop = dafny.range(
    of: "while (outer < limit)",
    options: [],
    range: dafny.range(of: "while (outer < limit)")!.upperBound..<dafny.endIndex
  )
  let innerInvariant = dafny.range(of: "invariant (outer >= 0)")
  #expect(outerInvariant != nil)
  #expect(innerLoop != nil)
  #expect(innerInvariant != nil)
  #expect(outerInvariant!.upperBound < innerLoop!.lowerBound)
  #expect(innerLoop!.upperBound < innerInvariant!.lowerBound)
}

@Test
func givesTheEnclosingFunctionPrecedenceForBodyPrefixDecreases() throws {
  let dafny = try emitDafny(
    for: """
      //@ pure
      //@ verify
      public func countdown(_ limit: Int) -> Int {
        //@ decreases limit
        while limit < 0 {
          //@ decreases 0 - limit
          return limit
        }
        return limit
      }
      """,
    integerModel: .mathematical
  )

  let functionMeasure = try #require(dafny.range(of: "decreases limit"))
  let loop = try #require(dafny.range(of: "while (limit < 0)"))
  let loopMeasure = try #require(dafny.range(of: "decreases (0 - limit)"))
  #expect(functionMeasure.upperBound < loop.lowerBound)
  #expect(loop.upperBound < loopMeasure.lowerBound)
}

@Test
func emitsProofStepsWrittenInsideABody() throws {
  let dafny = try emitDafny(
    for: """
      public enum Rules {
        //@ contract Doubles a bounded count, stepping through the proof.
        //@ pure
        //@ verify
        //@ requires value >= 0
        //@ requires value <= 100
        //@ ensures \\result >= value
        public static func doubled(value: Int) -> Int {
          var total = value
          //@ assert total >= 0
          total = total + value
          //@ assert total >= value
          return total
        }
      }
      """
  )
  // A proof step written above a statement runs before it, so it becomes a statement of its own.
  #expect(dafny.contains("assert (total >= 0);"))
  #expect(dafny.contains("assert (total >= value);"))
}

@Test
func marksAssumptionsAsDeliberateAxioms() throws {
  let dafny = try emitDafny(
    for: """
      public enum Rules {
        //@ contract Takes a bound on trust.
        //@ pure
        //@ verify
        //@ requires value >= 0
        //@ ensures \\result >= 0
        public static func trusted(value: Int) -> Int {
          var total = value
          //@ assume total <= 100
          total = total
          return total
        }
      }
      """
  )
  // `{:axiom}` records the assumption as deliberate. Without it Dafny warns, and the workspace
  // treats warnings as errors — the attribute is what keeps `assume` usable and explicit.
  #expect(dafny.contains("assume {:axiom} (total <= 100);"))
}

@Test
func emitsUserDefinedStructsAsDatatypesCarryingTheirFieldsObligations() throws {
  let dafny = try emitDafny(
    for: """
      public struct Score {
        public let made: Int
        public let total: Int
      }

      public enum Rules {
        //@ contract How many guesses are still available.
        //@ pure
        //@ verify
        //@ requires score.made >= 0
        //@ requires score.made <= score.total
        //@ ensures \\result >= 0
        public static func remaining(score: Score) -> Int {
          return score.total - score.made
        }
      }
      """
  )
  #expect(dafny.contains("datatype Score = Score(made: int, total: int)"))
  #expect(dafny.contains("score.total"))
  // A Dafny datatype's fields are unbounded, so Swift's bounds have to cross the type boundary
  // explicitly — without this, arithmetic on a field cannot be shown to stay in range.
  #expect(
    dafny.contains(
      "requires (InInt64(score.made))\n    requires (InInt64(score.total))"
    ))
}

@Test
func emitsSynthesizedMemberwiseStructConstruction() throws {
  let dafny = try emitDafny(
    for: """
      public struct Score {
        public let made: Int
        public let total: Int
      }

      public enum Rules {
        //@ contract Constructs the structural value Swift's memberwise initializer constructs.
        //@ pure
        //@ verify
        //@ ensures \\result.made == made
        //@ ensures \\result.total == total
        public static func score(made: Int, total: Int) -> Score {
          return Score(made: made, total: total)
        }
      }
      """
  )

  #expect(dafny.contains("datatype Score = Score(made: int, total: int)"))
  #expect(dafny.contains("Score(made, total)"))
}

@Test
func provesAssertedSequenceEqualityThroughNativeExtensionality() throws {
  let dafny = try emitDafny(
    for: """
      public enum Rules {
        //@ contract Reassembles pointwise equality into value equality.
        //@ pure
        //@ verify
        //@ requires left.length == right.length
        //@ requires forall(i, 0 <= i && i < left.length ==> left[i] == right[i])
        //@ ensures \\result
        public static func same(left: [Int], right: [Int]) -> Bool {
          var witness = 0
          witness = witness
          //@ assert left == right
          return left == right
        }
      }
      """
  )

  #expect(dafny.contains("assert (left == right);"))
  #expect(!dafny.contains("SeqIndex"))
  #expect(!dafny.contains("SeqExtensional"))
}

@Test
func resolvesNestedNominalFieldsBeforeConstructingThem() throws {
  // Both declarations have to exist before either field is resolved: `Ledger` contains an array
  // of the user-defined `Score` type, and then the verified function constructs both layers.
  let dafny = try emitDafny(
    for: """
      public struct Score {
        public let value: Int
      }

      public struct Ledger {
        public let scores: [Score]
      }

      public enum Rules {
        //@ contract Constructs a nested nominal value.
        //@ pure
        //@ verify
        //@ ensures \\result.scores.length == 1
        //@ ensures \\result.scores[0].value == value
        public static func ledger(value: Int) -> Ledger {
          return Ledger(scores: [Score(value: value)])
        }
      }
      """
  )

  #expect(dafny.contains("datatype Score = Score(value: int)"))
  #expect(dafny.contains("datatype Ledger = Ledger(scores: seq<Score>)"))
  #expect(dafny.contains("Ledger([Score(value)])"))
}

@Test
func refusesStructuralConstructionWhenSwiftDeclaresAnInitializer() throws {
  let source = """
    public struct Score {
      public let made: Int
      public let total: Int

      public init(made: Int, total: Int) {
        self.made = 0
        self.total = 0
      }
    }

    public enum Rules {
      //@ contract Must not erase the custom initializer's behavior.
      //@ pure
      //@ verify
      public static func score(made: Int, total: Int) -> Score {
        return Score(made: made, total: total)
      }
    }
    """

  #expect(throws: (any Error).self) { try emitDafny(for: source) }
}

@Test
func refusesStructuralConstructionWhenAnExtensionDeclaresTheInitializer() throws {
  let source = """
    public struct Score {
      public let made: Int
      public let total: Int
    }

    extension Score {
      public init(made: Int, total: Int) {
        self.made = 0
        self.total = 0
      }
    }

    public enum Rules {
      //@ contract Must see initializers declared outside the primary struct body too.
      //@ pure
      //@ verify
      public static func score(made: Int, total: Int) -> Score {
        return Score(made: made, total: total)
      }
    }
    """

  #expect(throws: (any Error).self) { try emitDafny(for: source) }
}

@Test
func refusesNamedTypesTheModuleDoesNotDeclare() throws {
  // An undeclared type has no datatype to refer to. Spelling it would claim a meaning nothing
  // in this module established.
  let source = """
    public enum Rules {
      //@ contract Takes text.
      //@ pure
      //@ verify
      //@ ensures \\result >= 0
      public static func length(puzzle: Puzzle) -> Int {
        return 0
      }
    }
    """
  #expect(throws: (any Error).self) { try emitDafny(for: source) }
}

@Test
func emitsInstanceMethodsAsFunctionsOfTheirReceiver() throws {
  let dafny = try emitDafny(
    for: """
      public struct Score {
        public let made: Int
        public let total: Int

        //@ contract How many guesses are still available.
        //@ pure
        //@ verify
        //@ requires self.made >= 0
        //@ requires self.made <= self.total
        //@ ensures \\result >= 0
        public func remaining() -> Int {
          return self.total - self.made
        }
      }
      """
  )
  // A prover has no notion of a receiver, so the method is verified as a function of the value it
  // is called on — sound precisely because the subset admits only immutable structs.
  #expect(dafny.contains("function Score_remaining(self: Score): int"))
  #expect(
    dafny.contains(
      "requires (InInt64(self.made))\n    requires (InInt64(self.total))"
    ))
  #expect(dafny.contains("SubtractInt64(self.total, self.made)"))
}

@Test
func dispatchesInstanceMethodsAndComputedPropertiesOnTheirReceiver() throws {
  let dafny = try emitDafny(
    for: """
      public struct Score {
        public let made: Int
        public let total: Int

        //@ contract Guesses still available.
        //@ pure
        //@ verify
        //@ requires self.made >= 0
        //@ requires self.made <= self.total
        //@ ensures \\result >= 0
        public func remaining() -> Int {
          return self.total - self.made
        }

        //@ contract Guesses still available, as a property.
        //@ pure
        //@ verify
        //@ requires self.made >= 0
        //@ requires self.made <= self.total
        //@ ensures \\result >= 0
        public var left: Int {
          return self.total - self.made
        }
      }

      public enum Rules {
        //@ contract Calls the method.
        //@ pure
        //@ verify
        //@ requires score.made >= 0
        //@ requires score.made <= score.total
        //@ ensures \\result >= 0
        public static func viaMethod(score: Score) -> Int {
          return score.remaining()
        }

        //@ contract Reads the property.
        //@ pure
        //@ verify
        //@ requires score.made >= 0
        //@ requires score.made <= score.total
        //@ ensures \\result >= 0
        public static func viaProperty(score: Score) -> Int {
          return score.left
        }
      }
      """
  )
  // The receiver becomes the leading argument in both spellings.
  #expect(dafny.contains("Score_remaining(score)"))
  #expect(dafny.contains("Score_left(score)"))
  #expect(dafny.contains("function Score_remaining(self: Score): int"))
  #expect(dafny.contains("function Score_left(self: Score): int"))
}

@Test
func resolvesImplicitSelfComputedPropertyReferences() throws {
  let dafny = try emitDafny(
    for: """
      public enum WindowAction: Equatable {
        case maximize
        case grid
        case move

        //@ contract Grid actions cycle.
        //@ pure
        //@ verify
        //@ ensures \\result <==> self == WindowAction.grid
        public var positionCycles: Bool {
          switch self {
          case .grid: return true
          default: return false
          }
        }

        //@ contract Cycling actions and maximize receive overlap offsets.
        //@ pure
        //@ verify
        //@ ensures \\result <==> self != WindowAction.move
        public var overlapOffsetApplies: Bool {
          return positionCycles || self == .maximize
        }

        //@ contract A local shadows an instance member with the same name.
        //@ pure
        //@ verify
        //@ ensures !\\result
        public var locallyShadowed: Bool {
          let positionCycles = false
          return positionCycles
        }
      }

      public struct Score {
        public let total: Int

        //@ contract An unqualified stored property still denotes self.total.
        //@ pure
        //@ verify
        //@ ensures \\result == self.total
        public var copiedTotal: Int {
          return total
        }
      }
      """,
    integerModel: .mathematical
  )

  #expect(dafny.contains("WindowAction_positionCycles(self)"))
  #expect(
    dafny.contains(
      "(WindowAction_positionCycles(self) || (self == WindowAction_maximize()))"
    ))
  #expect(dafny.contains("function WindowAction_locallyShadowed(self: WindowAction): bool"))
  #expect(dafny.contains("var positionCycles := false;"))
  #expect(dafny.contains("function Score_copiedTotal(self: Score): int"))
  #expect(dafny.contains("\n    self.total\n"))
  let verification = try verifyDafnyText(dafny)
  #expect(verification.succeeded, Comment(rawValue: verification.stdout + verification.stderr))
}

@Test
func keepsMethodAndComputedPropertySourceSpellingsDistinct() {
  #expect(throws: (any Error).self) {
    try emitDafny(
      for: """
        public struct Score {
          //@ pure
          //@ verify
          public func remaining() -> Int { return 1 }
        }

        public enum Rules {
          //@ pure
          //@ verify
          public static func methodValue(_ score: Score) -> Int {
            return score.remaining
          }
        }
        """
    )
  }

  #expect(throws: (any Error).self) {
    try emitDafny(
      for: """
        public struct Score {
          //@ pure
          //@ verify
          public var remaining: Int { return 1 }
        }

        public enum Rules {
          //@ pure
          //@ verify
          public static func calledProperty(_ score: Score) -> Int {
            return score.remaining()
          }
        }
        """
    )
  }
}

@Test
func emitsAComputedPropertyWithBodyPrefixAnnotations() throws {
  let dafny = try emitDafny(
    for: """
      public struct Score {
        public let total: Int

        public var doubled: Int {
          //@ pure
          //@ verify
          //@ ensures \\result == self.total * 2
          return self.total * 2
        }
      }
      """,
    integerModel: .mathematical
  )

  #expect(dafny.contains("function Score_doubled(self: Score): int"))
  #expect(dafny.contains("lemma Score_doubled_ensures(self: Score)"))
  #expect(dafny.contains("ensures (Score_doubled(self) == (self.total * 2))"))
}

@Test
func admitsStringsOnlyOverASCIIAndSaysSo() throws {
  let dafny = try emitDafny(
    for: """
      public enum Rules {
        //@ contract A guess is complete when it is as long as the answer.
        //@ pure
        //@ verify
        //@ ensures \\result <==> guess.length == answer.length
        public static func isComplete(guess: String, answer: String) -> Bool {
          return guess.count == answer.count
        }
      }
      """
  )
  #expect(dafny.contains("guess: string"))
  // Dafny's `string` compares code units; Swift's `String` compares canonical equivalence. Those
  // agree exactly on ASCII, so the restriction is an obligation the caller discharges, not an
  // assumption made quietly — and over ASCII `|s|` really is Swift's `count`.
  #expect(dafny.contains("guess[lemmaIndex0] as int < 128"))
  #expect(dafny.contains("(|guess| == |answer|)"))
}

@Test
func emitsAndVerifiesPlainASCIIStringLiterals() throws {
  let dafny = try emitDafny(
    for: #"""
      public enum Label {
        case primary
        case fallback

        //@ contract The shipped labels retain their exact spellings.
        //@ pure
        //@ verify
        //@ ensures \result == "primary" <==> self == Label.primary
        //@ ensures \result == "fallback" <==> self == Label.fallback
        public var name: String {
          switch self {
          case .primary: return "primary"
          case .fallback: return "fallback"
          }
        }

        //@ contract The optional legacy label remains an explicitly injected string.
        //@ pure
        //@ verify
        //@ ensures \result == "main" <==> self == Label.primary
        //@ ensures \result == nil <==> self == Label.fallback
        public var alias: String? {
          switch self {
          case .primary: return "main"
          case .fallback: return nil
          }
        }

        //@ contract The empty literal is still a represented ASCII string.
        //@ pure
        //@ verify
        //@ ensures \result == ""
        public static func empty() -> String { return "" }
      }
      """#
  )

  #expect(dafny.contains("function Label_name(self: Label): string"))
  #expect(dafny.contains("case Label_primary =>\n        \"primary\""))
  #expect(dafny.contains("case Label_fallback =>\n        \"fallback\""))
  #expect(dafny.contains("function Label_alias(self: Label): Option<string>"))
  #expect(dafny.contains("case Label_primary =>\n        Some(\"main\")"))
  #expect(dafny.contains("function Label_empty(): string"))
  let verification = try verifyDafnyText(dafny)
  #expect(verification.succeeded, Comment(rawValue: verification.stdout + verification.stderr))
}

@Test
func rejectsStringLiteralsOutsideThePlainASCIIBoundary() {
  // `\n` left this list when Stage 2 admitted decoded escapes, and interpolation left it with
  // the higher text APIs; the boundary is the value domain itself — non-ASCII scalars and
  // carriage return stay outside under the default profile.
  for body in [#""café""#, #""line\rfeed""#] {
    #expect(throws: (any Error).self) {
      try emitDafny(
        for: """
          public enum Label {
            //@ pure
            //@ verify
            public static func text(_ value: Int) -> String {
              return \(body)
            }
          }
          """
      )
    }
  }
}

@Test
func emitsTrustedDeclarationsAsAxiomsAndRecordsThem() throws {
  let dafny = try emitDafny(
    for: """
      public protocol Clock {
        //@ extern
        //@ contract The current tick, never negative.
        //@ ensures \\result >= 0
        static func tick() -> Int
      }

      public enum Rules {
        //@ contract Returns the trusted clock tick.
        //@ pure
        //@ verify
        //@ ensures \\result >= 0
        //@ ensures Clock.tick() >= 0
        public static func next() -> Int {
          return 0
        }
      }
      """
  )
  // `//@ extern` used to parse and then do nothing at all: no axiom, no record, a contract that
  // constrained no caller. It is now the one place a generated proof asserts without checking.
  #expect(dafny.contains("function {:axiom} Clock_tick(): int"))
  #expect(dafny.contains("ensures (Clock_tick() >= 0)"))
  // And the artifact says so, so a reader sees the hole without consulting anything else.
  #expect(dafny.contains("TRUSTED, NOT PROVED"))
  #expect(dafny.contains("//   Clock.tick"))
}

@Test
func refusesEqualityOnATypeThatDefinesItsOwn() throws {
  // Dafny compares datatypes structurally. This `Point` compares only `x`, so two points
  // differing in `tag` are equal in Swift and different in Dafny — and `a == b ==> a.tag == b.tag`
  // would be provable here and false in the program.
  let source = """
    public struct Point: Equatable {
      public let x: Int
      public let tag: Int

      public static func == (lhs: Point, rhs: Point) -> Bool {
        return lhs.x == rhs.x
      }
    }

    public enum Rules {
      //@ contract Compares two points.
      //@ pure
      //@ verify
      //@ ensures \\result <==> a == b
      public static func same(a: Point, b: Point) -> Bool {
        return a == b
      }
    }
    """
  #expect(throws: (any Error).self) { try emitDafny(for: source) }
}

@Test
func comparesStructsWhoseEqualityIsSynthesised() throws {
  // Synthesised conformance IS structural, so Dafny's `==` models it exactly.
  let dafny = try emitDafny(
    for: """
      public struct Point: Equatable {
        public let x: Int
        public let y: Int
      }

      public enum Rules {
        //@ contract Two points are the same when both fields match.
        //@ pure
        //@ verify
        //@ ensures \\result <==> a == b
        public static func same(a: Point, b: Point) -> Bool {
          return a == b
        }
      }
      """
  )
  #expect(dafny.contains("(a == b)"))
}

@Test
func aProofStepKeepsTheDeclarationCallableFromContracts() throws {
  let dafny = try emitDafny(
    for: """
      public enum Rules {
        //@ contract Doubles, stepping through the proof.
        //@ pure
        //@ verify
        //@ requires value >= 0
        //@ requires value <= 100
        //@ ensures \\result >= value
        public static func doubled(value: Int) -> Int {
          let total = value + value
          //@ assert total >= value
          return total
        }

        //@ contract Calls it.
        //@ pure
        //@ verify
        //@ requires value >= 0
        //@ requires value <= 100
        //@ ensures \\result >= value
        public static func caller(value: Int) -> Int {
          return Rules.doubled(value: value)
        }
      }
      """
  )
  // Dafny admits a statement prefixing an expression in a function body, so a proof step does not
  // force method form — which would have made this declaration nameable in no contract at all.
  #expect(dafny.contains("function Rules_doubled(value: int): int"))
  #expect(!dafny.contains("method Rules_doubled"))
  #expect(dafny.contains("assert (total >= value);"))
  #expect(dafny.contains("Rules_doubled(value)"))
}

@Test
func refusesSwiftNamesTheEmitterWouldCollideWith() throws {
  // The backend introduces `lemmaIndex0` for compound-value obligations. A Swift parameter of the
  // same name could be captured by that generated binder and silently change the proof.
  let source = """
    public enum Rules {
      //@ contract Uses a reserved name.
      //@ pure
      //@ verify
      //@ requires lemmaIndex0 >= 0
      //@ ensures \\result >= 0
      public static func broken(lemmaIndex0: Int) -> Int {
        return lemmaIndex0
      }
    }
    """
  #expect(throws: (any Error).self) { try emitDafny(for: source) }
}

@Test
func emitsRangeForLoopsAsCountedLoops() throws {
  let dafny = try emitDafny(
    for: """
      public enum Rules {
        //@ contract Counts values at or above the bar.
        //@ pure
        //@ verify
        //@ requires bar >= 0
        //@ ensures \\result >= 0
        //@ ensures \\result <= values.length
        public static func countAtLeast(values: [Int], bar: Int) -> Int {
          var count = 0
          for index in 0..<values.count {
            //@ invariant 0 <= count && count <= index
            if values[index] >= bar {
              count = count + 1
            }
          }
          return count
        }
      }
      """
  )
  #expect(dafny.contains("for index := 0 to |values|"))
  #expect(dafny.contains("invariant (0 <= count)\n      invariant (count <= index)"))
  // A half-open range needs no extra guard: Dafny's own `for` requires lower <= upper, which is
  // exactly what Swift traps on.
  #expect(!dafny.contains("assert 0 <= |values|;"))
}

@Test
func guardsTheTrapAClosedRangeCanHitAndDafnyWouldNotCatch() throws {
  let dafny = try emitDafny(
    for: """
      public enum Rules {
        //@ contract Counts the steps from low to high inclusive.
        //@ pure
        //@ verify
        //@ requires low >= 0
        //@ requires high >= low
        //@ requires high <= 100
        //@ ensures \\result >= 0
        public static func steps(low: Int, high: Int) -> Int {
          var count = 0
          //@ invariant count == step - low
          for step in low...high {
            count = count + 1
          }
          return count
        }
      }
      """
  )
  // `5...4` traps in Swift. Lowered as `for i := 5 to 4 + 1` Dafny needs only 5 <= 5, which
  // holds — it verifies clean and the program crashes. The stricter bound is asserted.
  #expect(dafny.contains("assert low <= high;"))
  #expect(dafny.contains("for step := low to high + 1"))
}
