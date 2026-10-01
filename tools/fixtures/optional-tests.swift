import Foundation

@main struct OptionalTests {
  static func main() throws {
    try checkOptionalMatchIR()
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
      precondition(optionalImplicit(value) == (value ?? 0))
      precondition(optionalImplicitArithmetic(value) == (value ?? 0))
      precondition(optionalImplicitResult(value) == value)
      precondition(optionalPattern(value) == (value ?? 0))
      precondition(optionalPureSwitch(value) == (value ?? 0))
      precondition(optionalPureBinding(value) == (value == nil ? 7 : 0))
      precondition(optionalInputSnapshot(value) == 7)
      precondition(optionalInitializer(value) != nil && optionalInitializer(value)! == value)
      precondition(optionalInitializerGeneric(value) != nil && optionalInitializerGeneric(value)! == value)
      precondition(optionalChainedField(OptionalRecord(value: value)) == value)
      precondition(optionalChainedPromotion(OptionalRecord(value: value)) != nil
        && optionalChainedPromotion(OptionalRecord(value: value))! == value)
      precondition(optionalChainedNested(OptionalLink(next: OptionalRecord(value: value))) == value)
      precondition(optionalWhileBreak(value) == (value ?? 0))
      precondition(optionalWhileMutable(value) == 0 && optionalWildcardPattern(value) == (value != nil))
      precondition(optionalChainedArrayElement(value) == value)
      precondition(optionalNestedField(.some(value)) != nil && optionalNestedField(.some(value))! == value)
      for choose in [false, true] { precondition(optionalElseIf(value, choose) == (value ?? 0)) }
      for other in values {
        precondition(optionalAlternative(value, other) == (value ?? other))
        precondition(optionalConditions(.some(value), other) == ((value ?? 0) > 0 && (other ?? 0) > 0 ? value! : 0))
        precondition(optionalCoalescingPromotion(value, .some(other)) != nil)
      }
      if let value {
        precondition(optionalForced(value) == value && optionalImplicitCall(value) == value)
        precondition(optionalImplicitField(value) == value && optionalExplicitInitializer(value) == value)
        precondition(optionalWrap(value) == value)
        precondition(optionalCalls(value) == value && optionalArgumentPromotion(value) == value)
        precondition(optionalCollections(value) == value && optionalQualified(value) == value)
        precondition(optionalRecursive(value))
      }
    }
    precondition(optionalNone() == nil && optionalSomeNil() != nil && (optionalSomeNil() ?? nil) == nil)
    precondition(optionalLazyFallbackCall() == 7 && optionalLazyIndexCall() == nil)
    precondition(optionalConditions(nil, 7) == 0)
    precondition(optionalRefined(nil) == 0 && optionalRefined(7) == 7)
    precondition(optionalChainedField(nil) == nil && optionalChainedNested(nil) == nil)
    precondition(optionalChainedPromotion(nil) != nil && optionalChainedPromotion(nil)! == nil)
    precondition(optionalChainedNested(OptionalLink(next: nil)) == nil)
    precondition(optionalNestedField(nil) == nil)
    precondition(optionalChainedCount(nil) == nil && optionalChainedCount([]) == 0 && optionalChainedCount([7]) == 1)
    precondition(optionalChainedIndex(nil) == nil && optionalChainedIndex([7]) == 7)
    for value in [nil, 0, 1, 2, 10] as [Int?] { precondition(optionalWhile(value) == 0) }
    for value in [0, 1, 2, 10] { precondition(optionalWhileCall(value) == 0) }
    for value in [false, true] { precondition(optionalImplicitBoolean(value) == value) }
    for divisor in [0, -1, Int.min, Int.max] {
      precondition(optionalLazy(divisor) == 7 && optionalLazyCondition(divisor) == 0)
      precondition(optionalChainedLazy(divisor) == nil)
      precondition(optionalWhileLazy(divisor) == 0)
    }

