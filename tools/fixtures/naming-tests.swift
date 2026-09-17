import Foundation

@main
struct NamingTests {
  static func main() throws {
    var names = DafnyNameAllocator()
    precondition(names.allocate(.declaration("outer"), preferred: "x") == "x")
    precondition(names.allocate(.declaration("suffixed"), preferred: "x_2") == "x_2")
    precondition(names.allocate(.declaration("inner"), preferred: "x") == "x0")
    precondition(names.allocate(.declaration("inner"), preferred: "ignored") == "x0")
    precondition(names.allocate(.declaration("keyword"), preferred: "method") == "swift_method")
    precondition(names.allocate(.declaration("escaped"), preferred: "swift_method") == "swift_method1")
    precondition(names.allocate(.declaration("/tmp/a/é"), preferred: "é") == "v")
    precondition(names.allocate(.declaration("/tmp/b/δ"), preferred: "δ") == "v2")
    precondition(names.allocate(.declaration("authoredTemp"), preferred: "tmp3") == "tmp3")
    precondition(names.fresh() == "tmp4")
    precondition(names.fresh("x") == "x5")
    precondition(names.fresh() == "tmp6")
    precondition(names.name(.declaration("outer")) == "x")
    precondition(names.allocate(.declaration("runtime"), preferred: "AsInt64") == "swift_AsInt64")

    func constant(_ id: String, name: String, value: String) -> VerificationFunction {
      VerificationFunction(id: id, sourceName: name, generics: [], parameters: [], resultType: .int,
        requires: [], ensures: [.binary("==", .variable("result", .int), .integer(value), .bool)],
        body: [.returned(.integer(value))])
    }

    // A forced logical-body slot exercises allocation independently of the
    // frontend's logical-body derivation; authored suffixes must remain callable.
    var pure = constant("pureID", name: "value", value: "1")
    pure.isPure = true
    let slotCollision = constant("slotID", name: "value_pure", value: "2")
    let lemmaCollision = constant("lemmaID", name: "value_ensures", value: "3")
    var options = DafnyOptions()
    options.logicalBodies[pure.id] = "  1"
    let companions = try emitDafny([pure, slotCollision, lemmaCollision], options: options)
    precondition(companions.contains("function value_pure0("))
    precondition(companions.contains("lemma value_ensures1("))
    precondition(companions.contains("method value_pure("))
    precondition(companions.contains("method value_ensures("))
    print(try verifyDafny(companions))

    // All files in a configured module must allocate from the same global
    // order, even when an overload's own file is emitted separately.
    let first = constant("firstID", name: "choose", value: "1")
    let second = constant("secondID", name: "choose", value: "2")
    let suffixed = constant("suffixID", name: "choose0", value: "3")
    let caller = VerificationFunction(id: "callerID", sourceName: "caller", generics: [], parameters: [],
      resultType: .int, requires: [],
      ensures: [.binary("==", .variable("result", .int), .integer("2"), .bool)],
      body: [.returned(.call(second.id, [], .int))])
    options = DafnyOptions()
    options.functions = [first, second, suffixed, caller]
    options.includeSupport = false
    let files = try options.functions.map { try emitDafny([$0], options: options) }
    precondition(files[0].contains("method choose()"))
    precondition(files[1].contains("method choose0()"))
    precondition(files[2].contains("method choose01()"))
    precondition(files[3].contains(":= choose0();"))
    print(try verifyDafny(emitDafnySupport(options: options) + files.joined(separator: "\n")))

    // Datatypes, constructors and selectors are visible global names too.
    let shape = VerificationDatatype(id: "cellID", name: "Cell", constructors: [
      VerificationConstructor(id: "constructorID", name: "Cell",
        fields: [VerificationParameter(id: "fieldID", type: .int)])
    ])
    let make = VerificationFunction(id: "makeID", sourceName: "make", generics: [],
      parameters: [VerificationParameter(id: "parameterID", type: .int)], resultType: .nominal(shape.id),
      requires: [], ensures: [],
      body: [.returned(.construct("constructorID", [.variable("parameterID", .int)], .nominal(shape.id)))],
      names: ["parameterID": "Cell", "fieldID": "value"])
    options = DafnyOptions()
    options.datatypes = [shape]
    let nominal = try emitDafny([make], options: options)
    precondition(nominal.contains("datatype Cell = Cell0(value: SwiftInt)"))
    precondition(nominal.contains("method make(Cell1: SwiftInt)"))
    print(try verifyDafny(nominal))

    // Dictionary insertion order and opaque compiler paths must not affect
    // fallback names. Explicit preferred names are sanitized and allocated too.
    func emitted(_ path: String, reverse: Bool) throws -> String {
      let ids = [path + "/parameter", path + "/local"]
      let bindings = reverse ? [(ids[1], "é"), (ids[0], "é")] : [(ids[0], "é"), (ids[1], "é")]
      let function = VerificationFunction(id: path + "/function", sourceName: "δ", generics: [],
        parameters: [VerificationParameter(id: ids[0], type: .int)], resultType: .int, requires: [],
        ensures: [.binary("==", .variable("result", .int), .variable(ids[0], .int), .bool)],
        body: [.bind(ids[1], .int, .variable(ids[0], .int)), .returned(.variable(ids[1], .int))],
        names: Dictionary(uniqueKeysWithValues: bindings))
      var options = DafnyOptions()
      options.names[function.id] = "method"
      return try emitDafny([function], options: options)
    }
    let stable = try emitted("/tmp/first-session", reverse: false)
    let repeated = try emitted("/tmp/second-session", reverse: true)
    precondition(stable == repeated)
    precondition(!stable.contains("/tmp/"))
    print(try verifyDafny(stable))
    print("Naming checks passed: allocator, companions, module-wide identities, visible types, deterministic fallbacks.")
  }
}
