// Swift overloads that can accept the stored-property label vector. LemmaSwift intentionally
// over-approximates this candidate set instead of reproducing Swift's type-directed ranking; only
// candidates independently proved equivalent to memberwise construction may remain.

import Testing

@Test
func extensionOverloadWithDefaultedTailRefusesStructuralConstruction() {
  // Both initializers can be called as `Sample(value: 1)`: the synthesized memberwise
  // initializer takes UInt8, while this overload takes Swift's default integer-literal type and
  // omits `flag`. Swift therefore selects the overload and stores zero. Treating the call as a
  // datatype constructor would instead prove that it stores one.
  expectConstruction(
    """
    public struct Sample {
      public let value: UInt8
    }

    extension Sample {
      public init(value: Int, flag: Bool = false) {
        self.value = 0
      }
    }

    //@ pure
    //@ verify
    //@ ensures \\result.value == 1
    public func makeSample() -> Sample {
      return Sample(value: 1)
    }
    """,
    refused: true
  )
}

@Test
func compilerSelectsMemberwiseOverInterleavedDefaultOverload() {
  // SourceKit selects the synthesized memberwise initializer for this exact call. LemmaSwift no
  // longer rejects it merely because a differently shaped overload is also present.
  expectConstruction(
    """
    public struct Span {
      public let start: Int
      public let end: Int
    }

    extension Span {
      public init(start: Int, reversed: Bool = false, end: Int) {
        self.start = reversed ? end : start
        self.end = reversed ? start : end
      }
    }

    \(constructingFunction)
    """,
    refused: false
  )
}

@Test
func compilerSelectsMemberwiseOverRepeatedDefaultedLabel() {
  // The compiler-selected USR points at the synthesized UInt8 memberwise initializer, so the
  // unrelated Int overload does not conservatively block structural construction.
  expectConstruction(
    """
    public struct Sample {
      public let value: UInt8
    }

    extension Sample {
      public init(value first: Int = 0, value second: Int) {
        self.value = 0
      }
    }

    //@ pure
    //@ verify
    public func makeSample() -> Sample {
      return Sample(value: 1)
    }
    """,
    refused: false
  )
}

@Test
func extensionOverloadMayOmitAVariadicTail() {
  expectConstruction(
    """
    public struct Sample {
      public let value: UInt8
    }

    extension Sample {
      public init(value: Int, flags: Bool...) {
        self.value = 0
      }
    }

    //@ pure
    //@ verify
    public func makeSample() -> Sample {
      return Sample(value: 1)
    }
    """,
    refused: true
  )
}

@Test
func extensionOverloadWithRequiredTailDoesNotCompete() {
  // Without a default, the extra parameter is required; the two-argument call can only reach the
  // synthesized memberwise initializer.
  expectConstruction(
    """
    public struct Span {
      public let start: Int
      public let end: Int
    }

    extension Span {
      public init(start: Int, end: Int, reversed: Bool) {
        self.start = reversed ? end : start
        self.end = reversed ? start : end
      }
    }

    \(constructingFunction)
    """,
    refused: false
  )
}

@Test
func suppliedDefaultsAndEquivalentTypeSpellingsStayMemberwise() {
  // A default attached to a parameter that the structural call supplies is never evaluated.
  // `Swift.Int` and `Int` also resolve to the same admitted semantic type.
  expectConstruction(
    """
    public struct Span {
      public let start: Swift.Int
      public let end: Swift.Int

      public init(start: Int = 0, end: Int = 0) {
        self.start = start
        self.end = end
      }
    }

    \(constructingFunction)
    """,
    refused: false
  )
}
