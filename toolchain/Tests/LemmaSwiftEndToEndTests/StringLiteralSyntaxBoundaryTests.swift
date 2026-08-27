import Testing

private struct RejectedStringSyntax {
  let name: String
  let body: String
  let diagnostic: String
}

private let rejectedStringSyntax = [
  RejectedStringSyntax(
    name: "carriage-return escape",
    body: #""\r""#,
    diagnostic: "semantic.string.literal-outside-model"
  ),
  RejectedStringSyntax(
    name: "line-feed escape",
    body: #""\n""#,
    diagnostic: "semantic.string.literal-outside-model"
  ),
  RejectedStringSyntax(
    name: "tab escape",
    body: #""\t""#,
    diagnostic: "semantic.string.literal-outside-model"
  ),
  RejectedStringSyntax(
    name: "non-ASCII value",
    body: #""café""#,
    diagnostic: "semantic.string.literal-outside-model"
  ),
  RejectedStringSyntax(
    name: "escaped quote",
    body: #""say \"hi\"""#,
    diagnostic: "semantic.string.literal-outside-model"
  ),
  RejectedStringSyntax(
    name: "escaped backslash",
    body: #""back\\slash""#,
    diagnostic: "semantic.string.literal-outside-model"
  ),
  RejectedStringSyntax(
    name: "raw literal",
    body: ##"#"plain"#"##,
    diagnostic: "semantic.expression.unsupported"
  ),
  RejectedStringSyntax(
    name: "multiline literal",
    body: "\"\"\"\n            line\n            \"\"\"",
    diagnostic: "semantic.expression.unsupported"
  ),
  RejectedStringSyntax(
    name: "interpolation",
    body: #""value: \(value)""#,
    diagnostic: "semantic.expression.unsupported"
  ),
]

@Test
func rejectsEveryUnmodelledStringLiteralSyntax() {
  for fixture in rejectedStringSyntax {
    let result = resolveStringTestSource(
      """
      //@ pure
      //@ verify
      public func text(_ value: Int) -> String {
        return \(fixture.body)
      }
      """
    )

    #expect(!result.succeeded, "unexpectedly accepted \(fixture.name)")
    #expect(
      result.diagnostics.contains { $0.code == fixture.diagnostic },
      "\(fixture.name): \(result.diagnostics.map(\.code))"
    )
  }
}

@Test
func emitsPrintableEndpointAndEmptyLiteralsExactly() throws {
  let dafny = try emitStringTestDafny(
    """
    //@ pure
    //@ verify
    public func empty() -> String { return "" }

    //@ pure
    //@ verify
    public func endpoints() -> String { return " !~" }
    """
  )

  #expect(dafny.contains("function empty(): string"))
  #expect(dafny.contains("\n    \"\"\n"))
  #expect(dafny.contains("function endpoints(): string"))
  #expect(dafny.contains("\n    \" !~\"\n"))
  let verification = try verifyStringTestDafny(dafny)
  #expect(verification.succeeded, Comment(rawValue: verification.stdout + verification.stderr))
}
