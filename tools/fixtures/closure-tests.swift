import Foundation

@main struct ClosureTests {
  static func main() throws {
    checkSwiftRuntime()
    let path = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("closures.swift")
    let source = try String(contentsOf: path, encoding: .utf8)
    let translated = try translateSource(source, moduleName: "ClosureQueries")
    let repeated = try translateSource(source, moduleName: "ClosureQueries")
    for model in [VerificationIntegerModel.swiftChecked, .mathematical] {
      let output = try emit(translated, model: model)
      let repeatedOutput = try emit(repeated, model: model)
      precondition(output == repeatedOutput, "Closure output depends on temporary compiler paths")
      try proved(output)
      try checkReachedObligations(model: model)
      try checkModule(model: model)
    }
    try checkRefusals()
    try checkReceiverOnce()
    try checkNoQuerySupport()
    print("Closure query tests passed: Swift execution, quantified results and first-index minimality, capture snapshots, lazy safety, both integer models, explicit refusals, cross-file compiler context, deterministic names, and single receiver evaluation.")
  }

  private static func checkSwiftRuntime() {
    let arrays = [[], [0], [1, 1, 1], [1, 0, 1], [Int.min, 0, Int.max]]
    for values in arrays {
      for needle in [Int.min, -1, 0, 1, Int.max] {
        let matches = values.indices.filter { values[$0] == needle }
        precondition(queryContains(values, needle) == !matches.isEmpty)
        precondition(queryTyped(values, needle) == !matches.isEmpty)
        precondition(queryAll(values, needle) == values.allSatisfy { $0 >= needle })
        let first = queryFirst(values, needle)
        precondition(first == matches.first)
        if let first {
          precondition(values[first] == needle && !values[..<first].contains(needle))
        }
      }
    }
    for needle in [Int.min, 0, Int.max] {
      precondition(queryShadowing(needle) && queryCaptureSnapshot(needle) && queryArraySnapshot(needle))
      precondition(queryReceiverSnapshot(needle) == 0)
      precondition(queryOptionals([nil, needle], needle))
      precondition(queryRecords([QueryRecord(value: needle, enabled: true)], QueryRecord(value: needle, enabled: false)))
      precondition(queryEvents([.empty, .value(needle), .value(needle)], needle) == 1)
    }
    precondition(!queryRecords([], QueryRecord(value: 0, enabled: true)))
    precondition(queryEvents([], 0) == nil && queryEvents([.empty], 0) == nil)
    precondition(queryOptionals([nil], 0) && !queryOptionals([], 0))
    precondition(queryLabels(["focus", "break", "focus"], "focus") && !queryLabels([], "focus"))
    for flag in [false, true] { precondition(queryFlags([], flag) && queryFlags([flag, flag], flag)) }
    precondition(querySkipRequired() && querySkipDivision() && !querySkipAll())
    precondition(queryGuardedDivision([0, 1]) && !queryGuardedDivision([-1, 0]))
    precondition(querySkipOverflow() == 0 && querySkipIndex() && querySkipUnwrap() == 0)
    precondition(queryEmpty())
    precondition(!queryHasAny([] as [Int]) && !queryHasAnyViaCall([] as [Bool]))
    precondition(queryHasAny([QueryEvent.empty]) && queryHasAnyViaCall([QueryRecord(value: 7, enabled: true)]))
    precondition(queryOptionalGuarded([nil, QueryRecord(value: 7, enabled: true)], 0))
    precondition(!queryOptionalGuarded([QueryRecord(value: -1, enabled: true)], 0))
    for divisor in [0, -1, Int.min, Int.max] { precondition(querySkipOptionalFallback(divisor) == 0) }
    var evaluations = 0
    func produce() -> [Int] { evaluations += 1; return [1, 0] }
    precondition(produce().contains { $0 == 1 } && evaluations == 1)
  }

  private static func emit(_ translated: TranslationResult, model: VerificationIntegerModel) throws -> String {
    var options = DafnyOptions()
    options.integerModel = model
    options.datatypes = translated.datatypes
    options.names = translated.names
    return try emitDafny(translated.functions, options: options)
  }

  private static func proved(_ output: String) throws {
    let result = try verifyDafny(output)
    precondition(result.contains("0 errors"), result)
  }

