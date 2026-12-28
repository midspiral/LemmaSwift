// Exhaustive semantic contracts for every modeled BuiltinOp (EN-18).
//
// Adding a new BuiltinOp case in Core/ir.swift is a compile error until its
// arity, evaluation policy, Data startIndex contract, collection-closure
// totality, text-profile admissibility, on-demand support features, and
// executable preconditions are declared here.

let swiftIntMinimum = "-9223372036854775808"
let swiftIntMaximum = "9223372036854775807"

enum BuiltinEvaluationPolicy: Equatable {
  /// Evaluate every operand left-to-right before applying the builtin.
  case eagerAll
  /// Nondeterministic runtime choice (`:|` in Dafny), disallowed in specs/closures.
  case nondeterministic
  /// Pure specification-only form (cannot appear in executable lowering).
  case specificationOnly
}

enum DataIndexContract: Equatable {
  case notApplicable
  /// Produces a zero-origin `SwiftData(..., 0)` (construction).
  case constructsZeroOrigin
  /// Preserves the receiver's `startIndex` (in-place growth, prefix, sliceTo).
  case preservesReceiverStartIndex
  /// Shifts or re-bases the receiver's `startIndex` (slice, sliceFrom, dropFirst, removeFirst).
  case shiftsReceiverStartIndex
  /// Reads or shifts an index relative to the receiver's `startIndex`.
  case readsRelativeToStartIndex
  /// Inspects only `.bytes` (ignores `startIndex`, e.g. `==`, `starts(with:)`, `count`).
  case readsBytesOnly
  /// Normalizes `Data` keys/elements to `startIndex == 0` when stored in `Set`/`Dictionary`.
  case normalizesDataKey
}

enum BuiltinClosureSafety: Equatable {
  case total
  case requiresConstantRadix
  case requiresOrderedConstantRange
  case forbidden(String)
}

enum BuiltinTextProfileRequirement: Equatable {
  case none
  /// Supported by both `opaque` (NFC canonical Unicode) and `asciiNoCR`.
  case opaqueAndAscii
  /// Supported only by `asciiNoCR` (character/length/index/parsing operations).
  case asciiNoCROnly
}

enum BuiltinSupportFeature: Hashable {
  case characters
  case textIndex
  case asciiUppercased
  case asciiLowercased
  case dropLast
  case asciiLexLess
  case reverseSeq
  case seqToSet
  case parseAsciiInt
  case parseAsciiRadix
  case byteSwapForResultType
  case mapUnionWhenLarge
}

struct BuiltinDescriptor {
  let arity: Int?
  let evaluation: BuiltinEvaluationPolicy
  let dataIndex: DataIndexContract
  let closureSafety: BuiltinClosureSafety
  let textProfile: BuiltinTextProfileRequirement
  let support: Set<BuiltinSupportFeature>

  init(
    arity: Int?,
    evaluation: BuiltinEvaluationPolicy = .eagerAll,
    dataIndex: DataIndexContract = .notApplicable,
    closureSafety: BuiltinClosureSafety = .total,
    textProfile: BuiltinTextProfileRequirement = .none,
    support: Set<BuiltinSupportFeature> = []
  ) {
    self.arity = arity
    self.evaluation = evaluation
    self.dataIndex = dataIndex
    self.closureSafety = closureSafety
    self.textProfile = textProfile
    self.support = support
  }
}

