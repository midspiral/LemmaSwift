import Foundation

@main struct ContainsTests {
  static func main() throws {
    try checkStandardIdentity()
    // Execute the very same fixture as Swift; annotations have no runtime effect.
    let arrays: [[Int]] = [[], [0], [-2], [-1], [7], [Int.min, -3, 0, 7, Int.max]]
    for values in arrays {
      for lower in [Int.min, -2, 0, 7, Int.max] {
        for upper in [Int.min, -1, 7, Int.max] {
          for enabled in [false, true] {
            precondition(containsRange(values, lower, upper, enabled)
              == values.contains { $0 >= lower && $0 <= upper && enabled })
          }
        }
        precondition(containsSnapshot(values, lower) == values.contains { $0 != lower })
        precondition(containsShadow(values, lower) == values.contains(7))
      }
      precondition(containsNegative(values) == values.contains { $0 == -1 || $0 < -2 })
      precondition(containsMinimum(values) == values.contains(Int.min))
      precondition(containsAny(values) == !values.isEmpty)
    }

    let source = try String(contentsOfFile: CommandLine.arguments[1], encoding: .utf8)
    let translated = try translateSource(source, moduleName: "ContainsFixture")
    let repeated = try translateSource(source, moduleName: "ContainsFixture")
    for model in [VerificationIntegerModel.swiftChecked, .mathematical] {
      var options = DafnyOptions()
      options.integerModel = model
      let emitted = try emitDafny(translated.functions, options: options)
      let emittedAgain = try emitDafny(repeated.functions, options: options)
      precondition(emitted == emittedAgain,
        "Contains emission depends on compiler temporary paths")
      precondition(emitted.contains("exists "), "Contains must reuse quantifier lowering")
      let proof = try verifyDafny(emitted)
      precondition(proof.contains("0 errors"))

      // A genuinely false contract must reach Dafny and fail in both models.
      let bad = try translateSource("""
        //@ verify
        //@ ensures \\result
        func bad(_ values: [Int]) -> Bool { values.contains { value in false } }
        """, moduleName: "ContainsFalse")
      do {
        _ = try verifyDafny(emitDafny(bad.functions, options: options))
        fatalError("Dafny accepted false contains contract")
      } catch let error as TranslationError {
        precondition(error.description.lowercased().contains("postcondition"), "Unexpected error: \(error)")
      }
    }

    // All refusal inputs typecheck as Swift. The verifier must fail closed.
    let bodies: [(String, String)] = [
      ("shorthand parameter", "values.contains { $0 == limit }"),
      ("typed parameter", "values.contains { (value: Int) in value == limit }"),
      ("local capture", "let local = limit; return values.contains { value in value == local }"),
      ("mutable capture", "var local = limit; local = 0; return values.contains { value in value == local }"),
      ("local receiver", "let copy = values; return copy.contains { value in value == limit }"),
      ("literal receiver", "[1, 2].contains { value in value == limit }"),
      ("arithmetic", "values.contains { value in value + 1 == limit }"),
      ("division", "values.contains { value in 10 / value == limit }"),
      ("negated variable", "values.contains { value in -value == limit }"),
      ("indexing", "values.contains { value in value == values[0] }"),
      ("helper call", "values.contains { value in predicate(value) }"),
      ("multiple statements", "values.contains { value in let same = value == limit; return same }"),
      ("mutation", "var found = false; return values.contains { value in found = true; return value == limit }"),
      ("capture list", "values.contains { [limit] value in value == limit }"),
      ("callback variable", "let predicate = { (value: Int) in value == limit }; return values.contains(where: predicate)"),
      ("ternary", "values.contains { value in value == limit ? true : false }"),
      ("other operation", "values.allSatisfy { value in value == limit }"),
      ("nested callback", "values.contains { value in values.contains { other in other == value } }"),
    ]
    for (name, body) in bodies {
      try refuse(name, """
        func predicate(_ value: Int) -> Bool { true }
        //@ verify
        func f(_ values: [Int], _ limit: Int) -> Bool { \(body) }
        """)
    }
    for (name, source) in [
      ("generic enclosing function", "func f<T>(_ values: [Int], _ unused: T) -> Bool { values.contains { value in value == 0 } }"),
      ("pure enclosing function", "//@ pure\nfunc f(_ values: [Int]) -> Bool { values.contains { value in value == 0 } }"),
      ("specification callback", "//@ ensures values.contains { value in value == 0 }\nfunc f(_ values: [Int]) -> Bool { false }"),
      ("inout receiver", "func f(_ values: inout [Int]) -> Bool { values.contains { value in value == 0 } }"),
      ("inout capture", "func f(_ values: [Int], _ limit: inout Int) -> Bool { values.contains { value in value == limit } }"),
      ("other element type", "func f(_ values: [Bool]) -> Bool { values.contains { value in value } }"),
      ("effect annotation", "func f(_ values: [Int]) throws -> Bool { try values.contains { value throws in value == 0 } }"),
    ] { try refuse(name, "//@ verify\n" + source) }
    for declaration in [
      "extension Array where Element == Int { func contains(where predicate: (Int) -> Bool) -> Bool { false } }",
      "extension Int { static func == (left: Int, right: Int) -> Bool { true } }",
      "extension Bool { static func && (lhs: Bool, rhs: @autoclosure () throws -> Bool) rethrows -> Bool { true } }",
    ] {
      try refuse("custom method/operator", declaration + """

        //@ verify
        func f(_ values: [Int]) -> Bool { values.contains { value in value == 0 && true } }
        """)
    }
    print("Contains tests passed: native Swift, both Dafny integer models, deterministic emission and subset refusals.")
  }

