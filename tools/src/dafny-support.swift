import Foundation

private struct DafnySupportNeeds {
  var seqLastIndex = false
  var seqCompactMap = false
  var mapUnion = false
  var ranges = false
  var data = false
  var uuid = false
  var anyError = false
  var characters = false
  var textIndex = false
  var asciiUppercased = false
  var asciiLowercased = false
  var dropLast = false
  var byteSwapWidths: Set<Int> = []
  var asciiLexLess = false
  var reverseSeq = false
  var seqToSet = false
  var parseAsciiInt = false
  var parseAsciiRadix = false
  var fixedInts: Set<FixedIntKind> = []
  var bitwiseWidths: Set<Int> = []

  static func collect(options: DafnyOptions) -> DafnySupportNeeds {
    var needs = DafnySupportNeeds()
    for shape in options.datatypes {
      for ctor in shape.constructors {
        for field in ctor.fields { needs.visit(type: field.type) }
      }
    }
    for fn in options.functions {
      for param in fn.parameters { needs.visit(type: param.type) }
      needs.visit(type: fn.resultType)
      if let err = fn.errorType { needs.visit(type: err) }
      for (_, refined) in fn.refinements { needs.visit(type: refined) }
      for req in fn.requires { needs.visit(expr: req) }
      for ens in fn.ensures { needs.visit(expr: ens) }
      for dec in fn.decreases { needs.visit(expr: dec) }
      needs.visit(statements: fn.body)
    }
    return needs
  }

  private mutating func visit(type: VerificationType) {
    switch type {
    case .data: data = true
    case .uuid: uuid = true
    case .anyError: anyError = true
    case .range, .closedRange: ranges = true
    case .character: characters = true
    case .textIndex: textIndex = true
    case .fixedInt(let kind): fixedInts.insert(kind)
    default: break
    }
    for child in type.children { visit(type: child) }
  }

  private mutating func visit(statements: [VerificationStatement]) {
    for stmt in statements {
      switch stmt {
      case .declare(_, let t): visit(type: t)
      case .bind(_, let t, let e), .refinedBind(_, let t, let e), .ghostBind(_, let t, let e):
        visit(type: t); visit(expr: e)
      case .assign(_, let e), .ghostAssign(_, let e), .discard(let e),
           .asserted(let e), .assumed(let e), .runtimeAssert(let e), .thrown(let e),
           .remove(_, let e), .append(_, let e), .setInsert(_, let e), .setRemove(_, let e),
           .dictionaryRemove(_, let e):
        visit(expr: e)
      case .update(_, let i, let v), .insert(_, let i, let v), .dictionaryUpdate(_, let i, let v):
        visit(expr: i); visit(expr: v)
      case .returned(let e): if let e { visit(expr: e) }
      case .pathUpdate(_, let steps, let e):
        for step in steps {
          switch step {
          case .field(_, let t): visit(type: t)
          case .index(let idx, let t): visit(expr: idx); visit(type: t)
          }
        }
        visit(expr: e)
      case .mutatingCall(_, let steps, _, let args, let bind):
        for step in steps {
          switch step {
          case .field(_, let t): visit(type: t)
          case .index(let idx, let t): visit(expr: idx); visit(type: t)
          }
        }
        for arg in args { visit(expr: arg) }
        if let bind { visit(type: bind.type) }
      case .branch(let c, let y, let n):
        visit(expr: c); visit(statements: y); visit(statements: n)
      case .matched(let m):
        visit(expr: m.input)
        for arm in m.cases {
          for b in arm.bindings.compactMap({ $0 }) { visit(type: b.type) }
          visit(statements: arm.body)
        }
      case .optionalMatch(let m):
        visit(expr: m.input)
        if let b = m.binding { visit(type: b.type) }
        visit(statements: m.present); visit(statements: m.absent)
      case .loop(let c, let invs, let decs, let body):
        visit(expr: c)
        for inv in invs { visit(expr: inv) }
        for dec in decs { visit(expr: dec) }
        visit(statements: body)
      case .forRange(_, _, let lo, let hi, _, let invs, let body):
        visit(expr: lo); visit(expr: hi)
        for inv in invs { visit(expr: inv) }
        visit(statements: body)
      case .forSequence(_, _, let elemType, let seq, let invs, let body):
        visit(type: elemType); visit(expr: seq)
        for inv in invs { visit(expr: inv) }
        visit(statements: body)
      case .doCatch(let body, let err, let catchBody):
        visit(type: err.type); visit(statements: body); visit(statements: catchBody)
      case .labeledBlock(_, let body):
        visit(statements: body)
      case .breakLabel, .broken, .continued: break
      }
    }
  }

