import Foundation

@main struct StructTests {
  static func main() throws {
    // Also execute the positive fixture as ordinary Swift, with annotations
    // ignored by the compiler, to check concrete record/copy behavior.
    let lap = makeLap("focus", ["work", "timer"], 7)
    precondition(readDuration(lap) == 7)
    precondition(sectionMatches(lap, "focus") && !sectionMatches(lap, "break"))
    precondition(hasTag(lap, "timer") && !hasTag(lap, "rest"))
    precondition(knownLabelAndTag())
    let history = makeHistory(7, true)
    precondition(firstDuration(history) == 7 && history.entries[0].selected)
    let model = Model(activeLap: lap, history: history)
    precondition(activeDuration(model) == 7)
    let pair = makePair(1, 2)
    precondition(pair.first == 1 && pair.second == 2)
    let copy = recordCopy(lap, 99)
    precondition(copy.first == 7 && copy.second == 99 && lap.duration == 7)
    let replaced = replaceArrayElement(7, 99)
    precondition(replaced.count == 2 && replaced[0].duration == 99 && replaced[1].duration == 7)
    precondition(readFields() == 42 && nestedType(true) && !nestedType(false))
    _ = makeEmpty()

    let refusals: [(name: String, diagnostic: String, source: String)] = [
      ("transformed initializer", "may only assign self.field = parameter", """
        struct Record { let value: Int; init(value: Int) { self.value = value + 1 } }
        //@ verify
        func build(_ n: Int) -> Record { Record(value: n) }
        """),
      ("initializer side effect", "unconditional, total memberwise assignment", """
        struct Record {
          let value: Int
          init(value: Int) { print(value); self.value = value }
        }
        //@ verify
        func build(_ n: Int) -> Record { Record(value: n) }
        """),
      ("stored default", "Stored default initializers", """
        struct Record { var value: Int = 99 }
        //@ verify
        func build(_ n: Int) -> Record { Record(value: n) }
        """),
      ("omitted default", "explicitly supply every stored field", """
        struct Record { var value: Int = 99 }
        //@ verify
        func build() -> Record { Record() }
        """),
      ("computed getter", "compiler-bound stored field", """
        struct Record { let value: Int; var count: Int { 99 } }
        //@ verify
        func read(_ record: Record) -> Int { record.count }
        """),
      ("extension getter", "compiler-bound stored field", """
        struct Record { let value: Int }
        extension Record { var other: Int { 99 } }
        //@ verify
        func read(_ record: Record) -> Int { record.other }
        """),
      ("property observer", "Stored-property observers", """
        struct Record { var value: Int { didSet {} } }
        //@ verify
        func read(_ record: Record) -> Int { record.value }
        """),
      ("lazy storage", "lazy storage", """
        struct Record { lazy var value: Int = 1 }
        //@ verify
        func identity(_ record: Record) -> Record { record }
        """),
      ("generic record", "No verification model for type", """
        struct Record<T> { let value: T }
        //@ verify
        func read(_ record: Record<Int>) -> Int { record.value }
        """),
      ("reference storage", "No verification model for type", """
        class Box { var value: Int = 0 }
        struct Record { let box: Box }
        //@ verify
        func identity(_ record: Record) -> Record { record }
        """),
      ("raw enum storage", "Raw-value enums are unsupported", """
        enum Value: Int { case number }
        struct Record { let value: Value }
        //@ verify
        func identity(_ record: Record) -> Record { record }
        """),
      ("unsupported field after recursive storage", "No verification model for type", """
        struct Node { let children: [Node]; let weight: Double }
        //@ verify
        func identity(_ node: Node) -> Node { node }
        """),
      ("record equality", "No verification model for operator '=='", """
        struct Record: Equatable { let value: Int }
        //@ verify
        func equal(_ a: Record, _ b: Record) -> Bool { a == b }
        """),
      ("custom equality", "No verification model for operator '=='", """
        struct Record: Equatable {
          let value: Int
          static func == (a: Record, b: Record) -> Bool { true }
        }
        //@ verify
        func equal(_ a: Record, _ b: Record) -> Bool { a == b }
        """),
      ("array-of-record equality", "No verification model for operator '=='", """
        struct Record: Equatable { let value: Int }
        //@ verify
        func equal(_ a: [Record], _ b: [Record]) -> Bool { a == b }
        """),
      ("out-of-profile string literal", "asciiNoCR rejects", """
        //@ verify
        func label() -> String { "café" }
        """),
      ("custom String equality", "Operator is not a supported Swift standard-library operation", #"""
        extension String {
          static func == (left: String, right: String) -> Bool { false }
        }
        //@ verify
        //@ ensures \result == true
        func equal() -> Bool { "a" == "a" }
        """#),
      ("custom String inequality", "Operator is not a supported Swift standard-library operation", #"""
        extension String {
          static func != (left: String, right: String) -> Bool { false }
        }
        //@ verify
        //@ ensures \result == true
        func differ() -> Bool { "a" != "b" }
        """#),
      ("custom String equality in contract", "Operator is not a supported Swift standard-library operation", """
        extension String {
          static func == (left: String, right: String) -> Bool { false }
        }
        //@ verify
        //@ ensures "a" == "a"
        func constant() -> Bool { true }
        """),
      ("field mutation", "Mutation requires a local variable", """
        struct Record { var value: Int }
        //@ verify
        func update(_ original: Record) -> Record {
          var copy = original
          copy.value = 1
          return copy
        }
        """),
      ("property wrapper", "attribute syntax", """
        @propertyWrapper struct Wrapped {
          var wrappedValue: Int
        }
        struct Record { @Wrapped var value: Int }
        //@ verify
        func read(_ record: Record) -> Int { record.value }
        """),
    ]
    for test in refusals {
      do {
        _ = try translateSource(test.source, moduleName: "StructRefusal")
      } catch let error as TranslationError {
        guard error.description.contains(test.diagnostic) else {
          throw TranslationError("\(test.name): unexpected refusal: \(error)")
        }
        continue
      }
      throw TranslationError("\(test.name): unsupported record operation was accepted")
    }

    // Unselected files can supply overloads too. Use the compiler-selected
    // declaration's module, not the file containing the verified function.
    for spelling in ["==", "!="] {
      let right = spelling == "==" ? "a" : "b"
      let sources = [
        TranslationInput(path: "StringOperators.swift", source: """
          extension String {
            static func \(spelling) (left: String, right: String) -> Bool { false }
          }
          """),
        TranslationInput(path: "Use.swift", source: """
          //@ verify
          //@ ensures \\result == true
          func customComparison() -> Bool { "a" \(spelling) "\(right)" }
          """),
      ]
      do {
        _ = try translateModule(sources: sources, moduleName: "StringOperatorRefusal",
          integerModel: "swiftChecked", textProfile: "asciiNoCR")
      } catch let error as TranslationError {
        guard error.description.contains("Operator is not a supported Swift standard-library operation") else {
          throw error
        }
        continue
      }
      throw TranslationError("Custom String \(spelling) across files was accepted")
    }

    // The canonical datatype orders fields as first/second, while Swift must
    // evaluate these calls as second/first before invoking the initializer.
    let ordered = try translateSource(#"""
      struct Pair {
        let first: Int
        let second: Int
        init(second: Int, first: Int) { self.first = first; self.second = second }
      }
      //@ verify
      //@ ensures \result == 1
      func computeFirst() -> Int { 1 }
      //@ verify
      //@ ensures \result == 2
      func computeSecond() -> Int { 2 }
      //@ verify
      //@ ensures \result.first == 1
      //@ ensures \result.second == 2
      func build() -> Pair { Pair(second: computeSecond(), first: computeFirst()) }
      """#, moduleName: "Order")
    guard let build = ordered.functions.last,
      case .returned(.construct(_, let arguments, _, let order)) = build.body.first,
      case .call(let second, _, _) = arguments[0],
      case .call(let first, _, _) = arguments[1] else {
      throw TranslationError("Reordered constructor lost its argument evaluation order")
    }
    precondition(order == [1, 0])
    precondition(second == ordered.functions[1].id && first == ordered.functions[0].id)
    var options = DafnyOptions()
    options.datatypes = ordered.datatypes
    options.names = ordered.names
    let emitted = try emitDafny(ordered.functions, options: options)
    guard let secondCall = emitted.range(of: ":= computeSecond();"),
      let firstCall = emitted.range(of: ":= computeFirst();") else {
      throw TranslationError("Reordered constructor did not emit both argument calls")
    }
    precondition(secondCall.lowerBound < firstCall.lowerBound)
    let orderedProof = try verifyDafny(emitted)
    precondition(orderedProof.contains("0 errors"))

    // A type-only file must contribute shapes. Calls and field identities cross
    // file boundaries; nested names must not collapse to their short spelling.
    let sources = [
      TranslationInput(path: "Domain.swift", source: """
        struct Record { let label: String; let tags: [String]; let value: Int }
        struct History { let records: [Record] }
        enum Namespace { struct Record { let value: Bool } }
        """),
      TranslationInput(path: "Factory.swift", source: #"""
        //@ verify
        //@ pure
        //@ ensures \result.label == label
        //@ ensures \result.tags.contains("timer")
        //@ ensures \result.value == n
        func makeRecord(_ label: String, _ n: Int) -> Record {
          .init(label: label, tags: ["timer"], value: n)
        }
        """#),
      TranslationInput(path: "Use.swift", source: #"""
        //@ verify
        //@ ensures \result.records.count == 1
        //@ ensures \result.records[0].label == label
        //@ ensures \result.records[0].tags.contains("timer")
        //@ ensures \result.records[0].value == n
        func makeHistory(_ label: String, _ n: Int) -> History {
          History(records: [makeRecord(label, n)])
        }
        //@ verify
        //@ ensures \result == flag
        func readNested(_ flag: Bool) -> Bool {
          let record = Namespace.Record(value: flag)
          return record.value
        }
        """#),
    ]
    let artifacts = try translateModule(sources: sources, moduleName: "Records",
      integerModel: "swiftChecked", textProfile: "asciiNoCR")
    precondition(artifacts["Domain.dfy"] == nil)
    let reversed = try translateModule(sources: sources.reversed(), moduleName: "Records",
      integerModel: "swiftChecked", textProfile: "asciiNoCR")
    precondition(artifacts == reversed, "Module output depends on source order or temporary paths")
    let combined = artifacts.keys.sorted().map { artifacts[$0]! }.joined(separator: "\n")
    let proof = try verifyDafny(combined)
    precondition(proof.contains("0 errors"))

    let ambiguous = ["First.swift", "Second.swift"].map { name in
      TranslationInput(path: name, source: """
        fileprivate struct Token { let value: Int }
        //@ verify
        private func read(_ token: Token) -> Int { token.value }
        """)
    }
    do {
      _ = try translateModule(sources: ambiguous, moduleName: "Ambiguous",
        integerModel: "swiftChecked", textProfile: "asciiNoCR")
      throw TranslationError("Ambiguous compiler type spelling was accepted")
    } catch let error as TranslationError {
      guard error.description.contains("multiple local identities") else { throw error }
    }
    print("Struct integration checks passed: Swift runtime cases, \(refusals.count) refusal cases, 2 cross-file String operator refusals, ordered construction and cross-file module proofs, deterministic emission, and ambiguous-identity rejection.")
  }
}
