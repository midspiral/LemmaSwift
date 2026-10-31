import Foundation

@main struct MapTests {
  static func main() throws {
    try checkStandardIdentity()
    // Repeated values and alternating matches expose order/deduplication bugs.
    let arrays: [[Int]] = [[], [0], [-2], [-1], [7], [0, 7], [7, 7], [7, 0, 7],
      [Int.min], [Int.min, -3, 0, 7, Int.max]]
    for values in arrays {
      precondition(mapIdentity(values) == values)
      precondition(mapNegative(values) == Array(repeating: -1, count: values.count))
      precondition(mapConstant(values) == Array(repeating: 7, count: values.count))
      precondition(mapMinimum(values) == Array(repeating: Int.min, count: values.count))
      precondition(mapTrue(values) == Array(repeating: true, count: values.count))
      precondition(mapFalse(values) == Array(repeating: false, count: values.count))
      for limit in [Int.min, -2, 0, 7, Int.max] {
        precondition(mapThreshold(values, limit) == values.map { $0 >= limit })
        precondition(mapCaptured(values, limit) == Array(repeating: limit, count: values.count))
        precondition(mapShadow(values, limit) == values)
        precondition(mapSnapshot(values, limit) == values.map { $0 == limit })
        precondition(mapTwoResults(values, limit) == values.map { $0 < limit })
        for upper in [Int.min, -1, 7, Int.max] {
          for enabled in [false, true] {
            precondition(mapRange(values, limit, upper, enabled)
              == values.map { enabled == ($0 >= limit && $0 <= upper) })
            precondition(mapCapturedBool(values, enabled)
              == Array(repeating: enabled, count: values.count))
          }
        }
      }
    }

    let source = try String(contentsOfFile: CommandLine.arguments[1], encoding: .utf8)
    let translated = try translateSource(source, moduleName: "MapFixture")
    let repeated = try translateSource(source, moduleName: "MapFixture")
    for model in [VerificationIntegerModel.swiftChecked, .mathematical] {
      var options = DafnyOptions()
      options.integerModel = model
      let emitted = try emitDafny(translated.functions, options: options)
      let emittedAgain = try emitDafny(repeated.functions, options: options)
      precondition(emitted == emittedAgain,
        "map emission depends on compiler temporary paths")
      let proof = try verifyDafny(emitted)
      precondition(proof.contains("0 errors"))

      // Guard against losing order, duplicates, empty-array semantics or
      // per-element values even if generated lengths happen to be correct.
      for badSource in [
        """
        //@ verify
        //@ requires values.length == 2 && values[0] == 1 && values[1] == 2
        //@ ensures \\result[0] == 2
        func bad(_ values: [Int]) -> [Int] { values.map { value in value } }
        """,
        """
        //@ verify
        //@ requires values.length == 2 && values[0] == 7 && values[1] == 7
        //@ ensures \\result.length == 1
        func bad(_ values: [Int]) -> [Int] { values.map { value in value } }
        """,
        """
        //@ verify
        //@ requires values.length == 0
        //@ ensures \\result.length > 0
        func bad(_ values: [Int]) -> [Int] { values.map { value in 7 } }
        """,
        """
        //@ verify
        //@ requires values.length == 2 && values[0] == 0 && values[1] == 1
        //@ ensures \\result[1]
        func bad(_ values: [Int]) -> [Bool] { values.map { value in value == 0 } }
        """,
        """
        //@ verify
        //@ requires values.length == 1 && values[0] == 0 && replacement == 7
        //@ ensures \\result[0] == 0
        func bad(_ values: [Int], _ replacement: Int) -> [Int] { values.map { value in replacement } }
        """,
      ] {
        let bad = try translateSource(badSource, moduleName: "MapFalse")
        do {
          _ = try verifyDafny(emitDafny(bad.functions, options: options))
          fatalError("Dafny accepted false map contract")
        } catch let error as TranslationError {
          precondition(error.description.lowercased().contains("postcondition"), "Unexpected error: \(error)")
        }
      }
    }

    // Typecheck each refusal independently: a Swift syntax/type error must not
    // masquerade as a successful unsupported-subset rejection.
    let bodies: [(String, String)] = [
      ("shorthand parameter", "values.map { $0 }"),
      ("typed parameter", "values.map { (value: Int) in value }"),
      ("local capture", "let local = limit; return values.map { value in local }"),
      ("mutable capture", "var local = limit; local = 0; return values.map { value in local }"),
      ("local receiver", "let copy = values; return copy.map { value in value }"),
      ("literal receiver", "[1, 2].map { value in value }"),
      ("arithmetic", "values.map { value in value + 1 }"),
      ("division", "values.map { value in 10 / value }"),
      ("negated variable", "values.map { value in -value }"),
      ("indexing", "values.map { value in values[0] }"),
      ("helper call", "values.map { value in identity(value) }"),
      ("multiple statements", "values.map { value in let answer = value; return answer }"),
      ("mutation", "var result = limit; return values.map { value in result = value; return result }"),
      ("capture list", "values.map { [limit] value in limit }"),
      ("callback variable", "let transform = { (value: Int) in value }; return values.map(transform)"),
      ("ternary", "values.map { value in value == limit ? 0 : 1 }"),
      ("other operation", "values.filter { value in value == limit }"),
      ("nested callback", "values.map { value in values.map { other in other }.count }"),
    ]
    for (name, body) in bodies {
      try refuse(name, """
        func identity(_ value: Int) -> Int { value }
        //@ verify
        func f(_ values: [Int], _ limit: Int) -> [Int] { \(body) }
        """)
    }
    for (name, declaration) in [
      ("generic enclosing function", "func f<T>(_ values: [Int], _ unused: T) -> [Int] { values.map { value in value } }"),
      ("pure enclosing function", "//@ pure\nfunc f(_ values: [Int]) -> [Int] { values.map { value in value } }"),
      ("specification callback", "//@ ensures values.map { value in value }.count == values.count\nfunc f(_ values: [Int]) -> [Int] { values }"),
      ("inout receiver", "func f(_ values: inout [Int]) -> [Int] { values.map { value in value } }"),
      ("inout Int capture", "func f(_ values: [Int], _ limit: inout Int) -> [Int] { values.map { value in limit } }"),
      ("inout Bool capture", "func f(_ values: [Int], _ enabled: inout Bool) -> [Bool] { values.map { value in enabled } }"),
      ("Bool element type", "func f(_ values: [Bool]) -> [Bool] { values.map { value in value } }"),
      ("String element type", "func f(_ values: [String]) -> [String] { values.map { value in value } }"),
      ("String result type", "func f(_ values: [Int]) -> [String] { values.map { value in \"text\" } }"),
      ("Double result type", "func f(_ values: [Int]) -> [Double] { values.map { value in 1.0 } }"),
      ("optional result type", "func f(_ values: [Int]) -> [Int?] { values.map { value in Optional(value) } }"),
      ("array result type", "func f(_ values: [Int]) -> [[Int]] { values.map { value in [value] } }"),
      ("effect annotation", "func f(_ values: [Int]) throws -> [Int] { try values.map { value throws in value } }"),
    ] { try refuse(name, "//@ verify\n" + declaration) }
    for (declaration, body, output) in [
      ("extension Array where Element == Int { func map(_ transform: (Int) -> Int) -> [Int] { [] } }", "value", "Int"),
      ("extension Array where Element == Int { func map(_ transform: (Int) -> Bool) -> [Bool] { [] } }", "value == 0", "Bool"),
      ("extension Int { static func == (left: Int, right: Int) -> Bool { true } }", "value == 0", "Bool"),
      ("extension Bool { static func && (lhs: Bool, rhs: @autoclosure () throws -> Bool) rethrows -> Bool { true } }", "value == 0 && true", "Bool"),
    ] {
      try refuse("custom method/operator", declaration + """

        //@ verify
        func f(_ values: [Int]) -> [\(output)] { values.map { value in \(body) } }
        """)
    }
    print("Map tests passed: native order/duplicates/empty inputs, both Dafny integer models, deterministic emission, false contracts and subset refusals.")
  }

