import Foundation

@main struct AllSatisfyTests {
  static func main() throws {
    try checkStandardIdentity()
    // Include all/some/none matches and empty inputs, not just singleton arrays.
    let arrays: [[Int]] = [[], [0], [-2], [-1], [7], [0, 7], [7, 7], [Int.min], [Int.min, -3, 0, 7, Int.max]]
    for values in arrays {
      for lower in [Int.min, -2, 0, 7, Int.max] {
        for upper in [Int.min, -1, 7, Int.max] {
          for enabled in [false, true] {
            precondition(allSatisfyRange(values, lower, upper, enabled)
              == values.allSatisfy { enabled ? ($0 >= lower && $0 <= upper) : ($0 < lower || $0 > upper) })
          }
        }
        precondition(allSatisfySnapshot(values, lower) == values.allSatisfy { $0 != lower })
        precondition(allSatisfyShadow(values, lower) == values.allSatisfy { $0 == 7 })
        precondition(!allSatisfyAndContains(values, lower))
      }
      precondition(allSatisfyNegative(values) == values.allSatisfy { $0 == -1 || $0 < -2 })
      precondition(allSatisfyMinimum(values) == values.allSatisfy { $0 == Int.min })
      precondition(allSatisfyAlways(values))
      precondition(allSatisfyNever(values) == values.isEmpty)
    }

    let source = try String(contentsOfFile: CommandLine.arguments[1], encoding: .utf8)
    let translated = try translateSource(source, moduleName: "AllSatisfyFixture")
    let repeated = try translateSource(source, moduleName: "AllSatisfyFixture")
    // No specification quantifier can hide a missing query quantifier here.
    let query = try translateSource("""
      //@ verify
      func f(_ values: [Int]) -> Bool { values.allSatisfy { value in value == 0 } }
      """, moduleName: "AllSatisfyQuery")
    for model in [VerificationIntegerModel.swiftChecked, .mathematical] {
      var options = DafnyOptions()
      options.integerModel = model
      let emitted = try emitDafny(translated.functions, options: options)
      let emittedAgain = try emitDafny(repeated.functions, options: options)
      precondition(emitted == emittedAgain,
        "allSatisfy emission depends on compiler temporary paths")
      let queryDafny = try emitDafny(query.functions, options: options)
      precondition(queryDafny.contains("forall ") && queryDafny.contains("(!((0 <= ")
        && queryDafny.contains(" || "),
        "allSatisfy must lower to a guarded universal quantifier")
      let proof = try verifyDafny(emitted)
      precondition(proof.contains("0 errors"))

      for source in [
        """
        //@ verify
        //@ requires values.length == 2 && values[0] == 0 && values[1] == 1
        //@ ensures \\result
        func bad(_ values: [Int]) -> Bool { values.allSatisfy { value in value == 0 } }
        """,
        """
        //@ verify
        //@ requires values.length == 0
        //@ ensures !\\result
        func bad(_ values: [Int]) -> Bool { values.allSatisfy { value in value == 0 } }
        """,
        """
        //@ verify
        //@ requires values.length == 0
        //@ ensures !\\result
        func bad(_ values: [Int]) -> Bool { values.allSatisfy { value in false } }
        """,
      ] {
        let bad = try translateSource(source, moduleName: "AllSatisfyFalse")
        do {
          _ = try verifyDafny(emitDafny(bad.functions, options: options))
          fatalError("Dafny accepted false allSatisfy contract")
        } catch let error as TranslationError {
          precondition(error.description.lowercased().contains("postcondition"), "Unexpected error: \(error)")
        }
      }
    }

    // Every refusal typechecks first, so a Swift error cannot satisfy this test.
    let bodies: [(String, String)] = [
      ("shorthand parameter", "values.allSatisfy { $0 == limit }"),
      ("typed parameter", "values.allSatisfy { (value: Int) in value == limit }"),
      ("local capture", "let local = limit; return values.allSatisfy { value in value == local }"),
      ("mutable capture", "var local = limit; local = 0; return values.allSatisfy { value in value == local }"),
      ("local receiver", "let copy = values; return copy.allSatisfy { value in value == limit }"),
      ("literal receiver", "[1, 2].allSatisfy { value in value == limit }"),
      ("arithmetic", "values.allSatisfy { value in value + 1 == limit }"),
      ("division", "values.allSatisfy { value in 10 / value == limit }"),
      ("negated variable", "values.allSatisfy { value in -value == limit }"),
      ("indexing", "values.allSatisfy { value in value == values[0] }"),
      ("helper call", "values.allSatisfy { value in predicate(value) }"),
      ("multiple statements", "values.allSatisfy { value in let same = value == limit; return same }"),
      ("mutation", "var found = false; return values.allSatisfy { value in found = true; return value == limit }"),
      ("capture list", "values.allSatisfy { [limit] value in value == limit }"),
      ("callback variable", "let predicate = { (value: Int) in value == limit }; return values.allSatisfy(predicate)"),
      ("ternary", "values.allSatisfy { value in value == limit ? true : false }"),
      ("other operation", "values.firstIndex { value in value == limit } != nil"),
      ("nested callback", "values.allSatisfy { value in values.contains { other in other == value } }"),
    ]
    for (name, body) in bodies {
      try refuse(name, """
        func predicate(_ value: Int) -> Bool { true }
        //@ verify
        func f(_ values: [Int], _ limit: Int) -> Bool { \(body) }
        """)
    }
    for (name, source) in [
      ("generic enclosing function", "func f<T>(_ values: [Int], _ unused: T) -> Bool { values.allSatisfy { value in value == 0 } }"),
      ("pure enclosing function", "//@ pure\nfunc f(_ values: [Int]) -> Bool { values.allSatisfy { value in value == 0 } }"),
      ("specification callback", "//@ ensures values.allSatisfy { value in value == 0 }\nfunc f(_ values: [Int]) -> Bool { false }"),
      ("inout receiver", "func f(_ values: inout [Int]) -> Bool { values.allSatisfy { value in value == 0 } }"),
      ("inout capture", "func f(_ values: [Int], _ limit: inout Int) -> Bool { values.allSatisfy { value in value == limit } }"),
      ("other element type", "func f(_ values: [Bool]) -> Bool { values.allSatisfy { value in value } }"),
      ("effect annotation", "func f(_ values: [Int]) throws -> Bool { try values.allSatisfy { value throws in value == 0 } }"),
    ] { try refuse(name, "//@ verify\n" + source) }
    for declaration in [
      "extension Array where Element == Int { func allSatisfy(_ predicate: (Int) -> Bool) -> Bool { false } }",
      "extension Int { static func == (left: Int, right: Int) -> Bool { true } }",
      "extension Bool { static func && (lhs: Bool, rhs: @autoclosure () throws -> Bool) rethrows -> Bool { true } }",
    ] {
      try refuse("custom method/operator", declaration + """

        //@ verify
        func f(_ values: [Int]) -> Bool { values.allSatisfy { value in value == 0 && true } }
        """)
    }
    print("allSatisfy tests passed: native Swift, both Dafny integer models, deterministic emission and subset refusals.")
  }

