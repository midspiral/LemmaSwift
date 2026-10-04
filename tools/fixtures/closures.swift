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

//@ verify
//@ pure
//@ ensures \result.count == values.count
//@ ensures forall(i, 0 <= i && i < values.count ==> \result[i] == values[i])
func queryMapIdentity(_ values: [Int]) -> [Int] { values.map { $0 } }

//@ verify
//@ ensures \result == [true, false]
func queryMapBoolLiterals() -> [Bool] { [true, false].map { $0 } }

//@ verify
//@ ensures \result.count == values.count
//@ ensures forall(i, 0 <= i && i < values.count ==> (\result[i] <==> values[i] >= floor))
func queryMapTyped(_ values: [Int], _ floor: Int) -> [Bool] {
  values.map { (value: Int) -> Bool in return value >= floor }
}

//@ verify
//@ ensures \result.count == values.count
func queryMapConstant<Element, Value>(_ values: [Element], _ replacement: Value) -> [Value] {
  values.map { element in replacement }
}

//@ verify
//@ pure
func queryIdentity<T>(_ value: T) -> T { value }

//@ verify
//@ ensures \result.count == values.count
func queryMapGeneric<T>(_ values: [T]) -> [T] { values.map { queryIdentity($0) } }

//@ verify
//@ ensures \result.count == values.count
//@ ensures forall(i, 0 <= i && i < values.count ==> \result[i] == values[i])
func queryMapOptionals(_ values: [Int]) -> [Int?] { values.map { Optional($0) } }

//@ verify
//@ ensures \result.count == values.count
//@ ensures forall(i, 0 <= i && i < values.count ==> \result[i] == (values[i] ?? fallback))
func queryMapUnwrapped(_ values: [Int?], _ fallback: Int) -> [Int] {
  values.map { $0 ?? fallback }
}

//@ verify
//@ ensures \result.count == values.count
//@ ensures forall(i, 0 <= i && i < values.count ==> \result[i].value == values[i] && \result[i].enabled)
func queryMapRecords(_ values: [Int]) -> [QueryRecord] {
  values.map { QueryRecord(value: $0, enabled: true) }
}

//@ verify
//@ ensures \result.count == values.count
func queryMapEvents(_ values: [Int]) -> [QueryEvent] { values.map { QueryEvent.value($0) } }

//@ verify
//@ ensures \result.count == values.count
//@ ensures forall(i, 0 <= i && i < values.count ==> \result[i] == needle)
func queryMapCapture(_ values: [Int], _ needle: Int) -> [Int] {
  var captured = needle
  let mapped = values.map { value in captured }
  captured = 0
  return mapped
}

//@ verify
//@ pure
//@ ensures \result.count <= values.count
//@ ensures forall(i, 0 <= i && i < \result.count ==> \result[i] >= floor)
//@ ensures forall(i, 0 <= i && i < values.count && values[i] >= floor ==> exists(j, 0 <= j && j < \result.count && \result[j] == values[i]))
func queryFilter(_ values: [Int], _ floor: Int) -> [Int] {
  values.filter { $0 >= floor }
}

//@ verify
//@ ensures \result == [3, 3, 2]
func queryFilterOrder() -> [Int] { [3, 1, 3, 2].filter { value in value != 1 } }

//@ verify
//@ ensures \result.count == values.count
func queryFilterGeneric<T>(_ values: [T]) -> [T] { values.filter { element in true } }

//@ verify
//@ ensures forall(i, 0 <= i && i < \result.count ==> \result[i].enabled)
func queryFilterRecords(_ values: [QueryRecord]) -> [QueryRecord] {
  values.filter { $0.enabled }
}

//@ verify
//@ ensures \result == 4
func queryReduceOrder() -> Int { [1, 2, 3].reduce(10) { $0 - $1 } }

//@ verify
//@ requires -100 <= initial && initial <= 100
//@ ensures \result == initial - 6
func queryReduceTyped(_ initial: Int) -> Int {
  [1, 2, 3].reduce(initial) { (accumulator: Int, element: Int) -> Int in return accumulator - element }
}

//@ verify
//@ ensures \result == 1
func queryReduceActualStates() -> Int {
  [2, 5].reduce(0) { accumulator, element in 10 / (accumulator + element) }
}

//@ verify
//@ ensures \result == 8
func queryReduceOptional() -> Int? {
  let initial: Int? = nil
  return [7, 8].reduce(initial) { accumulator, element in Optional(element) }
}

//@ verify
//@ ensures \result.value == 3 && \result.enabled
func queryReduceRecord() -> QueryRecord {
  [1, 2].reduce(QueryRecord(value: 0, enabled: true)) { accumulator, element in
    QueryRecord(value: accumulator.value + element, enabled: accumulator.enabled)
  }
}

//@ verify
func queryReduceGeneric<T>(_ values: [T], _ initial: T) -> T {
  values.reduce(initial) { accumulator, element in accumulator }
}

//@ verify
//@ pure
//@ requires value != 0
//@ ensures \result == value
func queryRequiredIdentity(_ value: Int) -> Int { value }

//@ verify
//@ ensures \result == [1, 2]
func queryMapRequired() -> [Int] { [1, 2].map { queryRequiredIdentity($0) } }

//@ verify
//@ ensures \result == 2
func queryReduceRequired() -> Int {
  [1, 2].reduce(0) { accumulator, element in queryRequiredIdentity(element) }
}

