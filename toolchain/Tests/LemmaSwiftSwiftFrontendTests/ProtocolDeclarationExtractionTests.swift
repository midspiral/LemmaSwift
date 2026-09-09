import LemmaSwiftCompiler
import LemmaSwiftSwiftFrontend
import Testing

@Test
func extractsExternalProtocolRequirements() throws {
  let source = #"""
    protocol Service {
      //@ extern
      //@ ensures \result > 0
      func load() async throws(ServiceError) -> Int
    }
    """#

  let file = SwiftSourceFrontend().parse(
    source: source,
    sourcePath: "/repo/Service.swift",
    moduleName: "Core"
  )
  let declaration = try #require(file.declarations.first { $0.name == "load" })

  #expect(!file.hasErrors)
  #expect(declaration.kind == .protocolRequirement)
  #expect(declaration.selection == .external)
  #expect(declaration.callableSignature?.effects.isAsync == true)
  #expect(declaration.callableSignature?.effects.throwsKind == .typed)
}