  private mutating func visit(expr: VerificationExpression) {
    visit(type: expr.type)
    switch expr {
    case .binary(let op, _, _, let type) where ["&", "|", "^", "<<", ">>"].contains(op):
      switch type {
      case .uint8: bitwiseWidths.insert(8)
      case .fixedInt(.uint16): bitwiseWidths.insert(16); fixedInts.insert(.uint16)
      case .fixedInt(.uint32): bitwiseWidths.insert(32); fixedInts.insert(.uint32)
      case .fixedInt(.uint64), .fixedInt(.uint): bitwiseWidths.insert(64); fixedInts.insert(.uint64)
      default: bitwiseWidths.insert(0)
      }
    case .builtin(let op, let args, _):
      switch op {
      case .textChars, .textAppendChar, .textFromChar, .textFirst, .charLiteral:
        characters = true
      case .textCharAtIndex:
        characters = true
        textIndex = true
      case .textUppercased:
        asciiUppercased = true
      case .textLowercased:
        asciiLowercased = true
      case .textDropLast:
        dropLast = true
      case .intBigEndian:
        switch expr.type {
        case .fixedInt(.uint16): byteSwapWidths.insert(16); fixedInts.insert(.uint16)
        case .fixedInt(.uint32): byteSwapWidths.insert(32); fixedInts.insert(.uint32)
        case .fixedInt(.uint64): byteSwapWidths.insert(64); fixedInts.insert(.uint64)
        default: break
        }
      case .textLess, .textGreater, .textLessOrEqual, .textGreaterOrEqual:
        asciiLexLess = true
      case .textStartIndex, .textEndIndex, .textIndexOffset, .textSlicePrefix, .textSliceSuffix, .textSliceRange:
        textIndex = true
      case .seqReversed:
        reverseSeq = true
      case .setFromSeq:
        seqToSet = true
      case .textParseInt:
        parseAsciiInt = true
      case .textParseIntRadix:
        parseAsciiRadix = true
      case .dictionaryDistinctLiteral where args.count > 16:
        mapUnion = true
      default:
        break
      }
    case .collectionClosure(let op, _, _, _, _):
      if op == .lastIndexWhere { seqLastIndex = true }
      if op == .compactMap { seqCompactMap = true }
    case .tryPropagate(_, _, let errorType):
      visit(type: errorType)
    default:
      break
    }
    expr.forEachChild { child, binders in
      for binder in binders { visit(type: binder.type) }
      visit(expr: child)
    }
  }
}

// The truncating definitions retain LemmaScript's names for portable proof additions.
// They are the proven, nonnegative-quotient definitions from the previous backend.
func emitDafnySupport(options: DafnyOptions = .init(), names: DafnyNameAllocator? = nil) throws -> String {
  let needs = DafnySupportNeeds.collect(options: options)
  return emitCoreSequenceSupport(needs: needs)
    + emitAsciiParsingSupport(needs: needs)
    + (try emitTextAndDataSupport(options: options, needs: needs))
    + emitBitwiseSupport(needs: needs)
    + emitNominalSupport(options: options, names: names)
    + emitCheckedModelSupport(options: options)
}

