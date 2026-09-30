struct StringRecord {
  let label: String
  let tags: [String]
  let duration: Int
}

enum StringAction {
  case select(String)
  case reset
}

//@ verify
//@ ensures \result == record.duration
func stringRecordDuration(_ record: StringRecord) -> Int {
  record.duration
}

//@ verify
//@ pure
//@ ensures \result == (record.label == candidate)
func stringLabelMatches(_ record: StringRecord, _ candidate: String) -> Bool {
  record.label == candidate
}

//@ verify
//@ pure
//@ ensures \result == !(left == right)
func stringLabelsDiffer(_ left: String, _ right: String) -> Bool {
  left != right
}

//@ verify
//@ pure
//@ ensures \result == record.tags.contains(candidate)
func stringTagMembership(_ record: StringRecord, _ candidate: String) -> Bool {
  record.tags.contains(candidate)
}

//@ verify
//@ pure
func stringActionMatches(_ action: StringAction, _ candidate: String) -> Bool {
  switch action {
  case .select(let label): return label == candidate
  case .reset: return false
  }
}

//@ verify
//@ ensures stringActionMatches(\result, label)
func makeStringAction(_ label: String) -> StringAction {
  .select(label)
}

//@ verify
//@ ensures \result
func proveKnownStringOperations() -> Bool {
  let record = StringRecord(label: "focus", tags: ["work", "timer"], duration: 25)
  return record.label == "focus" && record.tags.contains("timer")
}
