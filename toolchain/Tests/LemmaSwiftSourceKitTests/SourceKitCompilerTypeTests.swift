import LemmaSwiftCompiler
import Testing

@Test
func collectsCompilerCheckedExpressionAndVariableTypes() throws {
  let source = """
    func choose(_ value: Int) -> Int { value }

    func caller() -> Int {
      let result = choose(1)
      return result
    }
    """
  let bound = try bind(source)
  let types = try #require(bound.compilerBindings?.types)
  let resultOffset = try #require(source.utf8Offset(of: "result ="))
  let callOffset = try #require(source.utf8Offset(of: "choose(1)"))

  let variable = try #require(
    types.first { $0.role == .variable && $0.utf8Offset == resultOffset },
    "\(types)")
  let expression = try #require(
    types.first {
      $0.role == .expression && $0.utf8Offset == callOffset
        && $0.utf8Length == "choose(1)".utf8.count
    },
    "\(types)")

  #expect(variable.spelling == "Swift.Int")
  #expect(variable.isExplicit == false)
  #expect(expression.spelling == "Swift.Int")
  #expect(expression.utf8Length == "choose(1)".utf8.count)
}

@Test
func preservesCompilerInferredCollectionTypes() throws {
  let source = """
    func caller() {
      let values = [1]
      let lookup = ["one": 1]
      _ = values
      _ = lookup
    }
    """
  let types = try #require(try bind(source).compilerBindings?.types)
  let valuesOffset = try #require(source.utf8Offset(of: "values ="))
  let lookupOffset = try #require(source.utf8Offset(of: "lookup ="))
  let values = try #require(
    types.first { $0.role == .variable && $0.utf8Offset == valuesOffset })
  let lookup = try #require(
    types.first { $0.role == .variable && $0.utf8Offset == lookupOffset })

  #expect(values.spelling == "[Swift.Int]")
  #expect(lookup.spelling == "[Swift.String : Swift.Int]")
  #expect(values.isExplicit == false)
  #expect(lookup.isExplicit == false)
}

extension String {
  fileprivate func utf8Offset(of text: String) -> Int? {
    guard let range = range(of: text) else { return nil }
    return utf8.distance(from: utf8.startIndex, to: range.lowerBound)
  }
}
