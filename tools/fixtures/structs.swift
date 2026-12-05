// Basic record subset, including the reconstructed Talk Timer TT-001 case.
// The original report's Verification/Repros/LapRecord.swift was unavailable.
struct LapRecord {
  let section: String
  let tags: [String]
  let duration: Int
}

struct TemplateEntry {
  let lap: LapRecord
  let selected: Bool
}

struct History {
  let entries: [TemplateEntry]
}

struct Model {
  let activeLap: LapRecord
  let history: History
}

struct Pair {
  let first: Int
  let second: Int
  init(second: Int, first: Int) {
    self.first = first
    self.second = second
  }
}

struct Fields {
  let count: Int
  let result: Int
  let `method`: Int
}

enum Namespace {
  struct LapRecord { let duration: Bool }
}

struct Empty {}

//@ verify
//@ requires lap.duration >= 0
//@ ensures \result == lap.duration
//@ ensures \result >= 0
func readDuration(_ lap: LapRecord) -> Int {
  return lap.duration
}

//@ verify
//@ pure
//@ ensures \result.section == section
//@ ensures \result.tags.count == tags.count
//@ ensures \result.duration == duration
func makeLap(_ section: String, _ tags: [String], _ duration: Int) -> LapRecord {
  return LapRecord(section: section, tags: tags, duration: duration)
}

//@ verify
//@ pure
//@ ensures \result == (lap.section == label)
func sectionMatches(_ lap: LapRecord, _ label: String) -> Bool {
  lap.section == label
}

//@ verify
//@ pure
//@ ensures \result == lap.tags.contains(tag)
func hasTag(_ lap: LapRecord, _ tag: String) -> Bool {
  lap.tags.contains(tag)
}

//@ verify
//@ ensures \result
func knownLabelAndTag() -> Bool {
  let lap = LapRecord(section: "focus", tags: ["work", "timer"], duration: 25)
  return lap.section == "focus" && lap.tags.contains("timer")
}

//@ verify
//@ requires history.entries.count > 0
//@ ensures \result == history.entries[0].lap.duration
func firstDuration(_ history: History) -> Int {
  return history.entries[0].lap.duration
}

//@ verify
//@ ensures \result.entries.count == 1
//@ ensures \result.entries[0].lap.duration == duration
//@ ensures \result.entries[0].selected == selected
func makeHistory(_ duration: Int, _ selected: Bool) -> History {
  let entry = TemplateEntry(lap: makeLap("focus", ["timer"], duration), selected: selected)
  return History(entries: [entry])
}

//@ verify
//@ ensures \result == model.activeLap.duration
func activeDuration(_ model: Model) -> Int {
  model.activeLap.duration
}

//@ verify
//@ pure
//@ ensures \result.first == first
//@ ensures \result.second == second
func makePair(_ first: Int, _ second: Int) -> Pair {
  return Pair(second: second, first: first)
}

//@ verify
//@ ensures \result == 42
func readFields() -> Int {
  let fields = Fields(count: 42, result: 99, method: 7)
  return fields.count
}

//@ verify
//@ ensures \result.first == lap.duration
//@ ensures \result.second == replacement
func recordCopy(_ lap: LapRecord, _ replacement: Int) -> Pair {
  var copy = lap
  copy = .init(section: lap.section, tags: lap.tags, duration: replacement)
  return Pair(second: copy.duration, first: lap.duration)
}

//@ verify
//@ ensures \result.count == 2
//@ ensures \result[0].duration == replacement
//@ ensures \result[1].duration == original
func replaceArrayElement(_ original: Int, _ replacement: Int) -> [LapRecord] {
  let lap = LapRecord(section: "focus", tags: ["timer"], duration: original)
  var laps = [lap, lap]
  laps[0] = LapRecord(section: "break", tags: [], duration: replacement)
  return laps
}

//@ verify
//@ ensures \result == selected
func nestedType(_ selected: Bool) -> Bool {
  let lap = Namespace.LapRecord(duration: selected)
  return lap.duration
}

//@ verify
func makeEmpty() -> Empty {
  return Empty()
}

extension Namespace {
  struct SiblingDetail {
    let limit: Int
  }

  struct SiblingFilter {
    let threshold: Int

    //@ verify
    //@ ensures \result == (detail.limit <= self.threshold)
    func exceeds(_ detail: SiblingDetail) -> Bool {
      detail.limit <= threshold
    }

    //@ verify
    //@ ensures \result.limit == self.threshold
    func asDetail() -> SiblingDetail {
      SiblingDetail(limit: threshold)
    }
  }
}

struct IdentifiableItem: Identifiable, Equatable {
  let id: Int
  let count: Int
}

//@ verify
//@ ensures \result == (a.id == b.id && a.count == b.count)
func identifiableItemsEqual(_ a: IdentifiableItem, _ b: IdentifiableItem) -> Bool {
  a == b
}

struct StepCounter {
  var value: Int
  var lastDelta: Int

  //@ verify
  //@ requires delta >= 0 && delta <= 100
  //@ requires self.value >= 0 && self.value <= 1000
  //@ ensures self.value == \old(self.value) + delta
  //@ ensures \result == self.value
  mutating func bump(by delta: Int) -> Int {
    value = value + delta
    return value
  }

  //@ verify
  //@ requires self.value >= 0 && self.value <= 100
  //@ ensures self.value == \old(self.value) + 3
  //@ ensures self.lastDelta == \old(self.value) + 3
  //@ ensures \result == \old(self.value) + 1
  mutating func reassignFromSelfMutating() -> Int {
    var first = 0
    first = bump(by: 1)
    lastDelta = bump(by: 2)
    return first
  }
}

//@ verify
//@ requires start >= 0 && start <= 100
//@ ensures \result == start + 5
func reassignMutatingMethodResult(_ start: Int) -> Int {
  var counter = StepCounter(value: start, lastDelta: 0)
  var latest: Int? = nil
  latest = counter.bump(by: 5)
  var slots = [0, 0]
  slots[0] = counter.bump(by: 0)
  if let v = latest, v == slots[0] {
    return v
  }
  return 0
}
