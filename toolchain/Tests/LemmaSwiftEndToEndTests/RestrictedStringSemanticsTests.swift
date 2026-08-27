import LemmaSwiftCompiler
import Testing

private let stringOperations = #"""
  //@ contract Native equality is faithful inside the restricted text profile.
  //@ pure
  //@ verify
  //@ ensures \result <==> left == right
  public func same(_ left: String, _ right: String) -> Bool {
    return left == right
  }

  //@ contract Native inequality is the negation of equality inside the profile.
  //@ pure
  //@ verify
  //@ ensures \result <==> !(left == right)
  public func different(_ left: String, _ right: String) -> Bool {
    return left != right
  }

  //@ contract Restricted strings have one Swift Character per Dafny scalar.
  //@ pure
  //@ verify
  //@ ensures \result == text.length
  public func characterCount(_ text: String) -> Int {
    return text.count
  }
  """#

private func restrictionClauses(in dafny: String, subject: String) -> [Substring] {
  dafny.split(separator: "\n").filter {
    $0.contains(subject) && $0.contains("< 128") && $0.contains("!= 13")
  }
}

@Test
func nativeEqualityInequalityAndCountVerifyUnderTheRestrictedDomain() throws {
  let dafny = try emitStringTestDafny(stringOperations)

  #expect(dafny.contains("(left == right)"))
  #expect(dafny.contains("!(left == right)"))
  #expect(dafny.contains("|text|"))
  #expect(!restrictionClauses(in: dafny, subject: "left").isEmpty)
  #expect(!restrictionClauses(in: dafny, subject: "right").isEmpty)
  #expect(!restrictionClauses(in: dafny, subject: "text").isEmpty)

  let verification = try verifyStringTestDafny(dafny)
  #expect(verification.succeeded, Comment(rawValue: verification.stdout + verification.stderr))
}

@Test
func checkedAndMathematicalCountsDifferOnlyByTheSwiftLengthBound() throws {
  let source = #"""
    //@ pure
    //@ verify
    //@ ensures \result == text.length
    public func characterCount(_ text: String) -> Int { return text.count }
    """#
  let mathematical = try emitStringTestDafny(source, integerModel: .mathematical)
  let checked = try emitStringTestDafny(source, integerModel: .swiftChecked)

  for dafny in [mathematical, checked] {
    #expect(!restrictionClauses(in: dafny, subject: "text").isEmpty)
    #expect(dafny.contains("|text|"))
  }
  #expect(!mathematical.contains("InInt64(|text|)"))
  #expect(checked.contains("requires (InInt64(|text|))"))

  for dafny in [mathematical, checked] {
    let verification = try verifyStringTestDafny(dafny)
    #expect(verification.succeeded, Comment(rawValue: verification.stdout + verification.stderr))
  }
}

@Test
func verifiedCallersDischargeTheVisibleStringPrecondition() throws {
  let dafny = try emitStringTestDafny(
    """
    //@ pure
    //@ verify
    public func isEmpty(_ text: String) -> Bool { return text.count == 0 }

    //@ pure
    //@ verify
    public func forwarded(_ text: String) -> Bool { return isEmpty(text) }

    //@ pure
    //@ verify
    public func knownEmpty() -> Bool { return isEmpty("") }
    """
  )

  #expect(dafny.contains("function isEmpty(text: string): bool"))
  #expect(dafny.contains("function forwarded(text: string): bool"))
  #expect(restrictionClauses(in: dafny, subject: "text").count >= 2)
  #expect(dafny.contains("isEmpty(text)"))
  #expect(dafny.contains("isEmpty(\"\")"))

  let verification = try verifyStringTestDafny(dafny)
  #expect(verification.succeeded, Comment(rawValue: verification.stdout + verification.stderr))
}

@Test
func arbitraryUnicodeCannotCrossTheGeneratedCallerBoundary() throws {
  let emitted = try emitStringTestDafny(
    """
    //@ pure
    //@ verify
    public func isEmpty(_ text: String) -> Bool { return text.count == 0 }
    """
  )
  let invalidCaller = addingStringTestDeclaration(
    """
      lemma InvalidExternalCaller() {
        assert isEmpty("é");
      }
    """,
    to: emitted
  )

  let verification = try verifyStringTestDafny(invalidCaller)
  #expect(!verification.succeeded)
  #expect((verification.stdout + verification.stderr).contains("precondition"))
}