private func emitCoreSequenceSupport(needs: DafnySupportNeeds) -> String {
  var result = """
    function JSTruncDiv(a: int, b: int): int
      requires b != 0
    {
      var q := (if a < 0 then -a else a) / (if b < 0 then -b else b);
      if (a < 0) != (b < 0) then -q else q
    }

    function JSRem(a: int, b: int): int
      requires b != 0
    {
      var r := (if a < 0 then -a else a) % (if b < 0 then -b else b);
      if a < 0 then -r else r
    }

    function DropFirst<T>(s: seq<T>, n: int): seq<T>
      requires n >= 0
    {
      if n >= |s| then [] else s[n..]
    }

    function PrefixSeq<T>(s: seq<T>, n: int): seq<T>
      requires n >= 0
    {
      if n >= |s| then s else s[..n]
    }

    function SuffixSeq<T>(s: seq<T>, n: int): seq<T>
      requires n >= 0
    {
      if n >= |s| then s else s[|s| - n..]
    }

    predicate Perm<T(==)>(a: seq<T>, b: seq<T>)
    {
      multiset(a) == multiset(b)
    }

    function SeqFilter<T>(s: seq<T>, p: T -> bool): seq<T>
      ensures |SeqFilter(s, p)| <= |s|
      ensures forall x {:nowarn} :: x in SeqFilter(s, p) ==> x in s && p(x)
      ensures forall x {:nowarn} :: x in s && p(x) ==> x in SeqFilter(s, p)
      decreases |s|
    {
      if |s| == 0 then []
      else if p(s[0]) then [s[0]] + SeqFilter(s[1..], p)
      else SeqFilter(s[1..], p)
    }

    function SeqFirst<T>(s: seq<T>, p: T -> bool): Option<T>
      ensures SeqFirst(s, p).Some? ==> SeqFirst(s, p).value in s && p(SeqFirst(s, p).value)
      ensures SeqFirst(s, p).None? ==> forall i {:nowarn} :: 0 <= i < |s| ==> !p(s[i])
      decreases |s|
    {
      if |s| == 0 then None
      else if p(s[0]) then Some(s[0])
      else SeqFirst(s[1..], p)
    }

    function SeqFirstIndexFrom<T>(s: seq<T>, p: T -> bool, start: int): Option<int>
      requires 0 <= start <= |s|
      ensures SeqFirstIndexFrom(s, p, start).Some? ==>
        start <= SeqFirstIndexFrom(s, p, start).value < |s|
        && p(s[SeqFirstIndexFrom(s, p, start).value])
        && (forall j {:nowarn} :: start <= j < SeqFirstIndexFrom(s, p, start).value ==> !p(s[j]))
      ensures SeqFirstIndexFrom(s, p, start).None? ==>
        forall i {:nowarn} :: start <= i < |s| ==> !p(s[i])
      decreases |s| - start
    {
      if start == |s| then None
      else if p(s[start]) then Some(start)
      else SeqFirstIndexFrom(s, p, start + 1)
    }

    function SeqFirstIndex<T>(s: seq<T>, p: T -> bool): Option<int>
      ensures SeqFirstIndex(s, p).Some? ==>
        0 <= SeqFirstIndex(s, p).value < |s|
        && p(s[SeqFirstIndex(s, p).value])
        && (forall j {:nowarn} :: 0 <= j < SeqFirstIndex(s, p).value ==> !p(s[j]))
      ensures SeqFirstIndex(s, p).None? ==>
        forall i {:nowarn} :: 0 <= i < |s| ==> !p(s[i])
    {
      SeqFirstIndexFrom(s, p, 0)
    }

    """
  if needs.seqLastIndex {
    result += """
      function SeqLastIndexFrom<T>(s: seq<T>, p: T -> bool, i: int): Option<int>
        requires 0 <= i <= |s|
        ensures SeqLastIndexFrom(s, p, i).Some? ==>
          0 <= SeqLastIndexFrom(s, p, i).value < i
          && p(s[SeqLastIndexFrom(s, p, i).value])
          && (forall j {:nowarn} :: SeqLastIndexFrom(s, p, i).value < j < i ==> !p(s[j]))
        ensures SeqLastIndexFrom(s, p, i).None? ==>
          forall j {:nowarn} :: 0 <= j < i ==> !p(s[j])
        decreases i
      {
        if i == 0 then None
        else if p(s[i - 1]) then Some(i - 1)
        else SeqLastIndexFrom(s, p, i - 1)
      }

      function SeqLastIndex<T>(s: seq<T>, p: T -> bool): Option<int>
        ensures SeqLastIndex(s, p).Some? ==>
          0 <= SeqLastIndex(s, p).value < |s|
          && p(s[SeqLastIndex(s, p).value])
          && (forall j {:nowarn} :: SeqLastIndex(s, p).value < j < |s| ==> !p(s[j]))
        ensures SeqLastIndex(s, p).None? ==>
          forall i {:nowarn} :: 0 <= i < |s| ==> !p(s[i])
      {
        SeqLastIndexFrom(s, p, |s|)
      }

      """
  }
  result += "datatype Option<+T> = None | Some(value: T)\n"
  result += "datatype SwiftResult<+T, +E> = Ok(value: T) | Err(error: E)\n"
  if needs.anyError {
    result += "datatype SwiftAnyError = AnyError\n"
  }
  if needs.ranges {
    result += "datatype SwiftRange<+T> = MakeRange(lowerBound: T, upperBound: T)\n"
    result += "datatype SwiftClosedRange<+T> = MakeClosedRange(lowerBound: T, upperBound: T)\n"
  }
  if needs.reverseSeq {
    result += """
      function ReverseSeq<T>(s: seq<T>): seq<T>
        ensures |ReverseSeq(s)| == |s|
        ensures forall i :: 0 <= i < |s| ==> ReverseSeq(s)[i] == s[|s| - 1 - i]
      {
        seq(|s|, i requires 0 <= i < |s| => s[|s| - 1 - i])
      }
      """ + "\n"
  }
  if needs.seqToSet {
    result += """
      function SeqToSet<T>(s: seq<T>): set<T>
        ensures |SeqToSet(s)| <= |s|
        ensures SeqToSet(s) == (set x | x in s)
      {
        if |s| == 0 then {} else {s[0]} + SeqToSet(s[1..])
      }
      """ + "\n"
  }
  if needs.seqCompactMap {
    result += """
      function SeqCompactMap<T, U>(s: seq<T>, f: T -> Option<U>): seq<U>
        ensures |SeqCompactMap(s, f)| <= |s|
        ensures |SeqCompactMap(s, f)| == |s| <==> (forall i :: 0 <= i < |s| ==> f(s[i]).Some?)
        ensures |SeqCompactMap(s, f)| == |s| ==>
          forall i :: 0 <= i < |s| ==> f(s[i]).Some? && SeqCompactMap(s, f)[i] == f(s[i]).value
        ensures forall v :: v in SeqCompactMap(s, f) ==> exists x :: x in s && f(x) == Some(v)
        decreases |s|
      {
        if |s| == 0 then []
        else if |s| == 1 then
          var mapped := f(s[0]);
          if mapped.Some? then [mapped.value] else []
        else
          var rest := SeqCompactMap(s[1..], f);
          var mapped := f(s[0]);
          if mapped.Some? then [mapped.value] + rest else rest
      }
      """ + "\n"
  }
  if needs.mapUnion {
    result += """
      function {:opaque} MapFromSeq<K(==), V>(entries: seq<(K, V)>): map<K, V>
        ensures |MapFromSeq(entries)| <= |entries|
        ensures forall k :: k in MapFromSeq(entries) ==> (k, MapFromSeq(entries)[k]) in entries
        ensures forall i :: 0 <= i < |entries| ==> entries[i].0 in MapFromSeq(entries)
        ensures (forall i, j :: 0 <= i < j < |entries| ==> entries[i].0 != entries[j].0) ==>
          forall i :: 0 <= i < |entries| ==> MapFromSeq(entries)[entries[i].0] == entries[i].1
        decreases |entries|
      {
        if |entries| == 0 then map[]
        else MapFromSeq(entries[..|entries| - 1])[entries[|entries| - 1].0 := entries[|entries| - 1].1]
      }
      """ + "\n"
  }
  return result
}