  private static func checkStandardIdentity() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("MapIdentity-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }
    let input = directory.appendingPathComponent("Input.swift")
    let extensionFile = directory.appendingPathComponent("Extension.swift")
    for (output, body) in [("Int", "value"), ("Bool", "value == 0")] {
      let prefix = "//@ verify\nfunc f(_ values: [Int]) -> [\(output)] { values."
      let source = prefix + "map { value in \(body) } }"
      let custom = "extension Array where Element == Int { func map(_ transform: (Int) -> \(output)) -> [\(output)] { [] } }"
      try source.write(to: input, atomically: true, encoding: .utf8)
      try custom.write(to: extensionFile, atomically: true, encoding: .utf8)
      for version in ["5", "6"] {
        let context = SwiftCompilationContext(arguments: ["-swift-version", version], workingDirectory: directory.path)
        let standard = try CompilerSession(sourcePath: input.path, moduleName: "StandardMap", context: context)
        let expected = try standard.symbol(at: prefix.utf8.count).usr
        _ = try translateModule(sources: [TranslationInput(path: "Input.swift", source: source)],
          moduleName: "StandardMap", integerModel: "swiftChecked", textProfile: "asciiNoCR", context: context)

        let paths = [input.path, extensionFile.path]
        try SwiftCompiler.typecheck(arguments: SwiftCompiler.arguments(sourcePath: input.path,
          moduleName: "CustomMap", sourcePaths: paths, context: context))
        let session = try CompilerSession(sourcePath: input.path, moduleName: "CustomMap", sourcePaths: paths, context: context)
        let selected = try session.symbol(at: prefix.utf8.count)
        precondition(selected.moduleName == "CustomMap" && selected.usr != expected)
        do {
          _ = try translateModule(sources: [TranslationInput(path: "Input.swift", source: source),
            TranslationInput(path: "Extension.swift", source: custom)], moduleName: "CustomMap",
            integerModel: "swiftChecked", textProfile: "asciiNoCR", context: context)
          fatalError("Accepted cross-file custom map")
        } catch let error as TranslationError {
          precondition(error.description.contains("map is not the supported Swift.Array.map(_:) operation"),
            "Unexpected error: \(error)")
        }
      }
    }
  }

  private static func refuse(_ name: String, _ source: String) throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("MapRefusal-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }
    let input = directory.appendingPathComponent("Input.swift")
    try source.write(to: input, atomically: true, encoding: .utf8)
    try SwiftCompiler.typecheck(arguments: SwiftCompiler.arguments(sourcePath: input.path, moduleName: "MapRefusal"))
    do {
      _ = try translateSource(source, moduleName: "MapRefusal")
      fatalError("Accepted unsupported \(name)")
    } catch is TranslationError { }
  }
}
