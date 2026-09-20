import Foundation

@main struct EnumTests {
  static func main() throws {
    // Run the same source fixture as Swift, independently of its Dafny proofs.
    for time in [Int.min, -1, 0, 1, Int.max] {
      precondition(nonnegativeTime(setTime(time)) == max(time, 0))
      precondition(eventDuration(makeLapEvent(time)) == time)
      precondition(eventDuration(makeTimerEvent(time)) == max(time, 0))
      precondition(eventDuration(makeEventLog(time).entries[0]) == time)
      precondition(isHistory(makeEventLog(time).entries[0]))
      precondition(payloadShadowing(.setTime(time)) == 99)
      precondition(mutablePayload(.setTime(time)) == 7)
      precondition(payloadOrder(time, 99) == 99 && payloadOrder(99, time) == time)
      precondition(qualifiedCase(time) == time)
    }
    precondition(nonnegativeTime(resetTimer()) == 0)
    precondition(payloadShadowing(.reset) == 99 && mutablePayload(.reset) == 7)
    for flag in [false, true] {
      precondition(sameCaseNames(flag) == flag && switchExpression(flag) == flag)
      precondition(enabledEvent(.lap(record: EnumLap(duration: 1), enabled: flag)) == flag)
    }
    precondition(!enabledEvent(.idle) && !enabledEvent(.history([])))
    precondition(!isHistory(.idle) && !isHistory(.timer(.reset)))
    precondition(nestedSwitch(.timer(.setTime(7))) == 0 && nestedSwitch(.idle) == 0)
    precondition(loopInsideSwitch(.reset) == 7 && loopInsideSwitch(.setTime(0)) == 7)
    precondition(switchInsideLoop(.reset, 5) == 0 && switchInsideLoop(.setTime(1), 5) == 0)

    let refusals: [(name: String, diagnostic: String, source: String)] = [
      ("raw Int enum", "Raw-value enums", """
        enum E: Int { case a, b }
        //@ verify
        func f(_ e: E) -> E { e }
        """),
      ("raw Int64 enum", "Raw-value enums", """
        enum E: Int64 { case a, b }
        //@ verify
        func f(_ e: E) -> E { e }
        """),
      ("generic enum", "No verification model", """
        enum E<T> { case value(T) }
        //@ verify
        func f(_ e: E<Int>) -> E<Int> { e }
        """),
      ("indirect enum", "Indirect enums", """
        indirect enum E { case end; case next(E) }
        //@ verify
        func f(_ e: E) -> E { e }
        """),
      ("indirect case", "indirect enum cases", """
        enum E { case end; indirect case next(E) }
        //@ verify
        func f(_ e: E) -> E { e }
        """),
      ("array-mediated recursion", "Recursive nominal value types", """
        enum E { case children([E]) }
        //@ verify
        func f(_ e: E) -> E { e }
        """),
      ("empty enum", "Empty enums", """
        enum E {}
        //@ verify
        func f(_ e: E) -> E { e }
        """),
      ("reference payload", "No verification model", """
        class Box {}
        enum E { case value(Box) }
        //@ verify
        func f(_ e: E) -> E { e }
        """),
      ("tuple payload", "No verification model", """
        enum E { case value((Int, Bool)) }
        //@ verify
        func f(_ e: E) -> E { e }
        """),
      ("default payload", "Defaulted", """
        enum E { case value(Int = 9) }
        //@ verify
        func f() -> E { .value() }
        """),
      ("enum equality", "No verification model for operator '=='", """
        enum E: Equatable { case value(Int); case end }
        //@ verify
        func f(_ a: E, _ b: E) -> Bool { a == b }
        """),
      ("custom equality", "No verification model for operator '=='", """
        enum E: Equatable {
          case value(Int); case end
          static func == (a: E, b: E) -> Bool { true }
        }
        //@ verify
        func f(_ a: E, _ b: E) -> Bool { a == b }
        """),
      ("where pattern", "without where clauses", """
        enum E { case value(Int); case end }
        //@ verify
        func f(_ e: E) -> Int {
          switch e { case .value(let n) where n > 0: return n; default: return 0 }
        }
        """),
      ("literal payload pattern", "only bindings and wildcards", """
        enum E { case value(Int); case end }
        //@ verify
        func f(_ e: E) -> Int {
          switch e { case .value(42): return 1; default: return 0 }
        }
        """),
      ("nested payload pattern", "only bindings and wildcards", """
        enum Inner { case value(Int); case end }
        enum E { case inner(Inner); case end }
        //@ verify
        func f(_ e: E) -> Int {
          switch e { case .inner(.end): return 1; default: return 0 }
        }
        """),
      ("grouped patterns", "one case pattern per arm", """
        enum E { case a, b }
        //@ verify
        func f(_ e: E) -> Int { switch e { case .a, .b: return 0 } }
        """),
      ("expression pattern", "compiler-bound enum case", """
        enum E: Equatable { case a, b; static var chosen: E { .b } }
        //@ verify
        func f(_ e: E) -> Int { switch e { case .chosen: return 1; default: return 0 } }
        """),
      ("switch break inside loop", "break from a switch", """
        enum E { case a, b }
        //@ verify
        func f(_ e: E) -> Int {
          while true { switch e { case .a: break; case .b: return 1 }; return 0 }
        }
        """),
      ("fallthrough", "Unsupported statement", """
        enum E { case a, b }
        //@ verify
        func f(_ e: E) -> Int { switch e { case .a: fallthrough; case .b: return 0 } }
        """),
      ("integer switch", "Only switches over modeled enums", """
        //@ verify
        func f(_ n: Int) -> Int { switch n { case 0: return 1; default: return 0 } }
        """),
      ("custom initializer", "Enum construction requires a bound case", """
        enum E { case a, b; init() { self = .b } }
        //@ verify
        func f() -> E { E() }
        """),
      ("computed metatype", "static type qualifier", """
        enum E { case a, b }
        func getType() -> E.Type { print("effect"); return E.self }
        //@ verify
        func f() -> E { getType().a }
        """),
      ("static factory overload", "Only compiler-bound free-function calls", """
        enum E {
          case value(Int)
          static func value(flag: Bool) -> E { .value(99) }
        }
        //@ verify
        func f() -> E { E.value(flag: true) }
        """),
      ("repeated case", "Repeated enum cases", """
        enum E { case a, b }
        //@ verify
        func f(_ e: E) -> Int {
          switch e { case .a: return 1; case .a: return 2; case .b: return 0 }
        }
        """),
      ("false payload assertion", "assertion", #"""
        enum E { case value(Int); case end }
        //@ verify
        func f(_ e: E) -> Int {
          switch e {
          case .value(let n):
            //@ assert n == 0
            return n
          case .end: return 0
          }
        }
        """#),
      ("unproved payload refinement", "subset constraints", #"""
        enum E { case value(Int); case end }
        //@ verify
        //@ type n nat
        func f(_ e: E) -> Int {
          switch e { case .value(let n): return n; case .end: return 0 }
        }
        """#),
    ]
    for test in refusals {
      do {
        let translated = try translateSource(test.source, moduleName: "EnumRefusal")
        if test.name == "false payload assertion" || test.name == "unproved payload refinement" {
          var options = DafnyOptions()
          options.datatypes = translated.datatypes
          options.names = translated.names
          _ = try verifyDafny(emitDafny(translated.functions, options: options))
        }
      } catch let error as TranslationError {
        guard error.description.contains(test.diagnostic) else {
          throw TranslationError("\(test.name): unexpected refusal: \(error)")
        }
        continue
      }
      throw TranslationError("\(test.name): unsupported behavior was accepted")
    }

    do {
      _ = try translateSource("""
        enum E { case a, b }
        //@ verify
        func f(_ e: E) -> Int { switch e { case .a: return 0 } }
        """, moduleName: "MissingCase")
      throw TranslationError("Nonexhaustive switch bypassed Swift typechecking")
    } catch let error as SwiftCompilerError {
      precondition(error.description.contains("exhaustive"))
    }

    // A type-only file supplies both records and enum products. Reversing the
    // inputs must not alter case, field, or local names in emitted artifacts.
    let sources = [
      TranslationInput(path: "Domain.swift", source: """
        struct Record { let n: Int }
        enum Action { case reset; case pair(Record, Bool) }
        """),
      TranslationInput(path: "Use.swift", source: #"""
        //@ verify
        //@ pure
        func read(_ action: Action) -> Int {
          switch action {
          case .reset: return 0
          case .pair(let record, let flag): return flag ? record.n : 0
          }
        }
        //@ verify
        //@ ensures read(\result) == n
        func make(_ n: Int) -> Action { .pair(Record(n: n), true) }
        """#),
    ]
    let artifacts = try translateModule(sources: sources, moduleName: "EnumFiles",
      integerModel: "swiftChecked", textProfile: "asciiNoCR")
    let reversed = try translateModule(sources: sources.reversed(), moduleName: "EnumFiles",
      integerModel: "swiftChecked", textProfile: "asciiNoCR")
    precondition(artifacts == reversed && artifacts["Domain.dfy"] == nil)
    let proof = try verifyDafny(artifacts.keys.sorted().map { artifacts[$0]! }.joined(separator: "\n"))
    precondition(proof.contains("0 errors"))
    print("Enum tests passed: Swift execution, \(refusals.count) refusal/proof-failure cases, and cross-file proofs.")
  }
}