private func emitAsciiParsingSupport(needs: DafnySupportNeeds) -> String {
  var result = ""
  if needs.parseAsciiInt {
    result += """
      function ParseAsciiDigits(s: string): Option<nat>
        decreases |s|
      {
        if |s| == 0 then None
        else if |s| == 1 then
          if '0' <= s[0] <= '9' then Some((s[0] as int) - 48) else None
        else if |s| == 2 then
          if '0' <= s[0] <= '9' && '0' <= s[1] <= '9' then Some(((s[0] as int) - 48) * 10 + ((s[1] as int) - 48)) else None
        else
          var last := s[|s| - 1];
          if '0' <= last <= '9' then
            var prefix := ParseAsciiDigits(s[..|s| - 1]);
            if prefix.Some? then Some(prefix.value * 10 + ((last as int) - 48)) else None
          else None
      }
      function ParseAsciiSigned(s: string): Option<int>
      {
        if |s| == 0 then None
        else if s[0] == '-' then
          var mag := ParseAsciiDigits(s[1..]);
          if mag.Some? then Some(-(mag.value as int)) else None
        else if s[0] == '+' then
          var mag := ParseAsciiDigits(s[1..]);
          if mag.Some? then Some(mag.value as int) else None
        else
          var mag := ParseAsciiDigits(s);
          if mag.Some? then Some(mag.value as int) else None
      }
      function ParseAsciiUnsigned(s: string): Option<nat>
      {
        if |s| == 0 then None
        else if s[0] == '-' then
          var mag := ParseAsciiDigits(s[1..]);
          if mag.Some? && mag.value == 0 then Some(0) else None
        else if s[0] == '+' then ParseAsciiDigits(s[1..])
        else ParseAsciiDigits(s)
      }
      """ + "\n"
  }
  if needs.parseAsciiRadix {
    result += """
      function AsciiDigitValue(c: char, radix: int): Option<nat>
        requires 2 <= radix <= 36
        ensures AsciiDigitValue(c, radix).Some? ==> AsciiDigitValue(c, radix).value < radix
      {
        var v: int :=
          if '0' <= c <= '9' then (c as int) - 48
          else if 'a' <= c <= 'z' then (c as int) - 87
          else if 'A' <= c <= 'Z' then (c as int) - 55
          else -1;
        if 0 <= v < radix then Some(v) else None
      }
      function ParseAsciiRadixDigits(s: string, radix: int): Option<nat>
        requires 2 <= radix <= 36
        decreases |s|
      {
        if |s| == 0 then None
        else if |s| == 1 then AsciiDigitValue(s[0], radix)
        else if |s| == 2 then
          var d0 := AsciiDigitValue(s[0], radix);
          var d1 := AsciiDigitValue(s[1], radix);
          if d0.Some? && d1.Some? then Some(d0.value * radix + d1.value) else None
        else
          var d := AsciiDigitValue(s[|s| - 1], radix);
          if d.Some? then
            var prefix := ParseAsciiRadixDigits(s[..|s| - 1], radix);
            if prefix.Some? then Some(prefix.value * radix + d.value) else None
          else None
      }
      function ParseAsciiRadixSigned(s: string, radix: int): Option<int>
        requires 2 <= radix <= 36
      {
        if |s| == 0 then None
        else if s[0] == '-' then
          var mag := ParseAsciiRadixDigits(s[1..], radix);
          if mag.Some? then Some(-(mag.value as int)) else None
        else if s[0] == '+' then
          var mag := ParseAsciiRadixDigits(s[1..], radix);
          if mag.Some? then Some(mag.value as int) else None
        else
          var mag := ParseAsciiRadixDigits(s, radix);
          if mag.Some? then Some(mag.value as int) else None
      }
      function ParseAsciiRadixUnsigned(s: string, radix: int): Option<nat>
        requires 2 <= radix <= 36
      {
        if |s| == 0 then None
        else if s[0] == '-' then
          var mag := ParseAsciiRadixDigits(s[1..], radix);
          if mag.Some? && mag.value == 0 then Some(0) else None
        else if s[0] == '+' then ParseAsciiRadixDigits(s[1..], radix)
        else ParseAsciiRadixDigits(s, radix)
      }
      """ + "\n"
  }
  return result
}

