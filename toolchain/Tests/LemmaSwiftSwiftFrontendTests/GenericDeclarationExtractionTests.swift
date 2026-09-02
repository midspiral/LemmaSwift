// The frontend preserves unconstrained generic names for semantic resolution and records every
// richer Swift generic feature as an explicit fail-closed eligibility issue.

import LemmaSwiftCompiler
import LemmaSwiftSwiftFrontend
import Testing

@Test
func extractsUnconstrainedGenericFunctionParametersAndRejectsConstraints() throws {
  let file = SwiftSourceFrontend().parse(
    source: """
      //@ pure
      //@ verify
      func setAt<Element>(
        _ values: [Element], index: Int, value: Element
      ) -> [Element] {
        return values
      }

      //@ verify
      func constrained<Element: Equatable>(_ value: Element) -> Element {
        return value
      }
      """,
    sourcePath: "/repo/Generic.swift",
    moduleName: "Core"
  )

  let setAt = try #require(file.declarations.first { $0.name == "setAt" })
  let signature = try #require(setAt.callableSignature)
  #expect(signature.genericParameters == ["Element"])
  #expect(signature.parameters.map(\.type.spelling) == ["[Element]", "Int", "Element"])
  #expect(signature.parameters.first?.type.children.first?.name == "Element")
  #expect(signature.returnType.spelling == "[Element]")
  #expect(setAt.eligibilityIssues.isEmpty)

  let constrained = try #require(file.declarations.first { $0.name == "constrained" })
  #expect(
    constrained.eligibilityIssues.contains { $0.code == "eligibility.generic-constraints" }
  )
}

@Test
func recordsGenericActorsAsOwnersInsteadOfFlatteningTheirMembers() throws {
  let file = SwiftSourceFrontend().parse(
    source: """
      actor Box<Element> {
        //@ pure
        //@ verify
        static func identity(_ value: Element) -> Element {
          return value
        }
      }
      """,
    sourcePath: "/repo/Actor.swift",
    moduleName: "Core"
  )

  let actor = try #require(file.declarations.first { $0.kind == .actor })
  let method = try #require(file.declarations.first { $0.name == "identity" })
  #expect(actor.qualifiedName == "Box")
  #expect(actor.nominalSignature?.genericParameters == ["Element"])
  #expect(method.kind == .staticMethod)
  #expect(method.qualifiedName == "Box.identity")
  #expect(method.parentSymbolID == actor.symbolID)
}

@Test
func genericNamesContainingUnsupportedTypeWordsRemainGenericNames() throws {
  let file = SwiftSourceFrontend().parse(
    source: """
      //@ pure
      //@ verify
      func identity<CharacterElement>(
        _ value: CharacterElement
      ) -> CharacterElement {
        return value
      }
      """,
    sourcePath: "/repo/GenericName.swift",
    moduleName: "Core"
  )

  let identity = try #require(file.declarations.first { $0.name == "identity" })
  #expect(identity.callableSignature?.genericParameters == ["CharacterElement"])
  #expect(identity.eligibilityIssues.isEmpty)
}

@Test
func exactUnsupportedTypeNamesRemainValidScopedGenericParameters() throws {
  let file = SwiftSourceFrontend().parse(
    source: """
      //@ verify
      func characterIdentity<Character>(_ value: Character) -> Character { value }

      //@ verify
      func uuidIdentity<UUID>(_ value: UUID) -> UUID { value }

      //@ verify
      func dictionaryIdentity<Dictionary>(_ value: Dictionary) -> Dictionary { value }
      """,
    sourcePath: "/repo/ExactGenericNames.swift",
    moduleName: "Core"
  )

  for name in ["characterIdentity", "uuidIdentity", "dictionaryIdentity"] {
    let declaration = try #require(file.declarations.first { $0.name == name })
    #expect(declaration.eligibilityIssues.isEmpty)
  }
}

@Test
func actualAndQualifiedUnsupportedTypesRemainIneligible() throws {
  let file = SwiftSourceFrontend().parse(
    source: """
      //@ verify
      func actualCharacter(_ value: Character) -> Character { value }

      //@ verify
      func actualUUID(_ value: UUID) -> UUID { value }

      //@ verify
      func actualDictionary(_ value: Dictionary<Int, Int>) -> Int { 0 }

      //@ verify
      func qualified<Character, UUID, Dictionary>(
        _ character: Swift.Character,
        _ uuid: Foundation.UUID,
        _ dictionary: Swift.Dictionary<Int, Int>,
        characterWitness: Character,
        uuidWitness: UUID,
        dictionaryWitness: Dictionary
      ) -> Character {
        characterWitness
      }
      """,
    sourcePath: "/repo/ActualUnsupportedTypes.swift",
    moduleName: "Core"
  )

  let expectedCodes: [String: Set<String>] = [
    // `Character` is admitted since the grapheme text profile: whether it has verified semantics
    // is the profile's decision, made at type resolution where the diagnostic names the profile.
    "actualCharacter": [],
    "actualUUID": ["eligibility.type.uuid"],
    // Dictionaries are admitted since collections Stage 1: no eligibility issue, and an
    // unsupported spelling now fails at type resolution instead.
    "actualDictionary": [],
    "qualified": ["eligibility.type.uuid"],
  ]
  for (name, codes) in expectedCodes {
    let declaration = try #require(file.declarations.first { $0.name == name })
    #expect(Set(declaration.eligibilityIssues.map(\.code)) == codes)
  }
}
