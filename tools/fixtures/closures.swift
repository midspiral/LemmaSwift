// Café 👋: closure bindings retain compiler identities and UTF-8 positions.

//@ verify
//@ pure
//@ ensures \result <==> exists(i, 0 <= i && i < values.count && values[i] == needle)
func queryContains(_ values: [Int], _ needle: Int) -> Bool {
  values.contains { $0 == needle }
}

//@ verify
//@ ensures \result <==> exists(i, 0 <= i && i < values.count && values[i] == needle)
func queryTyped(_ values: [Int], _ needle: Int) -> Bool {
  values.contains { (value: Int) -> Bool in return value == needle }
}

//@ verify
//@ ensures \result <==> values.count > 0
func queryHasAny<T>(_ values: [T]) -> Bool {
  values.contains { value in true }
}

//@ verify
//@ pure
//@ ensures \result
func queryGenericTrue<T>(_ value: T) -> Bool { true }

//@ verify
//@ ensures \result <==> values.count > 0
func queryHasAnyViaCall<T>(_ values: [T]) -> Bool {
  values.contains { element in queryGenericTrue(element) }
}

//@ verify
//@ ensures \result <==> forall(i, 0 <= i && i < values.count ==> values[i] >= floor)
func queryAll(_ values: [Int], _ floor: Int) -> Bool {
  values.allSatisfy { value in value >= floor }
}

//@ verify
//@ ensures (\result == nil) <==> forall(i, 0 <= i && i < values.count ==> values[i] != needle)
//@ ensures \result != nil ==> 0 <= \result! && \result! < values.count && values[\result!] == needle
//@ ensures \result != nil ==> forall(i, 0 <= i && i < \result! ==> values[i] != needle)
func queryFirst(_ values: [Int], _ needle: Int) -> Int? {
  values.firstIndex(where: { value in return value == needle })
}

//@ verify
//@ ensures \result
func queryShadowing(_ value: Int) -> Bool {
  let values = [value]
  let contained = values.contains { value in value == values[0] }
  let all = values.allSatisfy { value in value == values[0] }
  return contained && all
}

struct QueryRecord { let value: Int; let enabled: Bool }
enum QueryEvent { case value(Int); case empty }

//@ verify
//@ pure
func queryEventMatches(_ event: QueryEvent, _ needle: Int) -> Bool {
  switch event { case .value(let value): return value == needle; case .empty: return false }
}

//@ verify
func queryRecords(_ values: [QueryRecord], _ settings: QueryRecord) -> Bool {
  values.contains { $0.enabled && $0.value >= settings.value }
}

//@ verify
func queryEvents(_ values: [QueryEvent], _ needle: Int) -> Int? {
  values.firstIndex { queryEventMatches($0, needle) }
}

//@ verify
func queryOptionals(_ values: [Int?], _ needle: Int) -> Bool {
  values.contains { ($0 ?? 0) == needle }
}

//@ verify
func queryOptionalGuarded(_ values: [QueryRecord?], _ divisor: Int) -> Bool {
  values.allSatisfy { $0 == nil || ($0?.value ?? (10 / divisor)) >= 0 }
}

//@ verify
//@ ensures \result == 0
func querySkipOptionalFallback(_ divisor: Int) -> Int? {
  let values: [QueryRecord?] = [QueryRecord(value: 7, enabled: true), nil]
  return values.firstIndex { ($0?.value ?? (10 / divisor)) == 7 }
}

//@ verify
func queryLabels(_ values: [String], _ needle: String) -> Bool {
  values.contains(where: { label in label == needle })
}

//@ verify
func queryFlags(_ values: [Bool], _ expected: Bool) -> Bool {
  values.allSatisfy { $0 == expected }
}

//@ verify
//@ ensures \result
func queryCaptureSnapshot(_ needle: Int) -> Bool {
  var captured = needle
  let matched = [needle].contains { $0 == captured }
  captured = 0
  return matched && captured == 0
}

//@ verify
//@ ensures \result
func queryArraySnapshot(_ needle: Int) -> Bool {
  var captured = [needle]
  let matched = [needle].allSatisfy { $0 == captured[0] }
  captured[0] = 0
  return matched && captured[0] == 0
}

//@ verify
//@ ensures \result == 0
func queryReceiverSnapshot(_ needle: Int) -> Int? {
  var values = [needle]
  let position = values.firstIndex { $0 == needle }
  values[0] = 0
  return position
}

//@ verify
//@ pure
//@ requires value != 0
//@ ensures \result
func queryRequired(_ value: Int) -> Bool { value != 0 }

//@ verify
//@ ensures \result
func querySkipRequired() -> Bool { [1, 0].contains { queryRequired($0) } }

//@ verify
//@ ensures \result
func querySkipDivision() -> Bool { [1, 0].contains { 10 / $0 > 0 } }

//@ verify
//@ ensures !\result
func querySkipAll() -> Bool { [1, 0].allSatisfy { 10 / $0 < 0 } }

//@ verify
func queryGuardedDivision(_ values: [Int]) -> Bool {
  values.allSatisfy { $0 == 0 || 10 / $0 > 0 }
}

//@ verify
//@ ensures \result == 0
func querySkipOverflow() -> Int? { [0, 9223372036854775807].firstIndex { $0 + 1 == 1 } }

//@ verify
//@ ensures \result
func querySkipIndex() -> Bool {
  let payload = [7]
  return [0, 1].contains { payload[$0] == 7 }
}

//@ verify
//@ ensures \result == 0
func querySkipUnwrap() -> Int? {
  let values: [Int?] = [7, nil]
  return values.firstIndex { $0! == 7 }
}

//@ verify
//@ ensures \result
func queryEmpty() -> Bool {
  let values: [Int] = []
  let contained = values.contains { queryRequired($0) }
  let all = values.allSatisfy { 10 / $0 > 0 }
  let position = values.firstIndex { [7][$0] > 0 }
  return !contained && all && position == nil
}
