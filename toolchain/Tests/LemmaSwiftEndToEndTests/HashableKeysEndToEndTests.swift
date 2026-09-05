// Hashable Stage 2 (LS-09): local structs and enums as set elements and dictionary keys, on the
// evidence syntax-only extraction can establish — the synthesized, structural conformance —
// under a closed-world boundary that fails closed the way generic declarations do. These prove,
// with real Dafny, that structurally equal keys are one key (a duplicate literal element counts
// once; a replacement lands on the equal key), that enum keys and nested standard-library keys
// work, and that every declaration which could change the selected witness — a member or free
// `==`, `hash(into:)`, `hashValue`, an attribute, `#if`, a foreign import, generics — is refused
// with its reason. A Swift differential pins the same facts against the runtime.

import Foundation
import LemmaSwiftCompiler
import LemmaSwiftDafny
import LemmaSwiftSwiftFrontend
import Testing

private func resolve(_ source: String) -> SemanticResolutionResult {
  let raw = SwiftSourceFrontend().parse(
    source: source, sourcePath: "Keys.swift", moduleName: "Core")
  return SemanticResolver(defaultModuleName: "Core")
    .resolve(RawExtractionBundle(files: [raw]))
}

private func emitDafny(_ source: String) throws -> String {
  let result = resolve(source)
  let typed = try #require(
    result.module, "\(result.diagnostics.map { "\($0.code): \($0.message)" })")
  let lowered = try VerificationLowerer().lowerOrThrow(typed)
  return try DafnyBackend().emit(lowered)
}

private func verifyWithDafny(_ text: String) throws -> Bool {
  let root = FileManager.default.temporaryDirectory
    .appendingPathComponent("LemmaSwift-keys-\(UUID().uuidString)")
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: root) }
  try text.write(
    to: root.appendingPathComponent("Generated.dfy"), atomically: true, encoding: .utf8)
  let configURL = root.appendingPathComponent("dfyconfig.toml")
  try """
  includes = ["Generated.dfy"]

  [options]
  allow-warnings = false
  unicode-char = true
  """.write(to: configURL, atomically: true, encoding: .utf8)
  return try DafnyRunner().verify(configurationURL: configURL).succeeded
}

private let point = """
  public struct Point: Hashable, Sendable {
    public let x: Int
    public let y: Int
  }

  """

// MARK: - Structural keys

@Test
func structurallyEqualKeysAreOneKey() throws {
  let dafny = try emitDafny(
    point + """
    //@ verify
    //@ ensures \\result == 1
    public func oneOfTwo() -> Int {
      let points: Set<Point> = [Point(x: 1, y: 2), Point(x: 1, y: 2)]
      return points.count
    }

    //@ verify
    //@ ensures \\result.count == 1
    //@ ensures \\result[Point(1, 2)] == 7
    public func replaced() -> [Point: Int] {
      var stock: [Point: Int] = [:]
      stock[Point(x: 1, y: 2)] = 5
      stock[Point(x: 1, y: 2)] = 7
      return stock
    }

    //@ verify
    //@ ensures \\result <==> points.contains(Point(x, y))
    public func has(_ points: Set<Point>, _ x: Int, _ y: Int) -> Bool {
      return points.contains(Point(x: x, y: y))
    }
    """
  )
  #expect(dafny.contains("set<Point>"))
  #expect(dafny.contains("map<Point, int>"))
  #expect(try verifyWithDafny(dafny))
}

@Test
func enumKeysNeedNoClauseWhenPayloadFreeAndOneOtherwise() throws {
  let dafny = try emitDafny(
    """
    public enum Suit: Sendable {
      case hearts
      case spades
    }

    public enum Shape: Hashable, Sendable {
      case circle(Int)
      case square(Int)
    }

    //@ verify
    //@ ensures \\result == 2
    public func suits() -> Int {
      let suits: Set<Suit> = [.hearts, .spades, .hearts]
      return suits.count
    }

    //@ verify
    //@ ensures \\result == 2
    public func shapes() -> Int {
      let shapes: Set<Shape> = [.circle(1), .circle(1), .square(1)]
      return shapes.count
    }
    """
  )
  #expect(try verifyWithDafny(dafny))
  let undeclared = resolve(
    """
    public enum Shape: Sendable { case circle(Int) }
    //@ verify
    public func f(_ shapes: Set<Shape>) -> Int { return shapes.count }
    """
  )
  #expect(undeclared.diagnostics.contains {
    $0.code == "semantic.type.unsupported-hashable" && $0.message.contains("does not declare Hashable")
  })
}