private func emitTextAndDataSupport(options: DafnyOptions, needs: DafnySupportNeeds) throws -> String {
  var result = "\n"
  result += "function MapAddUnique<K, V>(values: map<K, V>, key: K, value: V): map<K, V>\n"
    + "  requires key !in values\n{ values[key := value] }\n\n"
  result += try dafnyTextSupport(profile: options.textProfile, literals: options.textLiterals,
    includeCharacters: needs.characters)
  if needs.textIndex {
    result += "datatype SwiftTextIndex = SwiftTextIndex(source: SwiftText, offset: int)\n"
  }
  if needs.asciiUppercased {
    result += """
      function AsciiUpperChar(c: char): char
        requires c as int < 128 && c as int != 13
        ensures AsciiUpperChar(c) as int < 128 && AsciiUpperChar(c) as int != 13
      {
        if 'a' <= c <= 'z' then ((c as int) - 32) as char else c
      }
      function AsciiUppercased(s: SwiftText): SwiftText
        ensures |AsciiUppercased(s)| == |s|
        ensures forall i :: 0 <= i < |s| ==> AsciiUppercased(s)[i] == AsciiUpperChar(s[i])
      {
        seq(|s|, i requires 0 <= i < |s| => AsciiUpperChar(s[i]))
      }
      """ + "\n"
  }
  if needs.asciiLowercased {
    result += """
      function AsciiLowerChar(c: char): char
        requires c as int < 128 && c as int != 13
        ensures AsciiLowerChar(c) as int < 128 && AsciiLowerChar(c) as int != 13
      {
        if 'A' <= c <= 'Z' then ((c as int) + 32) as char else c
      }
      function AsciiLowercased(s: SwiftText): SwiftText
        ensures |AsciiLowercased(s)| == |s|
        ensures forall i :: 0 <= i < |s| ==> AsciiLowercased(s)[i] == AsciiLowerChar(s[i])
      {
        seq(|s|, i requires 0 <= i < |s| => AsciiLowerChar(s[i]))
      }
      """ + "\n"
  }
  if needs.dropLast {
    result += """
      function DropLast<T>(s: seq<T>, n: int): seq<T>
        requires n >= 0
      {
        if n >= |s| then [] else s[..|s| - n]
      }
      """ + "\n"
  }
  if options.textProfile == "asciiNoCR" && needs.asciiLexLess {
    result += """
      function AsciiLexLess(a: SwiftText, b: SwiftText): bool
        decreases |a| + |b|
      {
        if |b| == 0 then false
        else if |a| == 0 then true
        else if a[0] != b[0] then (a[0] as int) < (b[0] as int)
        else AsciiLexLess(a[1..], b[1..])
      }
      lemma AsciiLexLessStrictTotalOrder(a: SwiftText, b: SwiftText)
        ensures !AsciiLexLess(a, a)
        ensures !(AsciiLexLess(a, b) && AsciiLexLess(b, a))
        ensures a != b ==> (AsciiLexLess(a, b) || AsciiLexLess(b, a))
        decreases |a| + |b|
      {
        if |a| > 0 && |b| > 0 && a[0] == b[0] {
          AsciiLexLessStrictTotalOrder(a[1..], b[1..]);
        } else if |a| > 0 {
          AsciiLexLessStrictTotalOrder(a[1..], "");
        }
      }
      """ + "\n"
  }
  result += "type SwiftUInt8 = value: int | 0 <= value <= 255 witness 0\n"
  if needs.data {
    result += "datatype SwiftData = MakeSwiftData(bytes: seq<SwiftUInt8>, startIndex: int)\n"
  }
  if needs.uuid {
    result += "type SwiftUUID(==, !new)\n"
  }
  result += "function AsUInt8(value: int): SwiftUInt8 requires 0 <= value <= 255 { value }\n"
  for kind in FixedIntKind.allCases where needs.fixedInts.contains(kind) {
    result += "type \(kind.dafnyTypeName) = value: int | \(kind.minLiteral) <= value <= \(kind.maxLiteral) witness 0\n"
    result += "function \(kind.asHelperName)(value: int): \(kind.dafnyTypeName) requires \(kind.minLiteral) <= value <= \(kind.maxLiteral) { value }\n"
  }
  if needs.byteSwapWidths.contains(16) {
    result += """
      function ByteSwapUInt16(x: SwiftUInt16): SwiftUInt16
      {
        var b0 := (x as int) % 256;
        var b1 := ((x as int) / 256) % 256;
        AsSwiftUInt16(b0 * 256 + b1)
      }
      """ + "\n"
  }
  if needs.byteSwapWidths.contains(32) {
    result += """
      function ByteSwapUInt32(x: SwiftUInt32): SwiftUInt32
      {
        var v := x as int;
        var b0 := v % 256;
        var b1 := (v / 256) % 256;
        var b2 := (v / 65536) % 256;
        var b3 := (v / 16777216) % 256;
        AsSwiftUInt32(b0 * 16777216 + b1 * 65536 + b2 * 256 + b3)
      }
      """ + "\n"
  }
  if needs.byteSwapWidths.contains(64) {
    result += """
      function ByteSwapUInt64(x: SwiftUInt64): SwiftUInt64
      {
        var v := x as int;
        var b0 := v % 256;
        var b1 := (v / 256) % 256;
        var b2 := (v / 65536) % 256;
        var b3 := (v / 16777216) % 256;
        var b4 := (v / 4294967296) % 256;
        var b5 := (v / 1099511627776) % 256;
        var b6 := (v / 281474976710656) % 256;
        var b7 := (v / 72057594037927936) % 256;
        AsSwiftUInt64(b0 * 72057594037927936 + b1 * 281474976710656 + b2 * 1099511627776 + b3 * 4294967296 + b4 * 16777216 + b5 * 65536 + b6 * 256 + b7)
      }
      """ + "\n"
  }
  return result
}

