import Testing

private let nestedStringCarriers = """
  public struct Labels {
    public let primary: String?
    public let aliases: [String?]
  }

  public enum Message {
    case empty
    case text(String?)
    case batch([String])
  }

  public struct TextNode {
    public let title: String
    public let children: [TextNode]
  }

  //@ pure
  //@ verify
  public func keepLabels(_ value: Labels) -> Labels { return value }

  //@ pure
  //@ verify
  public func keepMessage(_ value: Message) -> Message { return value }

  //@ pure
  //@ verify
  public func keepNode(_ value: TextNode) -> TextNode { return value }
  """

@Test
func emitsStringRestrictionsThroughOptionalSequenceAndStructLayers() throws {
  let dafny = try emitStringTestDafny(nestedStringCarriers)

  #expect(dafny.contains("datatype Labels = Labels("))
  #expect(dafny.contains("primary: Option<string>"))
  #expect(dafny.contains("aliases: seq<Option<string>>"))
  #expect(dafny.contains("value.primary.Some? ==>"))
  #expect(dafny.contains("value.aliases[lemmaIndex0].Some? ==>"))
  #expect(dafny.contains("value.aliases[lemmaIndex0].value[lemmaIndex1] as int < 128"))
  #expect(dafny.contains("value.aliases[lemmaIndex0].value[lemmaIndex1] as int != 13"))
}

@Test
func enumPayloadValidityMatchesOnlyTheActiveStringCarrier() throws {
  let dafny = try emitStringTestDafny(nestedStringCarriers)

  #expect(dafny.contains("least predicate ValidMessage(subject: Message)"))
  #expect(dafny.contains("match subject"))
  #expect(dafny.contains("case Message_empty =>\n        true"))
  #expect(dafny.contains("case Message_text("))
  #expect(dafny.contains("Some? ==>"))
  #expect(dafny.contains("case Message_batch("))
  #expect(dafny.contains("as int < 128"))
  #expect(dafny.contains("as int != 13"))
  #expect(dafny.contains("requires (ValidMessage(value))"))
  #expect(dafny.contains("ensures (ValidMessage(keepMessage(value)))"))
}

@Test
func recursiveDatatypeValidityConstrainsEveryLabelAndDescendant() throws {
  let dafny = try emitStringTestDafny(nestedStringCarriers)

  #expect(dafny.contains("least predicate ValidTextNode(subject: TextNode)"))
  #expect(dafny.contains("subject.title[lemmaIndex0] as int < 128"))
  #expect(dafny.contains("subject.title[lemmaIndex0] as int != 13"))
  #expect(
    dafny.contains(
      "forall lemmaIndex0 :: 0 <= lemmaIndex0 < |subject.children| ==> "
        + "ValidTextNode(subject.children[lemmaIndex0])"
    )
  )
  #expect(dafny.contains("requires (ValidTextNode(value))"))
  #expect(dafny.contains("ensures (ValidTextNode(keepNode(value)))"))
}

@Test
func nestedStringCarrierObligationsVerifyWithRealDafny() throws {
  let dafny = try emitStringTestDafny(nestedStringCarriers)
  let verification = try verifyStringTestDafny(dafny)
  #expect(verification.succeeded, Comment(rawValue: verification.stdout + verification.stderr))
}