  private static func checkStandardIdentity() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("AllSatisfyIdentity-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }
    let input = directory.appendingPathComponent("Input.swift")
    let extensionFile = directory.appendingPathComponent("Extension.swift")
    let prefix = "//@ verify\nfunc f(_ values: [Int]) -> Bool { values."
    let source = prefix + "allSatisfy { value in value == 0 } }"
    let custom = "extension Array where Element == Int { func allSatisfy(_ predicate: (Int) -> Bool) -> Bool { false } }"
    try source.write(to: input, atomically: true, encoding: .utf8)
    try custom.write(to: extensionFile, atomically: true, encoding: .utf8)
    for version in ["5", "6"] {
      let context = SwiftCompilationContext(arguments: ["-swift-version", version], workingDirectory: directory.path)
      let standard = try CompilerSession(sourcePath: input.path, moduleName: "StandardAllSatisfy", context: context)
      let expected = try standard.symbol(at: prefix.utf8.count).usr
      _ = try translateModule(sources: [TranslationInput(path: "Input.swift", source: source)],
        moduleName: "StandardAllSatisfy", integerModel: "swiftChecked", textProfile: "asciiNoCR", context: context)

      let paths = [input.path, extensionFile.path]
      try SwiftCompiler.typecheck(arguments: SwiftCompiler.arguments(sourcePath: input.path,
        moduleName: "CustomAllSatisfy", sourcePaths: paths, context: context))
      let session = try CompilerSession(sourcePath: input.path, moduleName: "CustomAllSatisfy", sourcePaths: paths, context: context)
      let selected = try session.symbol(at: prefix.utf8.count)
      precondition(selected.moduleName == "CustomAllSatisfy" && selected.usr != expected)
      do {
        _ = try translateModule(sources: [TranslationInput(path: "Input.swift", source: source),
          TranslationInput(path: "Extension.swift", source: custom)], moduleName: "CustomAllSatisfy",
          integerModel: "swiftChecked", textProfile: "asciiNoCR", context: context)
        fatalError("Accepted cross-file custom allSatisfy")
      } catch let error as TranslationError {
        precondition(error.description.contains("allSatisfy is not the supported Swift.Array.allSatisfy(_:) operation"),
          "Unexpected error: \(error)")
      }
    }
  }

  private static func refuse(_ name: String, _ source: String) throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("AllSatisfyRefusal-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }
    let input = directory.appendingPathComponent("Input.swift")
    try source.write(to: input, atomically: true, encoding: .utf8)
    try SwiftCompiler.typecheck(arguments: SwiftCompiler.arguments(sourcePath: input.path, moduleName: "AllSatisfyRefusal"))
    do {
      _ = try translateSource(source, moduleName: "AllSatisfyRefusal")
      fatalError("Accepted unsupported \(name)")
    } catch is TranslationError { }
  }
}