//@ verify
//@ ensures \result
func queryEmptyTransforms(_ initial: Int) -> Bool {
  let values: [Int] = []
  let mapped = values.map { 10 / $0 }
  let filtered = values.filter { queryRequired($0) }
  let folded = values.reduce(initial) { accumulator, element in 10 / element }
  return mapped.count == 0 && filtered.count == 0 && folded == initial
}

//@ verify
//@ ensures \result
func queryIgnoredParameters() -> Bool {
  let values = [1, 2]
  let mapped = values.map { _ in true }
  let retained = values.reduce(9) { accumulator, element in accumulator }
  let last = values.reduce(9) { $1 }
  let named = values.reduce(9) { accumulator, _ in accumulator }
  return mapped == [true, true] && retained == 9 && last == 2 && named == 9
}

//@ verify
//@ ensures \result == 3
func queryChainedTransforms() -> Int {
  [1, 2, 3].map { $0 + 1 }.filter { $0 > 2 }.reduce(10) { $0 - $1 }
}

//@ verify
//@ pure
//@ ensures \result
func queryPureLiteralContains() -> Bool { [1, 2].contains { $0 == 2 } }

//@ verify
//@ pure
//@ ensures \result
func queryPureLiteralAll() -> Bool { [1, 2].allSatisfy { $0 > 0 } }

//@ verify
//@ pure
//@ ensures \result == 1
func queryPureLiteralFirst() -> Int? { [1, 2].firstIndex { $0 == 2 } }

//@ verify
//@ pure
//@ ensures \result == [8, 9]
func queryPureLiteralMap() -> [Int] { [1, 2].map { $0 + 7 } }

//@ verify
//@ pure
//@ ensures \result == [2, 2]
func queryPureLiteralFilter() -> [Int] { [2, 1, 2].filter { $0 == 2 } }

//@ verify
//@ pure
//@ ensures \result == 4
func queryPureLiteralReduce() -> Int { [1, 2, 3].reduce(10) { $0 - $1 } }

//@ verify
//@ pure
//@ ensures \result <==> values.count > 0
func queryPureGenericContains<T>(_ values: [T]) -> Bool { values.contains { _ in true } }

//@ verify
//@ pure
//@ ensures \result
func queryPureGenericAll<T>(_ values: [T]) -> Bool { values.allSatisfy { _ in true } }

//@ verify
//@ pure
//@ ensures (\result == nil) <==> values.count == 0
//@ ensures values.count > 0 ==> \result == 0
func queryPureGenericFirst<T>(_ values: [T]) -> Int? { values.firstIndex { _ in true } }

//@ verify
//@ pure
//@ ensures \result.count == values.count
func queryPureGenericMap<Element, Value>(_ values: [Element], _ replacement: Value) -> [Value] {
  values.map { _ in replacement }
}

//@ verify
//@ pure
//@ ensures \result.count == values.count
func queryPureGenericIdentityMap<T>(_ values: [T]) -> [T] { values.map { $0 } }

//@ verify
//@ pure
//@ ensures \result.count == values.count
func queryPureGenericFilter<T>(_ values: [T]) -> [T] { values.filter { _ in true } }

//@ verify
//@ pure
func queryPureGenericReduce<Element, Accumulator>(_ values: [Element], _ initial: Accumulator) -> Accumulator {
  values.reduce(initial) { accumulator, _ in accumulator }
}

//@ verify
//@ pure
//@ requires values.count == 0 || payload.count > 0
//@ ensures \result.count == values.count
//@ ensures forall(i, 0 <= i && i < values.count ==> \result[i] == payload[0])
func queryPureGenericCapturedIndex<T>(_ values: [T], _ payload: [Int]) -> [Int] {
  values.map { _ in payload[0] }
}

//@ verify
//@ pure
//@ ensures \result == 1
func queryPureGenericReduceStates<T>(_ first: T, _ second: T) -> Int {
  [first, second].reduce(1) { accumulator, _ in 10 / accumulator }
}

//@ verify
//@ pure
//@ ensures \result == [8, 9]
func queryPureCaptureSnapshot() -> [Int] {
  var x = 7
  let result = [1, 2].map { $0 + x }
  x = 99
  return result
}

// Callee requirements are ghost proof conditions, not executable callback tests.
//@ verify
//@ pure
//@ requires value >= 0
//@ requires forall(i, i >= 0 ==> i + value >= i)
//@ ensures \result == value
func queryQuantifiedRequiredIdentity(_ value: Int) -> Int { value }

//@ verify
//@ pure
//@ ensures \result == [1]
func queryPureQuantifiedRequirement() -> [Int] { [1].map { queryQuantifiedRequiredIdentity($0) } }

//@ verify
//@ ensures \result == [2]
func queryQuantifiedRequirement() -> [Int] { [2].map { queryQuantifiedRequiredIdentity($0) } }

//@ verify
//@ ensures \result
func queryPureComposition() -> Bool {
  let values = [1, 2]
  return queryPureLiteralContains() && queryPureLiteralAll() && queryPureLiteralFirst() == 1
    && queryPureLiteralMap() == [8, 9] && queryPureLiteralFilter() == [2, 2] && queryPureLiteralReduce() == 4
    && queryPureGenericContains(values) && queryPureGenericAll(values) && queryPureGenericFirst(values) == 0
    && queryPureGenericMap(values, 7).count == 2 && queryPureGenericIdentityMap(values).count == 2
    && queryPureGenericFilter(values).count == 2
    && queryPureGenericReduce(values, 7) == 7 && queryPureCaptureSnapshot() == [8, 9]
    && queryPureGenericCapturedIndex(values, [7]) == [7, 7] && queryPureGenericReduceStates(1, 2) == 1
}
