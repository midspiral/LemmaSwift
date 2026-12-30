import Foundation

// Independent Swift-vs-Dafny Differential Conformance Oracle (EN-17)
//
// Every function in this file is BOTH:
//   1. Verified formally by `lemmaswift check` (Dafny 4.11 + Z3, swiftChecked + asciiNoCR), AND
//   2. Compiled directly by Apple `swiftc` and executed natively via `runConformanceOracle()`.
//
// Each concrete witness function has `//@ ensures \result == <expected>` checked by Dafny AND
// `precondition(witness() == <expected>)` checked at native Swift runtime. Any divergence
// between the Dafny model and Apple Swift execution causes one of the two oracles to fail.

// MARK: - 1. Checked Int Arithmetic & Truncating Division / Remainder

//@ verify
//@ pure
//@ requires a > -9223372036854775808 && b != 0
//@ ensures \result == a / b
func divInt(_ a: Int, _ b: Int) -> Int { a / b }

//@ verify
//@ pure
//@ requires a > -9223372036854775808 && b != 0
//@ ensures \result == a % b
func remInt(_ a: Int, _ b: Int) -> Int { a % b }

//@ verify
//@ ensures \result == true
func witnessTruncatingDivRem() -> Bool {
  return divInt(-7, 2) == -3
    && divInt(7, -2) == -3
    && divInt(-7, -2) == 3
    && remInt(-7, 2) == -1
    && remInt(7, -2) == 1
    && remInt(-7, -2) == -1
    && (-6).isMultiple(of: 3)
    && !(-7).isMultiple(of: 3)
    && 0.isMultiple(of: 0)
    && !5.isMultiple(of: 0)
}

//@ verify
//@ ensures \result == true
func witnessIntBoundaries() -> Bool {
  let lo = Int.min
  let hi = Int.max
  let loPlusOne = lo + 1
  return loPlusOne == -9223372036854775807
    && -loPlusOne == hi
    && hi - hi == 0
}

// MARK: - 2. Fixed-Width Integers, Conversions, Overflow Ops, Bitwise & Endianness

//@ verify
//@ ensures \result == true
func witnessFixedWidthConversionsAndOverflow() -> Bool {
  let u64FromNeg = UInt64(bitPattern: Int64(-1))
  let i64FromMax = Int64(bitPattern: UInt64.max)
  let i32MinAsU32 = UInt32(bitPattern: Int32.min)
  let truncNeg = UInt8(truncatingIfNeeded: Int(-1))
  let truncWide = UInt8(truncatingIfNeeded: UInt16(0x1234))
  let exactOk = UInt8(exactly: 255)
  let exactNil = UInt8(exactly: 256)
  let addOv = UInt8(250).addingReportingOverflow(10)
  let subOv = UInt8(3).subtractingReportingOverflow(5)
  return u64FromNeg == UInt64.max
    && i64FromMax == -1
    && i32MinAsU32 == 0x8000_0000
    && truncNeg == 255
    && truncWide == 0x34
    && exactOk == 255
    && exactNil == nil
    && addOv.partialValue == 4 && addOv.overflow == true
    && subOv.partialValue == 254 && subOv.overflow == true
}

//@ verify
//@ ensures \result == true
func witnessBitwiseAndEndianness() -> Bool {
  let be16 = UInt16(0x1234).bigEndian
  let be32 = UInt32(0x01020304).bigEndian
  let negAndPos = (-5) & 7
  let posAndNeg = 15 & (-4)
  let u8Ops = ((UInt8(0xAA) & UInt8(0x0F)) | UInt8(0x30)) ^ UInt8(0x05)
  let shl8 = UInt8(0x03) << 4
  let shr8 = UInt8(0xF0) >> 4
  return be16 == 0x3412
    && be32 == 0x04030201
    && negAndPos == 3
    && posAndNeg == 12
    && u8Ops == 0x3F
    && shl8 == 0x30
    && shr8 == 0x0F
}

// MARK: - 3. Foundation.Data Slices, startIndex Preservation (SI-25), & Key Normalization (SI-02)