private func emitBitwiseSupport(needs: DafnySupportNeeds) -> String {
  var result = ""
  if !needs.bitwiseWidths.isEmpty {
    result += """
      function Pow2(n: nat): nat
        ensures Pow2(n) >= 1
        ensures n > 0 ==> Pow2(n) >= 2
        ensures n == 4 ==> Pow2(n) == 16
        ensures n == 7 ==> Pow2(n) == 128
        ensures n == 8 ==> Pow2(n) == 256
      {
        if n == 0 then 1
        else if n == 4 then 16
        else if n == 7 then 128
        else if n == 8 then 256
        else 2 * Pow2(n - 1)
      }
      function BitShrNat(a: nat, s: nat): nat
        ensures BitShrNat(a, s) <= a
        ensures s > 0 && a > 0 ==> BitShrNat(a, s) < a
        ensures s == 4 ==> BitShrNat(a, s) == a / 16
        ensures s == 7 ==> BitShrNat(a, s) == a / 128
        ensures s == 8 ==> BitShrNat(a, s) == a / 256
        decreases s
      {
        if s == 0 then a
        else if s == 4 then a / 16
        else if s == 7 then a / 128
        else if s == 8 then a / 256
        else BitShrNat(a / 2, s - 1)
      }
      function BitAndNat(a: nat, b: nat): nat
        ensures BitAndNat(a, b) <= a && BitAndNat(a, b) <= b
        ensures b == 3 ==> BitAndNat(a, b) == a % 4
        ensures b == 15 ==> BitAndNat(a, b) == a % 16
        ensures b == 127 ==> BitAndNat(a, b) == a % 128
        ensures b == 128 ==> BitAndNat(a, b) == (if (a / 128) % 2 == 1 then 128 else 0)
        ensures b == 255 ==> BitAndNat(a, b) == a % 256
        decreases a
      {
        if a == 0 || b == 0 then 0
        else if b == 3 then a % 4
        else if b == 15 then a % 16
        else if b == 127 then a % 128
        else if b == 128 then (if (a / 128) % 2 == 1 then 128 else 0)
        else if b == 255 then a % 256
        else (if a % 2 == 1 && b % 2 == 1 then 1 else 0) + 2 * BitAndNat(a / 2, b / 2)
      }
      function BitOrBounded(a: nat, b: nat, bound: nat): nat
        requires bound > 0 && a < bound && b < bound
        ensures BitOrBounded(a, b, bound) < bound
        ensures BitOrBounded(a, b, bound) >= a && BitOrBounded(a, b, bound) >= b
        ensures BitOrBounded(a, b, bound) <= a + b
        ensures (BitOrBounded(a, b, bound) == 0) <==> (a == 0 && b == 0)
        ensures bound % 256 == 0 && a % 256 == 0 && b < 256 ==> BitOrBounded(a, b, bound) == a + b
        ensures bound % 256 == 0 && a == 128 && b < 128 ==> BitOrBounded(a, b, bound) == 128 + b
        decreases bound
      {
        if a == 0 then b
        else if b == 0 then a
        else if bound == 1 then 0
        else if bound % 256 == 0 && a % 256 == 0 && b < 256 then a + b
        else if bound % 256 == 0 && a == 128 && b < 128 then 128 + b
        else if bound % 2 == 0 then
          (if a % 2 == 1 || b % 2 == 1 then 1 else 0) + 2 * BitOrBounded(a / 2, b / 2, bound / 2)
        else if a >= b then a else b
      }
      function BitXorBounded(a: nat, b: nat, bound: nat): nat
        requires bound > 0 && a < bound && b < bound
        ensures BitXorBounded(a, b, bound) < bound
        ensures BitXorBounded(a, b, bound) <= a + b
        ensures (BitXorBounded(a, b, bound) == 0) <==> (a == b)
        decreases bound
      {
        if a == 0 then b
        else if b == 0 then a
        else if bound == 1 then 0
        else if bound % 2 == 0 then
          (if (a % 2) != (b % 2) then 1 else 0) + 2 * BitXorBounded(a / 2, b / 2, bound / 2)
        else if a == b then 0
        else if a > b then a else b
      }

      """
    for (bits, ty, bound) in [
      (8, "SwiftUInt8", "256"),
      (16, "SwiftUInt16", "65536"),
      (32, "SwiftUInt32", "4294967296"),
      (64, "SwiftUInt64", "18446744073709551616"),
    ] where needs.bitwiseWidths.contains(bits) {
      result += """
        function BitAnd\(bits)(a: \(ty), b: \(ty)): \(ty)
          ensures BitAnd\(bits)(a, b) <= a && BitAnd\(bits)(a, b) <= b
          ensures b == 15 ==> BitAnd\(bits)(a, b) == a % 16
          ensures b == 127 ==> BitAnd\(bits)(a, b) == a % 128
          ensures b == 128 ==> BitAnd\(bits)(a, b) == (if (a / 128) % 2 == 1 then 128 else 0)
          ensures b == 255 ==> BitAnd\(bits)(a, b) == a % 256
        { BitAndNat(a, b) }
        function BitOr\(bits)(a: \(ty), b: \(ty)): \(ty)
          ensures BitOr\(bits)(a, b) >= a && BitOr\(bits)(a, b) >= b
          ensures BitOr\(bits)(a, b) <= a + b
          ensures (BitOr\(bits)(a, b) == 0) <==> (a == 0 && b == 0)
          ensures a % 256 == 0 && b < 256 ==> BitOr\(bits)(a, b) == a + b
          ensures a == 128 && b < 128 ==> BitOr\(bits)(a, b) == 128 + b
        { BitOrBounded(a, b, \(bound)) }
        function BitXor\(bits)(a: \(ty), b: \(ty)): \(ty)
          ensures BitXor\(bits)(a, b) <= a + b
          ensures (BitXor\(bits)(a, b) == 0) <==> (a == b)
        { BitXorBounded(a, b, \(bound)) }
        function BitShl\(bits)(a: \(ty), s: int): \(ty)
          requires 0 <= s < \(bits)
          ensures s == 8 && a * 256 < \(bound) ==> BitShl\(bits)(a, s) == a * 256 && BitShl\(bits)(a, s) % 256 == 0
        { (a * Pow2(s)) % \(bound) }
        function BitShr\(bits)(a: \(ty), s: int): \(ty)
          requires 0 <= s < \(bits)
          ensures BitShr\(bits)(a, s) <= a
          ensures s > 0 && a > 0 ==> BitShr\(bits)(a, s) < a
          ensures s == 4 ==> BitShr\(bits)(a, s) == a / 16
          ensures s == 7 ==> BitShr\(bits)(a, s) == a / 128
          ensures s == 8 ==> BitShr\(bits)(a, s) == a / 256
        { BitShrNat(a, s) }

        """
    }
    if needs.bitwiseWidths.contains(0) {
      result += """
        function BitAndInt(a: int, b: int): int
          requires (a >= 0 || b >= 0) && \(swiftIntMinimum) <= a <= \(swiftIntMaximum) && \(swiftIntMinimum) <= b <= \(swiftIntMaximum)
          ensures 0 <= BitAndInt(a, b) <= \(swiftIntMaximum)
          ensures a >= 0 ==> BitAndInt(a, b) <= a
          ensures b >= 0 ==> BitAndInt(a, b) <= b
          ensures a >= 0 && b == 3 ==> BitAndInt(a, b) == a % 4
          ensures a >= 0 && b == 15 ==> BitAndInt(a, b) == a % 16
          ensures a >= 0 && b == 127 ==> BitAndInt(a, b) == a % 128
          ensures a >= 0 && b == 128 ==> BitAndInt(a, b) == (if (a / 128) % 2 == 1 then 128 else 0)
          ensures a >= 0 && b == 255 ==> BitAndInt(a, b) == a % 256
          ensures a >= 0 && b == -4 ==> BitAndInt(a, b) == a - (a % 4)
        {
          if a >= 0 && b >= 0 then BitAndNat(a, b)
          else if a >= 0 then a - BitAndNat(a, -b - 1)
          else b - BitAndNat(b, -a - 1)
        }
        function BitOrInt(a: int, b: int): int
          requires 0 <= a <= \(swiftIntMaximum) && 0 <= b <= \(swiftIntMaximum)
          ensures 0 <= BitOrInt(a, b) <= \(swiftIntMaximum)
          ensures BitOrInt(a, b) >= a && BitOrInt(a, b) >= b
          ensures BitOrInt(a, b) <= a + b
          ensures a % 256 == 0 && b < 256 ==> BitOrInt(a, b) == a + b
          ensures a == 128 && b < 128 ==> BitOrInt(a, b) == 128 + b
        { BitOrBounded(a, b, 9223372036854775808) }
        function BitXorInt(a: int, b: int): int
          requires 0 <= a <= \(swiftIntMaximum) && 0 <= b <= \(swiftIntMaximum)
          ensures 0 <= BitXorInt(a, b) <= \(swiftIntMaximum)
          ensures BitXorInt(a, b) <= a + b
        { BitXorBounded(a, b, 9223372036854775808) }
        function BitShlInt(a: int, s: int): int
          requires 0 <= a <= \(swiftIntMaximum) && 0 <= s < 63
          requires a * Pow2(s) <= \(swiftIntMaximum)
          ensures 0 <= BitShlInt(a, s) <= \(swiftIntMaximum)
          ensures BitShlInt(a, s) == a * Pow2(s)
          ensures s == 8 ==> BitShlInt(a, s) == a * 256 && BitShlInt(a, s) % 256 == 0
        { a * Pow2(s) }
        function BitShrInt(a: int, s: int): int
          requires 0 <= a <= \(swiftIntMaximum) && 0 <= s < 63
          ensures 0 <= BitShrInt(a, s) <= a
          ensures s > 0 && a > 0 ==> BitShrInt(a, s) < a
          ensures s == 4 ==> BitShrInt(a, s) == a / 16
          ensures s == 7 ==> BitShrInt(a, s) == a / 128
          ensures s == 8 ==> BitShrInt(a, s) == a / 256
        { BitShrNat(a, s) }

        """
    }
  }
  result += "\n"
  return result
}

