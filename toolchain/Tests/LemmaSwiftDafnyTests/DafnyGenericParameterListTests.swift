import LemmaSwiftCompiler
import Testing

@testable import LemmaSwiftDafny

private let genericListSpan = SourceSpan(
  file: "Generic.swift",
  start: SourcePosition(utf8Offset: 0, line: 1, column: 1),
  end: SourcePosition(utf8Offset: 1, line: 1, column: 2)
)

@Test
func rendersNativeDafnyGenericParameterLists() throws {
  #expect(try DafnyGenericParameterList.render([], span: genericListSpan) == "")
  #expect(
    try DafnyGenericParameterList.render(
      ["Element", "Replacement"],
      span: genericListSpan
    ) == "<Element, Replacement>"
  )
}

@Test
func refusesAnUnrepresentableDafnyGenericParameterName() throws {
  for name in [
    "not-representable!", "_Element", "int", "assigned", "colemma", "copredicate", "inductive",
    "nonincreases", "replaceable", "replaces", "array2", "bv8", "Option", "Point",
  ] {
    #expect(throws: DafnyBackendError.self) {
      _ = try DafnyGenericParameterList.render(
        [name],
        disallowing: ["Option", "Point"],
        span: genericListSpan
      )
    }
  }
  #expect(
    try DafnyGenericParameterList.render(["array1", "bv02"], span: genericListSpan)
      == "<array1, bv02>"
  )
}
