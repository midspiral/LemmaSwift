// What the Swift frontend reports rather than extracting silently: rejected annotation
// placements and syntax outside the verification subset. Subset violations ride along as
// eligibility issues; the rest are diagnostics.

import LemmaSwiftCompiler
import LemmaSwiftSwiftFrontend
import Testing

@Test
func composesDeclarationLeadingAndBodyPrefixAnnotations() throws {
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

  let declaration = try #require(file.declarations.first { $0.name == "identity" })
  #expect(!file.hasErrors)
  #expect(declaration.annotations.map(\.kind) == [.verify, .ensures])
  #expect(declaration.annotations.map(\.placement) == [.declarationLeading, .bodyPrefix])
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
func identifiesExplicitGenericSpecializationAsTheUnsupportedFeature() throws {
  let source = """
    //@ verify
    func use(_ value: Int) -> Int {
      return identity<Int>(value)
    }
    """

  let file = SwiftSourceFrontend().parse(
    source: source,
    sourcePath: "/repo/ExplicitSpecialization.swift",
    moduleName: "Core"
  )
  let declaration = try #require(file.declarations.first { $0.name == "use" })
  let issue = try #require(
    declaration.eligibilityIssues.first {
      $0.code == "eligibility.syntax.genericSpecializationExpr"
    }
  )

  #expect(issue.message.contains("Explicit generic specialization"))
}

@Test
func rejectsLoopDirectivesThatGovernNoLoop() throws {
  let source = #"""
    //@ contract Identity.
    //@ pure
    //@ verify
    //@ requires value >= 0
    //@ ensures \result >= 0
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

  // The frontend now records the directive on the statement rather than refusing it outright —
  // that is what lets a real loop carry one. Whether it governs anything is a question about the
  // statement below it, so it is answered where the body is parsed.
  #expect(file.diagnostics.isEmpty)

  let resolved = SemanticResolver(defaultModuleName: "Core")
    .resolve(RawExtractionBundle(files: [try compilerBound(file, source: source)]))
  #expect(resolved.diagnostics.contains { $0.code == "semantic.body.directive-without-loop" })
}

@Test
func rejectsStatementOnlyDirectivesAboveADeclaration() {
  let source = #"""
    //@ invariant true
    //@ assert true
    //@ assume true
    //@ verify
    func identity(_ value: Int) -> Int {
      value
    }
    """#

  let file = SwiftSourceFrontend().parse(
    source: source,
    sourcePath: "/repo/Identity.swift",
    moduleName: "Core"
  )

  #expect(
    file.diagnostics.filter { $0.code == "annotation.statement-directive-placement" }.count == 3
  )
}

@Test
func rejectsDeclarationDirectivesInTheMiddleOfABody() throws {
  let source = #"""
    //@ verify
    func identity(_ value: Int) -> Int {
      let copy = value
      //@ type copy nat
      return copy
    }
    """#

  let file = SwiftSourceFrontend().parse(
    source: source,
    sourcePath: "/repo/Identity.swift",
    moduleName: "Core"
  )
  #expect(file.diagnostics.isEmpty)

  let resolved = SemanticResolver(defaultModuleName: "Core")
    .resolve(RawExtractionBundle(files: [try compilerBound(file, source: source)]))
  #expect(
    resolved.diagnostics.contains {
      $0.code == "semantic.body.declaration-directive-mid-body"
    }
  )
}
