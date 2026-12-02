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
datatype Option<+T> = None | Some(value: T)
datatype SwiftResult<+T, +E> = Ok(value: T) | Err(error: E)
datatype SwiftRange<+T> = MakeRange(lowerBound: T, upperBound: T)
datatype SwiftClosedRange<+T> = MakeClosedRange(lowerBound: T, upperBound: T)

function MapAddUnique<K, V>(values: map<K, V>, key: K, value: V): map<K, V>
  requires key !in values
{ values[key := value] }

// Text profile: ascii-no-cr-1.
// Caller premise: every reachable String is ASCII without CR; the verifier does not insert a runtime check.
predicate IsASCIIWithoutCR(s: string)
{ forall i :: 0 <= i < |s| ==> s[i] as int < 128 && s[i] as int != 13 }

type SwiftText = s: string | IsASCIIWithoutCR(s) && |s| <= 9223372036854775807 witness ""

type SwiftCharacter = c: char | c as int < 128 && c as int != 13 witness 'a'

function StringChars(s: SwiftText): seq<SwiftCharacter>
  ensures |StringChars(s)| == |s|
  ensures forall i :: 0 <= i < |s| ==> StringChars(s)[i] == s[i]
{
  seq(|s|, i requires 0 <= i < |s| => s[i] as SwiftCharacter)
}

function ConcatString(left: SwiftText, right: SwiftText): SwiftText
  requires |left| + |right| <= 9223372036854775807
  ensures |ConcatString(left, right)| == |left| + |right|
{
  left + right
}

