import Testing

@Test
func rejectsStaticAndInstanceCallablesInGenericNominals() {
  let staticMethod = genericPipeline(
    """
    public protocol ValueSource {
      static func read(_ value: Int) -> Int
    }

    public enum Namespace {
      public struct Element {
        //@ pure
        //@ verify
        public static func read(_ value: Int) -> Int {
          return 0
        }
      }
    }

    public struct Box<Element: ValueSource> {
      //@ pure
      //@ verify
      public static func read(_ value: Int) -> Int {
        return Element.read(value)
      }
    }
    """
  ).resolution
  #expect(
    staticMethod.diagnostics.contains { $0.code == "semantic.generics.unsupported-owner" }
  )

  let instanceMethod = genericPipeline(
    """
    public struct Box<Element> {
      public let marker: Int

      //@ pure
      //@ verify
      public func markerValue() -> Int {
        return self.marker
      }
    }
    """
  ).resolution
  #expect(
    instanceMethod.diagnostics.contains { $0.code == "semantic.generics.unsupported-owner" }
  )
}

@Test
func rejectsGenericAndUnprovenExtensionOwnerScopes() {
  let sameModuleGeneric = genericPipeline(
    """
    public struct Box<Element> {
      public let marker: Int
    }

    extension Box {
      //@ pure
      //@ verify
      public static func marker() -> Int {
        return 0
      }
    }
    """
  ).resolution
  #expect(
    sameModuleGeneric.diagnostics.contains {
      $0.code == "semantic.generics.unsupported-owner"
    }
  )

  let importedGeneric = genericPipeline(
    """
    extension Array {
      //@ pure
      //@ verify
      public static func zero() -> Int {
        return 0
      }
    }
    """
  ).resolution
  #expect(
    importedGeneric.diagnostics.contains {
      $0.code == "semantic.generics.unproven-extension-owner"
    }
  )
}

@Test
func permitsExtensionMethodsWhenTheOwnerIsProvenNongeneric() {
  let result = genericPipeline(
    """
    public struct Counter {
      public let value: Int
    }

    extension Counter {
      //@ pure
      //@ verify
      public static func identity(_ value: Int) -> Int {
        return value
      }
    }
    """
  ).resolution

  #expect(result.module != nil)
  #expect(!result.diagnostics.contains { $0.severity == .error })
}

@Test
func rejectsGenericActorScopeInsteadOfFlatteningItsMethods() {
  let resolution = genericPipeline(
    """
    public struct Element {
      public let marker: Int
    }

    public actor Box<Element> {
      //@ pure
      //@ verify
      public static func identity(_ value: Element) -> Element {
        return value
      }
    }
    """
  ).resolution

  #expect(resolution.module == nil)
  #expect(
    resolution.diagnostics.contains {
      $0.code == "semantic.generics.unsupported-owner"
    }
  )
}
