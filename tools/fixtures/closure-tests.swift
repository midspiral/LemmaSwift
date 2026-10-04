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
      // Instantiate generated generics with references to catch accidental !new restrictions.
      try proved(output + #"""
        class ClosureReference {}
        method CheckClosureReferenceInstantiation() {
          var first := new ClosureReference;
          var second := new ClosureReference;
          var values := [first, second];
          var contained := queryPureGenericContains(values);
          var all := queryPureGenericAll(values);
          var position := queryPureGenericFirst(values);
          var mapped := queryPureGenericMap([1, 2], second);
          var identities := queryPureGenericIdentityMap(values);
          var filtered := queryPureGenericFilter(values);
          var reduced := queryPureGenericReduce(values, 7);
          var replacement := queryPureGenericReduce([1, 2], first);
          assert contained && all && position == Some(0);
          assert |mapped| == 2 && |identities| == 2 && |filtered| == 2;
          assert reduced == 7 && replacement == first;
        }
        """#)
      try checkReachedObligations(model: model)
      try checkTransformObligations(model: model)
      try checkPureObligations(model: model)
      try checkModule(model: model)
    }
    try checkRefusals()
    try checkReceiverOnce()
    try checkNoQuerySupport()
    print("Closure tests passed: Swift execution, query results and first-index minimality, map/filter order, left-fold results and accumulator safety, pure literal/generic operations and contract composition, capture snapshots, lazy and eager safety, both integer models, explicit refusals, cross-file compiler context, deterministic names, and single receiver/initial-value evaluation.")
  }

  private static func checkSwiftRuntime() {
    let arrays = [[], [0], [1, 1, 1], [1, 0, 1], [Int.min, 0, Int.max]]
    for values in arrays {
      precondition(queryMapIdentity(values) == values)
      precondition(queryMapGeneric(values) == values)
      precondition(queryMapOptionals(values) == values.map { Optional($0) })
      precondition(queryMapConstant(values, true) == Array(repeating: true, count: values.count))
      precondition(queryFilterGeneric(values) == values)
      precondition(queryMapRecords(values).map(\.value) == values)
      precondition(queryMapRecords(values).allSatisfy(\.enabled))
      let events = queryMapEvents(values)
      precondition(events.count == values.count)
      for (event, value) in zip(events, values) {
        guard case .value(let payload) = event else { fatalError("map changed an enum payload constructor") }
        precondition(payload == value)
      }
      for needle in [Int.min, -1, 0, 1, Int.max] {
        let matches = values.indices.filter { values[$0] == needle }
        precondition(queryContains(values, needle) == !matches.isEmpty)
        precondition(queryTyped(values, needle) == !matches.isEmpty)
        precondition(queryAll(values, needle) == values.allSatisfy { $0 >= needle })
        precondition(queryMapTyped(values, needle) == values.map { $0 >= needle })
        precondition(queryMapCapture(values, needle) == Array(repeating: needle, count: values.count))
        precondition(queryFilter(values, needle) == values.filter { $0 >= needle })
        precondition(queryReduceGeneric(values, needle) == needle)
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
    precondition(queryFilterOrder() == [3, 3, 2])
    precondition(queryMapBoolLiterals() == [true, false])
    precondition(queryReduceOrder() == 4 && queryReduceActualStates() == 1)
    for initial in [-100, 0, 100] { precondition(queryReduceTyped(initial) == initial - 6) }
    precondition(queryReduceOptional() == 8)
    let foldedRecord = queryReduceRecord()
    precondition(foldedRecord.value == 3 && foldedRecord.enabled)
    precondition(queryMapRequired() == [1, 2] && queryReduceRequired() == 2)
    for initial in [Int.min, 0, Int.max] { precondition(queryEmptyTransforms(initial)) }
    precondition(queryMapUnwrapped([nil, 7, nil], 3) == [3, 7, 3])
    let records = [QueryRecord(value: 3, enabled: true), QueryRecord(value: 1, enabled: false), QueryRecord(value: 3, enabled: true)]
    precondition(queryFilterRecords(records).map(\.value) == [3, 3])
    precondition(queryMapConstant([true, false], QueryRecord(value: 7, enabled: true)).map(\.value) == [7, 7])
    precondition(queryIgnoredParameters() && queryChainedTransforms() == 3)
    checkPureRuntime()
    precondition(!queryHasAny([] as [Int]) && !queryHasAnyViaCall([] as [Bool]))
    precondition(queryHasAny([QueryEvent.empty]) && queryHasAnyViaCall([QueryRecord(value: 7, enabled: true)]))
    precondition(queryOptionalGuarded([nil, QueryRecord(value: 7, enabled: true)], 0))
    precondition(!queryOptionalGuarded([QueryRecord(value: -1, enabled: true)], 0))
    for divisor in [0, -1, Int.min, Int.max] { precondition(querySkipOptionalFallback(divisor) == 0) }
    var evaluations = 0
    func produce() -> [Int] { evaluations += 1; return [1, 0] }
    precondition(produce().contains { $0 == 1 } && evaluations == 1)
    var evaluationOrder: [String] = []
    func receiver() -> [Int] { evaluationOrder.append("receiver"); return [1, 2] }
    func initial() -> Int { evaluationOrder.append("initial"); return 10 }
    precondition(receiver().reduce(initial()) { $0 - $1 } == 7)
    precondition(evaluationOrder == ["receiver", "initial"])
  }

  private static func emit(_ translated: TranslationResult, model: VerificationIntegerModel) throws -> String {
    var options = DafnyOptions()
    options.integerModel = model
    options.datatypes = translated.datatypes
    options.names = translated.names
    return try emitDafny(translated.functions, options: options)
  }

  private static func checkPureRuntime() {
    precondition(queryPureLiteralContains() && queryPureLiteralAll() && queryPureLiteralFirst() == 1)
    precondition(queryPureLiteralMap() == [8, 9] && queryPureLiteralFilter() == [2, 2])
    precondition(queryPureLiteralReduce() == 4 && queryPureCaptureSnapshot() == [8, 9])
    precondition(queryPureQuantifiedRequirement() == [1] && queryQuantifiedRequirement() == [2])
    precondition(queryPureComposition())
    // Generic callbacks must also accept reference-containing instantiations;
    // the callback only copies the references, without inspecting their state.
    final class ReferenceValue { }
    let first = ReferenceValue(), second = ReferenceValue(), replacement = ReferenceValue()
    for values in [[ReferenceValue](), [first, second, first]] {
      precondition(queryPureGenericContains(values) == !values.isEmpty)
      precondition(queryPureGenericAll(values))
      precondition(queryPureGenericFirst(values) == (values.isEmpty ? nil : 0))
      let mapped = queryPureGenericMap(values, replacement)
      precondition(mapped.count == values.count && mapped.allSatisfy { $0 === replacement })
      let identityMapped = queryPureGenericIdentityMap(values)
      precondition(identityMapped.count == values.count)
      for (actual, expected) in zip(identityMapped, values) { precondition(actual === expected) }
      let filtered = queryPureGenericFilter(values)
      precondition(filtered.count == values.count)
      for (actual, expected) in zip(filtered, values) { precondition(actual === expected) }
      precondition(queryPureGenericReduce(values, replacement) === replacement)
      let fromCapture = queryPureGenericCapturedIndex(values, values.isEmpty ? [] : [7])
      precondition(fromCapture.count == values.count && fromCapture.allSatisfy { $0 == 7 })
    }
    precondition(queryPureGenericReduceStates(first, second) == 1)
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

  private static func checkTransformObligations(model: VerificationIntegerModel) throws {
    // Transforms visit every element; reduce checks only the accumulator values
    // actually produced by the preceding invocations of its callback.
    for (name, resultType, body) in [
      ("map division", "[Int]", "[1, 0].map { 10 / $0 }"),
      ("map index", "[Int]", "[0, 1].map { [7][$0] }"),
      ("filter division", "[Int]", "[1, 0].filter { 10 / $0 > 0 }"),
      ("filter pure precondition", "[Int]", "[1, 0].filter { required($0) > 0 }"),
      ("map pure precondition", "[Int]", "[1, 0].map { required($0) }"),
      ("reduce reached accumulator", "Int", "[1, 0].reduce(0) { accumulator, element in 10 / (accumulator * element + element) }"),
      ("reduce pure precondition", "Int", "[1, 0].reduce(0) { accumulator, element in required(element) }"),
    ] {
      try rejectedProof(name, source: """
        //@ verify
        //@ pure
        //@ requires value != 0
        func required(_ value: Int) -> Int { value }
        //@ verify
        func test() -> \(resultType) { \(body) }
        """, diagnostic: "assertion", model: model)
    }
    for (name, resultType, body, contract) in [
      ("map order", "[Int]", "[1, 2].map { $0 }", #"\result == [2, 1]"#),
      ("map length", "[Int]", "[1, 2].map { $0 }", #"\result.count == 1"#),
      ("filter order", "[Int]", "[3, 1, 2].filter { $0 > 1 }", #"\result == [2, 3]"#),
      ("filter multiplicity", "[Int]", "[3, 3, 1].filter { $0 > 1 }", #"\result == [3]"#),
      ("reduce direction", "Int", "[1, 2, 3].reduce(10) { $0 - $1 }", #"\result == -8"#),
      ("reduce initial", "Int", "empty.reduce(7) { $0 + $1 }", #"\result == 0"#),
    ] {
      let setup = name == "reduce initial" ? "let empty: [Int] = []; " : ""
      try rejectedProof(name, source: """
        //@ verify
        //@ ensures \(contract)
        func test() -> \(resultType) { \(setup)return \(body) }
        """, diagnostic: "postcondition", model: model)
    }
    for (name, resultType, body) in [
      ("map overflow", "[Int]", "[9223372036854775807].map { $0 + 1 }"),
      ("reduce overflow", "Int", "[1].reduce(9223372036854775807) { $0 + $1 }"),
    ] {
      let source = "//@ verify\nfunc test() -> \(resultType) { \(body) }"
      if model == .swiftChecked {
        try rejectedProof(name, source: source, diagnostic: "assertion", model: model)
      } else {
        try proved(emit(translateSource(source, moduleName: "MathematicalTransform"), model: model))
      }
    }
  }

  private static func checkPureObligations(model: VerificationIntegerModel) throws {
    for (name, source) in [
      ("pure literal map result", #"""
        //@ verify
        //@ pure
        //@ ensures \result == [3, 2]
        func test() -> [Int] { [1, 2].map { $0 + 1 } }
        """#),
      ("pure generic filter count", #"""
        //@ verify
        //@ pure
        //@ ensures \result.count > values.count
        func test<T>(_ values: [T]) -> [T] { values.filter { _ in true } }
        """#),
      ("pure capture after mutation", #"""
        //@ verify
        //@ pure
        //@ ensures \result == [100, 101]
        func test() -> [Int] {
          var x = 7
          let result = [1, 2].map { $0 + x }
          x = 99
          return result
        }
        """#),
    ] {
      try rejectedProof(name, source: source, diagnostic: "postcondition", model: model)
    }
    for (name, resultType, body) in [
      ("pure reached map division", "[Int]", "[1, 0].map { 10 / $0 }"),
      ("pure reached filter division", "[Int]", "[1, 0].filter { 10 / $0 > 0 }"),
      ("pure reached reduce division", "Int", "[0, 1].reduce(1) { accumulator, element in element / accumulator }"),
    ] {
      try rejectedProof(name, source: """
        //@ verify
        //@ pure
        func test() -> \(resultType) { \(body) }
        """, diagnostic: "precondition", model: model)
    }
    for (name, source) in [
      ("pure generic reached capture index", #"""
        //@ verify
        //@ pure
        func test<T>(_ value: T) -> [Int] {
          let payload: [Int] = []
          return [value].map { _ in payload[0] }
        }
        """#),
      ("pure generic reached accumulator division", #"""
        //@ verify
        //@ pure
        func test<T>(_ value: T) -> Int {
          [value, value].reduce(1) { accumulator, _ in (accumulator - 1) / accumulator }
        }
        """#),
    ] {
      try rejectedProof(name, source: source, diagnostic: "precondition", model: model)
    }
  }

  private static func checkRefusals() throws {
    let refusals: [(String, String)] = [
      ("stored callback", "let predicate: (Int) -> Bool = { $0 > 0 }; return values.contains(where: predicate)"),
      ("capture list", "return values.contains { [needle] value in value == needle }"),
      ("callback statements", "return values.contains { value in let matched = value == needle; return matched }"),
      ("capture mutation", "var count = 0; return values.contains { value in count += 1; return value == count }"),
      ("nested query", "return values.contains { value in [value].allSatisfy { $0 == needle } }"),
      ("nested map", "return values.contains { value in [value].map { $0 + 1 }.count > 0 }"),
      ("stored transform", "let transform: (Int) -> Int = { $0 }; return values.map(transform).count > 0"),
      ("reduce into", "return values.reduce(into: 0) { count, value in count += value } == needle"),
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
    for (method, parameterType, resultType, arguments, constant) in [
      ("map", "(Int) -> Int", "[Int]", "", "[]"),
      ("filter", "(Int) -> Bool", "[Int]", "", "[]"),
      ("reduce", "(Int, Int) -> Int", "Int", "_ initial: Int, ", "99"),
    ] {
      let call = method == "reduce" ? "values.reduce(0) { $0 + $1 }"
        : method == "filter" ? "values.filter { $0 > 0 }" : "values.map { $0 }"
      try refused("custom \(method) overload", source: """
        extension Array where Element == Int {
          func \(method)(\(arguments)_ callback: \(parameterType)) -> \(resultType) { \(constant) }
        }
        //@ verify
        func test(_ values: [Int]) -> \(resultType) { \(call) }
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
    try refused("custom Boolean literal type", source: """
      struct OtherBoolean: ExpressibleByBooleanLiteral {
        let value: Bool
        init(booleanLiteral value: Bool) { self.value = value }
      }
      //@ verify
      func test() -> Bool {
        let value: OtherBoolean = true
        return value.value
      }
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
        //@ verify
        //@ ensures \result == [needle, needle]
        func mapped(_ needle: Int) -> [Int] {
          [Record(value: needle), Record(value: needle)].map { $0.value }
        }
        //@ verify
        //@ ensures \result == needle
        func reduced(_ needle: Int) -> Int {
          [Record(value: needle)].reduce(0) { accumulator, element in element.value }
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
    let transforms = #"""
      //@ verify
      //@ ensures \result == [7]
      func mapReceiver() -> [Int] { [7] }
      //@ verify
      //@ ensures \result == [7]
      func filterReceiver() -> [Int] { [7] }
      //@ verify
      //@ ensures \result == [7]
      func reduceReceiver() -> [Int] { [7] }
      //@ verify
      //@ ensures \result == 10
      func initialValue() -> Int { 10 }
      //@ verify
      //@ ensures \result == [7]
      func useMap() -> [Int] { mapReceiver().map { $0 } }
      //@ verify
      //@ ensures \result == [7]
      func useFilter() -> [Int] { filterReceiver().filter { $0 == 7 } }
      //@ verify
      //@ ensures \result == 3
      func useReduce() -> Int { reduceReceiver().reduce(initialValue()) { $0 - $1 } }
      """#
    let transformed = try emit(translateSource(transforms, moduleName: "TransformEvaluation"), model: .swiftChecked)
    for name in ["mapReceiver", "filterReceiver", "reduceReceiver", "initialValue"] {
      precondition(transformed.components(separatedBy: ":= \(name)(").count == 2, "\(name) was not evaluated once")
    }
    guard let receiverCall = transformed.range(of: ":= reduceReceiver("),
      let initialCall = transformed.range(of: ":= initialValue(") else { fatalError("Missing reduce operand evaluation") }
    precondition(receiverCall.lowerBound < initialCall.lowerBound, "Reduce operands were evaluated out of order")
    try proved(transformed)
  }

  private static func checkNoQuerySupport() throws {
    let source = #"""
      //@ verify
      //@ pure
      //@ ensures \result == value
      func identity(_ value: Int) -> Int { value }
      """#
    let plain = try translateSource(source, moduleName: "NoQueries")
    let query = try translateSource(#"""
      //@ verify
      //@ ensures \result == [7]
      func mappedValue() -> [Int] { [7].map { $0 } }
      """#, moduleName: "WithQueries")
    let helpers = ["CollectionQueryReady", "CollectionQueryCallbackFacts", "CollectionFind",
      "CollectionEagerReady", "CollectionMap", "CollectionFilter", "CollectionFilterFacts",
      "CollectionReduceCallbackFacts", "CollectionReduceReady", "CollectionReduceTotalReady", "CollectionReduce"]
    for model in [VerificationIntegerModel.swiftChecked, .mathematical] {
      let output = try emit(plain, model: model)
      for name in helpers {
        precondition(!output.contains(name), "No-query output unexpectedly includes \(name)")
      }
      try proved(output)
      let queryOutput = try emit(query, model: model)
      precondition(helpers.allSatisfy { queryOutput.contains($0) })
      let afterQuery = try emit(plain, model: model)
      precondition(afterQuery == output, "Collection features leaked into a later emission")

      // Each function starts fresh, while separately rendered module files
      // contribute to one support tracker. A pure sibling keeps its own shape.
      var options = DafnyOptions()
      options.integerModel = model
      options.includeSupport = false
      options.functions = query.functions + plain.functions
      let features = DafnyFeatures()
      let queryFile = try emitDafny(query.functions, options: options, features: features)
      let plainFile = try emitDafny(plain.functions, options: options, features: features)
      let independent = try emitDafny(plain.functions, options: options)
      precondition(features.collections && plainFile == independent)
      let together = try emitDafny(options.functions, options: options)
      let marker = "// Swift: identity"
      precondition(together.components(separatedBy: marker).last == independent.components(separatedBy: marker).last,
        "A collection-bearing sibling changed a plain pure function")
      let support = try emitDafnySupport(options: options, features: features)
      precondition(helpers.allSatisfy { support.contains($0) })
      try proved(support + queryFile + plainFile)
    }
  }
}
