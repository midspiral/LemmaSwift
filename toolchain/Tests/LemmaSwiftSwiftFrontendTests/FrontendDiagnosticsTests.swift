// What the Swift frontend reports rather than extracting silently: rejected annotation
// placements, directives no IR exists for yet, and syntax outside the verification
// subset. Subset violations ride along as eligibility issues; the rest are diagnostics.

import LemmaSwiftCompiler
import LemmaSwiftSwiftFrontend
import Testing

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
