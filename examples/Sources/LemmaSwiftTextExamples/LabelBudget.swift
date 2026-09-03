// The utf8Bytes text profile on the Talk Timer label case: any user text is admitted, and the
// claims are about its UTF-8 byte budget — never about Swift equality or grapheme count, which a
// scalar sequence does not decide. This module selects `textProfile = "utf8Bytes"`.

//@ pure
//@ verify
//@ ensures \result <==> title.utf8.count <= 64
public func fitsLabelBudget(_ title: String) -> Bool {
  return title.utf8.count <= 64
}

//@ pure
//@ verify
//@ ensures \result.utf8.count == prefix.utf8.count + title.utf8.count
//@ ensures \result.unicodeScalars.count == prefix.unicodeScalars.count + title.unicodeScalars.count
public func tagged(_ prefix: String, _ title: String) -> String {
  return prefix + title
}
