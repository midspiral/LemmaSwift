// One rule for what the prelude must define before a value of a type can be spelled and
// constrained: the range predicates its integers name under `swiftChecked`, the optional
// datatype when it nests one, and the utf8Bytes length function when a string's bound is
// stated in bytes. Signatures, mutable locals, and datatype fields all register through here,
// so a new type form is registered once rather than in three printers.

import LemmaSwiftCompiler

extension DafnyPreludeRequirements {
  mutating func register(
    _ type: VerificationType,
    datatypes: [String: [VerificationParameter]],
    integerModel: VerificationIntegerModel,
    textProfile: VerificationTextProfile
  ) {
    if integerModel == .swiftChecked {
      for integer in DafnyType.integerTypes(in: type, datatypes: datatypes) {
        require(integer)
      }
      if textProfile.isScalarModel, DafnyType.mentionsString(type) {
        requireUTF8Length()
      }
    }
    if textProfile == .grapheme, DafnyType.mentionsCharacter(type) { requireSegmentation() }
    if DafnyType.mentionsOptional(type) { requireOptional() }
  }
}