  private static func checkReachedObligations(model: VerificationIntegerModel) throws {
    // Translation must succeed: these are real Dafny obligations, not frontend
    // refusals. Later elements are reached unless an earlier result ends the query.
    let failures: [(String, String, String)] = [
      ("division", "[1, 0].allSatisfy { 10 / $0 > 0 }", "assertion"),
      ("index", "[0, 1].allSatisfy { [7][$0] == 7 }", "assertion"),
      ("unwrap", "values.allSatisfy { $0! == 7 }", "assertion"),
      ("firstIndex missing match", "[1, 0].firstIndex { 10 / $0 == 0 } != nil", "assertion"),
      ("pure callee precondition", "[1, 0].allSatisfy { required($0) }", "assertion"),
    ]
    for (name, body, diagnostic) in failures {
      let setup = name == "unwrap" ? "let values: [Int?] = [7, nil]; " : ""
      let source = """
        //@ verify
        //@ pure
        //@ requires value != 0
        func required(_ value: Int) -> Bool { value != 0 }
        //@ verify
        func test() -> Bool { \(setup)return \(body) }
        """
      try rejectedProof(name, source: source, diagnostic: diagnostic, model: model)
    }
    try rejectedProof("reached optional fallback", source: """
      struct Record { let value: Int }
      //@ verify
      func test() -> Bool {
        let values: [Record?] = [Record(value: 7), nil]
        let divisor = 0
        return values.allSatisfy { ($0?.value ?? (10 / divisor)) == 7 }
      }
      """, diagnostic: "assertion", model: model)
    try rejectedProof("callback recursion", source: """
      //@ verify
      //@ pure
      func loops(_ value: Int) -> Bool { [value].contains { loops($0) } }
      """, diagnostic: "decreases", model: model)
    for (name, resultType, body, contract) in [
      ("empty contains", "Bool", "empty.contains { $0 == 1 }", #"\result"#),
      ("empty allSatisfy", "Bool", "empty.allSatisfy { $0 == 1 }", #"!\result"#),
      ("first-index minimality", "Int?", "[7, 7, 7].firstIndex { $0 == 7 }", #"\result == 2"#),
    ] {
      let setup = name.hasPrefix("empty ") ? "let empty: [Int] = []; " : ""
      try rejectedProof(name, source: """
        //@ verify
        //@ ensures \(contract)
        func test() -> \(resultType) { \(setup)return \(body) }
        """, diagnostic: "postcondition", model: model)
    }
    let overflow = """
      //@ verify
      func test() -> Bool { [0, 9223372036854775807].allSatisfy { $0 + 1 > 0 } }
      """
    if model == .swiftChecked {
      try rejectedProof("overflow", source: overflow, diagnostic: "assertion", model: model)
      try rejectedProof("signed division overflow", source: """
        //@ verify
        func test() -> Bool { [-9223372036854775808].contains { $0 / -1 > 0 } }
        """, diagnostic: "assertion", model: model)
    } else {
      try proved(emit(translateSource(overflow, moduleName: "MathematicalQuery"), model: model))
    }
  }

  private static func rejectedProof(_ name: String, source: String, diagnostic: String,
    model: VerificationIntegerModel) throws {
    let output = try emit(translateSource(source, moduleName: "QueryObligation"), model: model)
    do {
      _ = try verifyDafny(output)
      fatalError("Dafny accepted \(name) under \(model.rawValue)")
    } catch let error as TranslationError {
      precondition(error.description.lowercased().contains(diagnostic), "Unexpected \(name) diagnostic: \(error)")
    }
  }

  private static func checkRefusals() throws {
    let refusals: [(String, String)] = [
      ("stored callback", "let predicate: (Int) -> Bool = { $0 > 0 }; return values.contains(where: predicate)"),
      ("capture list", "return values.contains { [needle] value in value == needle }"),
      ("callback statements", "return values.contains { value in let matched = value == needle; return matched }"),
      ("capture mutation", "var count = 0; return values.contains { value in count += 1; return value == count }"),
      ("nested query", "return values.contains { value in [value].allSatisfy { $0 == needle } }"),
      ("map", "return values.map { $0 + 1 }.contains(needle)"),
      ("filter", "return values.filter { $0 == needle }.count > 0"),
      ("reduce", "return values.reduce(0) { $0 + $1 } == needle"),
      ("first element query", "return values.first { $0 == needle } != nil"),
      ("last index query", "return values.lastIndex { $0 == needle } != nil"),
      ("non-pure callback call", "return values.contains { plain($0) }"),
    ]
    for (name, body) in refusals {
      try refused(name, source: """
        //@ verify
        func plain(_ value: Int) -> Bool { value > 0 }
        //@ verify
        func test(_ values: [Int], _ needle: Int) -> Bool { \(body) }
        """)
    }
    for method in ["contains", "allSatisfy", "firstIndex"] {
      let label = method == "allSatisfy" ? "" : "where "
      let resultType = method == "firstIndex" ? "Int?" : "Bool"
      let constant = method == "firstIndex" ? "nil" : "false"
      try refused("custom \(method) overload", source: """
        extension Array where Element == Int {
          func \(method)(\(label)predicate: (Int) -> Bool) -> \(resultType) { \(constant) }
        }
        //@ verify
        func test(_ values: [Int]) -> \(resultType) { values.\(method) { $0 > 0 } }
        """)
    }
    try refused("escaping callback", source: """
      func invoke(_ predicate: @escaping (Int) -> Bool) -> Bool { predicate(0) }
      //@ verify
      func test() -> Bool { invoke { $0 == 0 } }
      """)
    try refused("throwing callback", source: """
      enum Failure: Error { case failed }
      //@ verify
      func test(_ values: [Int]) -> Bool {
        (try? values.contains { value in if value == 0 { throw Failure.failed }; return true }) ?? false
      }
      """)
    try refused("specification query", source: #"""
      //@ verify
      //@ ensures values.contains { $0 == 0 }
      func test(_ values: [Int]) -> Bool { true }
      """#)
    try refused("custom Array.Index alias", source: """
      extension Array where Element == Int { typealias Index = Int }
      //@ verify
      func test(_ values: [Int]) -> Int? { values.firstIndex { $0 > 0 } }
      """)
  }

  private static func refused(_ name: String, source: String) throws {
    do {
      _ = try translateSource(source, moduleName: "QueryRefusal")
      fatalError("Accepted unsupported \(name)")
    } catch is TranslationError { }
  }

  private static func checkModule(model: VerificationIntegerModel) throws {
    let inputs = [
      TranslationInput(path: "Record.swift", source: "struct Record { let value: Int }"),
      TranslationInput(path: "Predicate.swift", source: """
        //@ verify
        //@ pure
        func matches(_ record: Record, _ needle: Int) -> Bool { record.value == needle }
        """),
      TranslationInput(path: "Use.swift", source: #"""
        //@ verify
        //@ ensures \result == 0
        func use(_ needle: Int) -> Int? {
          let values = [Record(value: needle), Record(value: needle)]
          return values.firstIndex { matches($0, needle) }
        }
        """#),
    ]
    let context = SwiftCompilationContext(arguments: ["-D", "QUERY_CONTEXT"])
    let artifacts = try translateModule(sources: inputs, moduleName: "ClosureModule",
      integerModel: model.rawValue, textProfile: "asciiNoCR", context: context)
    let again = try translateModule(sources: inputs.reversed(), moduleName: "ClosureModule",
      integerModel: model.rawValue, textProfile: "asciiNoCR", context: context)
    precondition(artifacts == again && artifacts["Record.dfy"] == nil)
    try proved(artifacts.keys.sorted().map { artifacts[$0]! }.joined(separator: "\n"))

    // Selected functions remain unconditional. A primitive-only companion file
    // proves that the supplied context reaches the original-source typecheck,
    // without asking nominal modeling to interpret conditional shape evidence.
    let conditionalInputs = [
      TranslationInput(path: "Context.swift", source: """
        #if QUERY_CONTEXT
        let queryContextWitness: Int = 1
        #else
        let queryContextWitness: Int = true
        #endif
        """),
      TranslationInput(path: "Use.swift", source: #"""
        //@ verify
        //@ ensures \result == 0
        func use() -> Int? { [7, 7].firstIndex { $0 == 7 } }
        """#),
    ]
    let selected: Set<String> = ["Use.swift"]
    let conditional = try translateModule(sources: conditionalInputs, moduleName: "ConditionalQueryModule",
      integerModel: model.rawValue, textProfile: "asciiNoCR", context: context, verificationPaths: selected)
    let reversed = try translateModule(sources: conditionalInputs.reversed(), moduleName: "ConditionalQueryModule",
      integerModel: model.rawValue, textProfile: "asciiNoCR", context: context, verificationPaths: selected)
    precondition(conditional == reversed && conditional["Context.dfy"] == nil && conditional["Use.dfy"] != nil)
    try proved(conditional.keys.sorted().map { conditional[$0]! }.joined(separator: "\n"))
    do {
      _ = try translateModule(sources: conditionalInputs, moduleName: "MissingQueryContext",
        integerModel: model.rawValue, textProfile: "asciiNoCR", verificationPaths: selected)
      fatalError("Conditional compilation source ignored the absent QUERY_CONTEXT flag")
    } catch let error as SwiftCompilerError {
      precondition(error.description.contains("cannot convert value of type 'Bool'"), error.description)
    }
  }

  private static func checkReceiverOnce() throws {
    let source = #"""
      //@ verify
      //@ ensures \result.count == 1 && \result[0] == needle
      func produce(_ needle: Int) -> [Int] { [needle] }
      //@ verify
      //@ ensures \result
      func use(_ needle: Int) -> Bool { produce(needle).contains { $0 == needle } }
      """#
    let output = try emit(translateSource(source, moduleName: "QueryReceiver"), model: .swiftChecked)
    precondition(output.components(separatedBy: ":= produce(").count == 2, "Query receiver was not evaluated once")
    try proved(output)
  }

  private static func checkNoQuerySupport() throws {
    let source = "//@ verify\nfunc identity(_ value: Int) -> Int { value }"
    for model in [VerificationIntegerModel.swiftChecked, .mathematical] {
      let output = try emit(translateSource(source, moduleName: "NoQueries"), model: model)
      for name in ["CollectionQueryReady", "CollectionQueryTotalReady", "CollectionQueryCallbackFacts",
        "CollectionContains", "CollectionAllSatisfy", "CollectionFirstIndex"] {
        precondition(!output.contains(name), "No-query output unexpectedly includes \(name)")
      }
      try proved(output)
    }
  }
}
