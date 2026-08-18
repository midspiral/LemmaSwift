// What the Swift frontend extracts: which declarations it selects, the symbol IDs it
// builds for them, where their annotations sit, and the effects read off a signature.
// This is the extract stage; resolving those declarations is LemmaSwiftCompilerTests.

import LemmaSwiftCompiler
import LemmaSwiftSwiftFrontend
import Testing

@Test
func attachesDeclarationLeadingContractsAndBuildsStableSymbol() throws {
  let source = #"""
    enum Scorer {
      //@ contract Returns whether the value is positive.
      //@ verify
      //@ ensures \result <==> value > 0
      static func isPositive(_ value: Int) -> Bool {
        value > 0
      }
    }
    """#

  let file = SwiftSourceFrontend().parse(
    source: source,
    sourcePath: "/repo/Scorer.swift",
    moduleName: "Core"
  )
  let declaration = try #require(
    file.declarations.first { $0.qualifiedName == "Scorer.isPositive" })

  #expect(!file.hasErrors)
  #expect(declaration.selection == .selected)
  #expect(declaration.symbolID == "Core::Scorer.isPositive(_:Int)")
  #expect(
    declaration.annotations.map(\.placement) == [
      .declarationLeading,
      .declarationLeading,
      .declarationLeading,
    ])
  #expect(declaration.body.status == .syntaxPreserved)
}

@Test
func acceptsLemmaScriptCompatibleBodyPrefix() throws {
  let source = #"""
    func identity(_ value: Int) -> Int {
      //@ verify
      //@ ensures \result === value
      return value
    }
    """#

  let file = SwiftSourceFrontend().parse(
    source: source,
    sourcePath: "/repo/Identity.swift",
    moduleName: "Core"
  )
  let declaration = try #require(file.declarations.first { $0.name == "identity" })

  #expect(!file.hasErrors)
  #expect(declaration.annotations.allSatisfy { $0.placement == .bodyPrefix })
}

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
