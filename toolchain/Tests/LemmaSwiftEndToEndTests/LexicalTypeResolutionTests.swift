import LemmaSwiftCompiler
import Testing

@Test
func nestedTypeAliasBlocksSameNamedModuleNominalCapture() {
  let resolution = genericPipeline(
    """
    public struct Element {
      public let marker: Int
    }

    public struct Actual {
      public let marker: Int
    }

    public struct Host {
      public typealias Element = Actual

      //@ pure
      //@ verify
      public static func identity(_ value: Element) -> Element {
        return value
      }
    }
    """
  ).resolution

  #expect(resolution.module == nil)
  #expect(resolution.diagnostics.contains { $0.code == "semantic.type.unsupported" })
}

@Test
func nestedTypeNamedIntIsNotReinterpretedAsSwiftInt() {
  let resolution = genericPipeline(
    """
    public struct Host {
      public struct Int {
        public let marker: Swift.Int
      }

      //@ pure
      //@ verify
      public static func doubled(_ value: Int) -> Int {
        return value + value
      }
    }
    """
  ).resolution

  #expect(resolution.module == nil)
  #expect(resolution.diagnostics.contains { $0.code == "semantic.integer.required" })
}

@Test
func localSwiftRootWinsOverTheStandardLibraryModuleQualifier() throws {
  let result = genericPipeline(
    """
    public struct Swift {
      public struct Int {
        public let marker: Bool
      }
    }

    //@ pure
    //@ verify
    public func identity(_ value: Swift.Int) -> Swift.Int {
      return value
    }
    """
  )

  let module = try #require(result.resolution.module)
  let nested = try #require(module.datatypes.first { $0.qualifiedName == "Swift.Int" })
  let identity = try #require(module.functions.first { $0.qualifiedName == "identity" })
  let nestedType = SemanticType.nominal(symbolID: nested.symbolID)
  #expect(identity.parameters.map(\.type) == [nestedType])
  #expect(identity.returnType == nestedType)
}

@Test
func localSwiftRootWithUnsupportedNestedAliasFailsClosed() {
  let resolution = genericPipeline(
    """
    public struct Actual {
      public let marker: Bool
    }

    public struct Swift {
      public typealias Int = Actual
    }

    //@ pure
    //@ verify
    public func identity(_ value: Swift.Int) -> Swift.Int {
      return value
    }
    """
  ).resolution

  #expect(resolution.module == nil)
  #expect(resolution.diagnostics.contains { $0.code == "semantic.type.unsupported" })
}

@Test
func nestedStructFieldsDoNotLeakIntoTheirOuterDatatype() throws {
  let result = genericPipeline(
    """
    public struct Outer {
      public let value: Int

      public struct Inner {
        public let hidden: Bool
      }
    }

    //@ pure
    //@ verify
    public func read(_ value: Outer) -> Int {
      return value.value
    }
    """
  )

  let module = try #require(result.resolution.module)
  let outer = try #require(module.datatypes.first { $0.qualifiedName == "Outer" })
  #expect(outer.fields.map(\.localName) == ["value"])
}
