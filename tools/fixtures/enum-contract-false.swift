enum ContractValue {
  case value(Int)
  case empty
}

//@ verify
//@ ensures switch input { case .value(let payload): \result == payload + 1; case .empty: \result == 0 }
func enumContractFalse(_ input: ContractValue) -> Int {
  switch input {
  case .value(let payload): return payload
  case .empty: return 0
  }
}