predicate TextSequenceContains(values: seq<SwiftText>, target: SwiftText)
{
  target in values
}
type SwiftUInt8 = value: int | 0 <= value <= 255 witness 0
datatype SwiftData = MakeSwiftData(bytes: seq<SwiftUInt8>, startIndex: int)
function AsUInt8(value: int): SwiftUInt8 requires 0 <= value <= 255 { value }
function AddUInt8(a: int, b: int): SwiftUInt8
  requires 0 <= a <= 255 && 0 <= b <= 255
  requires 0 <= a + b <= 255
{ a + b }
function SubtractUInt8(a: int, b: int): SwiftUInt8
  requires 0 <= a <= 255 && 0 <= b <= 255
  requires 0 <= a - b <= 255
{ a - b }
function MultiplyUInt8(a: int, b: int): SwiftUInt8
  requires 0 <= a <= 255 && 0 <= b <= 255
  requires 0 <= a * b <= 255
{ a * b }
function DivideUInt8(a: int, b: int): SwiftUInt8
  requires 0 <= a <= 255 && 0 <= b <= 255
  requires b != 0
  requires 0 <= JSTruncDiv(a, b) <= 255
{ JSTruncDiv(a, b) }
function RemainderUInt8(a: int, b: int): SwiftUInt8
  requires 0 <= a <= 255 && 0 <= b <= 255
  requires b != 0
  requires 0 <= JSRem(a, b) <= 255
{ JSRem(a, b) }
type SwiftUInt16 = value: int | 0 <= value <= 65535 witness 0
function AsSwiftUInt16(value: int): SwiftUInt16 requires 0 <= value <= 65535 { value }
type SwiftUInt32 = value: int | 0 <= value <= 4294967295 witness 0
function AsSwiftUInt32(value: int): SwiftUInt32 requires 0 <= value <= 4294967295 { value }
type SwiftUInt64 = value: int | 0 <= value <= 18446744073709551615 witness 0
function AsSwiftUInt64(value: int): SwiftUInt64 requires 0 <= value <= 18446744073709551615 { value }
type SwiftInt32 = value: int | -2147483648 <= value <= 2147483647 witness 0
function AsSwiftInt32(value: int): SwiftInt32 requires -2147483648 <= value <= 2147483647 { value }
type SwiftInt64 = value: int | -9223372036854775808 <= value <= 9223372036854775807 witness 0
function AsSwiftInt64(value: int): SwiftInt64 requires -9223372036854775808 <= value <= 9223372036854775807 { value }
type SwiftUInt = value: int | 0 <= value <= 18446744073709551615 witness 0
function AsSwiftUInt(value: int): SwiftUInt requires 0 <= value <= 18446744073709551615 { value }
function Pow2(n: nat): nat
  ensures Pow2(n) >= 1
  ensures n > 0 ==> Pow2(n) >= 2
  ensures n == 7 ==> Pow2(n) == 128
  ensures n == 8 ==> Pow2(n) == 256
{
  if n == 0 then 1
  else if n == 7 then 128
  else if n == 8 then 256
  else 2 * Pow2(n - 1)
}
function BitShrNat(a: nat, s: nat): nat
  ensures BitShrNat(a, s) <= a
  ensures s > 0 && a > 0 ==> BitShrNat(a, s) < a
  ensures s == 7 ==> BitShrNat(a, s) == a / 128
  ensures s == 8 ==> BitShrNat(a, s) == a / 256
  decreases s
{
  if s == 0 then a
  else if s == 7 then a / 128
  else if s == 8 then a / 256
  else BitShrNat(a / 2, s - 1)
}
function BitAndNat(a: nat, b: nat): nat
  ensures BitAndNat(a, b) <= a && BitAndNat(a, b) <= b
  decreases a
{
  if a == 0 || b == 0 then 0
  else (if a % 2 == 1 && b % 2 == 1 then 1 else 0) + 2 * BitAndNat(a / 2, b / 2)
}
function BitOrBounded(a: nat, b: nat, bound: nat): nat
  requires bound > 0 && a < bound && b < bound
  ensures BitOrBounded(a, b, bound) < bound
  ensures BitOrBounded(a, b, bound) >= a && BitOrBounded(a, b, bound) >= b
  ensures BitOrBounded(a, b, bound) <= a + b
  decreases bound
{
  if a == 0 then b
  else if b == 0 then a
  else if bound == 1 then 0
  else if bound % 2 == 0 then
    (if a % 2 == 1 || b % 2 == 1 then 1 else 0) + 2 * BitOrBounded(a / 2, b / 2, bound / 2)
  else if a >= b then a else b
}
function BitXorBounded(a: nat, b: nat, bound: nat): nat
  requires bound > 0 && a < bound && b < bound
  ensures BitXorBounded(a, b, bound) < bound
  ensures BitXorBounded(a, b, bound) <= a + b
  decreases bound
{
  if a == 0 then b
  else if b == 0 then a
  else if bound == 1 then 0
  else if bound % 2 == 0 then
    (if (a % 2) != (b % 2) then 1 else 0) + 2 * BitXorBounded(a / 2, b / 2, bound / 2)
  else a
}
function BitAnd8(a: SwiftUInt8, b: SwiftUInt8): SwiftUInt8
  ensures BitAnd8(a, b) <= a && BitAnd8(a, b) <= b
{ BitAndNat(a, b) }
function BitOr8(a: SwiftUInt8, b: SwiftUInt8): SwiftUInt8
  ensures BitOr8(a, b) >= a && BitOr8(a, b) >= b
  ensures BitOr8(a, b) <= a + b
{ BitOrBounded(a, b, 256) }
function BitXor8(a: SwiftUInt8, b: SwiftUInt8): SwiftUInt8
  ensures BitXor8(a, b) <= a + b
{ BitXorBounded(a, b, 256) }
function BitShl8(a: SwiftUInt8, s: int): SwiftUInt8
  requires 0 <= s < 8
{ (a * Pow2(s)) % 256 }
function BitShr8(a: SwiftUInt8, s: int): SwiftUInt8
  requires 0 <= s < 8
  ensures BitShr8(a, s) <= a
  ensures s > 0 && a > 0 ==> BitShr8(a, s) < a
{ BitShrNat(a, s) }
function BitAnd16(a: SwiftUInt16, b: SwiftUInt16): SwiftUInt16
  ensures BitAnd16(a, b) <= a && BitAnd16(a, b) <= b
{ BitAndNat(a, b) }
function BitOr16(a: SwiftUInt16, b: SwiftUInt16): SwiftUInt16
  ensures BitOr16(a, b) >= a && BitOr16(a, b) >= b
  ensures BitOr16(a, b) <= a + b
{ BitOrBounded(a, b, 65536) }
function BitXor16(a: SwiftUInt16, b: SwiftUInt16): SwiftUInt16
  ensures BitXor16(a, b) <= a + b
{ BitXorBounded(a, b, 65536) }
function BitShl16(a: SwiftUInt16, s: int): SwiftUInt16
  requires 0 <= s < 16
{ (a * Pow2(s)) % 65536 }
function BitShr16(a: SwiftUInt16, s: int): SwiftUInt16
  requires 0 <= s < 16
  ensures BitShr16(a, s) <= a
  ensures s > 0 && a > 0 ==> BitShr16(a, s) < a
{ BitShrNat(a, s) }
function BitAnd32(a: SwiftUInt32, b: SwiftUInt32): SwiftUInt32
  ensures BitAnd32(a, b) <= a && BitAnd32(a, b) <= b
{ BitAndNat(a, b) }
function BitOr32(a: SwiftUInt32, b: SwiftUInt32): SwiftUInt32
  ensures BitOr32(a, b) >= a && BitOr32(a, b) >= b
  ensures BitOr32(a, b) <= a + b
{ BitOrBounded(a, b, 4294967296) }
function BitXor32(a: SwiftUInt32, b: SwiftUInt32): SwiftUInt32
  ensures BitXor32(a, b) <= a + b
{ BitXorBounded(a, b, 4294967296) }
function BitShl32(a: SwiftUInt32, s: int): SwiftUInt32
  requires 0 <= s < 32
{ (a * Pow2(s)) % 4294967296 }
function BitShr32(a: SwiftUInt32, s: int): SwiftUInt32
  requires 0 <= s < 32
  ensures BitShr32(a, s) <= a
  ensures s > 0 && a > 0 ==> BitShr32(a, s) < a
{ BitShrNat(a, s) }
function BitAnd64(a: SwiftUInt64, b: SwiftUInt64): SwiftUInt64
  ensures BitAnd64(a, b) <= a && BitAnd64(a, b) <= b
{ BitAndNat(a, b) }
function BitOr64(a: SwiftUInt64, b: SwiftUInt64): SwiftUInt64
  ensures BitOr64(a, b) >= a && BitOr64(a, b) >= b
  ensures BitOr64(a, b) <= a + b
{ BitOrBounded(a, b, 18446744073709551616) }
function BitXor64(a: SwiftUInt64, b: SwiftUInt64): SwiftUInt64
  ensures BitXor64(a, b) <= a + b
{ BitXorBounded(a, b, 18446744073709551616) }
function BitShl64(a: SwiftUInt64, s: int): SwiftUInt64
  requires 0 <= s < 64
{ (a * Pow2(s)) % 18446744073709551616 }
function BitShr64(a: SwiftUInt64, s: int): SwiftUInt64
  requires 0 <= s < 64
  ensures BitShr64(a, s) <= a
  ensures s > 0 && a > 0 ==> BitShr64(a, s) < a
{ BitShrNat(a, s) }
function BitAndInt(a: int, b: int): int
  requires 0 <= a <= 9223372036854775807 && 0 <= b <= 9223372036854775807
  ensures 0 <= BitAndInt(a, b) <= a && BitAndInt(a, b) <= b
{ BitAndNat(a, b) }
function BitOrInt(a: int, b: int): int
  requires 0 <= a <= 9223372036854775807 && 0 <= b <= 9223372036854775807
  ensures 0 <= BitOrInt(a, b) <= 9223372036854775807
  ensures BitOrInt(a, b) >= a && BitOrInt(a, b) >= b
  ensures BitOrInt(a, b) <= a + b
{ BitOrBounded(a, b, 9223372036854775808) }
function BitXorInt(a: int, b: int): int
  requires 0 <= a <= 9223372036854775807 && 0 <= b <= 9223372036854775807
  ensures 0 <= BitXorInt(a, b) <= 9223372036854775807
  ensures BitXorInt(a, b) <= a + b
{ BitXorBounded(a, b, 9223372036854775808) }
function BitShlInt(a: int, s: int): int
  requires 0 <= a <= 9223372036854775807 && 0 <= s < 63
  ensures 0 <= BitShlInt(a, s)
  ensures BitShlInt(a, s) == a * Pow2(s)
{ a * Pow2(s) }
function BitShrInt(a: int, s: int): int
  requires 0 <= a <= 9223372036854775807 && 0 <= s < 63
  ensures 0 <= BitShrInt(a, s) <= a
  ensures s > 0 && a > 0 ==> BitShrInt(a, s) < a
{ BitShrNat(a, s) }

