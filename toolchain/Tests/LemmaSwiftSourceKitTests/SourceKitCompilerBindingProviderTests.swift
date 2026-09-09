import Foundation
import LemmaSwiftCompiler
import LemmaSwiftSourceKit
import LemmaSwiftSwiftFrontend
import Testing

@Test
func bindsACallToTheCompilerSelectedOverload() throws {
  let source = """
    func select(_ value: Int) -> Int { value }
    func select(_ value: Bool) -> Bool { value }

    func caller(_ value: Bool) -> Bool {
      select(value)
    }
    """
  let bound = try bind(source)
  let overloads = bound.declarations.filter { $0.name == "select" }
  let call = try #require(
    bound.compilerBindings?.references.first {
      $0.name.hasPrefix("select(") && $0.line == 5
    })
  let target = call.targetSymbolID

  #expect(overloads.count == 2)
  #expect(target == overloads[1].symbolID)
  #expect(target != overloads[0].symbolID)
}

@Test
func mapsASynthesizedMemberwiseConstructorToItsNominalDeclaration() throws {
  let source = """
    struct Pair {
      let value: Int
    }

    func makePair(_ value: Int) -> Pair {
      Pair(value: value)
    }
    """
  let bound = try bind(source)
  let pair = try #require(bound.declarations.first { $0.name == "Pair" })
  let constructor = try #require(
    bound.compilerBindings?.references.first {
      $0.kind.contains(".function.constructor") && $0.line == 6
    })

  #expect(constructor.targetSymbolID == pair.symbolID)
}

@Test
func bindsAFunctionValuedStaticPropertyReference() throws {
  let bound = try bind(
    """
    struct Host {
      static let identity: (Int) -> Int = { $0 }
      static func use(_ value: Int) -> Int { identity(value) }
    }
    """)
  let property = try #require(
    bound.declarations.first { $0.kind == .storedProperty && $0.name == "identity" })
  let reference = try #require(
    bound.compilerBindings?.references.first { $0.name == "identity" && $0.line == 3 },
    "\(bound.compilerBindings?.references ?? [])")

  #expect(reference.targetSymbolID == property.symbolID)
}

@Test
func bindsANestedFunctionValuedStaticPropertyReference() throws {
  let bound = try bind(
    """
    enum Outer {
      enum Inner {
        case marker
        static let identity: (Int) -> Int = { _ in 0 }
      }
      static func use(_ value: Int) -> Int { Inner.identity(value) }
    }
    """)
  let property = try #require(
    bound.declarations.first { $0.kind == .storedProperty && $0.name == "identity" })
  let reference = try #require(
    bound.compilerBindings?.references.first { $0.name == "identity" && $0.line == 6 },
    "\(bound.compilerBindings?.references ?? [])")

  #expect(
    reference.targetSymbolID == property.symbolID,
    Comment(rawValue: "declarations: \(bound.declarations); reference: \(reference)"))
}

@Test
func bindsANestedPropertyDespiteASameNamedTopLevelType() throws {
  let bound = try bind(
    """
    enum A {
      enum B {
        case marker
        static let identity: (Int) -> Int = { _ in 0 }
      }
      static func caller(_ value: Int) -> Int { B.identity(value) }
    }
    struct B { static func identity(_ value: Int) -> Int { value } }
    """)
  let property = try #require(
    bound.declarations.first { $0.kind == .storedProperty && $0.name == "identity" })
  let reference = try #require(
    bound.compilerBindings?.references.first { $0.name == "identity" && $0.line == 6 })

  #expect(reference.targetSymbolID == property.symbolID)
}

@Test
func semanticResolutionKeepsACompilerBoundFunctionPropertyOutOfCallableLookup() throws {
  let bound = try bind(
    """
    public enum A {
      public enum B {
        case marker
        public static let identity: (Int) -> Int = { _ in 0 }
      }

      //@ pure
      //@ verify
      public static func caller(_ value: Int) -> Int {
        return B.identity(value)
      }
    }

    public struct B {
      //@ pure
      //@ verify
      public static func identity(_ value: Int) -> Int { value }
    }
    """)
  let resolution = SemanticResolver(defaultModuleName: "BindingTests")
    .resolve(RawExtractionBundle(files: [bound]))

  #expect(
    resolution.diagnostics.contains { $0.code == "semantic.call.unverified-lexical-target" },
    Comment(
      rawValue: "\(resolution.diagnostics); references: "
        + "\(bound.compilerBindings?.references ?? [])"))
}

@Test
func reportsCompilerInferredLocalAndGenericCallTypes() throws {
  let bound = try bind(
    """
    func identity<Element>(_ value: Element) -> Element { value }
    func use(_ value: Int) -> Int {
      let local = identity(value)
      return local
    }
    """)
  let facts = try #require(bound.compilerBindings?.typeFacts)
  let local = try #require(
    facts.first { $0.kind == .variable && $0.type.spelling == "Swift.Int" })
  let callee = try #require(
    facts.first { $0.kind == .expression && $0.type.kind == .function })

  #expect(local.type.spelling == "Swift.Int")
  #expect(callee.type.kind == .function)
  #expect(callee.type.children.map(\.spelling) == ["Swift.Int", "Swift.Int"])
}

private func bind(_ source: String) throws -> RawSourceFile {
  let directory = FileManager.default.temporaryDirectory
    .appendingPathComponent("LemmaSwift-SourceKit-tests-\(UUID().uuidString)")
  let file = directory.appendingPathComponent("Input.swift")
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: directory) }
  try source.write(to: file, atomically: true, encoding: .utf8)

  let raw = SwiftSourceFrontend().parse(
    source: source,
    sourcePath: "Input.swift",
    moduleName: "BindingTests"
  )
  let result = try SourceKitCompilerBindingProvider().bind(
    RawExtractionBundle(files: [raw]),
    sources: [
      CompilerBindingSource(
        absolutePath: file.path,
        logicalPath: "Input.swift",
        moduleName: "BindingTests"
      )
    ]
  )
  return try #require(result.files.first)
}
