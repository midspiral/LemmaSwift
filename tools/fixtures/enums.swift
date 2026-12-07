// Reconstructs the reported Talk Timer LS-002 shape, not the full app reducer.
enum TimerAction {
  case setTime(Int)
  case selectSection(String)
  case reset
}

//@ verify
//@ pure
//@ ensures \result >= 0
func nonnegativeTime(_ action: TimerAction) -> Int {
  switch action {
  case let .setTime(time):
    //@ assert time == time
    return time >= 0 ? time : 0
  case .selectSection:
    return 0
  case .reset:
    return 0
  }
}

//@ verify
//@ pure
//@ ensures \result == (actionLabelMatches(action, label))
func labelMatches(_ action: TimerAction, _ label: String) -> Bool {
  switch action {
  case .selectSection(let section): return section == label
  default: return false
  }
}

//@ verify
//@ pure
func actionLabelMatches(_ action: TimerAction, _ label: String) -> Bool {
  switch action {
  case .selectSection(let section): return section == label
  default: return false
  }
}

//@ verify
//@ ensures labelMatches(\result, label)
func selectSection(_ label: String) -> TimerAction {
  .selectSection(label)
}

//@ verify
//@ ensures nonnegativeTime(\result) == (time >= 0 ? time : 0)
func setTime(_ time: Int) -> TimerAction { .setTime(time) }

//@ verify
//@ ensures nonnegativeTime(\result) == 0
func resetTimer() -> TimerAction { TimerAction.reset }

struct EnumLap { let duration: Int }
enum Event {
  case idle
  case lap(record: EnumLap, enabled: Bool)
  case history([EnumLap])
  case timer(TimerAction)
}
struct EventLog { let entries: [Event] }

//@ verify
//@ pure
func eventDuration(_ event: Event) -> Int {
  switch event {
  case .idle: return 0
  case let .lap(record: record, enabled: enabled):
    return enabled ? record.duration : 0
  case .history(let records):
    return records.count > 0 ? records[0].duration : 0
  case .timer(let action):
    return nonnegativeTime(action)
  }
}

//@ verify
//@ ensures eventDuration(\result) == duration
func makeLapEvent(_ duration: Int) -> Event {
  Event.lap(record: EnumLap(duration: duration), enabled: true)
}

//@ verify
//@ ensures \result.entries.count == 2
//@ ensures eventDuration(\result.entries[0]) == duration
func makeEventLog(_ duration: Int) -> EventLog {
  EventLog(entries: [.history([EnumLap(duration: duration)]), .idle])
}

//@ verify
//@ pure
func enabledEvent(_ event: Event) -> Bool {
  switch event {
  case .lap(record: _, enabled: let enabled): return enabled
  default: return false
  }
}

//@ verify
//@ ensures enabledEvent(\result) == false
//@ ensures eventDuration(\result) == (time >= 0 ? time : 0)
func makeTimerEvent(_ time: Int) -> Event { .timer(.setTime(time)) }

//@ verify
//@ pure
//@ ensures switch event { case .history: \result; default: !\result }
func isHistory(_ event: Event) -> Bool {
  switch event {
  case .history: return true
  default: return false
  }
}

//@ verify
//@ pure
//@ ensures \result == 99
func payloadShadowing(_ action: TimerAction) -> Int {
  let value = 99
  switch action {
  case .setTime(let value):
    let value_2 = value
    //@ assert value_2 == value
    return 99
  case .selectSection:
    return value
  case .reset:
    return value
  }
}

enum OtherAction { case reset; case setTime(Bool) }

//@ verify
//@ ensures \result == flag
func sameCaseNames(_ flag: Bool) -> Bool {
  let action = OtherAction.setTime(flag)
  switch action {
  case .setTime(let flag): return flag
  case .reset: return false
  }
}

//@ verify
//@ pure
//@ ensures \result == 7
func mutablePayload(_ action: TimerAction) -> Int {
  var result = 0
  switch action {
  case .setTime(var time):
    time = 7
    result = time
  case .selectSection:
    result = 7
  case .reset:
    result = 7
  }
  return result
}

//@ verify
//@ pure
//@ ensures \result == flag
func switchExpression(_ flag: Bool) -> Bool {
  switch OtherAction.setTime(flag) {
  case .setTime(let value): value
  case .reset: false
  }
}

//@ verify
//@ ensures \result == 0
func nestedSwitch(_ event: Event) -> Int {
  switch event {
  case .timer(let action):
    switch action {
    case .setTime(_): return 0
    case .selectSection: return 0
    case .reset: return 0
    }
  default: return 0
  }
}

