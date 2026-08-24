// Which initializers a struct may declare while `Type(field:...)` in verified code stays
// structural construction. The sound question is not whether an initializer exists but whether
// every initializer that can own that call is plain memberwise assignment: each stored property
// set once from the parameter labelled after it, and nothing else. These tests pin both directions
// — the memberwise shapes that must be admitted, and the transforming, constant-assigning, and
// name-crossing shapes that must stay refused because the emitted datatype constructor would not
// match what they do.

import Foundation
import LemmaSwiftCompiler
import LemmaSwiftDafny
import LemmaSwiftSwiftFrontend
import Testing

func structConstructionPipeline(_ source: String) -> SemanticResolutionResult {
  let raw = SwiftSourceFrontend().parse(
    source: source,
    sourcePath: "Span.swift",
    moduleName: "Core"
  )
  return SemanticResolver(defaultModuleName: "Core")
    .resolve(RawExtractionBundle(files: [raw]))
}

func expectConstruction(
  _ source: String,
  refused: Bool,
  sourceLocation: Testing.SourceLocation = #_sourceLocation
) {
  let result = structConstructionPipeline(source)
  #expect(result.succeeded == !refused, sourceLocation: sourceLocation)
  #expect(
    result.diagnostics.contains { $0.code == "semantic.constructor.custom-initializer" }
      == refused,
    sourceLocation: sourceLocation
  )
}

let constructingFunction = """
  //@ contract Builds a span.
  //@ pure
  //@ verify
  //@ requires start <= end
  //@ ensures \\result.start == start
  //@ ensures \\result.end == end
  public func makeSpan(_ start: Int, _ end: Int) -> Span {
    return Span(start: start, end: end)
  }
  """

@Test
func structWithoutDeclaredInitializerConstructsStructurally() {
  expectConstruction(
    """
    public struct Span {
      public let start: Int
      public let end: Int
    }

    \(constructingFunction)
    """,
    refused: false
  )
}

@Test
func memberwiseBodyInitializerConstructsStructurally() {
  // The initializer a struct needs to be constructible across Swift modules — the synthesized
  // memberwise initializer is internal — and exactly what Swift would have synthesized.
  expectConstruction(
    """
    public struct Span {
      public let start: Int
      public let end: Int

      public init(start: Int, end: Int) {
        self.start = start
        self.end = end
      }
    }

    \(constructingFunction)
    """,
    refused: false
  )
}

@Test
func renamedInternalParametersStayMemberwise() {
  // Identity is about which argument reaches which field, not about spelling: the parameter
  // labelled `start` is locally named `s`, and `self.start = s` stores that argument unchanged.
  expectConstruction(
    """
    public struct Span {
      public let start: Int
      public let end: Int

      public init(start s: Int, end e: Int) {
        self.start = s
        self.end = e
      }
    }

    \(constructingFunction)
    """,
    refused: false
  )
}

@Test
func extensionInitializerWithOtherLabelsPreservesStructuralConstruction() {
  // An initializer declared in an extension leaves Swift's synthesized memberwise initializer
  // in place, and with different labels it can never own the memberwise-shaped call.
  expectConstruction(
    """
    public struct Span {
      public let start: Int
      public let end: Int
    }

    extension Span {
      public init(from: Int, to: Int, clamp: Bool = false) {
        self.init(start: from, end: to)
      }
    }

    \(constructingFunction)
    """,
    refused: false
  )
}

@Test
func memberwiseBodyInitializerPlusExtensionConvenienceStaysStructural() {
  expectConstruction(
    """
    public struct Span {
      public let start: Int
      public let end: Int

      public init(start: Int, end: Int) {
        self.start = start
        self.end = end
      }
    }

    extension Span {
      public init(from: Int, to: Int) {
        self.init(start: from, end: to)
      }
    }

    \(constructingFunction)
    """,
    refused: false
  )
}

@Test
func transformingBodyInitializerIsRefused() {
  // Swaps its arguments: `Span(start: a, end: b)` stores (b, a), while the datatype constructor
  // would claim (a, b). Modelling it structurally would prove a different program.
  expectConstruction(
    """
    public struct Span {
      public let start: Int
      public let end: Int

      public init(start: Int, end: Int) {
        self.start = end
        self.end = start
      }
    }

    \(constructingFunction)
    """,
    refused: true
  )
}

@Test
func crossedInternalParameterNamesAreRefused() {
  // Syntactically looks memberwise — `self.start = start` — but the name `start` is the local
  // name of the parameter labelled `end`, so the call stores the wrong argument.
  expectConstruction(
    """
    public struct Span {
      public let start: Int
      public let end: Int

      public init(start s: Int, end start: Int) {
        self.start = start
        self.end = s
      }
    }

    \(constructingFunction)
    """,
    refused: true
  )
}

@Test
func initializerWithExtraStatementIsRefused() {
  expectConstruction(
    """
    public struct Span {
      public let start: Int
      public let end: Int

      public init(start: Int, end: Int) {
        precondition(start <= end)
        self.start = start
        self.end = end
      }
    }

    \(constructingFunction)
    """,
    refused: true
  )
}

@Test
func bodyInitializerWithOtherLabelsIsRefused() {
  // The declared initializer suppresses the synthesized memberwise one without replacing its
  // signature, so the memberwise-shaped call has no owner at all.
  expectConstruction(
    """
    public struct Span {
      public let start: Int
      public let end: Int

      public init(offset: Int) {
        self.start = offset
        self.end = offset
      }
    }

    \(constructingFunction)
    """,
    refused: true
  )
}

@Test
func extensionInitializerWithMemberwiseLabelsAndConstantBodyIsRefused() {
  // The hazard shape: memberwise labels, but the body discards its arguments. Refused on what
  // the body does, not on where the initializer is declared.
  expectConstruction(
    """
    public struct Span {
      public let start: Int
      public let end: Int
    }

    extension Span {
      public init(start: Int, end: Int) {
        self.start = 0
        self.end = 0
      }
    }

    \(constructingFunction)
    """,
    refused: true
  )
}

@Test
func failableMemberwiseInitializerIsRefused() {
  // `init?` produces Span?, not Span; the memberwise-shaped call no longer means the datatype
  // constructor even when the body is plain assignment.
  expectConstruction(
    """
    public struct Span {
      public let start: Int
      public let end: Int

      public init?(start: Int, end: Int) {
        self.start = start
        self.end = end
      }
    }

    \(constructingFunction)
    """,
    refused: true
  )
}

@Test
func memberwiseBodyInitializerEmitsTheDatatypeConstructor() throws {
  let raw = SwiftSourceFrontend().parse(
    source: """
      public struct Span {
        public let start: Int
        public let end: Int

        public init(start: Int, end: Int) {
          self.start = start
          self.end = end
        }
      }

      \(constructingFunction)
      """,
    sourcePath: "Span.swift",
    moduleName: "Core"
  )
  let result = SemanticResolver(defaultModuleName: "Core")
    .resolve(RawExtractionBundle(files: [raw]))
  let typed = try #require(result.module)
  let lowered = try VerificationLowerer().lowerOrThrow(typed)
  let dafny = try DafnyBackend().emit(lowered)
  #expect(dafny.contains("datatype Span = Span(start: int, end: int)"))
  #expect(dafny.contains("Span(start, end)"))
}
