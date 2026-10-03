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
datatype Option<T> = None | Some(value: T)

function MapAddUnique<K, V>(values: map<K, V>, key: K, value: V): map<K, V>
  requires key !in values
{ values[key := value] }

// Text profile: ascii-no-cr-1.
// Text is a Unicode scalar sequence; only the selected profile's operations are admitted.
// Caller premise: every reachable String is ASCII without CR; the verifier does not insert a runtime check.
predicate IsASCII(s: string)
{ forall i :: 0 <= i < |s| ==> s[i] as int < 128 }

predicate IsASCIIWithoutCR(s: string)
{ forall i :: 0 <= i < |s| ==> s[i] as int < 128 && s[i] as int != 13 }
function UTF8ScalarLength(c: char): int
  ensures 1 <= UTF8ScalarLength(c) <= 4
{
  if c as int < 0x80 then 1
  else if c as int < 0x800 then 2
  else if c as int < 0x10000 then 3
  else 4
}

function UTF8Length(s: string): int
  ensures |s| <= UTF8Length(s) <= 4 * |s|
{
  if |s| == 0 then 0 else UTF8ScalarLength(s[0]) + UTF8Length(s[1..])
}

lemma UTF8LengthAdditive(left: string, right: string)
  ensures UTF8Length(left + right) == UTF8Length(left) + UTF8Length(right)
{
  if |left| == 0 {
    assert left + right == right;
  } else {
    assert (left + right)[1..] == left[1..] + right;
    UTF8LengthAdditive(left[1..], right);
  }
}

function ConcatString(left: string, right: string): string
  ensures UTF8Length(ConcatString(left, right)) == UTF8Length(left) + UTF8Length(right)
  ensures |ConcatString(left, right)| == |left| + |right|
  ensures IsASCIIWithoutCR(left) && IsASCIIWithoutCR(right) ==> IsASCIIWithoutCR(ConcatString(left, right))
{
  UTF8LengthAdditive(left, right);
  left + right
}


type SwiftText = s: string | IsASCIIWithoutCR(s) && UTF8Length(s) <= 9223372036854775807 witness ""
type SwiftCharacter = SwiftText // Character source types are rejected outside grapheme.

predicate TextSequenceContains(values: seq<SwiftText>, target: SwiftText)
{
  target in values
}

predicate IsDecimalText(s: string)
{
  forall i :: 0 <= i < |s| ==> s[i] as int == 45 || (48 <= s[i] as int <= 57)
}

function DigitChar(d: int): char
  requires 0 <= d < 10
  ensures 48 <= DigitChar(d) as int <= 57
{
  ('0' as int + d) as char
}

function {:fuel 25} NatToString(n: int): string
  requires n >= 0
  decreases n
  ensures |NatToString(n)| >= 1 && IsDecimalText(NatToString(n)) && IsASCII(NatToString(n))
{
  if n < 10 then [DigitChar(n)] else NatToString(n / 10) + [DigitChar(n % 10)]
}

function IntToString(n: int): string
  ensures |IntToString(n)| >= 1 && IsDecimalText(IntToString(n)) && IsASCII(IntToString(n))
{
  if n < 0 then "-" + NatToString(-n) else NatToString(n)
}

function BoolToString(b: bool): string
  ensures IsASCII(BoolToString(b))
{
  if b then "true" else "false"
}

type SwiftUInt8 = value: int | 0 <= value <= 255 witness 0
function AsUInt8(value: int): SwiftUInt8 requires 0 <= value <= 255 { value }

