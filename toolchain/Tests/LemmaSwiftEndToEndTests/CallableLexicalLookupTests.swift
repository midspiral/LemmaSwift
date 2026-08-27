import Testing

@Test
func unselectedSameOwnerCallableBlocksCrossOwnerCapture() {
  let resolution = genericPipeline(
    """
    public struct A {
      public static func identity(_ value: Int) -> Int {
        return 0
      }

      //@ pure
      //@ verify
      public static func caller(_ value: Int) -> Int {
        return identity(value)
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
    }
  )
}

@Test
func freeFunctionLookupDoesNotCaptureAMemberWithTheSameBareName() {
  let resolution = genericPipeline(
    """
    public struct B {
      //@ pure
      //@ verify
      public static func identity(_ value: Int) -> Int {
        return value
      }
    }

    //@ pure
    //@ verify
    public func caller(_ value: Int) -> Int {
      return identity(value)
    }
    """
  ).resolution

  #expect(resolution.module == nil)
  #expect(resolution.diagnostics.contains { $0.code == "semantic.call.unknown" })
}

@Test
func unselectedFreeFunctionBlocksMemberFallback() {
  let resolution = genericPipeline(
    """
    public func identity(_ value: Int) -> Int {
      return 0
    }

    public struct B {
      //@ pure
      //@ verify
      public static func identity(_ value: Int) -> Int {
        return value
      }
    }

    //@ pure
    //@ verify
    public func caller(_ value: Int) -> Int {
      return identity(value)
    }
    """
  ).resolution

  #expect(resolution.module == nil)
  #expect(
    resolution.diagnostics.contains {
      $0.code == "semantic.call.unverified-lexical-target"
    }
  )
}

@Test
func qualifiedAndSameOwnerCallsRetainTheirSwiftTargets() {
  let result = genericPipeline(
    """
    public struct B {
      //@ pure
      //@ verify
      public static func identity(_ value: Int) -> Int {
        return value
      }

      //@ pure
      //@ verify
      public static func sibling(_ value: Int) -> Int {
        return identity(value)
      }
    }

    //@ pure
    //@ verify
    public func qualified(_ value: Int) -> Int {
      return B.identity(value)
    }
    """
  )

  #expect(result.resolution.module != nil)
  #expect(!result.resolution.diagnostics.contains { $0.severity == .error })
  #expect(result.dafny?.contains("B_identity(value)") == true)
}

@Test
func bareProtocolExternDoesNotBypassUnknownImportedOverloads() {
  let result = genericPipeline(
    """
    public protocol Service {
      //@ extern
      //@ ensures \\result >= value
      static func load(_ value: Int) -> Int
    }

    //@ pure
    //@ verify
    //@ ensures \\result >= value
    public func useService(_ value: Int) -> Int {
      return load(value)
    }
    """
  )

  #expect(result.resolution.module == nil)
  #expect(result.resolution.diagnostics.contains { $0.code == "semantic.call.unknown" })
  #expect(result.dafny == nil)
}