//@ verify
//@ ensures \result == 7
func loopInsideSwitch(_ action: TimerAction) -> Int {
  switch action {
  case .reset:
    while true { break }
    return 7
  case .setTime: return 7
  case .selectSection: return 7
  }
}

//@ verify
//@ requires n >= 0
//@ ensures \result == 0
func switchInsideLoop(_ action: TimerAction, _ n: Int) -> Int {
  var remaining = n
  //@ invariant remaining >= 0
  //@ decreases remaining
  while remaining > 0 {
    switch action {
    case .setTime:
      remaining = remaining - 1
      continue
    case .selectSection:
      remaining = remaining - 1
      continue
    case .reset:
      remaining = 0
    }
  }
  return remaining
}

enum PairAction { case pair(first: Int, second: Int) }

//@ verify
//@ ensures \result == second
func payloadOrder(_ first: Int, _ second: Int) -> Int {
  switch PairAction.pair(first: first, second: second) {
  case .pair(let a, let b):
    //@ assert a == first
    return b
  }
}

//@ verify
//@ pure
//@ ensures switch action { case .pair(first: _, second: let second): \result == second }
func projectedSecond(_ action: PairAction) -> Int {
  switch action {
  case .pair(first: _, second: let second): return second
  }
}

//@ verify
//@ pure
//@ ensures switch action { case .setTime(let time): \result == time; case .selectSection: \result == 0; case .reset: \result == 0 }
func projectedTime(_ action: TimerAction) -> Int {
  //@ assert switch action { case .setTime(let time): time == time; case .selectSection: true; case .reset: true }
  switch action {
  case .setTime(let time): return time
  case .selectSection: return 0
  case .reset: return 0
  }
}

enum EventScope { enum Action { case setTime(Int); case reset } }

//@ verify
//@ ensures \result == time
func qualifiedCase(_ time: Int) -> Int {
  let action = EventScope.Action.setTime(time)
  switch action {
  case EventScope.Action.setTime(let time): return time
  case EventScope.Action.reset: return 0
  }
}

typealias TopLevelScopedAction = EventScope.Action

final class StatelessAliasRunner {
  typealias ScopedAction = EventScope.Action

  //@ verify
  //@ pure
  //@ ensures switch action { case .setTime(let n): \result == n; case .reset: \result == 0 }
  func extract(_ action: ScopedAction) -> Int {
    switch action {
    case .setTime(let n): return n
    case .reset: return 0
    }
  }
}

//@ verify
//@ ensures switch action { case .setTime(let n): \result == n; case .reset: \result == 0 }
func extractTopLevelAlias(_ action: TopLevelScopedAction) -> Int {
  switch action {
  case .setTime(let n): return n
  case .reset: return 0
  }
}


enum MultiCaseBound: Equatable {
  case first(Int)
  case second(Int)
  case empty
}

//@ verify
//@ pure
//@ ensures switch value { case .first(let n): \result == n; case .second(let n): \result == n; case .empty: \result == 0 }
func multiCaseBoundPayload(_ value: MultiCaseBound) -> Int {
  switch value {
  case .first(let n), .second(let n): return n
  case .empty: return 0
  }
}

//@ verify
//@ pure
//@ ensures x < 10 ==> \result == 1
//@ ensures x >= 10 && x < 20 ==> \result == 2
//@ ensures x >= 20 && x <= 30 ==> \result == 3
//@ ensures x > 30 ==> \result == 4
func rangeSwitchClassify(_ x: Int) -> Int {
  switch x {
  case ..<10: return 1
  case 10..<20: return 2
  case 20...30: return 3
  default: return 4
  }
}

//@ verify
//@ requires xs.count <= 100
//@ ensures \result.count <= xs.count
//@ ensures forall(i: int, 0 <= i && i < \result.count ==> \result[i] > 0)
func filterPositiveForWhere(_ xs: [Int]) -> [Int] {
  var out: [Int] = []
  for x in xs where x > 0 {
    //@ invariant out.count <= \index
    //@ invariant forall(k: int, 0 <= k && k < out.count ==> out[k] > 0)
    out.append(x)
  }
  return out
}

//@ verify
//@ requires a.count <= 50 && b.count <= 50
//@ ensures \result.count == b.count
func appendAndDrop(_ a: [UInt8], _ b: [UInt8]) -> [UInt8] {
  var buf = a
  buf.append(contentsOf: b)
  buf.removeFirst(a.count)
  return buf
}