@Test
func standardLibraryContainersOfKeysAreKeys() throws {
  let dafny = try emitDafny(
    """
    //@ verify
    //@ ensures \\result == 1
    public func rows(_ more: Set<[Int]>) -> Int {
      let rows: Set<[Int]> = [[1, 2], [1, 2]]
      return rows.count
    }

    //@ verify
    //@ ensures \\result == 2
    public func nested(_ inner: Set<Set<Int>>, _ byOptional: [Int?: Bool]) -> Int {
      let sets: Set<Set<Int>> = [[1], [2], [1]]
      return sets.count
    }
    """
  )
  #expect(dafny.contains("set<seq<int>>"))
  #expect(dafny.contains("map<Option<int>, bool>"))
  #expect(try verifyWithDafny(dafny))
}

@Test
func recursiveKeysResolve() throws {
  let dafny = try emitDafny(
    """
    public struct Node: Hashable, Sendable {
      public let children: [Node]
    }

    //@ verify
    //@ ensures \\result == nodes.count
    public func size(_ nodes: Set<Node>) -> Int { return nodes.count }
    """
  )
  #expect(dafny.contains("set<Node>"))
  #expect(try verifyWithDafny(dafny))
}

@Test
func conformanceDeclaredInAnExtensionIsVisible() {
  let result = resolve(
    """
    public struct Point: Sendable {
      public let x: Int
    }
    extension Point: Hashable {}
    //@ verify
    public func f(_ points: Set<Point>) -> Int { return points.count }
    """
  )
  #expect(result.succeeded, "\(result.diagnostics.map(\.message))")
}

// MARK: - The boundary

@Test
func declarationsThatCouldChangeTheWitnessAreRefused() {
  let use = """

    //@ verify
    public func f(_ points: Set<Point>) -> Int { return points.count }
    """
  let cases: [(source: String, reason: String)] = [
    (point + "extension Point { public static func == (a: Point, b: Point) -> Bool { return a.x == b.x } }" + use,
     "declares its own '=='"),
    (point + "public func == (a: Point, b: Point) -> Bool { return a.x == b.x }" + use,
     "declares its own '=='"),
    (point + "public func == <T: Hashable>(a: T, b: T) -> Bool { return false }" + use,
     "declares its own '=='"),
    (point + "extension Point { public func hash(into hasher: inout Hasher) { hasher.combine(x) } }" + use,
     "hash(into:)"),
    (point + "extension Point { public var hashValue: Int { return x } }" + use, "hashValue"),
    ("public struct Point: Sendable { public let x: Int }" + use, "does not declare Hashable"),
    // A property wrapper is what synthesis would hash; the attribute raises the module's
    // macro flag, which is the one mechanism that refuses it.
    ("public struct Point: Hashable, Sendable { @Clamped public var x: Int }" + use,
     "attribute or declaration macro"),
    ("import Combine\n" + point + use, "importing 'Combine'"),
    ("public struct Point<T: Hashable>: Hashable, Sendable { public let x: T }" + use,
     "unsupported type 'T'"),
    // The witnesses the review found: the standard library's `RawRepresentable` operators, a
    // local protocol's extension default, an extension of an alias, and a default on
    // `Hashable`/`Equatable` itself — each is Swift's choice over synthesis.
    ("public struct Point: Hashable, RawRepresentable, Sendable {\n"
      + "  public let rawValue: Int\n  public let y: Int\n"
      + "  public init?(rawValue: Int) { self.rawValue = rawValue; self.y = 0 }\n}" + use,
     "conforms to 'RawRepresentable'"),
    ("public protocol Keyed { var x: Int { get } }\n"
      + "public extension Keyed { static func == (a: Self, b: Self) -> Bool { return a.x == b.x } }\n"
      + "public struct Point: Hashable, Keyed, Sendable { public let x: Int; public let y: Int }" + use,
     "conforms to 'Keyed'"),
    (point + "public typealias Spot = Point\n"
      + "extension Spot { public static func == (a: Spot, b: Spot) -> Bool { return a.x == b.x } }"
      + use, "declares its own '=='"),
    (point + "extension Hashable { public static func == (a: Self, b: Self) -> Bool { return false } }"
      + use, "declares its own '=='"),
    (point + "extension Equatable { public static func == (a: Self, b: Self) -> Bool { return false } }"
      + use, "declares its own '=='"),
    // Operator lookup is global: a `==` naming the type from an unrelated type's body, or
    // through an alias, is a candidate witness wherever it sits.
    (point + "public struct Other { public static func == (a: Point, b: Point) -> Bool { return false } }"
      + use, "declares its own '=='"),
    (point + "public typealias Spot = Point\n"
      + "public func == (a: Spot, b: Spot) -> Bool { return a.x == b.x }" + use,
     "declares its own '=='"),
    (point + "public struct Pair: Hashable, Sendable { public let a: Point; public let b: Wrapped }\n"
      + "public struct Wrapped: Hashable, Sendable { public let v: Int }\n"
      + "public func == (a: Wrapped, b: Wrapped) -> Bool { return true }\n"
      + "//@ verify\npublic func g(_ pairs: Set<Pair>) -> Int { return pairs.count }",
     "stores 'b' of type 'Wrapped', which declares its own '=='"),
  ]
  for testCase in cases {
    let result = resolve(testCase.source)
    let refusal = result.diagnostics.first { $0.code == "semantic.type.unsupported-hashable" }
    #expect(refusal != nil, Comment(rawValue: "\(testCase.reason): \(result.diagnostics.map(\.code))"))
    #expect(
      refusal?.message.contains(testCase.reason) == true,
      Comment(rawValue: "\(testCase.reason): \(refusal?.message ?? "-")"))
  }
}