//@ verify
//@ ensures \result == true
func witnessDataSliceSemantics() -> Bool {
  let base = Data([10, 20, 30, 40, 50])
  var slice = base[2..<5]
  let okInit = slice.startIndex == 2 && slice.endIndex == 5 && slice.count == 3
    && slice[2] == 30 && slice[4] == 50

  // SI-25: Data.insert preserves non-zero startIndex and shifts suffix bytes
  slice.insert(99, at: 3)
  let okInsert = slice.startIndex == 2 && slice.endIndex == 6 && slice.count == 4
    && slice[2] == 30 && slice[3] == 99 && slice[4] == 40 && slice[5] == 50

  // Data.append preserves startIndex
  slice.append(77)
  let okAppend = slice.startIndex == 2 && slice.endIndex == 7 && slice.count == 5
    && slice[6] == 77

  // Data.dropFirst and removeFirst advance startIndex
  let dropped = slice.dropFirst(1)
  let okDrop = dropped.startIndex == 3 && dropped.count == 4 && dropped[3] == 99

  let pref = slice.prefix(2)
  let okPrefix = pref.startIndex == 2 && pref.count == 2 && pref[2] == 30 && pref[3] == 99

  var popped = slice
  let firstByte = popped.removeFirst()
  let okRemove = firstByte == 30 && popped.startIndex == 3 && popped.count == 4 && popped[3] == 99

  // Equality and Set/Dictionary keys compare bytes regardless of startIndex (SI-02)
  let fresh = Data([30, 99, 40, 50, 77])
  let okEq = (slice == fresh) && slice.starts(with: Data([30, 99]))
  let dataSet: Set<Data> = [slice]
  let dataMap: [Data: Int] = [slice: 42]
  let okCollections = dataSet.contains(fresh) && dataMap[fresh] == 42

  return okInit && okInsert && okAppend && okDrop && okPrefix && okRemove && okEq && okCollections
}

// MARK: - 4. Strings (asciiNoCR) & Radix Parsing

//@ verify
//@ ensures \result == true
func witnessAsciiStringAndParsing() -> Bool {
  let s = "Hello"
  let cat = s + "!"
  let okOps = s.count == 5
    && cat == "Hello!"
    && cat.hasPrefix("Hel")
    && cat.hasSuffix("lo!")
    && s.uppercased() == "HELLO"
    && s.lowercased() == "hello"
    && s.dropFirst(2) == "llo"
    && s.dropLast(2) == "Hel"
    && s.prefix(3) == "Hel"
    && ("ab" < "ac")
    && !("ac" < "ab")
  //@ assert UInt8("-0") == 0
  //@ assert UInt8("-0", radix: 16) == 0
  //@ assert UInt8("-1") == nil
  let okParse = Int("-0") == 0
    && Int("+42") == 42
    && UInt8("-0") == 0
    && UInt8("-0", radix: 16) == 0
    && UInt8("-1") == nil
    && UInt8("99") == 99
    && Int("-1f", radix: 16) == -31
    && Int("zz", radix: 16) == nil
  return okOps && okParse
}

// MARK: - 5. Optionals, Lazy Short-Circuit, Throws, Mutating, & Init Default Order (SI-27)

enum ConformanceError: Error, Equatable {
  case boom(Int)
}

struct Accumulator: Equatable {
  var total: Int

  //@ verify
  //@ requires delta >= -1000 && delta <= 1000
  //@ requires self.total >= -1000 && self.total <= 1000
  //@ ensures self.total == \old(self.total) + delta
  //@ ensures fail ==> \result == .failure(.boom(\old(self.total) + delta))
  //@ ensures !fail ==> \result == .success(\old(self.total) + delta)
  mutating func addAndMaybeFail(_ delta: Int, fail: Bool) throws(ConformanceError) -> Int {
    self.total += delta
    if fail {
      throw .boom(self.total)
    }
    return self.total
  }
}

struct InitDefaultOrderBox: Equatable {
  var a: Int = 10
  var b: Int = 20

  //@ verify
  //@ ensures \result.a == (overrideA ? 99 : 10)
  //@ ensures \result.b == 20
  init(overrideA: Bool) {
    if overrideA {
      self.a = 99
    }
  }
}

//@ verify
//@ ensures !shouldThrow ==> \result == .success(nil)
//@ ensures shouldThrow ==> \result == .failure(.boom(1))
func maybeOptionalThrow(_ shouldThrow: Bool) throws(ConformanceError) -> Int? {
  if shouldThrow {
    throw .boom(1)
  }
  return nil
}

