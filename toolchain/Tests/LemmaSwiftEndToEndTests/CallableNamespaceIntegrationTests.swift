import Testing

@Test
func shadowedBareCallDoesNotMakeAnUnrelatedExternReachable() {
  let resolution = genericPipeline(
    """
    public protocol Service {
      //@ extern
      static func load(_ value: Int) async -> Int
    }

    public struct Host {
      public static func load(_ value: Int) -> Int {
        return 0
      }

      //@ pure
      //@ verify
      public static func caller(_ value: Int) -> Int {
        return load(value)
      }
    }
    """
  ).resolution

  #expect(resolution.module == nil)
  #expect(
    Set(resolution.diagnostics.map(\.code)) == ["semantic.call.unverified-lexical-target"]
  )
}

@Test
func extensionMemberLookupDoesNotClimbTheExtendedTypesNominalParents() {
  let result = genericPipeline(
    """
    //@ pure
    //@ verify
    public func helper(_ value: Int) -> Int {
      return value
    }

    public struct Outer {
      //@ pure
      //@ verify
      public static func helper(_ value: Int) -> Int {
        return value + 1
      }

      public struct Inner {}
    }

    extension Outer.Inner {
      //@ pure
      //@ verify
      public static func caller(_ value: Int) -> Int {
        return helper(value)
      }
    }
    """
  )

  #expect(result.resolution.module != nil)
  #expect(!result.resolution.diagnostics.contains { $0.severity == .error })
  #expect(result.dafny?.contains("\n    helper(value)\n") == true)
  #expect(result.dafny?.contains("\n    Outer_helper(value)\n") == false)
}

@Test
func functionValuedStoredPropertyBlocksCrossOwnerCallableCapture() {
  let resolution = genericPipeline(
    """
    public enum A {
      public enum B {
        case marker
        public static let identity: (Int) -> Int = { _ in 0 }
      }

      //@ pure
      //@ verify
      public static func caller(_ value: Int) -> Int {
        return B.identity(value)
      }
    }

    public struct B {
      //@ pure
      //@ verify
      public static func identity(_ value: Int) -> Int {
        return value
      }
    }
    """
  ).resolution

  #expect(resolution.module == nil)
  #expect(
    resolution.diagnostics.contains {
      $0.code == "semantic.call.unverified-lexical-target"
    }, "\(resolution.diagnostics.map { "\($0.code): \($0.message)" })"
  )
}

@Test
func destructuredStoredPropertyNamesRemainLexicalCallBlockers() {
  let resolution = genericPipeline(
    """
    public struct Host {
      public static let (identity, marker): ((Int) -> Int, Int) = ({ _ in 0 }, 0)

      //@ pure
      //@ verify
      public static func caller(_ value: Int) -> Int {
        return identity(value)
      }
    }

    public struct Other {
      //@ pure
      //@ verify
      public static func identity(_ value: Int) -> Int {
        return value
      }
    }
    """
  ).resolution

  #expect(resolution.module == nil)
  #expect(
    resolution.diagnostics.contains {
      $0.code == "semantic.call.unverified-lexical-target"
    }, "\(resolution.diagnostics.map { "\($0.code): \($0.message)" })"
  )
}

@Test
func valueRootedCallDoesNotRetainASameSpelledProtocolExtern() {
  let result = genericPipeline(
    """
    public protocol P {
      //@ extern
      static func load(_ value: Int) async -> Int
    }

    public struct Q {
      public let marker: Int

      //@ pure
      //@ verify
      public func load(_ value: Int) -> Int {
        return value
      }
    }

    //@ pure
    //@ verify
    public func caller(_ P: Q, _ value: Int) -> Int {
      return P.load(value)
    }
    """
  )

  #expect(result.resolution.module != nil)
  #expect(!result.resolution.diagnostics.contains { $0.severity == .error })
  #expect(result.dafny?.contains("Q_load(P, value)") == true)
  #expect(result.dafny?.contains("P_load") == false)
}