@Test
func aTypeUnderConditionalCompilationIsRefusedBeforeTheKeyRule() {
  // Not a build-independent shape at all, so it never reaches the key rule: the set type is
  // refused as unsupported before any Hashable question arises.
  let result = resolve(
    "#if DEBUG\npublic struct Point: Hashable, Sendable { public let x: Int }\n#endif\n"
      + "//@ verify\npublic func f(_ points: Set<Point>) -> Int { return points.count }")
  #expect(!result.succeeded)
  #expect(result.diagnostics.contains { $0.code == "semantic.type.unsupported" })
}

@Test
func theSameWitnessesRefuseEqualityExpressionsOnTheType() {
  // The witness scan serves `==` expressions too: a module-level operator used to slip past the
  // member-name check and be modelled structurally, and a `RawRepresentable` struct compares by
  // `rawValue` in Swift while Dafny would compare every field.
  for source in [
    point + "public func == (a: Point, b: Point) -> Bool { return a.x == b.x }\n",
    "public struct Point: Hashable, RawRepresentable, Sendable {\n"
      + "  public let rawValue: Int\n  public let y: Int\n"
      + "  public init?(rawValue: Int) { self.rawValue = rawValue; self.y = 0 }\n}\n",
  ] {
    let result = resolve(
      source + "//@ verify\npublic func same(_ a: Point, _ b: Point) -> Bool { return a == b }")
    #expect(
      result.diagnostics.contains { $0.code == "semantic.equality.unfaithful" },
      Comment(rawValue: "\(result.diagnostics.map(\.code))"))
  }
}

// MARK: - Swift agrees

private struct SwiftPoint: Hashable { let x: Int; let y: Int }

/// The review's counterexample: Swift's `RawRepresentable` operators compare `rawValue` alone,
/// so two values differing in `label` are one key — which is why such a type is refused.
private struct RawKey: Hashable, RawRepresentable {
  let rawValue: Int
  let label: String
  init?(rawValue: Int) { self.rawValue = rawValue; self.label = "" }
  init(rawValue: Int, label: String) { self.rawValue = rawValue; self.label = label }
}

@Test
func swiftsRuntimeAgreesWithTheProvedFacts() {
  #expect(Set([SwiftPoint(x: 1, y: 2), SwiftPoint(x: 1, y: 2)]).count == 1)
  var stock: [SwiftPoint: Int] = [:]
  stock[SwiftPoint(x: 1, y: 2)] = 5
  stock[SwiftPoint(x: 1, y: 2)] = 7
  #expect(stock.count == 1 && stock[SwiftPoint(x: 1, y: 2)] == 7)
  #expect(Set([[1, 2], [1, 2]]).count == 1)
  #expect(Set<Set<Int>>([[1], [2], [1]]).count == 2)
  #expect(Set([RawKey(rawValue: 1, label: "a"), RawKey(rawValue: 1, label: "b")]).count == 1)
}
