// Basic record subset, including the reconstructed Talk Timer LS-001 case.
// The original report's Verification/Repros/LapRecord.swift was unavailable.
struct LapRecord {
  let duration: Int
}

struct TemplateEntry {
  let lap: LapRecord
  let selected: Bool
}

struct History {
  let entries: [TemplateEntry]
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
//@ ensures \result.duration == duration
func makeLap(_ duration: Int) -> LapRecord {
  return LapRecord(duration: duration)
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
  let entry = TemplateEntry(lap: makeLap(duration), selected: selected)
  return History(entries: [entry])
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
  copy = .init(duration: replacement)
  return Pair(second: copy.duration, first: lap.duration)
}

//@ verify
//@ ensures \result.count == 2
//@ ensures \result[0].duration == replacement
//@ ensures \result[1].duration == original
func replaceArrayElement(_ original: Int, _ replacement: Int) -> [LapRecord] {
  let lap = LapRecord(duration: original)
  var laps = [lap, lap]
  laps[0] = LapRecord(duration: replacement)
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
