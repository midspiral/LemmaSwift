// What the Swift frontend extracts: which declarations it selects, the symbol IDs it
// builds for them, where their annotations sit, and the effects read off a signature.
// This is the extract stage; resolving those declarations is LemmaSwiftCompilerTests.

import Foundation
import LemmaSwiftCompiler
import LemmaSwiftSwiftFrontend
import Testing

@Test
func extractsEnumAssociatedValuesAsConstructorParameters() throws {
  let source = """
    enum Event {
      case idle
      case value(Int)
      case pair(left: Int, _ right: UInt8)
    }
    """

  let file = SwiftSourceFrontend().parse(
    source: source,
    sourcePath: "/repo/Event.swift",
    moduleName: "Core"
  )
  let cases = file.declarations.filter { $0.kind == .enumCase }
  let idle = try #require(cases.first { $0.name == "idle" })
  let value = try #require(cases.first { $0.name == "value" })
  let pair = try #require(cases.first { $0.name == "pair" })

  #expect(file.schemaVersion == 12)
  #expect(!file.hasErrors)
  #expect(idle.callableSignature?.parameters.isEmpty == true)
  #expect(value.callableSignature?.parameters.first?.externalName == nil)
  #expect(value.callableSignature?.parameters.first?.type.spelling == "Int")
  #expect(pair.callableSignature?.parameters.map(\.externalName) == ["left", nil])
  #expect(pair.callableSignature?.parameters.map(\.localName) == ["left", "right"])
  #expect(pair.callableSignature?.parameters.map(\.type.spelling) == ["Int", "UInt8"])
}

@Test
func extractsExplicitEnumRawValuesWithoutInventingImplicitOnes() throws {
  let file = SwiftSourceFrontend().parse(
    source: """
      enum Code: Int {
        case missing = -1
        case ready
        case accepted = 2_00
      }
      """,
    sourcePath: "/repo/Code.swift",
    moduleName: "Core"
  )

  let cases = file.declarations.filter { $0.kind == .enumCase }
  let missing = try #require(cases.first { $0.name == "missing" })
  let ready = try #require(cases.first { $0.name == "ready" })
  let accepted = try #require(cases.first { $0.name == "accepted" })

  #expect(file.schemaVersion == 12)
  #expect(!file.hasErrors)
  guard case .some(.unary("-", .integer(1, _), _)) = missing.enumRawValue else {
    Issue.record("Expected the prefixed raw-value literal to be preserved")
    return
  }
  #expect(ready.enumRawValue == nil)
  guard case .some(.integer(200, _)) = accepted.enumRawValue else {
    Issue.record("Expected the grouped decimal raw-value literal to be preserved")
    return
  }
  let encoded = try JSONEncoder().encode(file)
  #expect(try JSONDecoder().decode(RawSourceFile.self, from: encoded) == file)
}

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
func keepsBodyPrefixTypeRefinementsOnTheDeclaration() throws {
  let source = #"""
    func identity(_ value: Int) -> Int {
      //@ verify
      //@ type value nat
      //@ type \result nat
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
  #expect(declaration.annotations.filter { $0.kind == .type }.count == 2)
  #expect(
    declaration.annotations.compactMap(\.typeRefinement).map(\.target)
      == ["value", "\\result"])
  #expect(declaration.annotations.allSatisfy { $0.placement == .bodyPrefix })
}

@Test
func acceptsBodyPrefixAnnotationsOnAComputedProperty() throws {
  let source = #"""
    struct Score {
      let total: Int

      var doubled: Int {
        //@ pure
        //@ verify
        //@ ensures \result == self.total * 2
        return self.total * 2
      }
    }
    """#

  let file = SwiftSourceFrontend().parse(
    source: source,
    sourcePath: "/repo/Score.swift",
    moduleName: "Core"
  )
  let declaration = try #require(file.declarations.first { $0.name == "doubled" })

  #expect(!file.hasErrors)
  #expect(declaration.selection == .selected)
  #expect(declaration.annotations.map(\.kind) == [.pure, .verify, .ensures])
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