extension BuiltinOp {
  var descriptor: BuiltinDescriptor {
    func trappingInClosure() -> BuiltinClosureSafety {
      .forbidden("Potentially trapping operation '\(rawValue)' is not supported inside collection closures")
    }

    switch self {
    // Core / control / meta
    case .voidUnit:
      return BuiltinDescriptor(arity: 0)
    case .specOld:
      return BuiltinDescriptor(arity: 1, evaluation: .specificationOnly)
    case .errorErase:
      return BuiltinDescriptor(arity: 1)
    case .tupleMake:
      return BuiltinDescriptor(arity: nil)

    // Optional
    case .optionalNone:
      return BuiltinDescriptor(arity: 0)
    case .optionalSome, .optionalIsSome:
      return BuiltinDescriptor(arity: 1)
    case .optionalValue:
      return BuiltinDescriptor(arity: 1, closureSafety: .forbidden("Force unwrap is not supported inside collection closures"))

    // Result
    case .resultSuccess, .resultFailure:
      return BuiltinDescriptor(arity: 1)

    // Integers & fixed-width integers
    case .uint8Convert, .intConvert, .fixedConvert, .fixedBitPattern, .fixedTruncatingIfNeeded, .fixedExactly:
      return BuiltinDescriptor(arity: 1)
    case .intBigEndian:
      return BuiltinDescriptor(arity: 1, support: [.byteSwapForResultType])
    case .intIsMultiple, .fixedAddOverflow, .fixedSubOverflow, .fixedAdvanced:
      return BuiltinDescriptor(arity: 2)
    case .intRandomInRange, .intRandomInClosedRange:
      return BuiltinDescriptor(arity: 1, evaluation: .nondeterministic, closureSafety: trappingInClosure())

    // Ranges
    case .rangeMake, .closedRangeMake:
      return BuiltinDescriptor(arity: 2, closureSafety: .requiresOrderedConstantRange)
    case .rangeLowerBound, .rangeUpperBound, .rangeIsEmpty:
      return BuiltinDescriptor(arity: 1)
    case .rangeContains, .closedRangeContains:
      return BuiltinDescriptor(arity: 2)

    // Foundation.Data
    case .dataEmpty:
      return BuiltinDescriptor(arity: 0, dataIndex: .constructsZeroOrigin)
    case .dataZeroFilled:
      return BuiltinDescriptor(arity: 1, dataIndex: .constructsZeroOrigin, closureSafety: trappingInClosure())
    case .dataFromBytes:
      return BuiltinDescriptor(arity: 1, dataIndex: .constructsZeroOrigin)
    case .dataBytes, .dataCount, .dataIsEmpty:
      return BuiltinDescriptor(arity: 1, dataIndex: .readsBytesOnly)
    case .dataFirstByte:
      return BuiltinDescriptor(arity: 1, dataIndex: .readsBytesOnly, closureSafety: trappingInClosure())
    case .dataStartsWith, .dataEqual:
      return BuiltinDescriptor(arity: 2, dataIndex: .readsBytesOnly)
    case .dataStartIndex, .dataEndIndex:
      return BuiltinDescriptor(arity: 1, dataIndex: .readsRelativeToStartIndex)
    case .dataShiftOptionalIndex:
      return BuiltinDescriptor(arity: 2, dataIndex: .readsRelativeToStartIndex)
    case .dataUnknownStartIndex:
      return BuiltinDescriptor(arity: 1, evaluation: .nondeterministic, dataIndex: .readsBytesOnly,
        closureSafety: .forbidden("Nondeterministic Data startIndex abstraction is not supported inside collection closures"))
    case .dataIndex:
      return BuiltinDescriptor(arity: 2, dataIndex: .readsRelativeToStartIndex, closureSafety: trappingInClosure())
    case .dataSlice:
      return BuiltinDescriptor(arity: 3, dataIndex: .shiftsReceiverStartIndex, closureSafety: trappingInClosure())
    case .dataSliceFrom:
      return BuiltinDescriptor(arity: 2, dataIndex: .shiftsReceiverStartIndex, closureSafety: trappingInClosure())
    case .dataSliceTo:
      return BuiltinDescriptor(arity: 2, dataIndex: .preservesReceiverStartIndex, closureSafety: trappingInClosure())
    case .dataConcat, .dataConcatSeq, .dataAppendByte, .dataAppendData, .dataPrefix:
      return BuiltinDescriptor(arity: 2, dataIndex: .preservesReceiverStartIndex)
    case .dataInsertByte:
      return BuiltinDescriptor(arity: 3, dataIndex: .preservesReceiverStartIndex, closureSafety: trappingInClosure())
    case .dataRemoveFirst:
      return BuiltinDescriptor(arity: 1, dataIndex: .shiftsReceiverStartIndex, closureSafety: trappingInClosure())
    case .dataRemoveFirstN:
      return BuiltinDescriptor(arity: 2, dataIndex: .shiftsReceiverStartIndex, closureSafety: trappingInClosure())
    case .dataDropFirst:
      return BuiltinDescriptor(arity: 2, dataIndex: .shiftsReceiverStartIndex)

    // Collections, Arrays & Sequences
    case .collectionIsEmpty, .collectionCount, .arrayFromSlice, .arrayFirst, .arrayLast, .arrayStartIndex:
      return BuiltinDescriptor(arity: 1)
    case .seqReversed:
      return BuiltinDescriptor(arity: 1, support: [.reverseSeq])
    case .arrayConcat, .arrayContains, .arrayDropFirst, .arrayPrefix, .arraySuffix:
      return BuiltinDescriptor(arity: 2)
    case .arrayRepeating, .arrayRemoveAt:
      return BuiltinDescriptor(arity: 2, closureSafety: trappingInClosure())
    case .arrayInsertAt:
      return BuiltinDescriptor(arity: 3, closureSafety: trappingInClosure())
    case .seqPerm:
      return BuiltinDescriptor(arity: 2, evaluation: .specificationOnly)

    // Sets
    case .setLiteral:
      return BuiltinDescriptor(arity: nil, dataIndex: .normalizesDataKey)
    case .setFromSeq:
      return BuiltinDescriptor(arity: 1, dataIndex: .normalizesDataKey, support: [.seqToSet])
    case .setContains:
      return BuiltinDescriptor(arity: 2, dataIndex: .normalizesDataKey)
    case .setUnion, .setIntersection, .setSubtracting,
         .setIsSubset, .setIsSuperset, .setIsStrictSubset, .setIsStrictSuperset, .setIsDisjoint:
      return BuiltinDescriptor(arity: 2)

    // Dictionaries
    case .dictionaryDistinctLiteral:
      return BuiltinDescriptor(arity: nil, dataIndex: .normalizesDataKey, support: [.mapUnionWhenLarge])
    case .dictionaryLiteral:
      return BuiltinDescriptor(arity: nil, dataIndex: .normalizesDataKey)
    case .dictionaryKeys:
      return BuiltinDescriptor(arity: 1)
    case .dictionaryLookup, .dictionaryRemoveKey, .dictionaryContains:
      return BuiltinDescriptor(arity: 2, dataIndex: .normalizesDataKey)
    case .dictionaryUpdateKey:
      return BuiltinDescriptor(arity: 3, dataIndex: .normalizesDataKey)

    // Characters & Text
    case .charLiteral:
      return BuiltinDescriptor(arity: 1, support: [.characters])
    case .textIsEmpty:
      return BuiltinDescriptor(arity: 1, textProfile: .opaqueAndAscii)
    case .textEqual, .textSequenceContains:
      return BuiltinDescriptor(arity: 2, textProfile: .opaqueAndAscii)
    case .textCount:
      return BuiltinDescriptor(arity: 1, textProfile: .asciiNoCROnly)
    case .textChars, .textFromChar, .textFirst:
      return BuiltinDescriptor(arity: 1, textProfile: .asciiNoCROnly, support: [.characters])
    case .textUppercased:
      return BuiltinDescriptor(arity: 1, textProfile: .asciiNoCROnly, support: [.asciiUppercased])
    case .textLowercased:
      return BuiltinDescriptor(arity: 1, textProfile: .asciiNoCROnly, support: [.asciiLowercased])
    case .textStartIndex, .textEndIndex:
      return BuiltinDescriptor(arity: 1, textProfile: .asciiNoCROnly, support: [.textIndex])
    case .textConcat, .textDropFirst, .textPrefix, .textHasPrefix, .textHasSuffix:
      return BuiltinDescriptor(arity: 2, textProfile: .asciiNoCROnly)
    case .textDropLast:
      return BuiltinDescriptor(arity: 2, textProfile: .asciiNoCROnly, support: [.dropLast])
    case .textAppendChar:
      return BuiltinDescriptor(arity: 2, textProfile: .asciiNoCROnly, support: [.characters])
    case .textLess, .textGreater, .textLessOrEqual, .textGreaterOrEqual:
      return BuiltinDescriptor(arity: 2, textProfile: .asciiNoCROnly, support: [.asciiLexLess])
    case .textSlicePrefix, .textSliceSuffix:
      return BuiltinDescriptor(arity: 2, closureSafety: trappingInClosure(), textProfile: .asciiNoCROnly, support: [.textIndex])
    case .textCharAtIndex:
      return BuiltinDescriptor(arity: 2, closureSafety: trappingInClosure(), textProfile: .asciiNoCROnly, support: [.characters, .textIndex])
    case .textIndexOffset, .textSliceRange:
      return BuiltinDescriptor(arity: 3, closureSafety: trappingInClosure(), textProfile: .asciiNoCROnly, support: [.textIndex])
    case .textParseInt:
      return BuiltinDescriptor(arity: 1, textProfile: .asciiNoCROnly, support: [.parseAsciiInt])
    case .textParseIntRadix:
      return BuiltinDescriptor(arity: 2, closureSafety: .requiresConstantRadix, textProfile: .asciiNoCROnly, support: [.parseAsciiRadix])
    }
  }