    // Equivalent optional patterns share the same binding and lowering path.
    var patternOutput: String?
    for (present, absent) in [
      ("let payload?", "case nil"),
      (".some(let payload)", "case .none"),
      ("let .some(payload)", "case nil"),
      ("let payload?", "default"),
    ] {
      let translated = try translateSource("""
        //@ verify
        //@ ensures \\result == (value ?? 0)
        func read(_ value: Int?) -> Int {
          switch value { case \(present): return payload; \(absent): return 0 }
        }
        """, moduleName: "OptionalPatterns")
      let emitted = try emitDafny(translated.functions)
      if let patternOutput {
        precondition(emitted == patternOutput, "Optional pattern spelling changed the generated match")
      } else { patternOutput = emitted }
    }
    let patternProof = try verifyDafny(patternOutput!)
    precondition(patternProof.contains("0 errors"))

    let refusals: [(String, String)] = [
      ("map", "//@ verify\nfunc f(_ x: Int?) -> Int? { x.map { $0 } }"),
      ("flatMap", "//@ verify\nfunc f(_ x: Int?) -> Int? { x.flatMap { $0 } }"),
      ("chained computed property", "struct R { var n: Int { 99 } }\n//@ verify\nfunc f(_ x: R?) -> Int? { x?.n }"),
      ("chained shadowed count", """
        extension Array where Element == Int { var count: Int { 99 } }
        //@ verify
        func f(_ x: [Int]?) -> Int? { x?.count }
        """),
      ("chained shadowed subscript", """
        extension Array where Element == Int { subscript(index: Int) -> Int { 99 } }
        //@ verify
        func f(_ x: [Int]?) -> Int? { x?[0] }
        """),
      ("custom optional initializer", """
        extension Optional where Wrapped == Int { init(_ value: Int) { self = .some(99) } }
        //@ verify
        func f(_ x: Int) -> Int? { Optional(x) }
        """),
      ("computed initializer metatype", """
        func getType() -> Optional<Int>.Type { Optional<Int>.self }
        //@ verify
        func f(_ x: Int) -> Int? { getType().init(x) }
        """),
      ("unsupported payload", "//@ verify\nfunc f(_ x: Double?) -> Double? { x }"),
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
      "//@ verify\nfunc f(_ x: Int?) -> Int { while let y = x { break }; return y }",
    ] {
      do {
        _ = try translateSource(source, moduleName: "InvalidOptionalScope")
        fatalError("Invalid optional scope passed Swift typechecking")
      } catch is SwiftCompilerError { }
    }

