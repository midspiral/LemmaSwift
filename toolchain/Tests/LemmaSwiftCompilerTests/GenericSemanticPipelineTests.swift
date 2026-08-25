// Generic type parameters must survive both backend-neutral IR layers and their serialized
// data contracts without becoming module nominal names.

import Foundation
import LemmaSwiftCompiler
import Testing

@Test
func carriesGenericSequenceTypesThroughTypedAndVerificationIR() throws {
  let generic = makeFunction(
    symbolID: "Core::identity(_:Element)",
    name: "identity",
    genericParameters: ["Element"],
    parameters: [parameter("values", type: arrayType(namedType("Element")))],
    returnType: arrayType(namedType("Element")),
    annotations: try annotations("//@ pure", "//@ verify"),
    body: [.return(.identifier("values", testSpan()), testSpan())]
  )

  let typed = try SemanticResolver().resolveOrThrow(bundle(containing: generic))
  let typedFunction = try #require(typed.functions.first)
  #expect(typedFunction.genericParameters == ["Element"])
  #expect(typedFunction.parameters.map(\.type) == [.sequence(.genericParameter("Element"))])
  #expect(typedFunction.returnType == .sequence(.genericParameter("Element")))
  let typedData = try JSONEncoder().encode(typed)
  #expect(try JSONDecoder().decode(TypedModule.self, from: typedData) == typed)

  let verification = try VerificationLowerer().lowerOrThrow(typed)
  let function = try #require(verification.functions.first)
  #expect(function.genericParameters == ["Element"])
  #expect(function.parameters.map(\.type) == [.sequence(.genericParameter("Element"))])
  #expect(function.returnType == .sequence(.genericParameter("Element")))
  let verificationData = try JSONEncoder().encode(verification)
  #expect(
    try JSONDecoder().decode(VerificationModule.self, from: verificationData) == verification
  )
}
