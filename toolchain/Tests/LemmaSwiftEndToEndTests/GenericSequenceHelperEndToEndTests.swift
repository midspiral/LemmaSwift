import LemmaSwiftCompiler
import LemmaSwiftWorkspace
import Testing

@Test
func emitsAndVerifiesGenericSetAtAndRemoveAtWithProofAdditions() throws {
  let pipeline = genericPipeline(
    genericSequenceHelperSource,
    integerModel: .swiftChecked
  )

  #expect(pipeline.resolution.succeeded)
  let dafny = try #require(pipeline.dafny)
  #expect(
    dafny.contains(
      "function setAt<Element>(values: seq<Element>, target: int, replacement: Element): seq<Element>"
    )
  )
  #expect(
    dafny.contains(
      "lemma setAt_ensures<Element>(values: seq<Element>, target: int, replacement: Element)")
  )
  #expect(
    dafny.contains("function removeAt<Element>(values: seq<Element>, target: int): seq<Element>")
  )
  #expect(
    dafny.contains("lemma removeAt_ensures<Element>(values: seq<Element>, target: int)")
  )
  #expect(dafny.contains("var result: seq<Element> := values;"))
  #expect(dafny.contains("assert 0 <= target < |result|;"))
  #expect(dafny.contains("result := result[target := replacement];"))
  #expect(dafny.contains("result := result + [values[index]];"))
  #expect(dafny.contains("requires (InInt64(|values|))"))
  #expect(
    !dafny.contains(
      "forall lemmaIndex0 :: 0 <= lemmaIndex0 < |values|"
    )
  )

  let completedDafny = fillGenericSequenceHelperProofSlots(dafny)
  #expect(completedDafny != dafny)
  #expect(ProofAdditionsOnly.validate(generated: dafny, proof: completedDafny).isValid)
  let verification = try verifyGenericDafny(completedDafny)
  #expect(verification.succeeded, "\(verification.stdout)\n\(verification.stderr)")
}