//@ verify
//@ requires zero == 0
//@ ensures \result == true
func witnessControlFlowAndEffects(_ zero: Int) -> Bool {
  // Nested optional distinction & lazy ?? RHS (must not divide by 0)
  let innerNil: Int?? = .some(nil)
  let outerNil: Int?? = nil
  let optVal: Int? = 7
  let lazyCoalesce = optVal ?? (1 / zero)
  let okOpt = (innerNil != outerNil) && lazyCoalesce == 7

  // mutating throws preserves self mutation on BOTH Ok and Err paths
  var acc = Accumulator(total: 5)
  var caughtCode = 0
  do {
    let r = try acc.addAndMaybeFail(4, fail: true)
    caughtCode = r
  } catch let e {
    switch e {
    case .boom(let code): caughtCode = code
    }
  }
  let okMutThrow = acc.total == 9 && caughtCode == 9

  // SE-0230 try? flattening
  let flatTry: Int? = try? maybeOptionalThrow(false)
  let flatErr: Int? = try? maybeOptionalThrow(true)
  let okTryOpt = flatTry == nil && flatErr == nil

  // Init default order (SI-27)
  let box1 = InitDefaultOrderBox(overrideA: false)
  let box2 = InitDefaultOrderBox(overrideA: true)
  let okInit = box1.a == 10 && box1.b == 20 && box2.a == 99 && box2.b == 20

  // Lazy assert message with eager line: argument (SI-24)
  assert(true, "never evaluated", line: UInt(1) + UInt(2))

  return okOpt && okMutThrow && okTryOpt && okInit
}

// MARK: - 6. Representation Identity & Operand Evaluation Order

//@ verify
//@ requires zero == 0
//@ ensures \result == true
func witnessShortCircuitAndNegativeCapacity(_ zero: Int) -> Bool {
  // Short-circuit &&, ||, ternary, and optional chaining do not evaluate guarded trapping RHS
  let optArr: [Int]? = nil
  let okShortCircuit = !((zero != 0) && ((1 / zero) > 0))
    && ((zero == 0) || ((1 / zero) > 0))
    && ((zero == 0) ? 42 : (1 / zero)) == 42
    && optArr?[1 / zero] == nil
    && optArr?.count == nil

  // Negative capacity on Data(capacity:) and Array.reserveCapacity(_:) does NOT trap in Swift
  let negCapData = Data(capacity: -1)
  var capArr: [Int] = []
  capArr.reserveCapacity(-1)
  let okNegCap = negCapData.isEmpty && negCapData.startIndex == 0 && capArr.isEmpty

  return okShortCircuit && okNegCap
}

//@ verify
//@ ensures \result == true
func witnessDataSliceRepresentation() -> Bool {
  // Sliced Data: empty slice, concatenation, draining, copying, closed range, lastIndex
  let base = Data([10, 20, 30, 40, 50])
  let s = base[1..<3] // [20, 30], startIndex=1, endIndex=3
  let dfPast = s.dropFirst(10)
  let prefPast = s.prefix(10)
  let plusData = s + Data([99])
  let zeroPlusSlice = Data() + s
  let copied = Data(s)
  var emptySlice = base[2..<2]
  emptySlice.append(88)
  var drained = base[2..<3]
  let drainedByte = drained.removeFirst()
  drained.append(77)
  let closedSlice = base[1...3]
  let foundIdx = base[1..<4].lastIndex(where: { $0 == 30 })
  return dfPast.startIndex == 3 && dfPast.isEmpty
    && prefPast.startIndex == 1 && prefPast.count == 2
    && plusData.startIndex == 1 && plusData.count == 3 && plusData[3] == 99
    && zeroPlusSlice.startIndex == 0 && zeroPlusSlice.count == 2 && zeroPlusSlice[0] == 20
    && copied.startIndex == 0 && copied.count == 2 && copied[0] == 20
    && emptySlice.startIndex == 2 && emptySlice.count == 1 && emptySlice[2] == 88
    && drainedByte == 30 && drained.startIndex == 3 && drained.count == 1 && drained[3] == 77
    && closedSlice.startIndex == 1 && closedSlice.endIndex == 4 && closedSlice.count == 3
    && foundIdx == 2
}

//@ verify
//@ ensures \result == true
func witnessDataCollectionKeys() -> Bool {
  // Set<Data> & Dictionary<Data, Int> with equal-bytes / different-startIndex keys
  let keyBase = Data([0, 7, 7, 9])
  let k1 = keyBase[1..<2] // [7], startIndex=1
  let k2 = keyBase[2..<3] // [7], startIndex=2
  let kFresh = Data([7])
  //@ assert k1 == k2 && k1 == kFresh
  var dSet: Set<Data> = [k1]
  let insExisting = dSet.insert(k2)
  let remExisting = dSet.remove(k2)
  let insNew = dSet.insert(kFresh)
  var dMap: [Data: Int] = [:]
  dMap[k1] = 10
  let prevMap = dMap.updateValue(20, forKey: k2)
  let remMap = dMap.removeValue(forKey: kFresh)
  dMap[k1] = 99
  dMap[kFresh] = nil
  return !insExisting.inserted
    && insExisting.memberAfterInsert == k2
    && insExisting.memberAfterInsert[insExisting.memberAfterInsert.startIndex] == 7
    && remExisting != nil
    && remExisting! == k2
    && insNew.inserted && insNew.memberAfterInsert.startIndex == 0
    && prevMap == 10 && remMap == 20 && dMap.isEmpty
}

