import LemmaSwiftCompiler
import LemmaSwiftSwiftFrontend
import Testing

private func resolveEnumDeclarations(_ source: String) -> SemanticResolutionResult {
  let raw = SwiftSourceFrontend().parse(
    source: source,
    sourcePath: "EnumDeclaration.swift",
    moduleName: "Core"
  )
  return SemanticResolver(defaultModuleName: "Core")
    .resolve(RawExtractionBundle(files: [raw]))
}

@Test
func resolvesEnumAssociatedValueTypes() throws {
  let resolution = resolveEnumDeclarations(
    """
    enum Event {
      case idle
      case payload(Int, String?)
    }

    //@ verify
    func identity(_ event: Event) -> Event { event }
    """
  )

  let module = try #require(resolution.module)
  let event = try #require(module.datatypes.first { $0.qualifiedName == "Event" })
  let payload = try #require(event.enumCases.first { $0.qualifiedName == "Event.payload" })
  #expect(payload.parameters.map(\.type) == [.swiftInt, .optional(.string)])
}

@Test
func rejectsInvalidEnumAssociatedValueTypes() {
  let voidPayload = resolveEnumDeclarations(
    """
    enum Event { case payload(Void) }
    //@ verify
    func identity(_ event: Event) -> Event { event }
    """
  )
  #expect(voidPayload.module == nil)
  #expect(
    voidPayload.diagnostics.contains { $0.code == "semantic.enum.void-associated-value" }
  )

  let recursivePayload = resolveEnumDeclarations(
    """
    enum Tree { case leaf; case children([Tree?]) }
    //@ verify
    func identity(_ tree: Tree) -> Tree { tree }
    """
  )
  #expect(recursivePayload.module == nil)
  #expect(
    recursivePayload.diagnostics.contains {
      $0.code == "semantic.enum.recursive-associated-value"
    }
  )
}

@Test
func localSwiftRootBlocksStandardLibraryRawTypesAndMarkerConformances() {
  let rawType = resolveEnumDeclarations(
    """
    enum Swift {
      struct Int {}
    }

    enum Code: Swift.Int { case zero }

    //@ verify
    func identity(_ code: Code) -> Code { code }
    """
  )
  #expect(rawType.module == nil)
  #expect(rawType.diagnostics.contains { $0.code == "semantic.enum.inheritance" })

  let marker = resolveEnumDeclarations(
    """
    enum Swift {
      protocol Equatable {}
    }

    enum Code: Swift.Equatable { case zero }

    //@ verify
    func identity(_ code: Code) -> Code { code }
    """
  )
  #expect(marker.module == nil)
  #expect(marker.diagnostics.contains { $0.code == "semantic.enum.inheritance" })
}
