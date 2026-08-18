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

@Test
func rejectsMixedAnnotationPlacement() {
  let source = #"""
    //@ verify
    func identity(_ value: Int) -> Int {
      //@ ensures \result === value
      return value
    }
    """#

  let file = SwiftSourceFrontend().parse(
    source: source,
    sourcePath: "/repo/Identity.swift",
    moduleName: "Core"
  )

  #expect(file.diagnostics.contains { $0.code == "annotation.mixed-placement" })
}

@Test
func reportsKnownUnsupportedSyntaxWithoutRejectingExtraction() throws {
  let source = #"""
    //@ verify
    //@ ensures \result === value
    func identity(_ value: Int) -> Int {
      defer { _ = value }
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
  #expect(
    declaration.eligibilityIssues.contains {
      $0.code == "eligibility.syntax.deferStmt"
    }
  )
}

@Test
func rejectsLoopDirectivesUntilLoopRawIRExists() {
  let source = #"""
    func identity(_ value: Int) -> Int {
      //@ invariant true
      return value
    }
    """#

  let file = SwiftSourceFrontend().parse(
    source: source,
    sourcePath: "/repo/Identity.swift",
    moduleName: "Core"
  )

  #expect(file.diagnostics.contains { $0.code == "annotation.loop-directive-unavailable" })
}
