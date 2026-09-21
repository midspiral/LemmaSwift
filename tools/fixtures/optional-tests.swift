import Foundation

@main struct OptionalTests {
  static func main() throws {
    let values: [Int?] = [nil, Int.min, -1, 0, 1, Int.max]
    for value in values {
      precondition(optionalOrZero(value) == (value ?? 0))
      precondition(optionalIf(value) == (value ?? 9))
      precondition(optionalGuard(value) == (value ?? 9))
      precondition(optionalSwitch(value) == (value ?? 0))
      precondition(optionalPresence(value) == (value == nil))
      precondition(optionalMutable(value) == 7)
      precondition(optionalCopy(value) == value && optionalNames(value) == 42)
      precondition(optionalNested(value) != nil && (optionalNested(value) ?? nil) == value)
      precondition(optionalEqualityPromotion(value))
      for choose in [false, true] { precondition(optionalElseIf(value, choose) == (value ?? 0)) }
      for other in values {
        precondition(optionalAlternative(value, other) == (value ?? other))
        precondition(optionalConditions(.some(value), other) == ((value ?? 0) > 0 && (other ?? 0) > 0 ? value! : 0))
        precondition(optionalCoalescingPromotion(value, .some(other)) != nil)
      }
      if let value {
        precondition(optionalWrap(value) == value)
        precondition(optionalCalls(value) == value && optionalArgumentPromotion(value) == value)
        precondition(optionalCollections(value) == value && optionalQualified(value) == value)
        precondition(optionalRecursive(value))
      }
    }
    precondition(optionalNone() == nil && optionalSomeNil() != nil && (optionalSomeNil() ?? nil) == nil)
    precondition(optionalConditions(nil, 7) == 0)
    precondition(optionalRefined(nil) == 0 && optionalRefined(7) == 7)
    for divisor in [0, -1, Int.min, Int.max] {
      precondition(optionalLazy(divisor) == 7 && optionalLazyCondition(divisor) == 0)
    }

    let refusals: [(String, String)] = [
      ("forced unwrap", "//@ verify\nfunc f(_ x: Int?) -> Int { x! }"),
      ("optional chaining", "struct R { let n: Int }\n//@ verify\nfunc f(_ x: R?) -> Int? { x?.n }"),
      ("while binding", "//@ verify\nfunc f(_ x: Int?) -> Int { while let y = x { return y }; return 0 }"),
      ("map", "//@ verify\nfunc f(_ x: Int?) -> Int? { x.map { $0 } }"),
      ("unsupported payload", "//@ verify\nfunc f(_ x: String?) -> String? { x }"),
      ("custom coalescing", """
        func ?? (lhs: Int?, rhs: @autoclosure () -> Int) -> Int { 99 }
        //@ verify
        func f(_ x: Int?) -> Int { x ?? 0 }
        """),
      ("custom nil equality", """
        func == (lhs: Int?, rhs: Int?) -> Bool { false }
        //@ verify
        func f(_ x: Int?) -> Bool { x == nil }
        """),
      ("custom nil inequality", """
        func != (lhs: Int?, rhs: Int?) -> Bool { false }
        //@ verify
        func f(_ x: Int?) -> Bool { nil != x }
        """),
      ("extension equality", """
        extension Optional where Wrapped == Int {
          static func == (lhs: Int?, rhs: Int?) -> Bool { true }
        }
        //@ verify
        func f(_ x: Int?, _ y: Int?) -> Bool { x == y }
        """),
      ("custom payload equality", """
        struct R: Equatable { let x: Int; static func == (a: R, b: R) -> Bool { true } }
        //@ verify
        func f(_ a: R?, _ b: R?) -> Bool { a == b }
        """),
      ("computed optional metatype", """
        func getType() -> Optional<Int>.Type { Optional<Int>.self }
        //@ verify
        func f() -> Int? { getType().some(1) }
        """),
    ]
    for (name, source) in refusals {
      do {
        _ = try translateSource(source, moduleName: "OptionalRefusal")
        fatalError("Accepted unsupported \(name)")
      } catch is TranslationError { }
    }

    // Optional facts do not override Swift's binding scopes.
    for source in [
      "//@ verify\nfunc f(_ x: Int?) -> Int { if let y = x { return y }; return y }",
      "//@ verify\nfunc f(_ x: Int?) -> Int { guard let y = x else { return y }; return y }",
    ] {
      do {
        _ = try translateSource(source, moduleName: "InvalidOptionalScope")
        fatalError("Invalid optional scope passed Swift typechecking")
      } catch is SwiftCompilerError { }
    }

    // A user-requested nat refinement is an obligation, not an assumption or
    // a frontend proof. The source translates; Dafny rejects negative payloads.
    for body in [
      "if let payload = x { return payload }; return 0",
      "guard let payload = x else { return 0 }; return payload",
    ] {
      let translated = try translateSource("//@ verify\n//@ type payload nat\nfunc f(_ x: Int?) -> Int { \(body) }",
        moduleName: "OptionalRefinement")
      let emitted = try emitDafny(translated.functions)
      do {
        _ = try verifyDafny(emitted)
        fatalError("Unproved optional payload refinement was accepted")
      } catch let error as TranslationError {
        precondition(error.description.contains("subset constraints"))
      }
    }

    // A user enum named Optional must not be confused with Swift.Optional.
    let lookalike = try translateSource("""
      enum Optional { case none, some(Int) }
      //@ verify
      //@ ensures \\result == 7
      func f() -> Int {
        let value = Optional.some(7)
        switch value { case .none: return 0; case .some(let n): return n }
      }
      """, moduleName: "Lookalike")
    var lookalikeOptions = DafnyOptions()
    lookalikeOptions.datatypes = lookalike.datatypes
    lookalikeOptions.names = lookalike.names
    let lookalikeProof = try verifyDafny(emitDafny(lookalike.functions, options: lookalikeOptions))
    precondition(lookalikeProof.contains("0 errors"))

    // Type-only files participate; optional fields and calls cross boundaries.
    let inputs = [
      TranslationInput(path: "Record.swift", source: "struct Record { let value: Int? }"),
      TranslationInput(path: "Use.swift", source: """
        //@ verify
        //@ pure
        func make(_ value: Int?) -> Record { Record(value: value) }
        //@ verify
        //@ ensures \\result == value
        func use(_ value: Int) -> Int {
          guard let unwrapped = make(value).value else { return 0 }
          //@ assert unwrapped == value
          return unwrapped
        }
        """),
    ]
    let artifacts = try translateModule(sources: inputs, moduleName: "OptionalModule", integerModel: "swiftChecked", textProfile: "asciiNoCR")
    let again = try translateModule(sources: inputs.reversed(), moduleName: "OptionalModule", integerModel: "swiftChecked", textProfile: "asciiNoCR")
    precondition(artifacts == again && artifacts["Record.dfy"] == nil)
    let proof = try verifyDafny(artifacts.keys.sorted().map { artifacts[$0]! }.joined(separator: "\n"))
    precondition(proof.contains("0 errors"))

    // Coalescing and optional bindings each evaluate their method operand once.
    let single = try translateSource("""
      //@ verify
      //@ ensures \\result == value
      func produce(_ value: Int) -> Int? { value }
      //@ verify
      //@ ensures \\result == value
      func use(_ value: Int) -> Int { produce(value) ?? 0 }
      //@ verify
      //@ ensures \\result == value
      func useIf(_ value: Int) -> Int {
        if let payload = produce(value) { return payload }
        return 0
      }
      //@ verify
      //@ ensures \\result == value
      func useGuard(_ value: Int) -> Int {
        guard let payload = produce(value) else { return 0 }
        return payload
      }
      """, moduleName: "SingleEvaluation")
    let emitted = try emitDafny(single.functions)
    precondition(emitted.components(separatedBy: ":= produce(").count == 4)
    let singleProof = try verifyDafny(emitted)
    precondition(singleProof.contains("0 errors"))
    print("Optional tests passed: Swift runtime cases, \(refusals.count) explicit refusals, compiler-bound lookalikes, module proofs, deterministic names, and single evaluation.")
  }
}