private func emitNominalSupport(options: DafnyOptions, names: DafnyNameAllocator?) -> String {
  var result = ""
  if !options.opaqueTypes.isEmpty {
    let opaqueContext = DafnyContext(options: options, names: names)
    for opaque in options.opaqueTypes {
      let chars = opaque.capability.supportsEquatable ? "==, !new" : "!new"
      result += "type {:axiom} \(opaqueContext.datatype(opaque.id))(\(chars))\n"
    }
    result += "\n"
  }
  for shape in options.datatypes {
    guard !shape.constructors.isEmpty else { continue }
    var dtContext = DafnyContext(options: options, names: names)
    let dtGenerics: String
    if shape.generics.isEmpty {
      dtGenerics = ""
    } else {
      let params = shape.generics.map { generic in
        let name = dtContext.names.allocate(.typeParameter(generic), preferred: generic)
        return shape.equatableGenerics.contains(generic) ? "\(name)(==)" : name
      }
      dtGenerics = "<\(params.joined(separator: ", "))>"
    }
    let constructors = shape.constructors.map { constructor in
      let fields = constructor.fields.map { "\(dtContext.variable($0.id)): \(dtContext.type($0.type))" }.joined(separator: ", ")
      return dtContext.constructor(constructor.id) + (fields.isEmpty ? "" : "(\(fields))")
    }
    result += "datatype \(dtContext.datatype(shape.id))\(dtGenerics) = \(constructors.joined(separator: " | "))\n\n"
  }
  return result
}

private func emitCheckedModelSupport(options: DafnyOptions) -> String {
  guard options.integerModel == .swiftChecked else { return "" }
  return """
    type SwiftInt = value: int | \(swiftIntMinimum) <= value <= \(swiftIntMaximum) witness 0
    type SwiftArray<T> = value: seq<T> | |value| <= \(swiftIntMaximum) witness []
    type SwiftSet<T> = value: set<T> | |value| <= \(swiftIntMaximum) witness {}
    type SwiftMap<K, V> = value: map<K, V> | |value| <= \(swiftIntMaximum) witness map[]
    lemma MapKeysUnionBound<K, V>(m: map<K, V>, a: map<K, V>, b: map<K, V>)
      requires m.Keys == a.Keys + b.Keys
      ensures |m| <= |a| + |b|
    {
      assert |m| == |m.Keys|;
      assert |a.Keys + b.Keys| <= |a.Keys| + |b.Keys|;
      assert |a| == |a.Keys| && |b| == |b.Keys|;
    }
    ghost predicate InInt64(value: int) { \(swiftIntMinimum) <= value <= \(swiftIntMaximum) }
    function AsInt64(value: int): SwiftInt requires InInt64(value) { value }

    """
}

