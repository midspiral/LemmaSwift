// The renderings interpolation needs, defined in Dafny rather than trusted: an integer's decimal
// text as Swift's `"\(n)"` spells it — a minus sign for negatives, no leading zeros, `"0"` for
// zero — and `true`/`false`. Both are proved to be ASCII, which is what lets every profile carry
// them: the ASCII-no-CR obligation follows from the digit range, and normalization leaves ASCII
// text unchanged. Fuel lets Dafny evaluate a literal's rendering to the width of an Int64.

enum DafnyDescriptionPrelude {
  static let integer = """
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


    """

  static let boolean = """
    function BoolToString(b: bool): string
      ensures IsASCII(BoolToString(b))
    {
      if b then "true" else "false"
    }


    """
}
