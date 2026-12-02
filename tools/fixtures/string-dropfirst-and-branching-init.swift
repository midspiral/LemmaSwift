extension String {
  //@ extern
  //@ pure
  var isValidTag: Bool { false }
}

struct Tag: Equatable {
  let raw: String

  //@ verify
  //@ ensures \result != nil ==> (input != nil && \result!.raw == input! && input!.isValidTag)
  //@ ensures (input != nil && input!.isValidTag) ==> \result != nil
  init?(_ input: String?) {
    guard let input, input.isValidTag else {
      return nil
    }
    self.raw = input
  }
}

struct NormalizedTag: Equatable {
  let value: String

  //@ verify
  //@ requires input.count < 100
  //@ ensures input.hasPrefix("pre-") ==> \result.value == "new-" + input.dropFirst(4)
  //@ ensures !input.hasPrefix("pre-") ==> \result.value == input
  init(_ input: String) {
    if input.hasPrefix("pre-") {
      self.value = "new-" + input.dropFirst(4)
    } else {
      self.value = input
    }
  }
}