  /// Exhaustive executable safety assertions emitted by `DafnyLowering` before
  /// applying this builtin in method bodies and quantified closure safety blocks.
  func executablePreconditions(arguments a: [String], type: VerificationType, checked: Bool,
    textOrigin: String = "0") -> [String] {
    switch self {
    // Text length & index preconditions
    case .textAppendChar where a.count == 2:
      return ["assert |\(a[0])| < \(swiftIntMaximum);"]
    case .textConcat where a.count == 2:
      return ["assert |\(a[0])| + |\(a[1])| <= \(swiftIntMaximum);"]
    case .textParseIntRadix where a.count == 2:
      return ["assert 2 <= \(a[1]) <= 36;"]
    case .textIndexOffset where a.count == 3:
      return [
        "assert (\(a[1])).source == \(a[0]) && (\(a[1])).origin == \(textOrigin);",
        "assert 0 <= (\(a[1])).offset + \(a[2]) <= |\(a[0])|;",
      ]
    case .textSlicePrefix, .textSliceSuffix:
      guard a.count == 2 else { return [] }
      return [
        "assert (\(a[1])).source == \(a[0]) && (\(a[1])).origin == \(textOrigin);",
        "assert 0 <= (\(a[1])).offset <= |\(a[0])|;",
      ]
    case .textSliceRange where a.count == 3:
      return [
        "assert (\(a[1])).source == \(a[0]) && (\(a[1])).origin == \(textOrigin) && (\(a[2])).source == \(a[0]) && (\(a[2])).origin == \(textOrigin);",
        "assert 0 <= (\(a[1])).offset <= (\(a[2])).offset <= |\(a[0])|;",
      ]
    case .textCharAtIndex where a.count == 2:
      return [
        "assert (\(a[1])).source == \(a[0]) && (\(a[1])).origin == \(textOrigin);",
        "assert 0 <= (\(a[1])).offset < |\(a[0])|;",
      ]

    // Array / Set / Dictionary / Range preconditions
    case .arrayConcat where checked && a.count == 2:
      return ["assert |\(a[0])| + |\(a[1])| <= \(swiftIntMaximum);"]
    case .arrayRepeating where a.count == 2:
      return checked
        ? ["assert \(a[1]) >= 0;", "assert \(a[1]) <= \(swiftIntMaximum);"]
        : ["assert \(a[1]) >= 0;"]
    case .arrayInsertAt where a.count == 3:
      return checked
        ? ["assert 0 <= \(a[2]) <= |\(a[0])|;", "assert |\(a[0])| < \(swiftIntMaximum);"]
        : ["assert 0 <= \(a[2]) <= |\(a[0])|;"]
    case .arrayRemoveAt where a.count == 2:
      return ["assert 0 <= \(a[1]) < |\(a[0])|;"]
    case .setUnion where checked && a.count == 2:
      return ["assert |\(a[0]) + \(a[1])| <= \(swiftIntMaximum);"]
    case .dictionaryUpdateKey where checked && a.count == 3:
      return ["assert |\(a[0])[\(a[1]) := \(a[2])]| <= \(swiftIntMaximum);"]
    case .arrayDropFirst, .arrayPrefix, .arraySuffix, .textDropFirst, .textDropLast, .textPrefix, .dataPrefix, .dataDropFirst:
      return a.count == 2 ? ["assert \(a[1]) >= 0;"] : []
    case .rangeMake, .closedRangeMake:
      return a.count == 2 ? ["assert \(a[0]) <= \(a[1]);"] : []

    // Integer conversion & stride preconditions
    case .fixedConvert where a.count == 1:
      if let bounds = type.fixedBounds {
        return ["assert \(bounds.min) <= \(a[0]) <= \(bounds.max);"]
      } else if type == .int && checked {
        return ["assert \(swiftIntMinimum) <= \(a[0]) <= \(swiftIntMaximum);"]
      }
      return []
    case .fixedAdvanced where a.count == 2:
      if let bounds = type.fixedBounds {
        return ["assert \(bounds.min) <= (\(a[0]) as int) + (\(a[1]) as int) <= \(bounds.max);"]
      } else if type == .int && checked {
        return ["assert \(swiftIntMinimum) <= (\(a[0]) as int) + (\(a[1]) as int) <= \(swiftIntMaximum);"]
      }
      return []

    // Foundation.Data preconditions
    case .dataZeroFilled where a.count == 1:
      return checked
        ? ["assert \(a[0]) >= 0;", "assert \(a[0]) <= \(swiftIntMaximum);"]
        : ["assert \(a[0]) >= 0;"]
    case .dataIndex where a.count == 2:
      return ["assert (\(a[0])).startIndex <= \(a[1]) < (\(a[0])).startIndex + |(\(a[0])).bytes|;"]
    case .dataSlice where a.count == 3:
      return ["assert (\(a[0])).startIndex <= \(a[1]) && \(a[1]) <= \(a[2]) && \(a[2]) <= (\(a[0])).startIndex + |(\(a[0])).bytes|;"]
    case .dataSliceTo, .dataSliceFrom:
      guard a.count == 2 else { return [] }
      return ["assert (\(a[0])).startIndex <= \(a[1]) && \(a[1]) <= (\(a[0])).startIndex + |(\(a[0])).bytes|;"]
    case .dataConcat, .dataAppendData:
      guard checked && a.count == 2 else { return [] }
      return [
        "assert |(\(a[0])).bytes| + |(\(a[1])).bytes| <= \(swiftIntMaximum);",
        "assert (\(a[0])).startIndex + |(\(a[0])).bytes| + |(\(a[1])).bytes| <= \(swiftIntMaximum);",
      ]
    case .dataConcatSeq where checked && a.count == 2:
      return [
        "assert |(\(a[0])).bytes| + |\(a[1])| <= \(swiftIntMaximum);",
        "assert (\(a[0])).startIndex + |(\(a[0])).bytes| + |\(a[1])| <= \(swiftIntMaximum);",
      ]
    case .dataAppendByte where checked && a.count == 2:
      return [
        "assert |(\(a[0])).bytes| < \(swiftIntMaximum);",
        "assert (\(a[0])).startIndex + |(\(a[0])).bytes| + 1 <= \(swiftIntMaximum);",
      ]
    case .dataInsertByte where a.count == 3:
      var out = ["assert (\(a[0])).startIndex <= \(a[2]) <= (\(a[0])).startIndex + |(\(a[0])).bytes|;"]
      if checked {
        out.append("assert |(\(a[0])).bytes| < \(swiftIntMaximum);")
        out.append("assert (\(a[0])).startIndex + |(\(a[0])).bytes| + 1 <= \(swiftIntMaximum);")
      }
      return out
    case .dataRemoveFirst, .dataFirstByte:
      return a.count == 1 ? ["assert |(\(a[0])).bytes| > 0;"] : []
    case .dataRemoveFirstN where a.count == 2:
      return ["assert 0 <= \(a[1]) <= |(\(a[0])).bytes|;"]

    // Operations whose preconditions are enforced by Dafny helper/subset obligations
    // (`AsUInt8`, `AsInt64`, `MapAddUnique`, `.Some?`, nondeterministic `: |`) or are total.
    case .voidUnit, .specOld, .errorErase, .tupleMake,
         .optionalNone, .optionalSome, .optionalIsSome, .optionalValue,
         .resultSuccess, .resultFailure,
         .uint8Convert, .intConvert, .intIsMultiple, .intBigEndian,
         .intRandomInRange, .intRandomInClosedRange,
         .fixedBitPattern, .fixedTruncatingIfNeeded, .fixedExactly,
         .fixedAddOverflow, .fixedSubOverflow,
         .rangeLowerBound, .rangeUpperBound, .rangeContains, .closedRangeContains, .rangeIsEmpty,
         .dataEmpty, .dataFromBytes, .dataBytes, .dataCount, .dataIsEmpty,
         .dataStartIndex, .dataEndIndex, .dataStartsWith, .dataEqual, .dataShiftOptionalIndex, .dataUnknownStartIndex,
         .collectionIsEmpty, .collectionCount, .arrayFromSlice, .arrayFirst, .arrayLast, .arrayStartIndex,
         .arrayContains, .seqReversed, .seqPerm,
         .setLiteral, .setFromSeq, .setContains, .setIntersection, .setSubtracting,
         .setIsSubset, .setIsSuperset, .setIsStrictSubset, .setIsStrictSuperset, .setIsDisjoint,
         .dictionaryDistinctLiteral, .dictionaryLiteral, .dictionaryLookup,
         .dictionaryRemoveKey, .dictionaryKeys, .dictionaryContains,
         .charLiteral, .textCount, .textIsEmpty, .textFromChar, .textChars,
         .textUppercased, .textLowercased, .textFirst, .textStartIndex, .textEndIndex,
         .textEqual, .textLess, .textGreater, .textLessOrEqual, .textGreaterOrEqual,
         .textSequenceContains, .textHasPrefix, .textHasSuffix, .textParseInt,
         // Unmatched arity / `!checked` fall-throughs for cases guarded above:
         .textAppendChar, .textConcat, .textParseIntRadix, .textIndexOffset, .textSliceRange, .textCharAtIndex,
         .arrayConcat, .arrayRepeating, .arrayInsertAt, .arrayRemoveAt, .setUnion, .dictionaryUpdateKey,
         .fixedConvert, .fixedAdvanced,
         .dataZeroFilled, .dataIndex, .dataSlice, .dataConcatSeq, .dataAppendByte, .dataInsertByte, .dataRemoveFirstN:
      return []
    }
  }
}
