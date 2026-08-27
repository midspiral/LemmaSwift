import Foundation
import LemmaSwiftCompiler
import LemmaSwiftSwiftFrontend
import Testing

@Test
func recordsPotentialAttachedDeclarationMacros() throws {
  let file = SwiftSourceFrontend().parse(
    source: """
      @GeneratePeers
      public struct Marker {}
      """,
    sourcePath: "Marker.swift",
    moduleName: "Core"
  )

  #expect(file.hasPotentialDeclarationMacros)
  let encoded = try JSONEncoder().encode(file)
  #expect(try JSONDecoder().decode(RawSourceFile.self, from: encoded) == file)
}

@Test
func recordsFreestandingDeclarationMacros() {
  let file = SwiftSourceFrontend().parse(
    source: "#generateDeclarations()",
    sourcePath: "Generated.swift",
    moduleName: "Core"
  )

  #expect(file.hasPotentialDeclarationMacros)
}

@Test
func ordinaryDeclarationsLeaveMacroBoundaryClosed() {
  let file = SwiftSourceFrontend().parse(
    source: "public struct Marker {}",
    sourcePath: "Marker.swift",
    moduleName: "Core"
  )

  #expect(!file.hasPotentialDeclarationMacros)
}
