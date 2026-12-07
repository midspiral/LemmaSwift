enum PropErr: Error {
  case forbidden
}

struct Envelope {
  let flag: Int?
  let payload: Int

  //@ verify
  //@ ensures switch \result { case .success(let v): self.flag == nil && v == self.payload case .failure(_): self.flag != nil }
  var checkedPayload: Int {
    get throws {
      if self.flag != nil {
        throw PropErr.forbidden
      }
      return self.payload
    }
  }
}