    // These inputs translate. Dafny, rather than the Swift frontend, rejects
    // possible nil access, unsafe present-chain access, and bad loop behavior.
    for (name, source, diagnostic) in [
      ("forced unwrap", "//@ verify\nfunc f(_ x: Int?) -> Int { x! }", "destructor"),
      ("implicit unwrap", "//@ verify\nfunc f(_ x: Int?) -> Int { let y: Int! = x; return y }", "destructor"),
      ("default nil IUO", "//@ verify\nfunc f() -> Int { var y: Int!; return y }", "destructor"),
      ("unsafe chain index", "//@ verify\nfunc f(_ xs: [Int]?) -> Int? { xs?[0] }", "assertion"),
      ("parentheses end chaining", "struct R { let value: Int }\n//@ verify\nfunc f(_ r: R?) -> Int { (r?.value)! }", "destructor"),
      ("forced payload inside chain", "struct R { let value: Int? }\n//@ verify\nfunc f(_ r: R?) -> Int? { r?.value! }", "destructor"),
      ("unsafe contract unwrap", "//@ verify\n//@ ensures x! == 0\nfunc f(_ x: Int?) -> Int? { x }", "destructor"),
      ("false chain contract", "//@ verify\n//@ ensures \\result == 99\nfunc f(_ xs: [Int]?) -> Int? { xs?.count }", "postcondition"),
      ("nondecreasing while binding", "//@ verify\nfunc f(_ x: Int?) -> Int { while let y = x { if y == 0 { return 0 } }; return 0 }", "decreases"),
      ("selected fallback call", """
        //@ verify
        //@ requires n > 0
        func required(_ n: Int) -> Int { 0 }
        //@ verify
        func f() -> Int { let x: Int? = nil; return x ?? required(0) }
        """, "precondition"),
      ("selected chained index call", """
        //@ verify
        //@ requires n > 0
        func required(_ n: Int) -> Int { 0 }
        //@ verify
        func f() -> Int? { let xs: [Int]? = [7]; return xs?[required(0)] }
        """, "precondition"),
    ] {
      let translated = try translateSource(source, moduleName: "OptionalObligation")
      var options = DafnyOptions()
      options.datatypes = translated.datatypes
      options.names = translated.names
      let emitted = try emitDafny(translated.functions, options: options)
      do {
        _ = try verifyDafny(emitted)
        fatalError("Dafny accepted \(name)")
      } catch let error as TranslationError {
        precondition(error.description.lowercased().contains(diagnostic), "Unexpected \(name) diagnostic: \(error)")
      }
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
      TranslationInput(path: "Record.swift", source: "struct Record { let value: Int! }"),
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
        //@ verify
        //@ ensures \\result == value
        func useImplicit(_ value: Int) -> Int { make(value).value }
        //@ verify
        //@ ensures \\result == value
        func useChain(_ value: Int) -> Int? {
          let record: Record? = make(value)
          return record?.value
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
      //@ verify
      //@ ensures \\result == value
      func useSwitch(_ value: Int) -> Int {
        switch produce(value) { case let payload?: return payload; case nil: return 0 }
      }
      //@ verify
      //@ ensures \\result == value
      func useForced(_ value: Int) -> Int { produce(value)! }
      """, moduleName: "SingleEvaluation")
    let emitted = try emitDafny(single.functions)
    precondition(emitted.components(separatedBy: ":= produce(").count == 6)
    let singleProof = try verifyDafny(emitted)
    precondition(singleProof.contains("0 errors"))
    let chain = try translateSource("""
      struct R { let value: Int }
      //@ verify
      //@ ensures \\result != nil && \\result!.value == value
      func produce(_ value: Int) -> R? { R(value: value) }
      //@ verify
      //@ ensures \\result == value
      func use(_ value: Int) -> Int? { produce(value)?.value }
      """, moduleName: "ChainEvaluation")
    var options = DafnyOptions()
    options.datatypes = chain.datatypes
    options.names = chain.names
    let chained = try emitDafny(chain.functions, options: options)
    precondition(chained.components(separatedBy: ":= produce(").count == 2)
    let chainProof = try verifyDafny(chained)
    precondition(chainProof.contains("0 errors"))
    print("Optional tests passed: shared match IR, Swift runtime cases, \(refusals.count) explicit refusals, compiler-bound lookalikes, module proofs, deterministic names, and single evaluation.")
  }

  private static func checkOptionalMatchIR() throws {
    let path = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("optionals.swift")
    let source = try String(contentsOf: path, encoding: .utf8)
    let module = try translateSource(source, moduleName: "OptionalMatchIR")
    let functions = Dictionary(uniqueKeysWithValues: module.functions.map { ($0.sourceName, $0) })
    for name in ["optionalOrZero", "optionalChainedField"] {
      guard case .returned(.optionalMatch(let match))? = functions[name]?.body.first else {
        fatalError("\(name) did not normalize to an optional match expression")
      }
      precondition(match.binding != nil && match.present.type == match.absent.type)
    }
    for name in ["optionalIf", "optionalGuard", "optionalSwitch", "optionalPattern"] {
      guard case .optionalMatch(let match)? = functions[name]?.body.first else {
        fatalError("\(name) did not normalize to an optional match statement")
      }
      precondition(match.binding != nil && !match.present.isEmpty && !match.absent.isEmpty)
    }
    guard let loop = functions["optionalWhile"]?.body.dropFirst().first,
      case .loop(_, _, _, let body) = loop, case .optionalMatch(let match)? = body.first,
      case .broken? = match.absent.first else {
      fatalError("while let must evaluate an optional match inside each iteration")
    }
  }
}
