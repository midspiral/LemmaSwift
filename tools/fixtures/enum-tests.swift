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
      precondition(projectedSecond(.pair(first: 99, second: time)) == time)
      precondition(projectedTime(.setTime(time)) == time)
      precondition(qualifiedCase(time) == time)
    }
    precondition(nonnegativeTime(resetTimer()) == 0 && projectedTime(.reset) == 0)
    let selected = selectSection("focus")
    precondition(labelMatches(selected, "focus") && !labelMatches(selected, "break"))
    precondition(nonnegativeTime(selected) == 0 && projectedTime(selected) == 0)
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

    var peano = zero()
    for _ in 0..<20 {
      precondition(isZero(eraseSuccessors(peano)))
      precondition(isZero(unwrapSuccessor(peano)) == isZero(peano))
      peano = successor(peano)
      precondition(!isZero(peano))
    }
    for value in [Int.min, 0, Int.max] {
      precondition(firstValue(prepend(value, .link(value: 1, next: .end))) == value)
      let tree = leaf(value)
      precondition(tree.children.isEmpty && tree.value == value)
      precondition(parent(tree).children[0].value == value)
      precondition(recursiveCopy(parent(tree), value) == 0)
      precondition(linkValue(link(value, .next(Link(value: 1, tail: .end)))) == value)
    }
    precondition(childCount(emptyForest()) == 0)

    let refusals: [(name: String, diagnostic: String, source: String)] = [
      ("raw Double enum", "raw-value enum", """
        enum E: Double { case a = 1.0, b = 2.0 }
        //@ verify
        func f(_ e: E) -> E { e }
        """),
      ("generic enum with reference payload", "No verification model", """
        class Box {}
        enum E<T> { case value(T) }
        //@ verify
        func f(_ e: E<Box>) -> E<Box> { e }
        """),
      ("unsupported field after recursive payload", "No verification model", """
        indirect enum E { case end; case next(E); case bad(Double) }
        //@ verify
        func f(_ e: E) -> E { e }
        """),
      ("unsupported optional recursive payload", "No verification model", """
        enum E { case end; indirect case next(E?); case bad(Double?) }
        //@ verify
        func f(_ e: E) -> E { e }
        """),
      ("unsupported field after mutual recursion", "No verification model", """
        struct Node { let children: [E] }
        enum E { case node(Node); case bad(Double) }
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
      ("default payload", "Defaulted", """
        enum E { case value(Int = 9) }
        //@ verify
        func f() -> E { .value() }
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
      ("deeply nested payload pattern", "only bindings and wildcards", """
        enum Leaf { case end; case other }
        enum Inner { case leaf(Leaf); case end }
        enum E { case inner(Inner); case end }
        //@ verify
        func f(_ e: E) -> Int {
          switch e { case .inner(.leaf(.end)): return 1; default: return 0 }
        }
        """),
      ("expression pattern", "compiler-bound enum case", """
        enum E: Equatable { case a, b; static var chosen: E { .b } }
        //@ verify
        func f(_ e: E) -> Int { switch e { case .chosen: return 1; default: return 0 } }
        """),
      ("non-tail switch break inside loop", "break from a switch", """
        enum E { case a, b }
        //@ verify
        func f(_ e: E, _ flag: Bool) -> Int {
          while true { switch e { case .a: if flag { break }; return 2; case .b: return 1 }; return 0 }
        }
        """),
      ("conditional fallthrough", "Unsupported statement", """
        enum E { case a, b }
        //@ verify
        func f(_ e: E, _ flag: Bool) -> Int { switch e { case .a: if flag { fallthrough } else { return 1 }; case .b: return 0 } }
        """),
      ("struct switch", "literal or static constant case patterns", """
        struct Box: Equatable { let x: Int }
        //@ verify
        func f(_ b: Box) -> Int { switch b { case Box(x: 0): return 1; default: return 0 } }
        """),
      ("scalar switch string range pattern", "literal or static constant case patterns", """
        //@ verify
        func f(_ s: String) -> Int { switch s { case "a"..."z": return 1; default: return 0 } }
        """),
      ("scalar switch non-literal pattern", "only literal case patterns", """
        //@ verify
        func f(_ n: Int, _ target: Int) -> Int { switch n { case target: return 1; default: return 0 } }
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
      ("static factory overload", "Only compiler-bound verified function and method calls", """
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
      ("contract where pattern", "without where clauses", #"""
        enum E { case value(Int); case end }
        //@ verify
        //@ ensures switch e { case .value(let n) where n > 0: true; default: false }
        func f(_ e: E) -> Bool { true }
        """#),
      ("contract struct switch", "literal or static constant case patterns", #"""
        struct Box: Equatable { let x: Int }
        //@ verify
        //@ ensures switch b { case Box(x: 0): \result; default: !\result }
        func f(_ b: Box) -> Bool { b.x == 0 }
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

    // Swift owns language validity, including recursive storage legality.
    let invalidSwift = [
      (diagnostic: "exhaustive", source: """
        enum E { case a, b }
        //@ verify
        func f(_ e: E) -> Int { switch e { case .a: return 0 } }
        """),
      (diagnostic: "recursive", source: """
        enum E { case end; case next(E) }
        //@ verify
        func f(_ e: E) -> E { e }
        """),
      (diagnostic: "recursively contains", source: """
        struct Node { let next: Node }
        //@ verify
        func f(_ node: Node) -> Node { node }
        """),
    ]
    for test in invalidSwift {
      do {
        _ = try translateSource(test.source, moduleName: "InvalidSwift")
        throw TranslationError("Invalid program bypassed Swift typechecking")
      } catch let error as SwiftCompilerError {
        precondition(error.description.contains(test.diagnostic))
      }
      do {
        _ = try translateModule(sources: [
          TranslationInput(path: "Invalid.swift", source: test.source),
          TranslationInput(path: "Control.swift", source: "//@ verify\nfunc control() -> Int { 0 }"),
        ], moduleName: "InvalidModule", integerModel: "swiftChecked", textProfile: "asciiNoCR")
        throw TranslationError("Invalid module bypassed Swift typechecking")
      } catch let error as SwiftCompilerError {
        precondition(error.description.contains(test.diagnostic))
      }
    }

    // An unselected companion file must pass the original-module Swift check.
    do {
      _ = try translateModule(sources: [
        TranslationInput(path: "Use.swift", source: "//@ verify\nfunc use() -> Int { 0 }"),
        TranslationInput(path: "Other.swift", source: "func other() -> Int { missingOriginal }"),
      ], moduleName: "InvalidCompanion", integerModel: "swiftChecked", textProfile: "asciiNoCR")
      throw TranslationError("Unselected module source bypassed Swift typechecking")
    } catch let error as SwiftCompilerError {
      precondition(error.description.contains("cannot find 'missingOriginal'"))
    }

    // Module helper queries still require usable compiler facts for contracts.
    var rejectedSpecification = false
    do {
      _ = try translateModule(sources: [
        TranslationInput(path: "Use.swift", source: "//@ verify\n//@ ensures missingSpec\nfunc use() -> Int { 0 }"),
        TranslationInput(path: "Other.swift", source: "struct Record { let value: Int }"),
      ], moduleName: "InvalidSpec", integerModel: "swiftChecked", textProfile: "asciiNoCR")
    } catch is TranslationError {
      rejectedSpecification = true
    } catch is SwiftCompilerError {
      rejectedSpecification = true
    }
    precondition(rejectedSpecification, "Missing specification facts were accepted")

    // Mutually recursive declarations live in different type-only files.
    // Reversing inputs must not change identities or emitted names.
    let sources = [
      TranslationInput(path: "Domain.swift", source: """
        struct Record { let n: Int }
        struct Branch { let action: Action }
        """),
      TranslationInput(path: "Action.swift", source: """
        enum Action { case reset; case pair(Record, Bool); indirect case branch(Branch) }
        """),
      TranslationInput(path: "Use.swift", source: #"""
        //@ verify
        //@ pure
        func read(_ action: Action) -> Int {
          switch action {
          case .reset: return 0
          case .pair(let record, let flag): return flag ? record.n : 0
          case .branch(let branch): return read(branch.action)
          }
        }
        //@ verify
        //@ ensures read(\result) == n
        //@ ensures switch \result { case .pair(let record, let flag): flag && record.n == n; default: false }
        func make(_ n: Int) -> Action { .pair(Record(n: n), true) }
        """#),
    ]
    let artifacts = try translateModule(sources: sources, moduleName: "EnumFiles",
      integerModel: "swiftChecked", textProfile: "asciiNoCR")
    let reversed = try translateModule(sources: sources.reversed(), moduleName: "EnumFiles",
      integerModel: "swiftChecked", textProfile: "asciiNoCR")
    precondition(artifacts == reversed && artifacts["Domain.dfy"] == nil && artifacts["Action.dfy"] == nil)
    let proof = try verifyDafny(artifacts.keys.sorted().map { artifacts[$0]! }.joined(separator: "\n"))
    precondition(proof.contains("0 errors"))

    // Scalar literal switch statements and expressions (Int, UInt8, Bool, Character, String).
    let scalarSwitchSource = #"""
      //@ verify
      //@ pure
      //@ ensures switch n { case -1: \result == 10; case 0, 1: \result == 20; default: \result == 30 }
      func classifyInt(_ n: Int) -> Int {
        switch n {
        case -1:
          return 10
        case 0, 1:
          return 20
        default:
          return 30
        }
      }

      //@ verify
      //@ pure
      //@ ensures \result == (b == 0 ? 1 : (b == 255 ? 2 : 0))
      func classifyByte(_ b: UInt8) -> Int {
        let code: Int = switch b {
        case 0: 1
        case 255: 2
        default: 0
        }
        return code
      }

      //@ verify
      //@ pure
      //@ ensures \result == (flag ? 1 : 0)
      func classifyBool(_ flag: Bool) -> Int {
        switch flag {
        case true: return 1
        case false: return 0
        }
      }

      //@ verify
      //@ pure
      //@ ensures \result == (ch == "0" ? 0 : (ch == "1" ? 1 : nil))
      func parseBit(_ ch: Character) -> Int? {
        switch ch {
        case "0": return 0
        case "1": return 1
        default: return nil
        }
      }

      //@ verify
      //@ pure
      //@ ensures \result == (cmd == "go" || cmd == "run")
      func isStartCommand(_ cmd: String) -> Bool {
        switch cmd {
        case "go", "run":
          return true
        default:
          return false
        }
      }
      """#
    let scalarArtifacts = try translateModule(
      sources: [TranslationInput(path: "ScalarSwitch.swift", source: scalarSwitchSource)],
      moduleName: "ScalarSwitch", integerModel: "swiftChecked", textProfile: "asciiNoCR")
    let scalarProof = try verifyDafny(scalarArtifacts.keys.sorted().map { scalarArtifacts[$0]! }.joined(separator: "\n"))
    precondition(scalarProof.contains("0 errors"))

    let opaqueStringSwitch = #"""
      //@ verify
      //@ pure
      //@ ensures \result == (cmd == "go" || cmd == "run")
      func isStartCommand(_ cmd: String) -> Bool {
        switch cmd {
        case "go", "run": return true
        default: return false
        }
      }
      """#
    let opaqueArtifacts = try translateModule(
      sources: [TranslationInput(path: "OpaqueStringSwitch.swift", source: opaqueStringSwitch)],
      moduleName: "OpaqueStringSwitch", integerModel: "swiftChecked", textProfile: "opaque")
    let opaqueProof = try verifyDafny(opaqueArtifacts.keys.sorted().map { opaqueArtifacts[$0]! }.joined(separator: "\n"))
    precondition(opaqueProof.contains("0 errors"))

    print("Enum tests passed: Swift execution, \(refusals.count) refusal/proof-failure cases, \(invalidSwift.count) single-file and module Swift rejections, cross-file recursive proofs, and scalar literal switches.")
  }
}