  private static func checkStandardIdentity() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ContainsIdentity-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }
    let input = directory.appendingPathComponent("Input.swift")
    let extensionFile = directory.appendingPathComponent("Extension.swift")
    let prefix = "//@ verify\nfunc f(_ values: [Int]) -> Bool { values."
    let source = prefix + "contains { value in value == 0 } }"
    let custom = "extension Array where Element == Int { func contains(where predicate: (Int) -> Bool) -> Bool { false } }"
    try source.write(to: input, atomically: true, encoding: .utf8)
    try custom.write(to: extensionFile, atomically: true, encoding: .utf8)
    for version in ["5", "6"] {
      let context = SwiftCompilationContext(arguments: ["-swift-version", version], workingDirectory: directory.path)
      let standard = try CompilerSession(sourcePath: input.path, moduleName: "StandardContains", context: context)
      let expected = try standard.symbol(at: prefix.utf8.count).usr
      let probed = try standard.standardArrayContainsUSR()
      let repeated = try standard.standardArrayContainsUSR()
      precondition(probed == expected && repeated == expected, "Probe must return the standard identity consistently")

      // The application call sees the extension; the isolated probe must not.
      let paths = [input.path, extensionFile.path]
      try SwiftCompiler.typecheck(arguments: SwiftCompiler.arguments(sourcePath: input.path,
        moduleName: "CustomContains", sourcePaths: paths, context: context))
      let session = try CompilerSession(sourcePath: input.path, moduleName: "CustomContains", sourcePaths: paths, context: context)
      let selected = try session.symbol(at: prefix.utf8.count)
      precondition(selected.moduleName == "CustomContains" && selected.usr != expected)
      let isolated = try session.standardArrayContainsUSR()
      precondition(isolated == expected, "Application extension contaminated the probe")
      do {
        _ = try translateModule(sources: [TranslationInput(path: "Input.swift", source: source),
          TranslationInput(path: "Extension.swift", source: custom)], moduleName: "CustomContains",
          integerModel: "swiftChecked", textProfile: "asciiNoCR", context: context)
        fatalError("Accepted cross-file custom contains")
      } catch let error as TranslationError {
        precondition(error.description.contains("contains is not the supported Swift.Array.contains(where:) operation"))
      }
    }
  }

  private static func refuse(_ name: String, _ source: String) throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ContainsRefusal-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }
    let input = directory.appendingPathComponent("Input.swift")
    try source.write(to: input, atomically: true, encoding: .utf8)
    try SwiftCompiler.typecheck(arguments: SwiftCompiler.arguments(sourcePath: input.path, moduleName: "ContainsRefusal"))
    do {
      _ = try translateSource(source, moduleName: "ContainsRefusal")
      fatalError("Accepted unsupported \(name)")
    } catch is TranslationError { }
  }
}