//@ verify
//@ ensures \result == true
func witnessAsciiRadixAndSubstringIndices() -> Bool {
  // Extra ASCII radix parsing & Substring index checks
  let full = "xxabc"
  let i2 = full.index(full.startIndex, offsetBy: 2)
  let sub: Substring = full[i2...]
  let subNext = sub.index(sub.startIndex, offsetBy: 1)
  return UInt8("+0") == 0
    && UInt8("+5") == 5
    && UInt8("-00") == 0
    && Int("z", radix: 36) == 35
    && Int("Z", radix: 36) == 35
    && Int("1_0") == nil
    && Int(" 5") == nil
    && sub[sub.startIndex] == "a"
    && sub[subNext] == "b"
}

// MARK: - 7. Collections & Pure Inline Closures

//@ verify
//@ ensures \result == true
func witnessCollectionsAndClosures() -> Bool {
  let nums = [1, 3]
  let mapped = nums.map { $0 * 2 }
  //@ assert mapped == [2, 6]
  let filtered = nums.filter { $0 > 2 }
  //@ assert filtered.contains(3) && !filtered.contains(1)
  let singleFiltered = [3].filter { $0 > 2 }
  //@ assert singleFiltered == [3]
  let compact = nums.compactMap { $0 > 2 ? $0 : nil }
  //@ assert compact == [3]
  let compactScaled = nums.compactMap { $0 > 2 ? $0 * 10 : nil }
  //@ assert compactScaled == [30]
  let zipped = zip([10, 20, 30], [1, 2]).map { $0 + $1 }
  //@ assert zipped == [11, 22]
  let m1: [Int: Int] = [1: 10, 2: 20]
  let m2: [Int: Int] = [2: 5, 3: 30]
  let merged = m1.merging(m2) { old, new in old + new }
  return mapped == [2, 6]
    && filtered.contains(3) && !filtered.contains(1)
    && singleFiltered == [3]
    && compact == [3]
    && compactScaled == [30]
    && zipped == [11, 22]
    && nums.allSatisfy { $0 > 0 }
    && nums.contains(where: { $0 == 3 })
    && nums.first(where: { $0 > 2 }) == 3
    && nums.firstIndex(where: { $0 > 2 }) == 1
    && nums.lastIndex(where: { $0 > 2 }) == 1
    && merged[1] == 10 && merged[2] == 25 && merged[3] == 30
}

// Native Swift execution entry point (invoked when compiled directly with -DRUN_CONFORMANCE_MAIN)
#if RUN_CONFORMANCE_MAIN
@main struct ConformanceOracleMain {
  static func main() {
    precondition(witnessTruncatingDivRem(), "witnessTruncatingDivRem failed at Swift runtime")
    precondition(witnessIntBoundaries(), "witnessIntBoundaries failed at Swift runtime")
    precondition(witnessFixedWidthConversionsAndOverflow(), "witnessFixedWidthConversionsAndOverflow failed at Swift runtime")
    precondition(witnessBitwiseAndEndianness(), "witnessBitwiseAndEndianness failed at Swift runtime")
    precondition(witnessDataSliceSemantics(), "witnessDataSliceSemantics failed at Swift runtime")
    precondition(witnessAsciiStringAndParsing(), "witnessAsciiStringAndParsing failed at Swift runtime")
    precondition(witnessControlFlowAndEffects(0), "witnessControlFlowAndEffects failed at Swift runtime")
    precondition(witnessShortCircuitAndNegativeCapacity(0), "witnessShortCircuitAndNegativeCapacity failed at Swift runtime")
    precondition(witnessDataSliceRepresentation(), "witnessDataSliceRepresentation failed at Swift runtime")
    precondition(witnessDataCollectionKeys(), "witnessDataCollectionKeys failed at Swift runtime")
    precondition(witnessAsciiRadixAndSubstringIndices(), "witnessAsciiRadixAndSubstringIndices failed at Swift runtime")
    precondition(witnessCollectionsAndClosures(), "witnessCollectionsAndClosures failed at Swift runtime")
    print("SWIFT_RUNTIME_VALUE_CONFORMANCE_PASS (12/12 suites)")
  }
}
#endif
